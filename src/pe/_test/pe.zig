//! The PE readers on the test programs (`build/testbins.zig`).

const std = @import("std");
const rstd = @import("rstd");
const bins = @import("rstd_test_bins");
const pe = rstd.pe;

const testing = std.testing;
const gpa = testing.allocator;

fn endsWithName(path: []const u8, name: []const u8) bool {
    const base = path[(std.mem.findScalarLast(u8, path, '\\') orelse std.mem.findScalarLast(u8, path, '/') orelse return std.mem.eql(u8, path, name)) + 1 ..];
    return std.ascii.eqlIgnoreCase(base, name);
}

test "pe: an x64 console program's headers and sections" {
    const data = bins.prog_c_image;
    try testing.expect(pe.BinInfo.checkMagic(data));
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    try testing.expectEqual(pe.BinInfo.Machine.AMD64, info.machine);
    try testing.expect(!info.is_pe32);
    try testing.expectEqual(std.coff.Subsystem.WINDOWS_CUI, info.subsystem);
    try testing.expect(!info.characteristics.DLL);
    try testing.expectEqual(@as(u64, 8), info.addressSize());
    try testing.expectEqual(@as(u32, 16), info.data_dir_count);
    var text: ?usize = null;
    var have_pdata = false;
    for (0..info.sections.len) |i| {
        const name = info.sectionName(data, i);
        if (std.mem.eql(u8, name, ".text")) text = i;
        if (std.mem.eql(u8, name, ".pdata")) have_pdata = true;
    }
    try testing.expect(have_pdata);
    const t = info.sections[text orelse return error.NoTextSection];
    // the entry point is code, and its file offset is inside .text's data
    try testing.expect(t.virtual_address <= info.entry_point and info.entry_point < t.virtual_address + t.virtual_size);
    const foff = info.foffFromVoff(info.entry_point);
    try testing.expectEqual(t.pointer_to_raw_data + (info.entry_point - t.virtual_address), foff);
    try testing.expectEqual(@as(?usize, text), pe.coff.sectionFromVoff(info.sections, info.entry_point));
    try testing.expectEqualStrings("main", pe.entryPointNames(info.machine, info.subsystem, info.characteristics)[0]);
}

test "pe: the debug directory names the PDB" {
    inline for (.{ .{ bins.prog_c_image, "prog_c.pdb" }, .{ bins.prog_zig_image, "prog_zig.pdb" }, .{ bins.lib_c_image, "lib_c.pdb" } }) |c| {
        var info: pe.BinInfo = try .init(gpa, c[0]);
        defer info.deinit(gpa);
        const dir = try info.directory(c[0], .debug);
        const infos = try pe.debugInfos(gpa, c[0], dir);
        defer gpa.free(infos);
        var found = false;
        for (infos) |d| {
            if (d.header.type != .CODEVIEW) continue;
            try testing.expectEqual(pe.format.codeview_pdb70_magic, d.cv_magic);
            try testing.expect(endsWithName(d.path, c[1]));
            try testing.expect(d.age >= 1);
            try testing.expect(!d.guid.eql(std.mem.zeroes(pe.Guid)));
            found = true;
        }
        try testing.expect(found);
    }
}

test "pe: .pdata covers the entry point" {
    const data = bins.prog_c_image;
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    const raw = try info.directory(data, .exceptions);
    try testing.expect(raw.len >= @sizeOf(pe.format.IntelPdata));
    const off = pe.pdata.offFromVoff(raw, info.entry_point) orelse return error.NoPdata;
    const e = pe.pdata.entry(raw, off / @sizeOf(pe.format.IntelPdata)).?;
    try testing.expect(e.voff_first <= info.entry_point and info.entry_point < e.voff_one_past_last);
    // before the first function and past the image, none
    try testing.expectEqual(@as(?u64, null), pe.pdata.offFromVoff(raw, 0));
    try testing.expectEqual(@as(?u64, null), pe.pdata.offFromVoff(raw, info.image_size + 0x1000));
}

test "pe: a DLL's exports" {
    const data = bins.lib_c_image;
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    try testing.expect(info.characteristics.DLL);
    try testing.expectEqualStrings("_DllMainCRTStartup", pe.entryPointNames(info.machine, info.subsystem, info.characteristics)[0]);
    const i = @backingInt(pe.DataDirectoryIndex.@"export");
    var table = try pe.exportsFromData(gpa, info.sections, data, info.data_dir_franges[i], info.data_dir_vranges[i]);
    defer table.deinit(gpa);
    var seen: [3]bool = @splat(false);
    var add_voff: u64 = 0;
    for (table.exports) |e| {
        for ([_][]const u8{ "lib_add", "lib_sub", "lib_value" }, 0..) |n, k| {
            if (std.mem.eql(u8, e.name, n)) seen[k] = true;
        }
        if (std.mem.eql(u8, e.name, "lib_add")) add_voff = e.voff;
        try testing.expect(!std.mem.eql(u8, e.name, "lib_hidden"));
        try testing.expect(e.ordinal >= table.ordinal_base);
        try testing.expectEqualStrings("", e.forwarder);
    }
    try testing.expect(seen[0] and seen[1] and seen[2]);
    // lib_add is code with its own .pdata entry
    const raw = try info.directory(data, .exceptions);
    const off = pe.pdata.offFromVoff(raw, add_voff) orelse return error.NoPdata;
    try testing.expectEqual(add_voff, pe.pdata.entry(raw, off / @sizeOf(pe.format.IntelPdata)).?.voff_first);
}

test "pe: thread-local storage" {
    const data = bins.prog_c_image;
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    try testing.expect(info.tls_header.index_address > info.image_base);
    try testing.expect(info.tls_header.raw_data_start <= info.tls_header.raw_data_end);
    const i = @backingInt(pe.DataDirectoryIndex.tls);
    var t = try pe.tlsFromData(gpa, info.machine, info.image_base, info.sections, data, info.data_dir_franges[i]);
    defer t.deinit(gpa);
    try testing.expectEqual(info.tls_header, t.header);
    for (t.callback_addrs) |a| try testing.expect(a > info.image_base and a < info.image_base + info.image_size);
    // loaded at its own base, the index is where the header says; moved, it moves
    const r = pe.tls.tlsIndexRange(&info, data, info.image_base);
    try testing.expectEqual(info.tls_header.index_address, r.min);
    try testing.expectEqual(r.min + 4, r.max);
    const moved = pe.tls.tlsIndexRange(&info, data, info.image_base + 0x10000);
    try testing.expectEqual(info.tls_header.index_address + 0x10000, moved.min);
}

test "pe: truncated and damaged images are errors" {
    const data = bins.prog_c_image;
    try testing.expectError(error.TruncatedHeader, pe.BinInfo.init(gpa, data[0..32]));
    try testing.expectError(error.TruncatedHeader, pe.BinInfo.init(gpa, data[0..0x90]));
    var bad: [256]u8 = undefined;
    @memcpy(&bad, data[0..256]);
    bad[0] = 'X';
    try testing.expectError(error.NotPe, pe.BinInfo.init(gpa, &bad));
    try testing.expect(!pe.BinInfo.checkMagic(&bad));
    // the headers fit, the debug directory does not
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    const dbg = info.data_dir_franges[@backingInt(pe.DataDirectoryIndex.debug)];
    const cut = data[0..@intCast(dbg.min + 1)];
    var cut_info: pe.BinInfo = try .init(gpa, cut);
    defer cut_info.deinit(gpa);
    try testing.expectError(error.DirectoryPastEnd, cut_info.directory(cut, .debug));
}
