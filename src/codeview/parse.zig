//! Reading CodeView records: numerics, the record framing of symbols and
//! leaves, iterators over records and over a field list's members, and the
//! symbol and leaf streams. Ported from the RAD Debugger's
//! `codeview/codeview_parse.h` and `codeview/codeview_parse.c` at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const kinds = @import("kinds.zig");
const sym = @import("sym.zig");
const leaf = @import("leaf.zig");
const info = @import("info.zig");
const SymKind = @import("sym_kind.zig").SymKind;
const LeafKind = @import("leaf_kind.zig").LeafKind;

const readAt = bytes.readAt;
const Allocator = std.mem.Allocator;

/// `CV_Leaf`: a type or id record without its header.
pub const Leaf = struct {
    kind: LeafKind = @fromBackingInt(0),
    data: []const u8 = "",
};

/// `CV_Symbol`: a symbol record without its header, and where it starts.
pub const Symbol = struct {
    kind: SymKind = @fromBackingInt(0),
    offset: u64 = 0,
    data: []const u8 = "",
};

/// `CV_Record`: a record's header, its data after the kind, and the bytes
/// it takes with its padding.
pub const Record = struct {
    header: sym.RecHeader,
    data: []const u8,
    consumed: u64,
};

/// `CV_Numeric`: a numeric leaf; `val` holds its value's bytes.
pub const Numeric = struct {
    kind: kinds.NumericKind = @fromBackingInt(0),
    val: []const u8 = "",
    encoded_size: u64 = 0,

    /// `cv_numeric_fits_in_u64`.
    pub fn fitsInU64(n: Numeric) bool {
        return switch (n.kind) {
            .ushort, .ulong, .uquadword => true,
            else => false,
        };
    }

    /// `cv_numeric_fits_in_s64`.
    pub fn fitsInS64(n: Numeric) bool {
        return switch (n.kind) {
            .char, .short, .long, .quadword => true,
            else => false,
        };
    }

    /// `cv_numeric_fits_in_f64`.
    pub fn fitsInF64(n: Numeric) bool {
        return switch (n.kind) {
            .float32, .float64 => true,
            else => false,
        };
    }

    /// The value as unsigned, signed kinds sign-extended; 0 for other
    /// kinds (`cv_u64_from_numeric`).
    pub fn toU64(n: Numeric) u64 {
        return switch (n.kind) {
            .char, .short, .long, .quadword => @bitCast(n.toS64()),
            .ushort => std.mem.readInt(u16, n.val[0..2], .little),
            .ulong => std.mem.readInt(u32, n.val[0..4], .little),
            .uquadword => std.mem.readInt(u64, n.val[0..8], .little),
            else => 0,
        };
    }

    /// The value of a signed kind, 0 for others (`cv_s64_from_numeric`).
    pub fn toS64(n: Numeric) i64 {
        return switch (n.kind) {
            .char => std.mem.readInt(i8, n.val[0..1], .little),
            .short => std.mem.readInt(i16, n.val[0..2], .little),
            .long => std.mem.readInt(i32, n.val[0..4], .little),
            .quadword => std.mem.readInt(i64, n.val[0..8], .little),
            else => 0,
        };
    }

    /// The value of a float kind, 0 for others (`cv_f64_from_numeric`).
    pub fn toF64(n: Numeric) f64 {
        return switch (n.kind) {
            .float32 => @as(f32, @bitCast(std.mem.readInt(u32, n.val[0..4], .little))),
            .float64 => @bitCast(std.mem.readInt(u64, n.val[0..8], .little)),
            else => 0,
        };
    }
};

/// The bytes of a numeric's value after its kind; 0 for the kinds the
/// reference does not size.
fn numericValueSize(kind: u16) u64 {
    return switch (kind) {
        0x8000 => 1, // CHAR
        0x8001, 0x8002, 0x801c => 2, // SHORT, USHORT, FLOAT16
        0x8003, 0x8004, 0x8005 => 4, // LONG, ULONG, FLOAT32
        0x8006, 0x8009, 0x800a, 0x800c => 8, // FLOAT64, QUADWORD, UQUADWORD, COMPLEX32
        0x8007 => 10, // FLOAT80
        0x8008, 0x800d, 0x8017, 0x8018 => 16, // FLOAT128, COMPLEX64, OCTWORD, UOCTWORD
        0x800b => 6, // FLOAT48
        0x800e => 20, // COMPLEX80
        0x800f => 32, // COMPLEX128
        else => 0, // VARSTRING, DECIMAL, DATE, UTF8STRING and unknown kinds
    };
}

