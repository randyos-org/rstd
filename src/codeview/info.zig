//! What CodeView's records say beyond their headers: architectures and
//! registers, frame pointers, defined ranges, record classes, symbol names,
//! user-defined types, type servers and precompiled headers, and the inline
//! annotations' integers. Ported from the RAD Debugger's
//! `codeview/codeview.c` at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const kinds = @import("kinds.zig");
const sym = @import("sym.zig");
const leaf = @import("leaf.zig");
const regs_x64 = @import("regs_x64.zig");
const regs_x64_info = @import("regs_x64_info.zig");
const pe_format = @import("../pe/format.zig");
const parse = @import("parse.zig");
const SymKind = @import("sym_kind.zig").SymKind;
const LeafKind = @import("leaf_kind.zig").LeafKind;

const readAt = bytes.readAt;
const Range = bytes.Range;
const Arch = kinds.Arch;
const Allocator = std.mem.Allocator;
const Machine = std.coff.IMAGE.FILE.MACHINE;

/// The CodeView architecture of a COFF machine; `8080` (0) for those the
/// reference does not map (`cv_arch_from_coff_machine`).
pub fn archFromCoffMachine(machine: Machine) Arch {
    return switch (machine) {
        .AMD64 => .x64,
        .I386 => .@"8086",
        .AM33 => .am33,
        .ARM64 => .arm64,
        .ARMNT => .armnt,
        .EBC => .ebc,
        .IA64 => Arch.ia64,
        .M32R => .m32r,
        .MIPS16 => .mips16,
        .POWERPCFP => .ppcfp,
        .SH3 => .sh3,
        .SH3DSP => .sh3dsp,
        .SH4 => .sh4,
        .THUMB => .thumb,
        else => .@"8080",
    };
}

/// The size of a register, 0 for an unknown one or another architecture
/// than x64 (`cv_size_from_reg`).
pub fn sizeFromReg(arch: Arch, reg: kinds.Reg) u64 {
    return if (arch == .x64) sizeFromRegX64(reg) else 0;
}

/// Whether the register is the stack pointer (`cv_is_reg_sp`).
pub fn isRegSp(arch: Arch, reg: kinds.Reg) bool {
    return arch == .x64 and reg == @backingInt(regs_x64.X64Reg.rsp);
}

/// `cv_size_from_reg_x64`.
pub fn sizeFromRegX64(reg: kinds.Reg) u64 {
    return if (regs_x64_info.x64RegInfo(reg)) |r| r.size else 0;
}

/// The frame pointer a procedure uses for its parameters or its locals
/// (`cv_pick_fp_encoding`).
pub fn pickFpEncoding(frameproc: sym.Frameproc, is_local_param: bool) sym.EncodedFramePtrReg {
    return if (is_local_param) frameproc.paramBasePointer() else frameproc.localBasePointer();
}

/// The register an encoded frame pointer names, 0 for none or another
/// architecture than x64 (`cv_decode_fp_reg`).
pub fn decodeFpReg(arch: Arch, encoded: sym.EncodedFramePtrReg) kinds.Reg {
    if (arch != .x64) return 0;
    return switch (encoded) {
        .stack_ptr => @backingInt(regs_x64.X64Reg.rsp),
        .frame_ptr => @backingInt(regs_x64.X64Reg.rbp),
        .base_ptr => @backingInt(regs_x64.X64Reg.r13),
        else => 0,
    };
}

/// `cv_map_encoded_base_pointer`.
pub fn mapEncodedBasePointer(arch: Arch, encoded: u32) u32 {
    if (arch != .x64 or encoded > 3) return 0;
    return decodeFpReg(arch, @fromBackingInt(@as(u8, @intCast(encoded))));
}

/// The parts of `defrange` outside its gaps, in order
/// (`cv_make_defined_range_list_from_gaps`); `gaps` is the raw array of
/// `sym.LvarAddrGap` that ends a DEFRANGE record.
pub fn definedRangesFromGaps(gpa: Allocator, defrange: Range, gaps: []const u8) Allocator.Error![]Range {
    const gap_count = gaps.len / @sizeOf(sym.LvarAddrGap);
    var out: std.ArrayList(Range) = .empty;
    errdefer out.deinit(gpa);
    if (gap_count == 0) {
        try out.append(gpa, defrange);
        return out.toOwnedSlice(gpa);
    }
    var cursor = defrange.min;
    var last: sym.LvarAddrGap = undefined;
    for (0..gap_count) |i| {
        // zwanzig-disable-next-line optional-unwrap -- `i` is below the gap count
        last = readAt(sym.LvarAddrGap, gaps, i * @sizeOf(sym.LvarAddrGap)).?;
        try out.append(gpa, .{ .min = cursor, .max = cursor + last.off });
        cursor = defrange.min + last.off + last.len;
    }
    const last_size = defrange.len() -% (@as(u64, last.off) + last.len);
    if (last_size != 0) try out.append(gpa, .{ .min = defrange.min + last.off + last.len, .max = defrange.max });
    return out.toOwnedSlice(gpa);
}

