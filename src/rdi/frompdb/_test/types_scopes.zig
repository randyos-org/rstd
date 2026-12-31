//! The converter's types, scopes and locals on the test programs' PDBs,
//! checked against the PDB read with `rstd.codeview` and against the
//! sources' marked lines.

const std = @import("std");
const bins = @import("rstd_test_bins");
const frompdb = @import("../__root__.zig");
const rdi = @import("../../__root__.zig");
const cv = @import("../../../codeview/__root__.zig");
const pdb = @import("../../../pdb/__root__.zig");
const bytes = @import("../../../bytes.zig");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;
const lookup = rdi.lookup;
const Parsed = rdi.Parsed;
const Symbol = rdi.format.Symbol;
const TypeNode = rdi.types.TypeNode;

/// The local named `name` in scope `scope_idx` or a scope inside it.
fn localIn(p: *const Parsed, scope_idx: u32, name: []const u8) ?Symbol {
    const s = p.element(.scopes, scope_idx);
    const locals = p.table(.local_variables).sub(s.local_first, s.local_count);
    for (0..@intCast(locals.len)) |i| {
        const l = locals.get(i);
        if (std.mem.eql(u8, p.stringFromIdx(l.name_string_idx), name)) return l;
    }
    var c = s.first_child_scope_idx;
    while (c != 0) : (c = p.element(.scopes, c).next_sibling_scope_idx) {
        if (localIn(p, c, name)) |l| return l;
    }
    return null;
}

/// The local `name` of the procedure `proc`.
fn procLocal(p: *const Parsed, proc: []const u8, name: []const u8) !Symbol {
    return localIn(p, lookup.procedureFromName(p, proc).root_scope_idx, name) orelse error.NoLocal;
}

/// The type `idx`, its aliases and the references `skip` names followed.
fn typeThrough(p: *const Parsed, idx: u32, skip: []const rdi.types.TypeKind) TypeNode {
    var t = p.element(.type_nodes, idx);
    var n: usize = 0;
    while (n < 16) : (n += 1) {
        const through = t.kind == .alias or std.mem.findScalar(rdi.types.TypeKind, skip, t.kind) != null;
        if (!through or t.directTypeIdx() == 0) break;
        t = p.element(.type_nodes, t.directTypeIdx());
    }
    return t;
}

fn typeName(p: *const Parsed, t: TypeNode) []const u8 {
    return p.stringFromIdx(t.nameStringIdx());
}

fn members(p: *const Parsed, t: TypeNode) rdi.View(rdi.types.Member) {
    const u = p.element(.udts, t.udtIdx());
    return p.table(.members).sub(u.member_first, u.member_count);
}

/// A field of a PDB field list: name and offset or value.
const Field = struct { name: []const u8, numeric: u64 };

/// The fields of the PDB's type named `name`, and its size.
fn pdbFields(o: *const common.cv_common.Opened, name: []const u8, out: []Field) !struct { fields: []Field, size: u64 } {
    var tpi = try o.leaves(gpa, pdb.FixedStream.tpi);
    defer tpi.deinit(gpa);
    const t: pdb.Tpi = .init(o.m.stream(pdb.FixedStream.tpi));
    var hash: pdb.TpiHash = try .init(gpa, &o.strtbl, &t, o.m.stream(t.hash_sn));
    defer hash.deinit(gpa);
    const itype = try pdb.firstItypeFromName(gpa, &hash, tpi, t.itype_first, name, false);
    const l = tpi.getLeaf(itype -| t.itype_first) orelse return error.NoLeaf;
    const field_itype: u32, const size: u64 = switch (l.kind) {
        .structure => .{
            (bytes.readAt(cv.leaf.Struct, l.data, 0) orelse return error.NoLeaf).field_itype,
            cv.readNumeric(l.data, @sizeOf(cv.leaf.Struct)).toU64(),
        },
        .@"enum" => .{ (bytes.readAt(cv.leaf.Enum, l.data, 0) orelse return error.NoLeaf).field_itype, 0 },
        else => return error.NoLeaf,
    };
    const fl = tpi.getLeaf(field_itype -| t.itype_first) orelse return error.NoLeaf;
    var f: cv.FieldIter = .{};
    var n: usize = 0;
    while (f.nextField(fl.data)) : (n += 1) out[n] = .{ .name = f.name, .numeric = f.numeric[0].toU64() };
    return .{ .fields = out[0..n], .size = size };
}