/// The numeric at the start of `data`; a zero `encoded_size` where none
/// fits (`cv_numeric_from_data_range`).
pub fn numericFromData(data: []const u8) Numeric {
    if (data.len < 2) return .{};
    const x = std.mem.readInt(u16, data[0..2], .little);
    if (x < 0x8000) return .{ .kind = .ushort, .val = data[0..2], .encoded_size = 2 };
    const size = numericValueSize(x);
    if (size == 0 or size > data.len - 2) return .{};
    return .{ .kind = @fromBackingInt(x), .val = data[2..][0..@intCast(size)], .encoded_size = 2 + size };
}

/// The numeric at `offset` (`cv_read_numeric`).
pub fn readNumeric(data: []const u8, offset: u64) Numeric {
    if (offset >= data.len) return .{};
    return numericFromData(data[@intCast(offset)..]);
}

/// The record at `offset`, padded to `align_to`, or null where it does not
/// fit (`cv_read_record`).
pub fn readRecord(data: []const u8, offset: u64, align_to: u64) ?Record {
    const header = readAt(sym.RecHeader, data, offset) orelse return null;
    if (header.size < 2) return null;
    const size = 2 + @as(u64, header.size);
    const pad = (align_to - (size % align_to)) % align_to;
    if (size > data.len - offset or pad > data.len - offset - size) return null;
    const start: usize = @intCast(offset + @sizeOf(sym.RecHeader));
    return .{ .header = header, .data = data[start..][0 .. header.size - 2], .consumed = size + pad };
}

/// The leaf at `offset` and the bytes it takes, 0 where none fits
/// (`cv_read_leaf`).
pub fn readLeaf(data: []const u8, offset: u64, align_to: u64, out: *Leaf) u64 {
    out.* = .{};
    const r = readRecord(data, offset, align_to) orelse return 0;
    out.* = .{ .kind = @fromBackingInt(r.header.kind), .data = r.data };
    return r.consumed;
}

/// The leaf at the start of `data` (`cv_leaf_from_string`).
pub fn leafFromBytes(data: []const u8) Leaf {
    var l: Leaf = .{};
    _ = readLeaf(data, 0, 1, &l);
    return l;
}

/// The symbol at `offset` and the bytes it takes, 0 where none fits
/// (`cv_read_symbol`).
pub fn readSymbol(data: []const u8, offset: u64, align_to: u64, out: *Symbol) u64 {
    out.* = .{};
    const r = readRecord(data, offset, align_to) orelse return 0;
    out.* = .{ .kind = @fromBackingInt(r.header.kind), .offset = offset, .data = r.data };
    return r.consumed;
}

/// The symbol at the start of `data` (`cv_symbol_from_string`).
pub fn symbolFromBytes(data: []const u8) Symbol {
    var s: Symbol = .{};
    _ = readSymbol(data, 0, 1, &s);
    return s;
}

/// `CV_RecordKind`.
pub const RecordKind = enum { null, leaf, symbol };

/// The records of a symbol or leaf stream, skipping those too short for
/// their kind's header (`CV_RecIter`).
pub const RecIter = struct {
    data: []const u8,
    kind: RecordKind,
    cursor: u64 = 0,
    align_to: u64,

    /// `cv_record_iter_init_ex`.
    pub fn initEx(data: []const u8, kind: RecordKind, align_to: u64) RecIter {
        return .{ .data = data, .kind = kind, .align_to = align_to };
    }

    /// `cv_record_iter_init`.
    pub fn init(data: []const u8, kind: RecordKind) RecIter {
        return initEx(data, kind, if (kind == .leaf) kinds.leaf_align else kinds.symbol_align);
    }

    /// The next record, null at the end or at a record that does not fit
    /// (`cv_record_iter_next`).
    pub fn next(it: *RecIter) ?Record {
        while (it.cursor < it.data.len) {
            const r = readRecord(it.data, it.cursor, it.align_to) orelse {
                it.cursor = std.math.maxInt(u64);
                return null;
            };
            it.cursor += r.consumed;
            const header_size = if (it.kind == .leaf)
                LeafKind.headerSize(@fromBackingInt(r.header.kind))
            else
                SymKind.headerSize(@fromBackingInt(r.header.kind));
            if (header_size <= r.data.len) return r;
        }
        return null;
    }
};

