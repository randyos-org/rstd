//! The converter on the test programs' PDBs (`build/testbins.zig`):
//! converted, baked, read back with `rstd.rdi`, and checked against the
//! PDB read with `rstd.codeview` and against the sources' marked lines.

const std = @import("std");
const bins = @import("rstd_test_bins");
const frompdb = @import("../__root__.zig");
const rdi = @import("../../__root__.zig");
const cv = @import("../../../codeview/__root__.zig");
const pdb = @import("../../../pdb/__root__.zig");
const canonical = @import("../cv2r/canonical.zig");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;
const lookup = rdi.lookup;

/// A test program: its PDB and image, the unit its source makes, the
/// source and its file's name.
const Program = struct {
    pdb: []const u8,
    image: []const u8,
    unit: []const u8,
    src: []const u8,
    file: []const u8,
    /// A mark on a line of the unit's own code, not inlined.
    own_mark: []const u8,
};

const programs = [_]Program{
    .{ .pdb = bins.prog_c_pdb, .image = bins.prog_c_image, .unit = "prog.obj", .src = bins.prog_c_src, .file = "prog.c", .own_mark = "add_sum" },
    .{ .pdb = bins.prog_c_x86_pdb, .image = bins.prog_c_x86_image, .unit = "prog.obj", .src = bins.prog_c_x86_src, .file = "prog.c", .own_mark = "add_sum" },
    .{ .pdb = bins.lib_c_pdb, .image = bins.lib_c_image, .unit = "lib.obj", .src = bins.lib_c_src, .file = "lib.c", .own_mark = "lib_add_body" },
    .{ .pdb = bins.prog_zig_pdb, .image = bins.prog_zig_image, .unit = "prog_zig", .src = bins.prog_zig_src, .file = "prog.zig", .own_mark = "add_sum" },
};

test "rdi frompdb: procedures at their addresses, with link names" {
    for (programs) |prog| {
        var conv: common.Converted = try .init(prog.pdb, prog.image, 1);
        defer conv.deinit();
        var o: common.cv_common.Opened = try .init(prog.pdb, prog.unit);
        defer o.deinit();
        const procs = try common.unitProcs(&o);
        defer gpa.free(procs);
        try testing.expect(procs.len > 0);
        var linked: usize = 0;
        for (procs) |want| {
            // found by name among those of the name, at the record's address
            const got = procedureAt(&conv.p, want.name, want.voff) orelse return error.NoProcedure;
            try testing.expectEqual(want.voff + want.len, lookup.oplVoffFromProcedure(&conv.p, got));
            const at = lookup.procedureFromVoff(&conv.p, want.voff + want.len / 2);
            try testing.expectEqualStrings(want.name, lookup.nameFromProcedure(&conv.p, at));
            // the link name is the PUB32 record's at the entry
            const link = conv.p.stringFromIdx(got.link_name_string_idx);
            if (common.pubName(&o, want.voff)) |pub_name| {
                try testing.expectEqualStrings(pub_name, link);
                const map = lookup.parsedFromNameMap(&conv.p, conv.p.element(.name_maps, @backingInt(rdi.format.NameMapKind.link_name_procedures)));
                const matches = lookup.matchesFromMapNode(&conv.p, lookup.nameMapLookup(&conv.p, map, link));
                var by_link = false;
                var i: u64 = 0;
                while (i < matches.len) : (i += 1) {
                    by_link = by_link or lookup.firstVoffFromProcedure(&conv.p, conv.p.element(.procedures, matches.get(i))) == want.voff;
                }
                try testing.expect(by_link);
                linked += 1;
            } else {
                try testing.expectEqualStrings("", link);
            }
        }
        try testing.expect(linked > 0);
        // `main` of the C program, by name
        if (std.mem.eql(u8, prog.file, "prog.c")) {
            const main = lookup.procedureFromName(&conv.p, "main");
            try testing.expectEqualStrings("main", lookup.nameFromProcedure(&conv.p, main));
        }
    }
}

/// The procedure named `name` whose code starts at `voff`.
fn procedureAt(p: *const rdi.Parsed, name: []const u8, voff: u64) ?rdi.format.Symbol {
    const map = lookup.parsedFromNameMap(p, p.element(.name_maps, @backingInt(rdi.format.NameMapKind.procedures)));
    const matches = lookup.matchesFromMapNode(p, lookup.nameMapLookup(p, map, name));
    var i: u64 = 0;
    while (i < matches.len) : (i += 1) {
        const s = p.element(.procedures, matches.get(i));
        if (lookup.firstVoffFromProcedure(p, s) == voff) return s;
    }
    return null;
}

/// Whether a line table has a line of source file `file_idx` starting at
/// `voff`: `line` itself, or, for a line with no code of its own, a later
/// line at the same address, which the bake keeps in its place.
fn anyTableMaps(p: *const rdi.Parsed, voff: u64, line: u32, file_idx: u64) bool {
    const tables = p.table(.line_tables);
    var i: u64 = 1;
    while (i < tables.len) : (i += 1) {
        const lt = rdi.lines.parsedFromLineTable(p, tables.get(i));
        var k: u64 = 0;
        while (k < lt.count) : (k += 1) {
            const l = lt.lines.get(k);
            if (lt.voffs.get(k) == voff and l.line_num >= line and l.file_idx == file_idx) return true;
        }
    }
    return false;
}

