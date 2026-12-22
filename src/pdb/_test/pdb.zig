//! The PDB readers on the test programs' PDBs (`build/testbins.zig`),
//! checked against their images and against `std.debug.Pdb`.

const std = @import("std");
const bins = @import("rstd_test_bins");
const pdb = @import("../__root__.zig");
const pe = @import("../../pe/__root__.zig");
const bytes = @import("../../bytes.zig");

const testing = std.testing;
const gpa = testing.allocator;

/// The PE debug directory's CodeView record of `image`.
fn codeviewRecord(image: []const u8) !pe.DebugInfo {
    var bi: pe.BinInfo = try .init(gpa, image);
    defer bi.deinit(gpa);
    const infos = try pe.debugInfos(gpa, image, try bi.directory(image, .debug));
    defer gpa.free(infos);
    for (infos) |d| if (d.header.type == .CODEVIEW) return d;
    return error.NoCodeView;
}

test "pdb: the MSF's streams and the info stream match the image" {
    inline for (.{ .{ bins.prog_c_pdb, bins.prog_c_image }, .{ bins.prog_zig_pdb, bins.prog_zig_image }, .{ bins.lib_c_pdb, bins.lib_c_image } }) |c| {
        var m: pdb.msf.Parsed = try .init(gpa, c[0]);
        defer m.deinit(gpa);
        try testing.expect(m.streams.len > 5);
        try testing.expect(std.math.isPowerOfTwo(m.page_size));
        var info: pdb.Info = try .init(gpa, m.stream(pdb.FixedStream.info));
        defer info.deinit(gpa);
        try testing.expectEqual(pdb.format.InfoVersion.vc70, info.version);
        const cv = try codeviewRecord(c[1]);
        try testing.expect(info.auth_guid.eql(cv.guid));
        try testing.expectEqual(cv.age, info.age);
        try testing.expect(info.features.has_id_stream);
        const names = info.namedStream(pdb.format.names_stream_name);
        try testing.expect(names != pdb.msf.invalid_stream);
        const strtbl: pdb.Strtbl = .init(m.stream(names));
        try testing.expect(strtbl.bucket_count > 0);
        // every string in a bucket is found again by its hash
        for (0..strtbl.bucket_count) |i| {
            const s = strtbl.stringFromIndex(@intCast(i));
            if (s.len == 0) continue;
            try testing.expectEqual(@as(?u32, @intCast(i)), strtbl.indexFromString(s));
        }
    }
}

test "pdb: DBI's units, contributions and sections" {
    var m: pdb.msf.Parsed = try .init(gpa, bins.prog_c_pdb);
    defer m.deinit(gpa);
    const d: pdb.Dbi = .init(m.stream(pdb.FixedStream.dbi));
    try testing.expectEqual(@as(u16, 0x8664), d.machine);
    const units = try pdb.dbi.compUnits(gpa, d.rangeData(.module_info));
    defer gpa.free(units);
    var prog: ?usize = null;
    for (units, 0..) |u, i| {
        if (std.mem.find(u8, u.obj_name, "prog") != null and u.sn != pdb.msf.invalid_stream) prog = i;
    }
    const pu = units[prog orelse return error.NoProgUnit];
    try testing.expect(pu.rangeData(&m, .symbols).len > 0);
    try testing.expect(pu.rangeData(&m, .c13).len > 0);

    // the section headers DBI names are the image's
    const sh_sn = d.dbgStream(.section_header);
    try testing.expect(sh_sn != pdb.msf.invalid_stream);
    const sections = try pdb.dbi.sectionHeaders(gpa, m.stream(sh_sn));
    defer gpa.free(sections);
    var bi: pe.BinInfo = try .init(gpa, bins.prog_c_image);
    defer bi.deinit(gpa);
    try testing.expectEqual(bi.sections.len, sections.len);
    for (bi.sections, sections) |a, b| try testing.expectEqual(a.virtual_address, b.virtual_address);

    // the entry point's code was contributed by some unit
    const contribs = try pdb.dbi.contributions(gpa, d.rangeData(.sec_con), sections);
    defer gpa.free(contribs);
    std.mem.sortUnstable(pdb.dbi.Contribution, contribs, {}, struct {
        fn lt(_: void, a: pdb.dbi.Contribution, b: pdb.dbi.Contribution) bool {
            return a.voff_first < b.voff_first;
        }
    }.lt);
    const c = pdb.dbi.contributionFromVoff(contribs, bi.entry_point) orelse return error.NoContribution;
    try testing.expect(c.mod < units.len);
    try testing.expectEqual(@as(?*const pdb.dbi.Contribution, null), pdb.dbi.contributionFromVoff(contribs, 0));
}

/// The names of the two record kinds the indices hold here: S_PUB32 and
/// S_PROCREF (and S_LPROCREF), CodeView's own reader standing in.
fn testName(kind: u16, raw: []const u8) []const u8 {
    return switch (kind) {
        0x110e, 0x1125, 0x1127, 0x110c, 0x110d => bytes.cstrAt(raw, 10),
        else => "",
    };
}

