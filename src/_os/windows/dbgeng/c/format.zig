//! A value's text, as C writes it: `3`, `113 'q'`, `0x7ff6... "last"`,
//! `{x=1, y=2, weight=0.5}`, `color_green (5)`.

const std = @import("std");
const Engine = @import("../Engine.zig");
const types = @import("../types.zig");
const item = @import("item.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const Item = item.Item;

pub const unreadable = "<cannot be read>";
pub const nowhere = "<not available here>";

/// The elements and members of a value within another that are written out.
const max_parts = 16;
const max_string = 256;
/// How far into values within values its text goes.
const max_depth = 2;

/// `i`'s value, in `a`.
pub fn text(e: *Engine, a: Allocator, i: Item) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try put(e, a, &out, i, 0);
    return out.items;
}

fn put(e: *Engine, a: Allocator, out: *std.ArrayList(u8), i: Item, depth: u32) Error!void {
    if (i.place == .nowhere) return out.appendSlice(a, nowhere);
    switch (i.kind) {
        .address_of => return out.print(a, "0x{x}", .{i.int(e, 8) orelse 0}),
        .number => return out.print(a, "{d}", .{item.signed(i.int(e, 8) orelse 0, 64)}),
        .value => {},
    }
    switch (e.shape(i.type)) {
        .base => |b| try putBase(e, a, out, i, b.kind, b.size),
        .pointer => |p| {
            const at = i.int(e, p.size) orelse return out.appendSlice(a, unreadable);
            if (p.reference) {
                if (depth < max_depth) return put(e, a, out, .{ .place = .{ .memory = at }, .type = p.to }, depth + 1);
            }
            try out.print(a, "0x{x}", .{at});
            if (at != 0) try putTarget(e, a, out, p.to, at);
        },
        .array => |r| try putArray(e, a, out, i, r.of, r.count, depth),
        .structure => {
            if (depth == max_depth) return out.appendSlice(a, "{...}");
            try out.append(a, '{');
            var n: u32 = 0;
            for (try e.members(a, i.type)) |m| {
                if (n == max_parts) {
                    try out.appendSlice(a, ", ...");
                    break;
                }
                if (n != 0) try out.appendSlice(a, ", ");
                try out.print(a, "{s}=", .{m.name});
                try put(e, a, out, i.part(m.offset, m.type, m.bits), depth + 1);
                n += 1;
            }
            try out.append(a, '}');
        },
        .enumeration => |n| {
            const v = item.signed(i.int(e, n.size) orelse return out.appendSlice(a, unreadable), widthOf(i, n.size));
            if (try e.enumName(a, i.type, v)) |name| try out.print(a, "{s} ({d})", .{ name, v }) else try out.print(a, "{d}", .{v});
        },
        .function => switch (i.place) {
            .memory => |at| {
                try out.print(a, "0x{x}", .{at});
                try putSymbol(e, a, out, at);
            },
            .register, .constant, .nowhere => try out.appendSlice(a, unreadable),
        },
        .unknown => switch (i.place) {
            .memory => |at| try out.print(a, "<unknown type> at 0x{x}", .{at}),
            .register, .constant, .nowhere => try out.appendSlice(a, "<unknown type>"),
        },
    }
}

fn widthOf(i: Item, size: u32) u32 {
    return if (i.bits) |b| b.count else size * 8;
}

fn putBase(e: *Engine, a: Allocator, out: *std.ArrayList(u8), i: Item, kind: types.Base, size: u32) Error!void {
    if (kind == .float) return putFloat(e, a, out, i, size);
    if (kind == .void) return out.appendSlice(a, "<void>");
    if (size == 16) {
        var b: [16]u8 = undefined;
        _ = i.read(e, &b) orelse return out.appendSlice(a, unreadable);
        return if (kind == .uint) out.print(a, "{d}", .{std.mem.readInt(u128, &b, .little)}) else out.print(a, "{d}", .{std.mem.readInt(i128, &b, .little)});
    }
    const v = i.int(e, size) orelse return out.appendSlice(a, unreadable);
    const s = item.signed(v, widthOf(i, size));
    switch (kind) {
        .bool => try out.appendSlice(a, if (v != 0) "true" else "false"),
        .char => {
            try out.print(a, "{d}", .{s});
            try putCharacter(a, out, "", v);
        },
        .char8 => {
            try out.print(a, "{d}", .{v});
            try putCharacter(a, out, "u8", v);
        },
        .char16 => {
            try out.print(a, "{d}", .{v});
            try putCharacter(a, out, "L", v);
        },
        .char32 => {
            try out.print(a, "{d}", .{v});
            try putCharacter(a, out, "U", v);
        },
        .int => try out.print(a, "{d}", .{s}),
        .uint => try out.print(a, "{d}", .{v}),
        .none => try out.print(a, "0x{x}", .{v}),
        .void, .float => unreachable,
    }
}

fn putCharacter(a: Allocator, out: *std.ArrayList(u8), prefix: []const u8, v: u64) Error!void {
    if (v < 32 or v == 127) {
        const name: []const u8 = switch (v) {
            0 => "\\0",
            '\t' => "\\t",
            '\n' => "\\n",
            '\r' => "\\r",
            else => return,
        };
        return out.print(a, " {s}'{s}'", .{ prefix, name });
    }
    // a byte over 127 is a character of no known set
    const is_byte = prefix.len != 1;
    if (v > 0x10ffff or (is_byte and v > 127) or (v >= 0xd800 and v < 0xe000)) return;
    try out.print(a, " {s}'{u}'", .{ prefix, @as(u21, @intCast(v)) });
}