test "rdi frompdb: a struct's members, with offsets and types" {
    var conv: common.Converted = try .init(bins.prog_c_pdb, bins.prog_c_image, 1);
    defer conv.deinit();
    const p = &conv.p;
    var o: common.cv_common.Opened = try .init(bins.prog_c_pdb, "prog.obj");
    defer o.deinit();
    var buf: [8]Field = undefined;

    // struct point, the type of main's `p`: the PDB's fields
    const point = typeThrough(p, (try procLocal(p, "main", "p")).type_idx, &.{});
    try testing.expectEqual(rdi.types.TypeKind.@"struct", point.kind);
    try testing.expectEqualStrings("point", typeName(p, point));
    const want = try pdbFields(&o, "point", &buf);
    try testing.expectEqual(want.size, point.byte_size);
    const ms = members(p, point);
    try testing.expectEqual(@as(u64, want.fields.len), ms.len);
    for (want.fields, 0..) |f, i| {
        const m = ms.get(i);
        try testing.expectEqual(rdi.types.MemberKind.data_field, m.kind);
        try testing.expectEqualStrings(f.name, p.stringFromIdx(m.name_string_idx));
        try testing.expectEqual(f.numeric, m.off);
    }
    const kinds = [_]rdi.types.TypeKind{ .s32, .s32, .f64 };
    for (kinds, 0..) |k, i| try testing.expectEqual(k, typeThrough(p, ms.get(i).type_idx, &.{}).kind);

    // union number, 4 bytes
    const number = typeThrough(p, (try procLocal(p, "main", "n")).type_idx, &.{});
    try testing.expectEqual(rdi.types.TypeKind.@"union", number.kind);
    try testing.expectEqual(@as(u32, 4), number.byte_size);
    try testing.expectEqual(@as(u64, 2), members(p, number).len);

    // enum color: its values, the PDB's
    const color = typeThrough(p, (try procLocal(p, "main", "c")).type_idx, &.{});
    try testing.expectEqual(rdi.types.TypeKind.@"enum", color.kind);
    const u = p.element(.udts, color.udtIdx());
    try testing.expect(u.flags & rdi.types.UdtFlags.enum_members != 0);
    const vals = p.table(.enum_members).sub(u.member_first, u.member_count);
    const want_vals = try pdbFields(&o, "color", &buf);
    try testing.expectEqual(@as(u64, want_vals.fields.len), vals.len);
    for (want_vals.fields, 0..) |f, i| {
        try testing.expectEqualStrings(f.name, p.stringFromIdx(vals.get(i).name_string_idx));
        try testing.expectEqual(f.numeric, vals.get(i).val);
    }
}

/// A local of a PDB procedure and where its first frame range says it is.
const PdbLocal = struct { name: []const u8, param: bool, off: i32 = 0, voff: u64 = 0 };