/// Whether a type's name marks it anonymous, as `fUDTAnon` in
/// `dbi/tm.cpp` does (`cv_is_udt_name_anon`).
pub fn isUdtNameAnon(name: []const u8) bool {
    return std.mem.eql(u8, name, "<unnamed-tag>") or std.mem.eql(u8, name, "__unnamed") or
        std.mem.endsWith(u8, name, "::<unnamed-tag>") or std.mem.endsWith(u8, name, "::__unnamed");
}

/// `cv_is_udt`.
pub fn isUdt(kind: LeafKind) bool {
    return switch (kind) {
        .class, .structure, .class2, .struct2, .interface, .@"union", .@"enum", .udt_mod_src_line, .udt_src_line, .alias => true,
        else => false,
    };
}

/// `cv_is_global_symbol`.
pub fn isGlobalSymbol(kind: SymKind) bool {
    return switch (kind) {
        .constant, .gdata16, .gdata32_16t, .gdata32_st, .gdata32, .gthread32_16t, .gthread32_st, .gthread32 => true,
        else => false,
    };
}

/// `cv_is_typedef`.
pub fn isTypedef(kind: SymKind) bool {
    return switch (kind) {
        .udt_16t, .udt_st, .udt => true,
        else => false,
    };
}

/// `cv_is_scope_symbol`.
pub fn isScopeSymbol(kind: SymKind) bool {
    return switch (kind) {
        .gproc32, .lproc32, .block32, .thunk32, .inlinesite, .inlinesite2, .with32, .sepcode, .gproc32_id, .lproc32_id => true,
        else => false,
    };
}

/// `cv_is_end_symbol`.
pub fn isEndSymbol(kind: SymKind) bool {
    return switch (kind) {
        .end, .proc_id_end, .inlinesite_end => true,
        else => false,
    };
}

/// `cv_is_leaf_type_server`.
pub fn isLeafTypeServer(kind: LeafKind) bool {
    return switch (kind) {
        .typeserver, .typeserver2, .typeserver_st => true,
        else => false,
    };
}

/// `cv_is_leaf_pch`.
pub fn isLeafPch(kind: LeafKind) bool {
    return switch (kind) {
        .precomp, .precomp_st, .precomp_16t => true,
        else => false,
    };
}

/// `CV_IsProc32`.
pub fn isProc32(kind: SymKind) bool {
    return switch (kind) {
        .gproc32, .lproc32, .gproc32_id, .lproc32_id, .lproc32_dpc, .lproc32_dpc_id => true,
        else => false,
    };
}

/// `cv_is_gproc`.
pub fn isGproc(kind: SymKind) bool {
    return switch (kind) {
        .gproc32, .gprocmips, .gprocia64, .gproc32_id, .gprocmips_id, .gprocia64_id, .gproc16, .gproc32_16t, .gprocmips_16t, .gproc32_st, .gprocmips_st, .gprocia64_st => true,
        else => false,
    };
}

/// `cv_is_lproc`.
pub fn isLproc(kind: SymKind) bool {
    return switch (kind) {
        .lproc32, .lprocmips, .lprocia64, .lproc32_id, .lprocmips_id, .lprocia64_id, .lproc32_dpc, .lproc32_dpc_id, .lproc16, .lproc32_16t, .lprocmips_16t, .lproc32_st, .lprocmips_st, .lprocia64_st => true,
        else => false,
    };
}

/// `CV_TypeIndexSource`: which stream a type index refers to.
pub const TypeIndexSource = enum { null, tpi, ipi };

/// `cv_type_index_source_from_leaf_kind`.
pub fn typeIndexSourceFromLeafKind(kind: LeafKind) TypeIndexSource {
    return switch (kind) {
        .func_id, .mfunc_id, .buildinfo, .substr_list, .string_id, .udt_src_line, .udt_mod_src_line => .ipi,
        .notype => .null,
        else => .tpi,
    };
}

/// The kind a symbol's `_ID` form stands for (`cv_final_symbol_kind`).
pub fn finalSymbolKind(kind: SymKind) SymKind {
    return switch (kind) {
        .proc_id_end => .end,
        .lproc32_id => .lproc32,
        .gproc32_id => .gproc32,
        .lproc32_dpc_id => .lproc32_dpc,
        .lprocmips_id => .lprocmips,
        .gprocmips_id => .gprocmips,
        .lprocia64_id => .lprocia64,
        .gprocia64_id => .gprocia64,
        else => kind,
    };
}

