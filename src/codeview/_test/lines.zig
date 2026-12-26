//! The C13 line information of the test programs' PDBs: the lines that map
//! code to the marked source lines, and an inline site's annotations.

const std = @import("std");
const bins = @import("rstd_test_bins");
const cv = @import("../__root__.zig");
const pdb = @import("../../pdb/__root__.zig");
const bytes = @import("../../bytes.zig");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;

/// Every line array of the unit, with virtual offsets.
fn lineArrays(o: *const common.Opened, stream: cv.C13Stream) ![]cv.LineArray {
    var out: std.ArrayList(cv.LineArray) = .empty;
    errdefer {
        for (out.items) |*l| l.deinit(gpa);
        out.deinit(gpa);
    }
    const data = o.c13Data();
    var it = stream.iter();
    while (it.nextKind(.lines)) {
        var headers: std.ArrayList(cv.c13_stream.LinesHeader) = .empty;
        defer headers.deinit(gpa);
        try cv.c13_stream.linesFromSubSections(gpa, &headers, data, .{ .min = it.data_offset, .max = it.data_offset + it.data.len });
        for (headers.items) |h| try out.append(gpa, try cv.c13_stream.lineArrayFromData(gpa, data, o.sectionVoff(h.sec_idx), h));
    }
    return out.toOwnedSlice(gpa);
}

fn freeLineArrays(arrays: []cv.LineArray) void {
    for (arrays) |*l| l.deinit(gpa);
    gpa.free(arrays);
}

test "codeview: C13 lines map code to the marked lines" {
    inline for (.{ .{ bins.prog_c_pdb, "prog.obj", bins.prog_c_src, "prog_add", "prog.c" }, .{ bins.prog_zig_pdb, "prog_zig", bins.prog_zig_src, "add", "prog.zig" } }) |c| {
        var o: common.Opened = try .init(c[0], c[1]);
        defer o.deinit();
        const stream = cv.C13Stream.fromC13(o.c13Data()) orelse return error.NoC13;
        const checksums = stream.fileChksms();
        try testing.expect(checksums.len > 0);
        const arrays = try lineArrays(&o, stream);
        defer freeLineArrays(arrays);
        try testing.expect(arrays.len > 0);

        const proc = common.findProc(o.symbols(), c[3]) orelse return error.NoProc;
        const lo = o.sectionVoff(proc.header.sec) + proc.header.off;
        const hi = lo + proc.header.len;
        const want = common.markLine(c[2], "add_sum");
        try testing.expect(want > 0);
        var found: ?u64 = null;
        for (arrays) |a| {
            for (a.line_nums, a.voffs[0..a.line_nums.len]) |num, voff| {
                if (num != want or voff < lo or voff >= hi) continue;
                const file = cv.c13.fileInfoFromChecksum(checksums, o.strings(), a.file_off) orelse return error.NoFile;
                try testing.expect(std.mem.endsWith(u8, file.name, c[4]));
                if (file.checksum_kind == .md5) try testing.expectEqual(@as(usize, 16), file.checksum.len);
                found = voff;
            }
            // each array's addresses rise, and its end is past its last line
            for (a.voffs[0 .. a.voffs.len - 1], a.voffs[1..]) |x, y| try testing.expect(x <= y);
        }
        const voff = found orelse return error.NoMarkedLine;

        // the accelerator finds the line from the address
        var accel: cv.c13_stream.LinesAccel = try .init(gpa, arrays);
        defer accel.deinit(gpa);
        const at = accel.lineFromVoff(voff);
        try testing.expect(at.len > 0);
        var has = false;
        for (at) |l| has = has or l.line_num == want;
        try testing.expect(has);
        try testing.expectEqual(@as(usize, 0), accel.lineFromVoff(0).len);
    }
}

test "codeview: an inline site's annotations" {
    var o: common.Opened = try .init(bins.prog_c_pdb, "prog.obj");
    defer o.deinit();
    const main = common.findProc(o.symbols(), "main") orelse return error.NoProc;
    const main_lo = o.sectionVoff(main.header.sec) + main.header.off;
    const main_hi = main_lo + main.header.len;

    // the site of prog_twice, an id of IPI
    var site: ?cv.Record = null;
    var it = cv.RecIter.init(main.body, .symbol);
    while (it.next()) |r| if (r.header.kind == @backingInt(cv.SymKind.inlinesite)) {
        site = r;
    };
    const r = site orelse return error.NoInlineSite;
    // zwanzig-disable-next-line optional-unwrap -- the iterator checked the header's size
    const s = bytes.readAt(cv.sym.InlineSite, r.data, 0).?;
    var ipi = try o.leaves(gpa, pdb.FixedStream.ipi);
    defer ipi.deinit(gpa);
    const id = ipi.getLeaf(s.inlinee - cv.kinds.min_complex_type_index) orelse return error.NoLeaf;
    try testing.expectEqual(cv.LeafKind.func_id, id.kind);
    try testing.expectEqualStrings("prog_twice", bytes.cstrAt(id.data, @sizeOf(cv.leaf.FuncId)));

    // its inlinee lines start at the function's first line
    const stream = cv.C13Stream.fromC13(o.c13Data()) orelse return error.NoC13;
    var inlinees: std.ArrayList(cv.c13.InlineeLinesParsed) = .empty;
    defer inlinees.deinit(gpa);
    try cv.c13_stream.inlineeLinesFromSubSections(gpa, &inlinees, stream);
    var accel: cv.c13_stream.InlineeLinesAccel = try .init(gpa, inlinees.items);
    defer accel.deinit(gpa);
    const lines = accel.find(s.inlinee) orelse return error.NoInlineeLines;
    const twice_body = common.markLine(bins.prog_c_src, "twice_body");
    try testing.expect(lines.first_source_ln > 0 and lines.first_source_ln <= twice_body);

    // the annotations: code inside main, at the marked line of prog_twice
    const annots = r.data[@sizeOf(cv.sym.InlineSite)..];
    var d = cv.InlineSiteDecoder.init(lines.file_off, lines.first_source_ln, main_lo);
    var ranges: usize = 0;
    var at_line = false;
    while (true) {
        const step = d.step(annots);
        try testing.expect(step.flags & cv.inline_site.StepFlags.@"error" == 0);
        if (step.flags == 0) break;
        if (step.flags & cv.inline_site.StepFlags.emit_range != 0) {
            try testing.expect(step.range.min >= main_lo and step.range.max <= main_hi and step.range.min < step.range.max);
            ranges += 1;
        }
        if (step.flags & cv.inline_site.StepFlags.emit_line != 0 and step.ln == twice_body) at_line = true;
    }
    try testing.expect(ranges > 0);
    try testing.expect(at_line);

    var parsed = try cv.inline_site.parseInlineBinaryAnnots(gpa, main_lo, lines.*, annots, &.{});
    defer parsed.deinit(gpa);
    try testing.expect(parsed.code_ranges.len > 0);
    try testing.expectEqual(@as(usize, 1), parsed.lines.len);
    const file = cv.c13.fileInfoFromChecksum(stream.fileChksms(), o.strings(), parsed.lines[0].file_off) orelse return error.NoFile;
    try testing.expect(std.mem.endsWith(u8, file.name, "prog.c"));
    try testing.expectEqual(parsed.lines[0].line_nums.len + 1, parsed.lines[0].voffs.len);
    try testing.expect(std.mem.findScalar(u32, parsed.lines[0].line_nums, twice_body) != null);
}
