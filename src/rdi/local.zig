//! Helpers on a parsed RDI file: architectures, paths and qualified names
//! from their nodes, and the names of enums, flags and bytecode as the
//! dump writes them. Ported from the RAD Debugger's `rdi/rdi_local.h` and
//! `rdi/rdi_local.c` at d33d0a49 (MIT; Epic Games Tools), on `std.Io.Writer`
//! where the reference builds strings in arenas.

const std = @import("std");
const format = @import("format.zig");
const types = @import("types.zig");
const eval = @import("eval.zig");
const regs = @import("regs.zig");
const parse_ = @import("parse.zig");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Parsed = parse_.Parsed;

/// `arch_from_rdi_arch`, on `std.Target.Cpu.Arch`; null for none.
pub fn cpuArchFromArch(arch: format.Arch) ?std.Target.Cpu.Arch {
    return switch (arch) {
        .x86 => .x86,
        .x64 => .x86_64,
        else => null,
    };
}

/// `rdi_arch_from_arch`.
pub fn archFromCpuArch(arch: std.Target.Cpu.Arch) format.Arch {
    return switch (arch) {
        .x86 => .x86,
        .x86_64 => .x64,
        else => .null,
    };
}

/// `path_style_from_str8` (`base/base_strings.c`).
pub const PathStyle = enum { relative, windows_absolute, unix_absolute };

pub fn pathStyle(s: []const u8) PathStyle {
    if (s.len >= 1 and s[0] == '/') return .unix_absolute;
    if (s.len >= 2 and std.ascii.isAlphabetic(s[0]) and s[1] == ':' and (s.len == 2 or s[2] == '/' or s[2] == '\\')) return .windows_absolute;
    return .relative;
}