/// The locals of the PDB's procedure `proc` that live in the frame, and
/// the register its frame pointer names for locals and for parameters.
fn pdbFrameLocals(o: *const common.cv_common.Opened, proc: []const u8, out: []PdbLocal) !struct { locals: []PdbLocal, frameproc: cv.sym.Frameproc } {
    const found = common.cv_common.findProc(o.symbols(), proc) orelse return error.NoProc;
    var frameproc: ?cv.sym.Frameproc = null;
    var n: usize = 0;
    var seen = false;
    var it = cv.RecIter.init(found.body, .symbol);
    while (it.next()) |r| {
        const kind: cv.SymKind = @fromBackingInt(r.header.kind);
        switch (kind) {
            .frameproc => frameproc = bytes.readAt(cv.sym.Frameproc, r.data, 0),
            .local => {
                const l = bytes.readAt(cv.sym.Local, r.data, 0) orelse return error.NoLocal;
                out[n] = .{ .name = cv.nameFromSymbol(kind, r.data), .param = l.flags & cv.sym.LocalFlags.param != 0 };
                seen = true;
            },
            .defrange_framepointer_rel => if (seen) {
                const d = bytes.readAt(cv.sym.DefrangeFramepointerRel, r.data, 0) orelse return error.NoLocal;
                out[n].off = d.off;
                out[n].voff = o.sectionVoff(d.range.sec) + d.range.off;
                n += 1;
                seen = false;
            },
            else => {},
        }
    }
    return .{ .locals = out[0..n], .frameproc = frameproc orelse return error.NoFrameproc };
}

test "rdi frompdb: locals and parameters in the frame, where the PDB says" {
    var conv: common.Converted = try .init(bins.prog_c_pdb, bins.prog_c_image, 1);
    defer conv.deinit();
    const p = &conv.p;
    var o: common.cv_common.Opened = try .init(bins.prog_c_pdb, "prog.obj");
    defer o.deinit();
    var buf: [8]PdbLocal = undefined;
    const want = try pdbFrameLocals(&o, "prog_add", &buf);
    try testing.expectEqual(@as(usize, 3), want.locals.len);
    for (want.locals, [_][]const u8{ "a", "b", "sum" }, [_]bool{ true, true, false }) |w, name, param| {
        try testing.expectEqualStrings(name, w.name);
        try testing.expectEqual(param, w.param);
        const l = try procLocal(p, "prog_add", w.name);
        try testing.expectEqual(param, l.symbol_flags & rdi.format.SymbolFlags.is_param != 0);
        try testing.expectEqual(rdi.types.TypeKind.s32, typeThrough(p, l.type_idx, &.{}).kind);
        // at the frame pointer plus the record's offset
        const cv_reg = cv.info.decodeFpReg(.x64, cv.info.pickFpEncoding(want.frameproc, param));
        const reg_name = (cv.x64RegInfo(cv_reg) orelse return error.NoRegister).base;
        const loc = lookup.locationFromLocationVoff(p, l.location, w.voff);
        try testing.expectEqual(rdi.location.LocationKind.addr_reg_plus_off, rdi.location.kind(loc));
        const reg: rdi.regs.RegCodeX64 = @fromBackingInt(rdi.location.regCode(loc));
        try testing.expectEqualStrings(reg_name, @tagName(reg));
        try testing.expectEqual(@as(i64, w.off), rdi.location.regOff(loc));
    }
    // the procedure's type: int (int, int)
    const f = p.element(.type_nodes, lookup.procedureFromName(p, "prog_add").type_idx);
    try testing.expectEqual(rdi.types.TypeKind.function, f.kind);
    try testing.expectEqual(@as(u32, 2), f.count());
    try testing.expectEqual(rdi.types.TypeKind.s32, typeThrough(p, f.directTypeIdx(), &.{}).kind);
}

test "rdi frompdb: a 32-bit program's pointers and frames" {
    var conv: common.Converted = try .init(bins.prog_c_x86_pdb, bins.prog_c_x86_image, 1);
    defer conv.deinit();
    const p = &conv.p;
    try testing.expectEqual(rdi.format.Arch.x86, p.element(.top_level_info, 0).arch);
    const ptr = typeThrough(p, (try procLocal(p, "prog_scale", "p")).type_idx, &.{});
    try testing.expectEqual(rdi.types.TypeKind.ptr, ptr.kind);
    try testing.expectEqual(4, ptr.byte_size);
    try testing.expectEqualStrings("point", typeName(p, typeThrough(p, ptr.directTypeIdx(), &.{})));

    // the parameters after the caller's ebp and the return address
    const voff = lookup.firstVoffFromSourceFileLineNum(p, (conv.sourceFile("prog.c") orelse return error.NoSourceFile).file, common.cv_common.markLine(bins.prog_c_x86_src, "add_sum"));
    for ([_][]const u8{ "a", "b" }, [_]i64{ 8, 12 }) |name, off| {
        const loc = lookup.locationFromLocationVoff(p, (try procLocal(p, "prog_add", name)).location, voff);
        try testing.expectEqual(rdi.location.LocationKind.addr_reg_plus_off, rdi.location.kind(loc));
        try testing.expectEqual(rdi.regs.RegCodeX64.rbp, @as(rdi.regs.RegCodeX64, @fromBackingInt(rdi.location.regCode(loc))));
        try testing.expectEqual(off, rdi.location.regOff(loc));
    }
}