/// One member of a field list or method list (`CV_FieldIter`); `data` is
/// the member after its kind, `type_offsets` where its type indices are in
/// the list.
pub const FieldIter = struct {
    next_offset: u64 = 0,
    malformed: bool = false,
    kind: LeafKind = @fromBackingInt(0),
    data: []const u8 = "",
    name: []const u8 = "",
    numeric: [2]Numeric = .{ .{}, .{} },
    numeric_count: u32 = 0,
    virtual_offset: u32 = 0,
    type_offset_count: u32 = 0,
    type_offsets: [2]u64 = .{ 0, 0 },

    fn addType(f: *FieldIter, off: u64) void {
        f.type_offsets[f.type_offset_count] = off;
        f.type_offset_count += 1;
    }

    /// The next member of the field list `data` (`cv_field_next`).
    pub fn nextField(iter: *FieldIter, data: []const u8) bool {
        const start = iter.next_offset;
        if (iter.malformed or start == data.len) return false;
        if (start > data.len or data.len - start < 2) return iter.fail();
        var field: FieldIter = .{ .kind = @fromBackingInt(std.mem.readInt(u16, data[@intCast(start)..][0..2], .little)) };
        var cursor = start + 2;
        var fixed_size: u64 = 0;
        var has_name = false;
        var has_virtual_offset = false;
        switch (field.kind) {
            .index => {
                fixed_size = @sizeOf(leaf.Index);
                field.addType(cursor + @offsetOf(leaf.Index, "itype"));
            },
            .member => {
                fixed_size = @sizeOf(leaf.Member);
                field.addType(cursor + @offsetOf(leaf.Member, "itype"));
                field.numeric_count = 1;
                has_name = true;
            },
            .stmember => {
                fixed_size = @sizeOf(leaf.StMember);
                field.addType(cursor + @offsetOf(leaf.StMember, "itype"));
                has_name = true;
            },
            .method => {
                fixed_size = @sizeOf(leaf.Method);
                field.addType(cursor + @offsetOf(leaf.Method, "list_itype"));
                has_name = true;
            },
            .onemethod => {
                fixed_size = @sizeOf(leaf.OneMethod);
                field.addType(cursor + @offsetOf(leaf.OneMethod, "itype"));
                has_name = true;
                has_virtual_offset = true;
            },
            .enumerate => {
                fixed_size = @sizeOf(leaf.Enumerate);
                field.numeric_count = 1;
                has_name = true;
            },
            .nesttype => {
                fixed_size = @sizeOf(leaf.NestType);
                field.addType(cursor + @offsetOf(leaf.NestType, "itype"));
                has_name = true;
            },
            .nesttypeex => {
                fixed_size = @sizeOf(leaf.NestTypeEx);
                field.addType(cursor + @offsetOf(leaf.NestTypeEx, "itype"));
                has_name = true;
            },
            .bclass => {
                fixed_size = @sizeOf(leaf.BClass);
                field.addType(cursor + @offsetOf(leaf.BClass, "itype"));
                field.numeric_count = 1;
            },
            .binterface => {
                fixed_size = @sizeOf(leaf.BInterface);
                field.addType(cursor + @offsetOf(leaf.BInterface, "itype"));
                field.numeric_count = 1;
            },
            .vbclass, .ivbclass => {
                fixed_size = @sizeOf(leaf.VBClass);
                field.addType(cursor + @offsetOf(leaf.VBClass, "itype"));
                field.addType(cursor + @offsetOf(leaf.VBClass, "vbptr_itype"));
                field.numeric_count = 2;
            },
            .vfunctab => {
                fixed_size = @sizeOf(leaf.VFuncTab);
                field.addType(cursor + @offsetOf(leaf.VFuncTab, "itype"));
            },
            .vfuncoff => {
                fixed_size = @sizeOf(leaf.VFuncOff);
                field.addType(cursor + @offsetOf(leaf.VFuncOff, "itype"));
            },
            .friendfcn => {
                fixed_size = @sizeOf(leaf.FriendFcn);
                field.addType(cursor + @offsetOf(leaf.FriendFcn, "itype"));
                has_name = true;
            },
            .friendcls => {
                fixed_size = @sizeOf(leaf.FriendCls);
                field.addType(cursor + @offsetOf(leaf.FriendCls, "itype"));
            },
            .membermodify => {
                fixed_size = @sizeOf(leaf.MemberModify);
                field.addType(cursor + @offsetOf(leaf.MemberModify, "itype"));
                has_name = true;
            },
            else => return iter.fail(),
        }
        if (fixed_size > data.len - cursor) return iter.fail();
        if (has_virtual_offset) {
            const attribs = std.mem.readInt(u16, data[@intCast(cursor)..][0..2], .little);
            const prop = leaf.FieldAttribs.methodProp(attribs);
            has_virtual_offset = prop == .intro or prop == .pure_intro;
        }
        cursor += fixed_size;
        if (has_virtual_offset) {
            field.virtual_offset = readAt(u32, data, cursor) orelse return iter.fail();
            cursor += 4;
        }
        for (field.numeric[0..field.numeric_count]) |*n| {
            n.* = readNumeric(data, cursor);
            if (n.encoded_size == 0) return iter.fail();
            cursor += n.encoded_size;
        }
        if (has_name) {
            if (cursor == data.len) return iter.fail();
            const rest = data[@intCast(cursor)..];
            const len = std.mem.findScalar(u8, rest, 0) orelse return iter.fail();
            field.name = rest[0..len];
            cursor += len + 1;
        }
        field.data = data[@intCast(start + 2)..@intCast(cursor)];
        const pad = (4 - (cursor % 4)) % 4;
        if (cursor != data.len and pad > data.len - cursor) return iter.fail();
        field.next_offset = if (cursor == data.len) cursor else cursor + pad;
        iter.* = field;
        return true;
    }

    /// The next member of the method list `data` (`cv_method_next`).
    pub fn nextMethod(iter: *FieldIter, data: []const u8) bool {
        const start = iter.next_offset;
        if (iter.malformed or start == data.len) return false;
        const method = readAt(leaf.MethodListMember, data, start) orelse return iter.fail();
        const prop = leaf.FieldAttribs.methodProp(method.attribs);
        const has_virtual_offset = prop == .intro or prop == .pure_intro;
        var size: u64 = @sizeOf(leaf.MethodListMember);
        if (has_virtual_offset) size += 4;
        if (size > data.len - start) return iter.fail();
        iter.* = .{
            .kind = .methodlist,
            .data = data[@intCast(start)..@intCast(start + size)],
            .next_offset = start + size,
            .type_offset_count = 1,
            .type_offsets = .{ start + @offsetOf(leaf.MethodListMember, "itype"), 0 },
        };
        if (has_virtual_offset) iter.virtual_offset = readAt(u32, data, start + @sizeOf(leaf.MethodListMember)) orelse 0;
        return true;
    }

    fn fail(iter: *FieldIter) bool {
        iter.malformed = true;
        return false;
    }
};