/// `str8_from_rdi_path_node_idx`: the path of a file path node, its parts
/// joined by `/` (led by one where the root's name is a Unix root).
pub fn pathFromPathNodeIdx(gpa: Allocator, p: *const Parsed, path_node_idx: u32) Allocator.Error![]u8 {
    const nodes = p.table(.file_path_nodes);
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(gpa);
    var style: PathStyle = .relative;
    var idx: u64 = path_node_idx;
    // a cycle in a damaged file ends the walk after as many steps as nodes
    var budget = nodes.len;
    while (idx != 0 and idx < nodes.len and budget > 0) : (budget -= 1) {
        const n = nodes.get(idx);
        const name = p.stringFromIdx(n.name_string_idx);
        if (n.parent_path_node == 0) style = pathStyle(name);
        var split: std.ArrayList([]const u8) = .empty;
        defer split.deinit(gpa);
        var it = std.mem.tokenizeAny(u8, name, "/\\");
        while (it.next()) |part| try split.append(gpa, part);
        try parts.insertSlice(gpa, 0, split.items);
        idx = n.parent_path_node;
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (style == .unix_absolute) try out.append(gpa, '/');
    for (parts.items, 0..) |part, i| {
        if (i > 0) try out.append(gpa, '/');
        try out.appendSlice(gpa, part);
    }
    return out.toOwnedSlice(gpa);
}

/// `fully_qualified_from_rdi_string_and_container`: a name with the names
/// of its containers (types, procedures, namespaces) before it, joined by
/// `::`; a cycle of containers ends the walk.
pub fn fullyQualifiedName(gpa: Allocator, p: *const Parsed, name_string_idx: u32, container_idx: u32, container_flags: u8) Allocator.Error![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(gpa);
    var visited: std.AutoHashMapUnmanaged(struct { u32, u8 }, void) = .empty;
    defer visited.deinit(gpa);
    try parts.append(gpa, p.stringFromIdx(name_string_idx));
    var idx = container_idx;
    var flags = container_flags;
    while (idx != 0) {
        if ((try visited.getOrPut(gpa, .{ idx, flags })).found_existing) break;
        var next_idx: u32 = 0;
        var next_flags: u8 = 0;
        switch (flags & format.ContainerFlags.kind_mask) {
            format.ContainerKind.type_kind => {
                const udt = p.element(.udts, idx);
                const t = p.element(.type_nodes, udt.self_type_idx);
                try parts.insert(gpa, 0, p.stringFromIdx(t.nameStringIdx()));
                next_idx = udt.container_idx;
                next_flags = udt.container_flags;
            },
            format.ContainerKind.scope => {
                const sym = p.procedureFromScope(p.element(.scopes, idx));
                try parts.insert(gpa, 0, p.stringFromIdx(sym.name_string_idx));
                next_idx = sym.container_idx;
                next_flags = sym.container_flags;
            },
            format.ContainerKind.namespace => {
                const ns = p.element(.namespaces, idx);
                try parts.insert(gpa, 0, p.stringFromIdx(ns.name_string_idx));
                next_idx = ns.container_idx;
                next_flags = ns.container_flags;
            },
            else => {},
        }
        idx = next_idx;
        flags = next_flags;
    }
    return std.mem.join(gpa, "::", parts.items);
}

/// `fully_qualified_str8_from_rdi_symbol`.
pub fn fullyQualifiedSymbol(gpa: Allocator, p: *const Parsed, s: format.Symbol) Allocator.Error![]u8 {
    return fullyQualifiedName(gpa, p, s.name_string_idx, s.container_idx, s.container_flags);
}

/// `fully_qualified_str8_from_rdi_udt`.
pub fn fullyQualifiedUdt(gpa: Allocator, p: *const Parsed, udt: types.Udt) Allocator.Error![]u8 {
    const name = p.element(.type_nodes, udt.self_type_idx).nameStringIdx();
    return fullyQualifiedName(gpa, p, name, udt.container_idx, udt.container_flags);
}

/// `fully_qualified_str8_from_rdi_type`.
pub fn fullyQualifiedType(gpa: Allocator, p: *const Parsed, t: types.TypeNode) Allocator.Error![]u8 {
    const udt = p.element(.udts, t.udtIdx());
    return fullyQualifiedName(gpa, p, t.nameStringIdx(), udt.container_idx, udt.container_flags);
}

/// `fully_qualified_str8_from_rdi_namespace`.
pub fn fullyQualifiedNamespace(gpa: Allocator, p: *const Parsed, ns: format.Namespace) Allocator.Error![]u8 {
    return fullyQualifiedName(gpa, p, ns.name_string_idx, ns.container_idx, ns.container_flags);
}

/// `%#x` as the reference's `stb_sprintf` writes it: `0x` before a value
/// other than 0, the whole zero-padded to `width`.
pub fn writeHexAlt(w: *Writer, v: u64, width: usize) Writer.Error!void {
    var buf: [16]u8 = undefined;
    const digits = std.fmt.printInt(&buf, v, 16, .lower, .{});
    const prefix: usize = if (v != 0) 2 else 0;
    if (prefix != 0) try w.writeAll("0x");
    if (width > prefix + digits) try w.splatByteAll('0', width - prefix - digits);
    try w.writeAll(buf[0..digits]);
}

/// Which side `writePadded` pads.
pub const Pad = enum { left, right };

/// `%-NS` (`.right`) and `%NS` (`.left`): `parts` written one after
/// another, padded with spaces to `width`.
pub fn writePadded(w: *Writer, parts: []const []const u8, width: usize, pad: Pad) Writer.Error!void {
    var len: usize = 0;
    for (parts) |s| len += s.len;
    if (pad == .left) try w.splatByteAll(' ', width -| len);
    for (parts) |s| try w.writeAll(s);
    if (pad == .right) try w.splatByteAll(' ', width -| len);
}

/// `%.*s` of the dump's indent, 128 spaces: `n` of them, all where `n` is
/// negative.
pub fn writeIndent(w: *Writer, n: i64) Writer.Error!void {
    const all = 128;
    try w.splatByteAll(' ', if (n < 0) all else @intCast(@min(n, all)));
}

/// `rdi_string_from_data_section_kind`.
pub fn writeSectionKind(w: *Writer, k: format.SectionKind) Writer.Error!void {
    if (k.name()) |n| return w.writeAll(n);
    try w.print("<invalid RDI_SectionKind {d}>", .{@backingInt(k)});
}

/// `rdi_string_from_arch`.
pub fn writeArch(w: *Writer, a: format.Arch) Writer.Error!void {
    if (a.name()) |n| return w.writeAll(n);
    try w.print("<invalid RDI_Arch {d}>", .{@backingInt(a)});
}

/// `rdi_string_from_language`, whose X-list also names `COUNT`.
pub fn writeLanguage(w: *Writer, l: format.Language) Writer.Error!void {
    if (l.name()) |n| return w.writeAll(n);
    if (@backingInt(l) == format.Language.count) return w.writeAll("COUNT");
    try w.print("<invalid RDI_Language {d}>", .{@backingInt(l)});
}

/// `rdi_string_from_member_kind`.
pub fn writeMemberKind(w: *Writer, k: types.MemberKind) Writer.Error!void {
    if (k.name()) |n| return w.writeAll(n);
    try w.print("<invalid RDI_MemberKind {d}>", .{@backingInt(k)});
}

/// `rdi_string_from_reg_code`: the register's name for x64, else
/// `??? (code)`.
pub fn writeRegCode(w: *Writer, arch: format.Arch, reg_code: u64) Writer.Error!void {
    if (arch == .x64) {
        if (reg_code <= std.math.maxInt(u8)) try w.writeAll(@as(regs.RegCodeX64, @fromBackingInt(@as(u8, @intCast(reg_code)))).name());
        return;
    }
    try w.print("??? ({d})", .{reg_code});
}

/// `rdi_string_from_eval_op`.
pub fn writeEvalOp(w: *Writer, op: eval.EvalOp) Writer.Error!void {
    if (@backingInt(op) < eval.EvalOp.count) return w.writeAll(op.info().name);
    try writeHexAlt(w, @backingInt(op), 0);
}

/// `rdi_string_from_eval_type_group`.
pub fn writeEvalTypeGroup(w: *Writer, g: eval.EvalTypeGroup) Writer.Error!void {
    if (g.name()) |n| return w.writeAll(n);
    try writeHexAlt(w, @backingInt(g), 0);
}

/// The names of the flags set in `flags`, joined by `|`, or `None`.
/// `rdi_string_from_binary_section_flags`, `..._type_modifier_flags`,
/// `..._udt_flags`.
pub fn writeFlags(w: *Writer, flags: u64, names: anytype) Writer.Error!void {
    var any = false;
    for (names) |n| {
        if (flags & n[0] != 0) {
            if (any) try w.writeByte('|');
            try w.writeAll(n[1]);
            any = true;
        }
    }
    if (!any) try w.writeAll("None");
}

/// `rdi_string_from_bytecode`: each operation as `RDI_EvalOp_Name(imm)`,
/// joined by `, `, up to `stop` or the end.
pub fn writeBytecode(w: *Writer, arch: format.Arch, bc: []const u8) Writer.Error!void {
    var cursor: usize = 0;
    var first = true;
    while (cursor < bc.len) {
        const op: eval.EvalOp = @fromBackingInt(bc[cursor]);
        cursor += 1;
        const imm_size = op.info().decodes;
        if (bc.len - cursor < imm_size) {
            if (!first) try w.writeAll(", ");
            try w.writeAll("(ERROR: not enough bytes to read immediate)");
            return;
        }
        const imm = bc[cursor..][0..imm_size];
        cursor += imm_size;
        if (op == .stop) return;
        if (!first) try w.writeAll(", ");
        first = false;
        try w.writeAll("RDI_EvalOp_");
        try writeEvalOp(w, op);
        cursor = try writeImmediate(w, arch, op, imm, bc, cursor);
    }
}

fn le(comptime T: type, imm: []const u8) T {
    return std.mem.readInt(T, imm[0..@sizeOf(T)], .little);
}

/// The immediate of `op` in parentheses, where the reference formats one;
/// returns the cursor past any bytes it reads after the immediate.
fn writeImmediate(w: *Writer, arch: format.Arch, op: eval.EvalOp, imm: []const u8, bc: []const u8, cursor: usize) Writer.Error!usize {
    switch (op) {
        .skip => try w.print("({d})", .{le(u16, imm)}),
        .mem_read, .const_u8, .trunc, .trunc_signed, .pick, .value_read, .byte_swap => try w.print("({d})", .{imm[0]}),
        .reg_read => {
            const v = le(u32, imm);
            try w.writeByte('(');
            try writeRegCode(w, arch, @as(u8, @truncate(v)));
            try w.print("+{d}, Size: {d})", .{ @as(u8, @truncate(v >> 16)), @as(u8, @truncate(v >> 8)) });
        },
        .frame_off => {
            const v = le(i64, imm);
            try w.print("({s}{d})", .{ if (v >= 0) "+" else "", v });
        },
        .module_off, .tls_off, .const_u32, .partial_value => try w.print("({d})", .{le(u32, imm)}),
        .const_u16 => try w.print("({d})", .{le(u16, imm)}),
        .const_u64 => try w.print("({d})", .{le(u64, imm)}),
        .const_u128 => try w.print("(Lo: {d}, Hi: {d})", .{ le(u64, imm), le(u64, imm[8..]) }),
        .const_string => {
            const size = imm[0];
            const s = bc[cursor..][0..@min(size, bc.len - cursor)];
            try w.print("(({d}) \"{s}\")", .{ size, s });
            return cursor + s.len;
        },
        .abs, .neg, .add, .sub, .mul, .div, .mod, .lshift, .rshift, .bit_and, .bit_or, .bit_xor, .bit_not, .log_and, .log_or, .log_not, .eq_eq, .nt_eq, .ls_eq, .gr_eq, .less, .grtr => {
            try w.writeByte('(');
            try writeEvalTypeGroup(w, @fromBackingInt(imm[0]));
            try w.writeByte(')');
        },
        .convert => {
            try w.writeAll("(in: ");
            try writeEvalTypeGroup(w, @fromBackingInt(imm[0]));
            try w.writeAll(" out: ");
            try writeEvalTypeGroup(w, @fromBackingInt(imm[1]));
            try w.writeByte(')');
        },
        .call_site_value => {
            const size = le(u32, imm);
            const sub = bc[cursor..][0..@min(size, bc.len - cursor)];
            var probe: Writer.Discarding = .init(&.{});
            try writeBytecode(&probe.writer, arch, sub);
            // an empty string formats to nothing, as the reference's `%S`
            if (probe.fullCount() != 0) {
                try w.writeByte('(');
                try writeBytecode(w, arch, sub);
                try w.writeByte(')');
            }
            return cursor + sub.len;
        },
        .partial_value_bit => {
            const v = le(u64, imm);
            // the reference prints the size as `Off` and the offset as `Size`
            try w.print("(Off: {d}, Size: {d})", .{ @as(u32, @truncate(v)), @as(u32, @truncate(v >> 32)) });
        },
        else => {},
    }
    return cursor;
}