test "rdi frompdb: a Zig slice's and optional's types" {
    var conv: common.Converted = try .init(bins.prog_zig_pdb, bins.prog_zig_image, 1);
    defer conv.deinit();
    const p = &conv.p;
    for ([_][]const u8{ "s", "opt", "p" }) |name| {
        const l = try procLocal(p, "sliceLen", name);
        try testing.expect(l.symbol_flags & rdi.format.SymbolFlags.is_param != 0);
    }
    const extra = try procLocal(p, "sliceLen", "extra");
    try testing.expect(extra.symbol_flags & rdi.format.SymbolFlags.is_param == 0);

    // a slice: a pointer to bytes, and a length
    const s = typeThrough(p, (try procLocal(p, "sliceLen", "s")).type_idx, &.{});
    try testing.expectEqual(rdi.types.TypeKind.@"struct", s.kind);
    try testing.expectEqualStrings("[]const u8", typeName(p, s));
    try testing.expectEqual(@as(u32, 16), s.byte_size);
    const sm = members(p, s);
    try testing.expectEqual(@as(u64, 2), sm.len);
    try testing.expectEqualStrings("ptr", p.stringFromIdx(sm.get(0).name_string_idx));
    try testing.expectEqual(@as(u32, 0), sm.get(0).off);
    const ptr = p.element(.type_nodes, sm.get(0).type_idx);
    try testing.expectEqual(rdi.types.TypeKind.ptr, ptr.kind);
    try testing.expectEqual(@as(u32, 8), ptr.byte_size);
    try testing.expectEqual(@as(u32, 1), typeThrough(p, ptr.directTypeIdx(), &.{}).byte_size);
    try testing.expectEqualStrings("len", p.stringFromIdx(sm.get(1).name_string_idx));
    try testing.expectEqual(@as(u32, 8), sm.get(1).off);
    try testing.expectEqual(@as(u32, 8), typeThrough(p, sm.get(1).type_idx, &.{}).byte_size);

    // an optional: a payload and whether there is one, passed by reference
    const opt = typeThrough(p, (try procLocal(p, "sliceLen", "opt")).type_idx, &.{ .lref, .ptr });
    try testing.expectEqual(rdi.types.TypeKind.@"struct", opt.kind);
    try testing.expectEqualStrings("?u32", typeName(p, opt));
    const om = members(p, opt);
    try testing.expectEqual(@as(u64, 2), om.len);
    try testing.expectEqual(rdi.types.TypeKind.u32, typeThrough(p, om.get(0).type_idx, &.{}).kind);
    try testing.expectEqual(@as(u32, 0), om.get(0).off);
    try testing.expectEqual(@as(u32, 4), om.get(1).off);

    // a pointer to the program's struct, whose name has its namespace
    const point = typeThrough(p, (try procLocal(p, "sliceLen", "p")).type_idx, &.{.ptr});
    try testing.expectEqual(rdi.types.TypeKind.@"struct", point.kind);
    try testing.expectEqualStrings("prog.Point", typeName(p, point));
    try testing.expectEqual(@as(u64, 3), members(p, point).len);
}