/// The zero-terminated string at `off` of `data`, null where it starts past
/// the end or has no zero.
fn cstrStrict(data: []const u8, off: u64) ?[]const u8 {
    if (off >= data.len) return null;
    const rest = data[@intCast(off)..];
    const len = std.mem.findScalar(u8, rest, 0) orelse return null;
    return rest[0..len];
}

/// `CV_TypeServerInfo`.
pub const TypeServerInfo = struct {
    name: []const u8,
    sig: pe_format.Guid,
    age: u32,
};

/// What a TYPESERVER or TYPESERVER2 leaf says (`cv_type_server_info_from_leaf`).
pub fn typeServerInfoFromLeaf(l: parse.Leaf) ?TypeServerInfo {
    var result: TypeServerInfo = .{ .name = "", .sig = std.mem.zeroes(pe_format.Guid), .age = 0 };
    var name_offset: u64 = 0;
    switch (l.kind) {
        .typeserver => {
            const ts = readAt(leaf.TypeServer, l.data, 0) orelse return null;
            result.sig.data1 = ts.sig;
            result.age = ts.age;
            name_offset = @sizeOf(leaf.TypeServer);
        },
        .typeserver2 => {
            const ts = readAt(leaf.TypeServer2, l.data, 0) orelse return null;
            result.sig = ts.sig70;
            result.age = ts.age;
            name_offset = @sizeOf(leaf.TypeServer2);
        },
        else => return null,
    }
    result.name = cstrStrict(l.data, name_offset) orelse return null;
    return result;
}

/// `CV_PrecompInfo`.
pub const PrecompInfo = struct {
    start_index: kinds.TypeIndex,
    sig: u32,
    leaf_count: u32,
    obj_name: []const u8,
};

/// What a PRECOMP leaf says (`cv_precomp_info_from_leaf`).
pub fn precompInfoFromLeaf(l: parse.Leaf) ?PrecompInfo {
    if (l.kind != .precomp or l.data.len <= @sizeOf(leaf.PreComp)) return null;
    const p = readAt(leaf.PreComp, l.data, 0) orelse return null;
    return .{
        .start_index = p.start_index,
        .sig = p.sig,
        .leaf_count = p.count,
        .obj_name = cstrStrict(l.data, @sizeOf(leaf.PreComp)) orelse return null,
    };
}

/// `CV_UDTInfo`. For UDT_SRC_LINE and UDT_MOD_SRC_LINE, `name` is the four
/// bytes of the type index, as the reference has it.
pub const UDTInfo = struct {
    name: []const u8 = "",
    unique_name: []const u8 = "",
    props: u32 = 0,
};

/// The name, unique name and properties of a user-defined type's leaf;
/// empty where it does not fit (`cv_get_udt_info`).
pub fn udtInfo(kind: LeafKind, data: []const u8) UDTInfo {
    var result: UDTInfo = .{};
    var cursor: u64 = 0;
    var has_size = false;
    if (kind.headerSize() > data.len) return result;
    switch (kind) {
        .class, .structure, .interface => {
            // zwanzig-disable-next-line optional-unwrap -- the header size was checked
            result.props = readAt(leaf.Struct, data, 0).?.props;
            cursor = @sizeOf(leaf.Struct);
            has_size = true;
        },
        .class2, .struct2 => {
            // zwanzig-disable-next-line optional-unwrap -- the header size was checked
            result.props = readAt(leaf.Struct2, data, 0).?.props;
            cursor = @sizeOf(leaf.Struct2);
            has_size = true;
        },
        .@"union" => {
            // zwanzig-disable-next-line optional-unwrap -- the header size was checked
            result.props = readAt(leaf.Union, data, 0).?.props;
            cursor = @sizeOf(leaf.Union);
            has_size = true;
        },
        .@"enum" => {
            // zwanzig-disable-next-line optional-unwrap -- the header size was checked
            result.props = readAt(leaf.Enum, data, 0).?.props;
            cursor = @sizeOf(leaf.Enum);
        },
        // dbi/tpi.cpp:1332
        .udt_src_line, .udt_mod_src_line => {
            result.name = data[0..4];
            return result;
        },
        .alias => cursor = @sizeOf(leaf.Alias),
        else => return result,
    }
    if (has_size) {
        const size = parse.readNumeric(data, cursor);
        if (size.encoded_size == 0) return .{};
        cursor += size.encoded_size;
    }
    if (cursor >= data.len) return .{};
    result.name = cstrStrict(data, cursor) orelse return .{};
    cursor += result.name.len + 1;
    if (result.props & leaf.TypeProps.has_unique_name != 0) {
        if (cursor >= data.len) return .{};
        result.unique_name = cstrStrict(data, cursor) orelse return .{};
    }
    return result;
}