test "pdb: the symbol indices find main by name" {
    inline for (.{ .{ bins.prog_c_pdb, "main", "prog_add" }, .{ bins.lib_c_pdb, "lib_add", "lib_hidden" } }) |c| {
        var m: pdb.msf.Parsed = try .init(gpa, c[0]);
        defer m.deinit(gpa);
        const d: pdb.Dbi = .init(m.stream(pdb.FixedStream.dbi));
        const symbols = m.stream(d.sym_sn);
        var g: pdb.Gsi = try .init(gpa, m.stream(d.gsi_sn));
        defer g.deinit(gpa);
        var p: pdb.Gsi = try .init(gpa, bytes.clampedSlice(m.stream(d.psi_sn), @sizeOf(pdb.format.PsiHeader), std.math.maxInt(u64)));
        defer p.deinit(gpa);
        inline for (.{ c[1], c[2] }) |name| {
            const off = p.symbolFromName(symbols, name, testName) orelse return error.NoPublic;
            try testing.expectEqual(@as(?u16, 0x110e), bytes.readAt(u16, symbols, off + 2));
            const goff = g.symbolFromName(symbols, name, testName) orelse return error.NoGlobal;
            try testing.expectEqualStrings(name, testName(bytes.readAt(u16, symbols, goff + 2).?, symbols[goff + 4 ..]));
        }
        try testing.expectEqual(@as(?u32, null), p.symbolFromName(symbols, "no_such_symbol", testName));
        // every record of every bucket is a symbol in the stream
        var total: usize = 0;
        for (0..pdb.gsi.bucket_count) |b| {
            for (g.bucket(b)) |off| try testing.expect(off + 4 <= symbols.len);
            total += g.bucket(b).len;
        }
        try testing.expectEqual(g.offs.len, total);
    }
}

test "pdb: TPI and IPI headers and hash chains" {
    var m: pdb.msf.Parsed = try .init(gpa, bins.prog_c_pdb);
    defer m.deinit(gpa);
    var info: pdb.Info = try .init(gpa, m.stream(pdb.FixedStream.info));
    defer info.deinit(gpa);
    const strtbl: pdb.Strtbl = .init(m.stream(info.namedStream(pdb.format.names_stream_name)));
    inline for (.{ pdb.FixedStream.tpi, pdb.FixedStream.ipi }) |sn| {
        const data = m.stream(sn);
        const h = pdb.tpi.header(data) orelse return error.NoHeader;
        try testing.expectEqual(@as(u32, @sizeOf(pdb.tpi.Header)), h.header_size);
        try testing.expectEqual(@as(u32, 0x1000), h.type_index_begin);
        try testing.expect(h.type_index_end > h.type_index_begin);
        try testing.expectEqual(@as(usize, h.header_size + h.type_record_bytes), data.len);
        const t: pdb.Tpi = .init(data);
        // the leaves are records, one per type index
        var off: u64 = 0;
        var n: u64 = 0;
        const leaves = t.leafData();
        while (bytes.readAt(u16, leaves, off)) |size| : (n += 1) off += 2 + @as(u64, size);
        try testing.expectEqual(@as(u64, leaves.len), off);
        try testing.expectEqual(@as(u64, t.itype_opl - t.itype_first), n);
        var th: pdb.TpiHash = try .init(gpa, &strtbl, &t, m.stream(t.hash_sn));
        defer th.deinit(gpa);
        try testing.expectEqual(@as(usize, n), th.items.len);
        try testing.expect(th.bucket_count > 0);
    }
}

test "pdb: std.debug.Pdb reads the same modules, GUID and age" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "prog_c.pdb", .data = bins.prog_c_pdb });
    const file = try tmp.dir.openFile(io, "prog_c.pdb", .{});
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(io, &buf);
    var ref: std.debug.Pdb = try .init(gpa, &reader);
    defer ref.deinit();
    try ref.parseInfoStream();
    try ref.parseDbiStream();

    var m: pdb.msf.Parsed = try .init(gpa, bins.prog_c_pdb);
    defer m.deinit(gpa);
    var info: pdb.Info = try .init(gpa, m.stream(pdb.FixedStream.info));
    defer info.deinit(gpa);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&info.auth_guid), &ref.guid);
    try testing.expectEqual(ref.age, info.age);
    const d: pdb.Dbi = .init(m.stream(pdb.FixedStream.dbi));
    const units = try pdb.dbi.compUnits(gpa, d.rangeData(.module_info));
    defer gpa.free(units);
    try testing.expectEqual(ref.modules.len, units.len);
    for (ref.modules, units) |rm, u| {
        try testing.expectEqualStrings(rm.module_name, u.obj_name);
        try testing.expectEqualStrings(rm.obj_file_name, u.group_name);
        try testing.expectEqual(rm.mod_info.module_sym_stream, u.sn);
    }
}

test "pdb: truncated MSFs and streams past the end are errors" {
    const data = bins.prog_c_pdb;
    try testing.expectError(error.TruncatedMsf, pdb.msf.RawStreamTable.init(gpa, data[0..40]));
    try testing.expectError(error.NotMsf, pdb.msf.RawStreamTable.init(gpa, "not an msf at all"));
    var st: pdb.msf.RawStreamTable = try .init(gpa, data);
    defer st.deinit(gpa);
    // the directory still reads, the largest stream's pages are gone
    var big: u16 = 0;
    for (st.streams, 0..) |s, i| if (s.size > st.streams[big].size) {
        big = @intCast(i);
    };
    try testing.expectError(error.StreamPastEnd, st.streamData(gpa, data[0..@intCast(st.page_size * 4)], big, .{ .max = std.math.maxInt(u64) }));
    // a range of a stream reads as the same bytes of the whole
    const whole = try st.streamData(gpa, data, big, .{ .max = std.math.maxInt(u64) });
    defer gpa.free(whole);
    const part = try st.streamData(gpa, data, big, .{ .min = st.page_size - 10, .max = 3 * st.page_size + 7 });
    defer gpa.free(part);
    try testing.expectEqualSlices(u8, whole[@intCast(st.page_size - 10)..@intCast(3 * st.page_size + 7)], part);
}