test "rdi frompdb: every marked line maps to code and back" {
    for (programs) |prog| {
        var conv: common.Converted = try .init(prog.pdb, prog.image, 1);
        defer conv.deinit();
        const sf = conv.sourceFile(prog.file) orelse return error.NoSourceFile;
        const names = try common.markNames(prog.src);
        defer gpa.free(names);
        try testing.expect(names.len > 0);
        for (names) |name| {
            const line = common.cv_common.markLine(prog.src, name);
            const voff = lookup.firstVoffFromSourceFileLineNum(&conv.p, sf.file, line);
            try testing.expect(voff != 0);
            try testing.expect(anyTableMaps(&conv.p, voff, line, sf.idx));
        }
        // a line of the unit's own code maps back through its unit
        const first = common.cv_common.markLine(prog.src, prog.own_mark);
        const l = lookup.lineFromVoff(&conv.p, lookup.firstVoffFromSourceFileLineNum(&conv.p, sf.file, first));
        try testing.expectEqual(first, l.line_num);
        try testing.expectEqual(sf.idx, l.file_idx);
    }
}

test "rdi frompdb: a global variable's address" {
    const cases = [_]struct { prog: Program, name: []const u8 }{
        .{ .prog = programs[0], .name = "prog_counter" },
        .{ .prog = programs[2], .name = "lib_value" },
    };
    for (cases) |c| {
        var conv: common.Converted = try .init(c.prog.pdb, c.prog.image, 1);
        defer conv.deinit();
        var o: common.cv_common.Opened = try .init(c.prog.pdb, c.prog.unit);
        defer o.deinit();
        const voff = common.globalVoff(&o, c.name) orelse return error.NoGlobal;
        const g = lookup.globalVariableFromVoff(&conv.p, voff);
        try testing.expectEqualStrings(c.name, conv.p.stringFromIdx(g.name_string_idx));
        const loc = lookup.locationFromLocationVoff(&conv.p, g.location, voff);
        try testing.expectEqual(rdi.location.LocationKind.module_off, rdi.location.kind(loc));
        try testing.expectEqual(voff, rdi.location.voff(loc));
    }
}

test "rdi frompdb: the source files' checksums are the PDB's" {
    for (programs) |prog| {
        var conv: common.Converted = try .init(prog.pdb, prog.image, 1);
        defer conv.deinit();
        var o: common.cv_common.Opened = try .init(prog.pdb, prog.unit);
        defer o.deinit();
        const stream = cv.C13Stream.fromC13(o.c13Data()) orelse return error.NoC13;
        var entries: std.ArrayList(cv.c13_stream.ChecksumEntry) = .empty;
        defer entries.deinit(gpa);
        try cv.c13_stream.parseChecksumData(gpa, &entries, stream.fileChksms());
        var checked: usize = 0;
        for (entries.items) |e| {
            const name = cv.c13.nameFromStringTable(o.strings(), e.header.name_off) orelse continue;
            if (!std.mem.eql(u8, common.lastPart(name), prog.file)) continue;
            const sf = conv.sourceFile(prog.file) orelse return error.NoSourceFile;
            var buf: [32]u8 = undefined;
            try testing.expectEqualSlices(u8, e.value, conv.checksum(sf.file, &buf));
            try testing.expectEqual(canonical.checksumKindFromCv(e.header.kind), sf.file.checksum_kind);
            checked += 1;
        }
        try testing.expect(checked > 0);
    }
}

test "rdi frompdb: the same bytes on one thread and several" {
    for (programs) |prog| {
        var one: common.Converted = try .init(prog.pdb, prog.image, 1);
        defer one.deinit();
        var four: common.Converted = try .init(prog.pdb, prog.image, 4);
        defer four.deinit();
        try testing.expectEqualSlices(u8, one.file, four.file);
    }
}

test "rdi frompdb: a damaged PDB is an error" {
    const data = bins.prog_c_pdb;
    // cut short
    for ([_]usize{ 0, 16, data.len / 2, data.len / 4 * 3 }) |len| {
        if (frompdb.toFile(gpa, .{ .pdb_data = data[0..len] })) |file| {
            gpa.free(file);
            return error.TestExpectedError;
        } else |_| {}
    }

    // the DBI stream's bytes wiped
    const copy = try gpa.dupe(u8, data);
    defer gpa.free(copy);
    var st: pdb.msf.RawStreamTable = try .init(gpa, copy);
    defer st.deinit(gpa);
    const dbi = st.streams[pdb.FixedStream.dbi];
    var k: u64 = 0;
    while (k < dbi.page_count) : (k += 1) {
        const at: usize = @intCast(dbi.indices_off + k * st.index_size);
        const page: u64 = if (st.index_size == 4) std.mem.readInt(u32, st.directory[at..][0..4], .little) else std.mem.readInt(u16, st.directory[at..][0..2], .little);
        @memset(copy[@intCast(page * st.page_size)..][0..@intCast(st.page_size)], 0);
    }
    try testing.expectError(error.MissingDbi, frompdb.toFile(gpa, .{ .pdb_data = copy }));
}
