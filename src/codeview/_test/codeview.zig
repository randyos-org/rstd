//! The CodeView readers on the test programs' PDBs (`build/testbins.zig`):
//! procedures, their parameters and locals, their types, and the types the
//! programs declare.

const std = @import("std");
const bins = @import("rstd_test_bins");
const cv = @import("../__root__.zig");
const pdb = @import("../../pdb/__root__.zig");
const bytes = @import("../../bytes.zig");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;
const int32: u32 = @backingInt(cv.BasicType.int32);
const float64: u32 = @backingInt(cv.BasicType.float64);

test {
    _ = @import("lines.zig");
    _ = @import("damaged.zig");
}

/// The LOCAL records directly in `body`, by name and flags.
const LocalSeen = struct { name: []const u8, itype: u32, flags: u16 };

fn locals(body: []const u8, out: []LocalSeen) usize {
    var n: usize = 0;
    var it = cv.RecIter.init(body, .symbol);
    while (it.next()) |r| {
        if (r.header.kind != @backingInt(cv.SymKind.local) or n == out.len) continue;
        // zwanzig-disable-next-line optional-unwrap -- the iterator checked the header's size
        const l = bytes.readAt(cv.sym.Local, r.data, 0).?;
        out[n] = .{ .name = cv.nameFromSymbol(.local, r.data), .itype = l.itype, .flags = l.flags };
        n += 1;
    }
    return n;
}

test "codeview: a C procedure, its parameters, locals and type" {
    var o: common.Opened = try .init(bins.prog_c_pdb, "prog.obj");
    defer o.deinit();
    const symbols = o.symbols();

    // the module's compiler
    var stream: cv.SymbolStream = try .init(gpa, symbols, 1);
    defer stream.deinit(gpa);
    try testing.expect(stream.count > 10);
    try testing.expectEqual(cv.Arch.x64, stream.info.arch);
    try testing.expectEqual(cv.kinds.Language.c, stream.info.language);
    try testing.expect(std.mem.startsWith(u8, stream.info.compiler_name, "clang version"));

    const add = common.findProc(symbols, "prog_add") orelse return error.NoProc;
    try testing.expect(add.header.len > 0);
    var seen: [8]LocalSeen = undefined;
    const n = locals(add.body, &seen);
    try testing.expectEqual(@as(usize, 3), n);
    for (seen[0..3], [_][]const u8{ "a", "b", "sum" }, [_]bool{ true, true, false }) |l, name, param| {
        try testing.expectEqualStrings(name, l.name);
        try testing.expectEqual(int32, l.itype);
        try testing.expectEqual(param, l.flags & cv.sym.LocalFlags.param != 0);
    }
    // each local lives in the frame, over code inside the procedure
    var it = cv.RecIter.init(add.body, .symbol);
    var ranges: usize = 0;
    while (it.next()) |r| {
        if (r.header.kind != @backingInt(cv.SymKind.defrange_framepointer_rel)) continue;
        // zwanzig-disable-next-line optional-unwrap -- the iterator checked the header's size
        const d = bytes.readAt(cv.sym.DefrangeFramepointerRel, r.data, 0).?;
        try testing.expectEqual(add.header.sec, d.range.sec);
        try testing.expect(d.range.off >= add.header.off and d.range.off + d.range.len <= add.header.off + add.header.len);
        const parts = try cv.info.definedRangesFromGaps(gpa, .{ .min = d.range.off, .max = d.range.off + d.range.len }, r.data[@sizeOf(cv.sym.DefrangeFramepointerRel)..]);
        defer gpa.free(parts);
        try testing.expect(parts.len >= 1);
        ranges += 1;
    }
    try testing.expectEqual(@as(usize, 3), ranges);

    // its type: int (int, int)
    var tpi = try o.leaves(gpa, pdb.FixedStream.tpi);
    defer tpi.deinit(gpa);
    const proc_leaf = tpi.getLeaf(add.header.itype - cv.kinds.min_complex_type_index) orelse return error.NoLeaf;
    try testing.expectEqual(cv.LeafKind.procedure, proc_leaf.kind);
    // zwanzig-disable-next-line optional-unwrap -- getLeaf checked the header's size
    const proc = bytes.readAt(cv.leaf.Procedure, proc_leaf.data, 0).?;
    try testing.expectEqual(int32, proc.ret_itype);
    try testing.expectEqual(@as(u16, 2), proc.arg_count);
    const args = tpi.getLeaf(proc.arg_itype - cv.kinds.min_complex_type_index) orelse return error.NoLeaf;
    try testing.expectEqual(cv.LeafKind.arglist, args.kind);
    try testing.expectEqual(@as(?u32, 2), bytes.readAt(u32, args.data, 0));
    try testing.expectEqual(@as(?u32, int32), bytes.readAt(u32, args.data, 4));
    try testing.expectEqual(@as(?u32, int32), bytes.readAt(u32, args.data, 8));
}