/// The unique name where the type has one, else its name
/// (`cv_name_from_udt_info`).
pub fn nameFromUdtInfo(u: UDTInfo) []const u8 {
    return if (u.props & leaf.TypeProps.has_unique_name != 0) u.unique_name else u.name;
}

/// `CV_ObjInfo`.
pub const ObjInfo = struct {
    sig: u32 = 0,
    name: []const u8 = "",
};

/// What an OBJNAME record says (`cv_obj_info_from_symbol`).
pub fn objInfoFromSymbol(s: parse.Symbol) ObjInfo {
    if (s.kind != .objname) return .{};
    const obj = readAt(sym.ObjName, s.data, 0) orelse return .{};
    return .{ .sig = obj.sig, .name = bytes.cstrAt(s.data, @sizeOf(sym.ObjName)) };
}

/// Where a symbol's name starts in its data, its size where it has none
/// (`cv_name_offset_from_symbol`).
pub fn nameOffsetFromSymbol(kind: SymKind, data: []const u8) u64 {
    const offset: u64 = switch (kind) {
        .compile => @sizeOf(sym.Compile),
        .objname => @sizeOf(sym.ObjName),
        .block32 => @sizeOf(sym.Block32),
        .filestatic => @sizeOf(sym.FileStatic),
        .thunk32 => @sizeOf(sym.Thunk32),
        .label32 => @sizeOf(sym.Label32),
        .register => @sizeOf(sym.Register),
        .constant => blk: {
            const n = parse.readNumeric(data, @sizeOf(sym.Constant));
            break :blk if (n.encoded_size != 0) @sizeOf(sym.Constant) + n.encoded_size else data.len;
        },
        .udt => @sizeOf(sym.UDT),
        .bprel32 => @sizeOf(sym.BPRel32),
        .ldata32, .gdata32, .lthread32, .gthread32 => @sizeOf(sym.Data32),
        .pub32 => @sizeOf(sym.Pub32),
        .lproc32, .gproc32, .lproc32_id, .gproc32_id => @sizeOf(sym.Proc32),
        .regrel32 => @sizeOf(sym.Regrel32),
        .compile2 => @sizeOf(sym.Compile2),
        .compile3 => @sizeOf(sym.Compile3),
        .localslot => @sizeOf(sym.Slot),
        .procref, .lprocref, .dataref => @sizeOf(sym.Ref2),
        .local => @sizeOf(sym.Local),
        else => data.len,
    };
    return @min(offset, data.len);
}

/// A symbol's name, empty for a kind without one
/// (`cv_name_from_symbol`).
pub fn nameFromSymbol(kind: SymKind, data: []const u8) []const u8 {
    const off = nameOffsetFromSymbol(kind, data);
    if (off >= data.len) return "";
    return bytes.cstrAt(data, off);
}

/// A compressed integer of the inline annotations at `offset`, and the
/// bytes it takes, 0 where it does not fit (`cv_decode_inline_annot_u32`).
pub fn decodeInlineAnnotU32(data: []const u8, offset: u64, out: *u32) u64 {
    if (offset >= data.len) return 0;
    const o: usize = @intCast(offset);
    const first = data[o];
    const encoded_size: u64 = if (first < 0x80) 1 else if (first < 0xc0) 2 else if (first < 0xe0) 4 else 0;
    if (encoded_size == 0 or encoded_size > data.len - offset) return 0;
    out.* = switch (encoded_size) {
        1 => first,
        2 => (@as(u32, first & 0x3f) << 8) | data[o + 1],
        else => (@as(u32, first & 0x1f) << 24) | (@as(u32, data[o + 1]) << 16) | (@as(u32, data[o + 2]) << 8) | data[o + 3],
    };
    return encoded_size;
}

/// A signed compressed integer (`cv_decode_inline_annot_s32`).
pub fn decodeInlineAnnotS32(data: []const u8, offset: u64, out: *i32) u64 {
    var value: u32 = 0;
    const size = decodeInlineAnnotU32(data, offset, &value);
    if (size == 0) return 0;
    out.* = inlineAnnotSignedFromUnsignedOperand(value);
    return size;
}

/// The low bit says the sign of the rest
/// (`cv_inline_annot_signed_from_unsigned_operand`).
pub fn inlineAnnotSignedFromUnsignedOperand(value: u32) i32 {
    const v: u32 = if (value & 1 != 0) 0 -% (value >> 1) else value >> 1;
    return @bitCast(v);
}