/// The first scope under `scope_idx` with an inline site.
fn inlineScope(p: *const Parsed, scope_idx: u32) ?u32 {
    var c = p.element(.scopes, scope_idx).first_child_scope_idx;
    while (c != 0) : (c = p.element(.scopes, c).next_sibling_scope_idx) {
        if (p.element(.scopes, c).inline_site_idx != 0) return c;
        if (inlineScope(p, c)) |found| return found;
    }
    return null;
}

test "rdi frompdb: an inline site's scope and lines" {
    var conv: common.Converted = try .init(bins.prog_c_pdb, bins.prog_c_image, 1);
    defer conv.deinit();
    const p = &conv.p;
    const main = lookup.procedureFromName(p, "main");
    const first = lookup.firstVoffFromProcedure(p, main);
    const opl = lookup.oplVoffFromProcedure(p, main);
    const scope_idx = inlineScope(p, main.root_scope_idx) orelse return error.NoInlineSite;
    const scope = p.element(.scopes, scope_idx);
    const site = p.element(.inline_sites, scope.inline_site_idx);
    try testing.expectEqualStrings("prog_twice", p.stringFromIdx(site.name_string_idx));
    try testing.expectEqual(rdi.types.TypeKind.function, p.element(.type_nodes, site.type_idx).kind);
    try testing.expect(site.line_table_idx != 0);

    // its code is inside main's, and its line table maps it to the inlined body
    const voffs = p.table(.scope_voff_data);
    try testing.expect(scope.voff_range_opl > scope.voff_range_first + 1);
    const body_line = common.cv_common.markLine(bins.prog_c_src, "twice_body");
    const lt = p.element(.line_tables, site.line_table_idx);
    var r = scope.voff_range_first;
    while (r + 1 < scope.voff_range_opl) : (r += 2) {
        const lo = voffs.get(r);
        const hi = voffs.get(r + 1);
        try testing.expect(first <= lo and lo < hi and hi <= opl);
        try testing.expectEqual(body_line, lookup.lineFromLineTableVoff(p, lt, lo).line_num);
    }
    // the inlined parameter is in it
    try testing.expect(localIn(p, scope_idx, "v") != null);
}

/// `data` with the pages of stream `sn` filled from `seed`, in `gpa`.
fn damagedStream(data: []const u8, sn: pdb.msf.StreamNumber, seed: u64) ![]u8 {
    const copy = try gpa.dupe(u8, data);
    errdefer gpa.free(copy);
    var st: pdb.msf.RawStreamTable = try .init(gpa, copy);
    defer st.deinit(gpa);
    const s = st.streams[sn];
    var rng: std.Random.DefaultPrng = .init(seed);
    var k: u64 = 0;
    while (k < s.page_count) : (k += 1) {
        const at: usize = @intCast(s.indices_off + k * st.index_size);
        const page: u64 = if (st.index_size == 4) std.mem.readInt(u32, st.directory[at..][0..4], .little) else std.mem.readInt(u16, st.directory[at..][0..2], .little);
        const bytes_ = copy[@intCast(page * st.page_size)..][0..@intCast(st.page_size)];
        // keep the first page's header so the passes read past it
        if (k == 0) rng.fill(bytes_[64..]) else rng.fill(bytes_);
    }
    return copy;
}

test "rdi frompdb: damaged types and symbols are no panic" {
    var o: common.cv_common.Opened = try .init(bins.prog_c_pdb, "prog.obj");
    const unit_sn = o.unit.sn;
    o.deinit();
    for ([_]pdb.msf.StreamNumber{ pdb.FixedStream.tpi, pdb.FixedStream.ipi, unit_sn }) |sn| {
        for ([_]u64{ 1, 2, 3 }) |seed| {
            const copy = try damagedStream(bins.prog_c_pdb, sn, seed);
            defer gpa.free(copy);
            for ([_]usize{ 1, 4 }) |threads| {
                if (frompdb.toFile(gpa, .{ .pdb_data = copy, .exe_data = bins.prog_c_image, .thread_count = threads })) |file| {
                    gpa.free(file);
                } else |_| {}
            }
        }
    }
}
