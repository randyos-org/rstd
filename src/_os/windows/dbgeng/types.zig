//! The program's types, as dbghelp has them. Part of `Engine`: each
//! function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const Engine = @import("Engine.zig");
const symbols = @import("symbols.zig");
const wide = @import("wide.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const dbg = win32.system.diagnostics.debug;
const kernel32 = win32.kernel32;

/// dbghelp's index of a type, in the module at `module`; 0 for none.
pub const Type = struct { module: u64, index: u32 };

/// `SymTagEnum` of Microsoft's `cvconst.h`, which the Windows SDK's headers
/// do not have.
pub const SymTag = enum(u32) {
    function = 5,
    data = 7,
    structure = 11,
    enumeration = 12,
    function_type = 13,
    pointer = 14,
    array = 15,
    base = 16,
    typedef = 17,
    base_class = 18,
    vtable = 25,
    custom = 28,
    _,
};

/// `BasicType` of `cvconst.h`.
const BasicType = enum(u32) {
    none = 0,
    void = 1,
    char = 2,
    wchar = 3,
    int = 6,
    uint = 7,
    float = 8,
    bool = 10,
    long = 13,
    ulong = 14,
    hresult = 31,
    char16 = 32,
    char32 = 33,
    char8 = 34,
    _,
};

pub const Base = enum { none, void, bool, char, char8, char16, char32, int, uint, float };

pub const Shape = union(enum) {
    base: struct { kind: Base, size: u32 },
    pointer: struct { to: Type, size: u32, reference: bool },
    array: struct { of: Type, count: u32, size: u64 },
    /// A structure, class or union.
    structure: struct { size: u64 },
    enumeration: struct { size: u32 },
    function,
    unknown,
};

/// dbghelp's answer about `t`, a `u32` or a `u64`; null for none.
pub fn typeInfo(e: *Engine, comptime T: type, t: Type, what: dbg.IMAGEHLP_SYMBOL_TYPE_INFO) ?T {
    var v: T = 0;
    return if (e.help.SymGetTypeInfo(e.process, t.module, t.index, what, @ptrCast(&v)) != 0) v else null;
}

fn tag(e: *Engine, t: Type) ?SymTag {
    return @fromBackingInt(typeInfo(e, u32, t, .TI_GET_SYMTAG) orelse return null);
}

fn typeOf(e: *Engine, t: Type) Type {
    return .{ .module = t.module, .index = typeInfo(e, u32, t, .TI_GET_TYPEID) orelse 0 };
}

/// What `t` is, its typedefs followed.
pub fn shape(e: *Engine, t: Type) Shape {
    var at = t;
    for (0..32) |_| {
        const length = typeInfo(e, u64, at, .TI_GET_LENGTH) orelse 0;
        const size: u32 = std.math.lossyCast(u32, length);
        switch (tag(e, at) orelse return .unknown) {
            .typedef => at = typeOf(e, at),
            .base => return .{ .base = .{ .kind = baseOf(@fromBackingInt(typeInfo(e, u32, at, .TI_GET_BASETYPE) orelse 0)), .size = size } },
            .pointer => return .{ .pointer = .{
                .to = typeOf(e, at),
                .size = if (size != 0) size else e.machine.pointerSize(),
                .reference = (typeInfo(e, u32, at, .TI_GET_IS_REFERENCE) orelse 0) != 0,
            } },
            .array => return .{ .array = .{ .of = typeOf(e, at), .count = typeInfo(e, u32, at, .TI_GET_COUNT) orelse 0, .size = length } },
            .structure => return .{ .structure = .{ .size = length } },
            .enumeration => return .{ .enumeration = .{ .size = size } },
            .function, .function_type => return .function,
            .data, .base_class, .vtable, .custom, _ => return .unknown,
        }
    }
    return .unknown;
}

fn baseOf(b: BasicType) Base {
    return switch (b) {
        .void => .void,
        .bool => .bool,
        .char => .char,
        .char8 => .char8,
        .wchar, .char16 => .char16,
        .char32 => .char32,
        .int, .long, .hresult => .int,
        .uint, .ulong => .uint,
        .float => .float,
        .none, _ => .none,
    };
}

/// The name written with the symbol or type `t`; empty where it has none.
pub fn symbolName(e: *Engine, a: Allocator, t: Type) Allocator.Error![]const u8 {
    var name: ?[*:0]u16 = null;
    if (e.help.SymGetTypeInfo(e.process, t.module, t.index, .TI_GET_SYMNAME, @ptrCast(&name)) == 0) return "";
    const n = name orelse return "";
    // dbghelp's own allocation, for the caller to free
    defer _ = kernel32.LocalFree(@bitCast(@intFromPtr(n)));
    return wide.to(a, std.mem.span(n));
}

/// `t` as C writes it, in `a`: `struct` and `enum` left out.
pub fn typeName(e: *Engine, a: Allocator, t: Type) Allocator.Error![]const u8 {
    return nameDepth(e, a, t, 0);
}

fn nameDepth(e: *Engine, a: Allocator, t: Type, depth: u32) Allocator.Error![]const u8 {
    if (depth == 16) return "...";
    switch (tag(e, t) orelse return "") {
        .typedef, .structure, .enumeration => return symbolName(e, a, t),
        .base => return baseName(e, t),
        .pointer => {
            const to = typeOf(e, t);
            const mark: []const u8 = if ((typeInfo(e, u32, t, .TI_GET_IS_REFERENCE) orelse 0) != 0) "&" else "*";
            return a.print("{s}{s}", .{ try nameDepth(e, a, to, depth + 1), mark });
        },
        .array => {
            // the outermost bound is the first
            var bounds: std.ArrayList(u8) = .empty;
            var at = t;
            while (tag(e, at) == .array) : (at = typeOf(e, at)) try bounds.print(a, "[{d}]", .{typeInfo(e, u32, at, .TI_GET_COUNT) orelse 0});
            return a.print("{s}{s}", .{ try nameDepth(e, a, at, depth + 1), bounds.items });
        },
        .function, .function_type => {
            const of = typeOf(e, t);
            return a.print("{s}()", .{if (of.index == t.index) "" else try nameDepth(e, a, of, depth + 1)});
        },
        .data, .base_class, .vtable, .custom, _ => return "",
    }
}

fn baseName(e: *Engine, t: Type) []const u8 {
    const size = typeInfo(e, u64, t, .TI_GET_LENGTH) orelse 0;
    const kind: BasicType = @fromBackingInt(typeInfo(e, u32, t, .TI_GET_BASETYPE) orelse 0);
    return switch (kind) {
        .void => "void",
        .bool => "bool",
        .char => "char",
        .char8 => "char8_t",
        .wchar => "wchar_t",
        .char16 => "char16_t",
        .char32 => "char32_t",
        .long => "long",
        .ulong => "unsigned long",
        .hresult => "HRESULT",
        .int => switch (size) {
            1 => "signed char",
            2 => "short",
            4 => "int",
            8 => "long long",
            16 => "__int128",
            else => "int",
        },
        .uint => switch (size) {
            1 => "unsigned char",
            2 => "unsigned short",
            4 => "unsigned int",
            8 => "unsigned long long",
            16 => "unsigned __int128",
            else => "unsigned int",
        },
        .float => switch (size) {
            2 => "_Float16",
            4 => "float",
            8 => "double",
            else => "long double",
        },
        .none, _ => "",
    };
}

pub const Bits = struct { at: u32, count: u32 };

pub const Member = struct {
    name: []const u8,
    offset: u64,
    type: Type,
    /// Which bits of its type it is, where not all.
    bits: ?Bits = null,
    /// A class this one is made from: its members are this one's too.
    base_class: bool = false,
};

const max_children = 1 << 16;

fn children(e: *Engine, a: Allocator, t: Type) Allocator.Error![]const u32 {
    const n = typeInfo(e, u32, t, .TI_GET_CHILDRENCOUNT) orelse return &.{};
    if (n == 0 or n > max_children) return &.{};
    // `TI_FINDCHILDREN_PARAMS`: how many, from which, and then they
    const params = try a.alloc(u32, n + 2);
    params[0] = n;
    params[1] = 0;
    if (e.help.SymGetTypeInfo(e.process, t.module, t.index, .TI_FINDCHILDREN, @ptrCast(params.ptr)) == 0) return &.{};
    return params[2..];
}

fn plain(e: *Engine, t: Type) Type {
    var at = t;
    for (0..32) |_| {
        if (tag(e, at) != .typedef) break;
        at = typeOf(e, at);
    }
    return at;
}

/// The data members of the structure `t`, in `a`, its base classes first
/// where it has any; its static members are left out.
pub fn members(e: *Engine, a: Allocator, t: Type) Error![]const Member {
    const full = try definition(e, a, plain(e, t));
    var out: std.ArrayList(Member) = .empty;
    for (try children(e, a, full)) |index| {
        const child: Type = .{ .module = t.module, .index = index };
        const base_class = switch (tag(e, child) orelse continue) {
            .base_class => true,
            .data => false,
            else => continue,
        };
        const offset = typeInfo(e, u32, child, .TI_GET_OFFSET) orelse continue;
        const of = typeOf(e, child);
        const bits: ?Bits = if (typeInfo(e, u32, child, .TI_GET_BITPOSITION)) |at| .{ .at = at, .count = std.math.lossyCast(u32, typeInfo(e, u64, child, .TI_GET_LENGTH) orelse 0) } else null;
        try out.append(a, .{
            .name = if (base_class) try typeName(e, a, of) else try symbolName(e, a, child),
            .offset = offset,
            .type = of,
            .bits = if (bits) |b| (if (b.count == 0) null else b) else null,
            .base_class = base_class,
        });
    }
    return out.items;
}

/// The name of the enumeration `t`'s constant of `value`, in `a`; null for
/// none.
pub fn enumName(e: *Engine, a: Allocator, t: Type, value: i64) Allocator.Error!?[]const u8 {
    for (try children(e, a, plain(e, t))) |index| {
        const child: Type = .{ .module = t.module, .index = index };
        if (constantValue(e, child) == value) return try symbolName(e, a, child);
    }
    return null;
}

/// The value of the enumeration `t`'s constant `name`; null for none.
pub fn enumValue(e: *Engine, a: Allocator, t: Type, name: []const u8) Allocator.Error!?i64 {
    for (try children(e, a, plain(e, t))) |index| {
        const child: Type = .{ .module = t.module, .index = index };
        if (std.mem.eql(u8, try symbolName(e, a, child), name)) return constantValue(e, child);
    }
    return null;
}

fn constantValue(e: *Engine, t: Type) ?i64 {
    var v = std.mem.zeroes(win32.system.com.VARIANT);
    if (e.help.SymGetTypeInfo(e.process, t.module, t.index, .TI_GET_VALUE, @ptrCast(&v)) == 0) return null;
    return variantInt(&v);
}

fn variantInt(v: *const win32.system.com.VARIANT) ?i64 {
    const u = v.Anonymous.Anonymous;
    const bytes: *const [8]u8 = @ptrCast(&u.Anonymous);
    const raw = std.mem.readInt(u64, bytes, .little);
    return switch (@as(u16, @intCast(@backingInt(u.vt)))) {
        2 => @as(i16, @bitCast(@as(u16, @truncate(raw)))),
        3, 22 => @as(i32, @bitCast(@as(u32, @truncate(raw)))),
        16 => @as(i8, @bitCast(@as(u8, @truncate(raw)))),
        17 => @as(u8, @truncate(raw)),
        18 => @as(u16, @truncate(raw)),
        19, 23 => @as(u32, @truncate(raw)),
        20, 21 => @bitCast(raw),
        else => null,
    };
}

/// The type called `name` in the module at `base`, or in a scope of it
/// (`main::point`); its definition, not a mention of it. Null for none.
pub fn typeNamed(e: *Engine, a: Allocator, base: u64, name: []const u8) Error!?Type {
    var c: symbols.Collect = .{ .a = a, .e = e };
    for ([_][]const u8{ name, try a.print("*::{s}", .{name}) }) |mask| {
        _ = e.help.SymEnumTypesByNameW(e.process, base, try wide.from(a, mask), &symbols.Collect.onSymbol, &c);
        if (c.failed) return error.OutOfMemory;
    }
    var other: ?Type = null;
    for (c.out.items) |v| {
        if ((typeInfo(e, u32, v.type, .TI_GET_CHILDRENCOUNT) orelse 0) > 0) return v.type;
        if (other == null) other = v.type;
    }
    return other;
}

/// `t` itself, or for a mention of a structure without its members the
/// definition of the same name in its module.
pub fn definition(e: *Engine, a: Allocator, t: Type) Error!Type {
    if (tag(e, t) != .structure or (typeInfo(e, u32, t, .TI_GET_CHILDRENCOUNT) orelse 0) > 0) return t;
    const name = try symbolName(e, a, t);
    if (name.len == 0) return t;
    const found = try typeNamed(e, a, t.module, name) orelse return t;
    return if ((typeInfo(e, u32, found, .TI_GET_CHILDRENCOUNT) orelse 0) > 0) found else t;
}