fn putFloat(e: *Engine, a: Allocator, out: *std.ArrayList(u8), i: Item, size: u32) Error!void {
    var b: [16]u8 = @splat(0);
    if (size > b.len) return out.appendSlice(a, unreadable);
    _ = i.read(e, b[0..size]) orelse return out.appendSlice(a, unreadable);
    switch (size) {
        2 => try out.print(a, "{d}", .{@as(f16, @bitCast(b[0..2].*))}),
        4 => try out.print(a, "{d}", .{@as(f32, @bitCast(b[0..4].*))}),
        8 => try out.print(a, "{d}", .{@as(f64, @bitCast(b[0..8].*))}),
        // the 80-bit format, in 10, 12 or 16 bytes
        10, 12, 16 => try out.print(a, "{d}", .{@as(f64, @floatCast(@as(f80, @bitCast(std.mem.readInt(u80, b[0..10], .little)))))}),
        else => try out.appendSlice(a, unreadable),
    }
}

/// What a pointer to `to` at `at` points to, where that is short: text, or
/// a function.
fn putTarget(e: *Engine, a: Allocator, out: *std.ArrayList(u8), to: Engine.Type, at: u64) Error!void {
    switch (e.shape(to)) {
        .function => try putSymbol(e, a, out, at),
        .base => |b| if (characterSize(b.kind)) |unit| {
            var buf: [max_string * 4]u8 = undefined;
            const n = e.read(at, buf[0 .. max_string * unit]);
            const whole = n - n % unit;
            if (whole == 0) return;
            try out.append(a, ' ');
            try putString(a, out, buf[0..whole], unit);
        },
        .pointer, .array, .structure, .enumeration, .unknown => {},
    }
}

fn putSymbol(e: *Engine, a: Allocator, out: *std.ArrayList(u8), at: u64) Error!void {
    const s = try e.symbolAt(a, at) orelse return;
    if (s.name.len == 0) return;
    try out.print(a, " {{{s}!{s}", .{ s.module, s.name });
    if (s.displacement != 0) try out.print(a, "+0x{x}", .{s.displacement});
    try out.append(a, '}');
}

fn characterSize(kind: types.Base) ?u32 {
    return switch (kind) {
        .char, .char8 => 1,
        .char16 => 2,
        .char32 => 4,
        .none, .void, .bool, .int, .uint, .float => null,
    };
}

fn putArray(e: *Engine, a: Allocator, out: *std.ArrayList(u8), i: Item, of: Engine.Type, count: u32, depth: u32) Error!void {
    const size = e.typeInfo(u64, of, .TI_GET_LENGTH) orelse 0;
    switch (e.shape(of)) {
        .base => |b| if (characterSize(b.kind)) |unit| {
            const buf = try a.alloc(u8, @as(usize, @min(count, max_string)) * unit);
            _ = i.read(e, buf) orelse return out.appendSlice(a, unreadable);
            return putString(a, out, buf, unit);
        },
        .pointer, .array, .structure, .enumeration, .function, .unknown => {},
    }
    if (depth == max_depth) return out.appendSlice(a, "{...}");
    try out.append(a, '{');
    for (0..@min(count, max_parts)) |n| {
        if (n != 0) try out.appendSlice(a, ", ");
        try put(e, a, out, i.part(n * size, of, null), depth + 1);
    }
    if (count > max_parts) try out.appendSlice(a, ", ...");
    try out.append(a, '}');
}

/// The characters of `unit` bytes each in `bytes`, up to a null, quoted.
fn putString(a: Allocator, out: *std.ArrayList(u8), bytes: []const u8, unit: u32) Error!void {
    var chars: std.ArrayList(u8) = .empty;
    var ended = false;
    switch (unit) {
        1 => {
            const n = std.mem.findScalar(u8, bytes, 0);
            ended = n != null;
            try chars.print(a, "{f}", .{std.unicode.fmtUtf8(bytes[0 .. n orelse bytes.len])});
        },
        2 => {
            var wide: std.ArrayList(u16) = .empty;
            var at: usize = 0;
            while (at < bytes.len) : (at += 2) {
                const c = std.mem.readInt(u16, bytes[at..][0..2], .little);
                if (c == 0) break;
                try wide.append(a, c);
            }
            ended = at < bytes.len;
            try chars.print(a, "{f}", .{std.unicode.fmtUtf16Le(wide.items)});
        },
        else => {
            var at: usize = 0;
            while (at < bytes.len) : (at += 4) {
                const c = std.mem.readInt(u32, bytes[at..][0..4], .little);
                if (c == 0) break;
                try chars.print(a, "{u}", .{std.math.cast(u21, c) orelse 0xfffd});
            }
            ended = at < bytes.len;
        },
    }
    try out.appendSlice(a, switch (unit) {
        1 => "\"",
        2 => "L\"",
        else => "U\"",
    });
    for (chars.items) |c| switch (c) {
        '\n' => try out.appendSlice(a, "\\n"),
        '\r' => try out.appendSlice(a, "\\r"),
        '\t' => try out.appendSlice(a, "\\t"),
        '"' => try out.appendSlice(a, "\\\""),
        '\\' => try out.appendSlice(a, "\\\\"),
        else => if (c < 32) try out.print(a, "\\x{x:0>2}", .{c}) else try out.append(a, c),
    };
    try out.append(a, '"');
    if (!ended and bytes.len / unit == max_string) try out.appendSlice(a, "...");
}