/// The members of the field list `itype`: name, offset and type.
const Member = struct { name: []const u8, offset: u64, itype: u32 };

fn fieldList(tpi: cv.LeafStream, itype: u32, out: []Member) !usize {
    const l = tpi.getLeaf(itype - cv.kinds.min_complex_type_index) orelse return error.NoLeaf;
    try testing.expectEqual(cv.LeafKind.fieldlist, l.kind);
    var f: cv.FieldIter = .{};
    var n: usize = 0;
    while (f.nextField(l.data)) : (n += 1) {
        const t: u32 = if (f.type_offset_count > 0) bytes.readAt(u32, l.data, f.type_offsets[0]) orelse 0 else 0;
        out[n] = .{ .name = f.name, .offset = f.numeric[0].toU64(), .itype = t };
    }
    try testing.expect(!f.malformed);
    return n;
}

test "codeview: C types found by name, with their fields" {
    var o: common.Opened = try .init(bins.prog_c_pdb, "prog.obj");
    defer o.deinit();
    var tpi = try o.leaves(gpa, pdb.FixedStream.tpi);
    defer tpi.deinit(gpa);
    const t: pdb.Tpi = .init(o.m.stream(pdb.FixedStream.tpi));
    var hash: pdb.TpiHash = try .init(gpa, &o.strtbl, &t, o.m.stream(t.hash_sn));
    defer hash.deinit(gpa);

    var members: [8]Member = undefined;
    // struct point: x, y, weight; 16 bytes
    const point = try pdb.firstItypeFromName(gpa, &hash, tpi, t.itype_first, "point", false);
    try testing.expect(point >= cv.kinds.min_complex_type_index);
    const pl = tpi.getLeaf(point - t.itype_first) orelse return error.NoLeaf;
    try testing.expectEqual(cv.LeafKind.structure, pl.kind);
    // zwanzig-disable-next-line optional-unwrap -- getLeaf checked the header's size
    const ps = bytes.readAt(cv.leaf.Struct, pl.data, 0).?;
    try testing.expectEqual(@as(u64, 16), cv.readNumeric(pl.data, @sizeOf(cv.leaf.Struct)).toU64());
    try testing.expectEqualStrings("point", cv.info.udtInfo(pl.kind, pl.data).name);
    try testing.expectEqual(@as(usize, 3), try fieldList(tpi, ps.field_itype, &members));
    try testing.expectEqualDeep(Member{ .name = "x", .offset = 0, .itype = int32 }, members[0]);
    try testing.expectEqualDeep(Member{ .name = "y", .offset = 4, .itype = int32 }, members[1]);
    try testing.expectEqualDeep(Member{ .name = "weight", .offset = 8, .itype = float64 }, members[2]);

    // union number: 4 bytes
    const number = try pdb.firstItypeFromName(gpa, &hash, tpi, t.itype_first, "number", false);
    const nl = tpi.getLeaf(number - t.itype_first) orelse return error.NoLeaf;
    try testing.expectEqual(cv.LeafKind.@"union", nl.kind);
    try testing.expectEqual(@as(u64, 4), cv.readNumeric(nl.data, @sizeOf(cv.leaf.Union)).toU64());

    // enum color: red 0, green 5, blue 6
    const color = try pdb.firstItypeFromName(gpa, &hash, tpi, t.itype_first, "color", false);
    const cl = tpi.getLeaf(color - t.itype_first) orelse return error.NoLeaf;
    try testing.expectEqual(cv.LeafKind.@"enum", cl.kind);
    // zwanzig-disable-next-line optional-unwrap -- getLeaf checked the header's size
    const ce = bytes.readAt(cv.leaf.Enum, cl.data, 0).?;
    try testing.expectEqual(@as(usize, 3), try fieldList(tpi, ce.field_itype, &members));
    for (members[0..3], [_][]const u8{ "color_red", "color_green", "color_blue" }, [_]u64{ 0, 5, 6 }) |m, name, v| {
        try testing.expectEqualStrings(name, m.name);
        try testing.expectEqual(v, m.offset);
    }
    try testing.expectEqual(@as(u32, 0), try pdb.firstItypeFromName(gpa, &hash, tpi, t.itype_first, "no_such_type", false));
}