/// `CV_SymTopLevelInfo`: what a module's COMPILE record says.
pub const SymTopLevelInfo = struct {
    arch: kinds.Arch = @fromBackingInt(0),
    language: kinds.Language = .c,
    /// For COMPILE2 and COMPILE3, the version string and the version
    /// ("clang 17.0.6"), owned by the caller's allocator.
    compiler_name: []const u8 = "",
    compiler_name_owned: bool = false,

    pub fn deinit(i: *SymTopLevelInfo, gpa: Allocator) void {
        if (i.compiler_name_owned) gpa.free(i.compiler_name);
        i.* = .{};
    }
};

/// Updates `out` from a COMPILE, COMPILE2 or COMPILE3 record
/// (`cv_sym_top_level_info_from_symbol`).
pub fn symTopLevelInfoFromSymbol(gpa: Allocator, symbol: Symbol, out: *SymTopLevelInfo) Allocator.Error!void {
    switch (symbol.kind) {
        .compile => if (readAt(sym.Compile, symbol.data, 0)) |c| {
            out.deinit(gpa);
            out.arch = @fromBackingInt(c.machine);
            out.language = @fromBackingInt(@as(u16, c.language()));
            out.compiler_name = info.nameFromSymbol(symbol.kind, symbol.data);
        },
        .compile2 => if (readAt(sym.Compile2, symbol.data, 0)) |c| {
            const name = try std.fmt.allocPrint(gpa, "{s} {d}.{d}.{d}", .{ info.nameFromSymbol(symbol.kind, symbol.data), c.ver_major, c.ver_minor, c.ver_build });
            out.deinit(gpa);
            out.* = .{ .arch = c.machine, .language = c.language(), .compiler_name = name, .compiler_name_owned = true };
        },
        .compile3 => if (readAt(sym.Compile3, symbol.data, 0)) |c| {
            const name = try std.fmt.allocPrint(gpa, "{s} {d}.{d}.{d}", .{ info.nameFromSymbol(symbol.kind, symbol.data), c.ver_major, c.ver_minor, c.ver_build });
            out.deinit(gpa);
            out.* = .{ .arch = c.machine, .language = c.language(), .compiler_name = name, .compiler_name_owned = true };
        },
        else => {},
    }
}