test "codeview: a Zig slice as Zig records it" {
    var o: common.Opened = try .init(bins.prog_zig_pdb, "prog_zig");
    defer o.deinit();
    const slice_len = common.findProc(o.symbols(), "sliceLen") orelse return error.NoProc;
    var seen: [8]LocalSeen = undefined;
    const n = locals(slice_len.body, &seen);
    try testing.expect(n >= 3);
    try testing.expectEqualStrings("s", seen[0].name);
    try testing.expect(seen[0].flags & cv.sym.LocalFlags.param != 0);

    // a slice is a structure of a pointer and a length
    var tpi = try o.leaves(gpa, pdb.FixedStream.tpi);
    defer tpi.deinit(gpa);
    const sl = tpi.getLeaf(seen[0].itype - cv.kinds.min_complex_type_index) orelse return error.NoLeaf;
    try testing.expectEqual(cv.LeafKind.structure, sl.kind);
    try testing.expectEqual(@as(u64, 16), cv.readNumeric(sl.data, @sizeOf(cv.leaf.Struct)).toU64());
    // zwanzig-disable-next-line optional-unwrap -- getLeaf checked the header's size
    const ss = bytes.readAt(cv.leaf.Struct, sl.data, 0).?;
    var members: [4]Member = undefined;
    try testing.expectEqual(@as(usize, 2), try fieldList(tpi, ss.field_itype, &members));
    try testing.expectEqualStrings("ptr", members[0].name);
    try testing.expectEqual(@as(u64, 0), members[0].offset);
    try testing.expectEqualStrings("len", members[1].name);
    try testing.expectEqual(@as(u64, 8), members[1].offset);
    // the pointer, a basic type's 64-bit pointer or a POINTER leaf, is to a byte
    var pointee = members[0].itype;
    if (pointee < cv.kinds.min_complex_type_index) {
        try testing.expectEqual(cv.kinds.BasicPointerKind.@"64bit", cv.kinds.basicPointerKindFromTypeId(pointee));
    } else {
        const ptr = tpi.getLeaf(pointee - cv.kinds.min_complex_type_index) orelse return error.NoLeaf;
        try testing.expectEqual(cv.LeafKind.pointer, ptr.kind);
        // zwanzig-disable-next-line optional-unwrap -- getLeaf checked the header's size
        const pa = bytes.readAt(cv.leaf.Pointer, ptr.data, 0).?;
        try testing.expectEqual(@as(u32, 8), cv.leaf.PointerAttribs.size(pa.attribs));
        pointee = pa.itype;
    }
    const byte = cv.kinds.basicTypeFromTypeId(pointee);
    try testing.expect(byte == .uchar or byte == .uint8 or byte == .rchar or byte == .char8);
}

test "codeview: the x64 registers" {
    var prev: i32 = -1;
    for (cv.regs_x64_info.x64_regs) |r| {
        try testing.expect(@as(i32, @backingInt(r.reg)) > prev);
        prev = @backingInt(r.reg);
    }
    const eax = cv.x64RegInfo(@backingInt(cv.X64Reg.eax)) orelse return error.NoReg;
    try testing.expectEqualStrings("rax", eax.base);
    try testing.expectEqual(@as(u8, 4), eax.size);
    const ah = cv.x64RegInfo(@backingInt(cv.X64Reg.ah)) orelse return error.NoReg;
    try testing.expectEqual(@as(u8, 1), ah.pos);
    try testing.expectEqual(@as(u64, 1), cv.info.sizeFromReg(.x64, @backingInt(cv.X64Reg.al)));
    try testing.expectEqual(@as(u64, 0), cv.info.sizeFromReg(.arm64, @backingInt(cv.X64Reg.al)));
    try testing.expect(cv.info.isRegSp(.x64, @backingInt(cv.X64Reg.rsp)));
    try testing.expectEqual(@as(u16, @backingInt(cv.X64Reg.rbp)), cv.info.decodeFpReg(.x64, .frame_ptr));
    try testing.expectEqual(@as(u32, @backingInt(cv.X64Reg.r13)), cv.info.mapEncodedBasePointer(.x64, 3));
    try testing.expectEqual(@as(?cv.regs_x64_info.X64RegInfo, null), cv.x64RegInfo(60000));
    try testing.expectEqual(cv.Arch.x64, cv.info.archFromCoffMachine(.AMD64));
}