/// `CV_SymbolStream`: a module's symbols, how many fit, and their
/// top-level information.
pub const SymbolStream = struct {
    data: []const u8,
    sym_align: u64,
    count: u64 = 0,
    info: SymTopLevelInfo = .{},

    /// `cv_symbol_stream_from_data`.
    pub fn init(gpa: Allocator, data: []const u8, sym_align: u64) Allocator.Error!SymbolStream {
        var s: SymbolStream = .{ .data = data, .sym_align = sym_align };
        errdefer s.deinit(gpa);
        var cursor: u64 = 0;
        while (readRecord(data, cursor, sym_align)) |r| {
            s.count += 1;
            try symTopLevelInfoFromSymbol(gpa, .{ .kind = @fromBackingInt(r.header.kind), .offset = cursor, .data = r.data }, &s.info);
            cursor += r.consumed;
        }
        return s;
    }

    pub fn deinit(s: *SymbolStream, gpa: Allocator) void {
        s.info.deinit(gpa);
    }
};

/// `CV_RecRange`.
pub const RecRange = struct {
    off: u32 = 0,
    hdr: sym.RecHeader = .{ .size = 0, .kind = 0 },
};

/// `CV_LeafStream`: a TPI or IPI stream's records and where each starts.
pub const LeafStream = struct {
    data: []const u8,
    offsets: []const u32,
    align_to: u64,
    owned: bool = false,

    pub const Error = error{TooLarge};

    /// A leaf stream over offsets the caller has
    /// (`cv_make_leaf_stream_checked`).
    pub fn make(data: []const u8, align_to: u64, offsets: []const u32) Error!LeafStream {
        if (data.len > std.math.maxInt(u32) - 2 or offsets.len > data.len / @sizeOf(sym.RecHeader)) return error.TooLarge;
        return .{ .data = data, .offsets = offsets, .align_to = align_to };
    }

    /// The stream with its offsets found by reading every record
    /// (`cv_leaf_stream_from_data_checked`); `Malformed` where a record
    /// does not fit.
    pub fn init(gpa: Allocator, data: []const u8, align_to: u64) (Error || error{Malformed} || Allocator.Error)!LeafStream {
        _ = try make(data, align_to, &.{});
        var n: usize = 0;
        var cursor: u64 = 0;
        while (cursor < data.len) {
            const r = readRecord(data, cursor, align_to) orelse return error.Malformed;
            cursor += r.consumed;
            n += 1;
        }
        const offsets = try gpa.alloc(u32, n);
        cursor = 0;
        for (offsets) |*o| {
            o.* = @intCast(cursor);
            // zwanzig-disable-next-line optional-unwrap -- every record was read above
            cursor += readRecord(data, cursor, align_to).?.consumed;
        }
        return .{ .data = data, .offsets = offsets, .align_to = align_to, .owned = true };
    }

    pub fn deinit(s: *LeafStream, gpa: Allocator) void {
        if (s.owned) gpa.free(s.offsets);
        s.* = undefined;
    }

    pub fn count(s: LeafStream) u64 {
        return s.offsets.len;
    }

    /// The record `ordinal`, read no further than the next record's start
    /// (`cv_leaf_stream_read_record`). Panics if `ordinal` is not below
    /// `count`.
    pub fn readRecordAt(s: LeafStream, ordinal: u64) ?Record {
        const offset = s.offsets[@intCast(ordinal)];
        const opl: u64 = if (ordinal + 1 < s.offsets.len) s.offsets[@intCast(ordinal + 1)] else s.data.len;
        if (offset > opl or opl > s.data.len) return null;
        return readRecord(s.data[0..@intCast(opl)], offset, s.align_to);
    }

    /// The leaf `ordinal`, null where it is too short for its kind
    /// (`cv_leaf_stream_get_leaf`).
    pub fn getLeaf(s: LeafStream, ordinal: u64) ?Leaf {
        const r = s.readRecordAt(ordinal) orelse return null;
        const kind: LeafKind = @fromBackingInt(r.header.kind);
        if (kind.headerSize() > r.data.len) return null;
        return .{ .kind = kind, .data = r.data };
    }

    /// Where the leaf `ordinal`'s kind is, and its header
    /// (`cv_leaf_stream_rec_range`); zero where it does not fit.
    pub fn recRange(s: LeafStream, ordinal: u64) RecRange {
        const r = s.readRecordAt(ordinal) orelse return .{};
        if (LeafKind.headerSize(@fromBackingInt(r.header.kind)) > r.data.len) return .{};
        return .{ .off = s.offsets[@intCast(ordinal)] + 2, .hdr = r.header };
    }
};
