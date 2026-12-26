//! Giving a value of the program's a new one, written as C writes it, or
//! as an expression that names another.

const std = @import("std");
const Engine = @import("../Engine.zig");
const Language = @import("../Language.zig");
const item = @import("item.zig");
const path = @import("path.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const Item = item.Item;

/// Writes the value `text` to `i`; why it could not, or null. `at` is the
/// frame `i` is of, where it is one's.
pub fn set(e: *Engine, a: Allocator, at: ?Language.At, i: Item, text: []const u8) Error!?[]const u8 {
    if (i.kind == .address_of) return "An address cannot be set.";
    var bytes: [16]u8 = @splat(0);
    if (i.kind == .number) {
        const v = integer(e, a, at, text) catch |err| return try why(a, err, text);
        std.mem.writeInt(u64, bytes[0..8], v, .little);
        return put(e, at, i, bytes[0..8]);
    }
    const size: u32 = switch (e.shape(i.type)) {
        .base => |b| size: {
            if (b.size == 0 or b.size > 16) return "A value of this type cannot be set.";
            if (b.kind == .float) {
                const f = std.fmt.parseFloat(f64, text) catch return try a.print("\"{s}\" is not a number.", .{text});
                switch (b.size) {
                    2 => bytes[0..2].* = @bitCast(@as(f16, @floatCast(f))),
                    4 => bytes[0..4].* = @bitCast(@as(f32, @floatCast(f))),
                    8 => bytes[0..8].* = @bitCast(f),
                    else => return "A value of this type cannot be set.",
                }
                break :size b.size;
            }
            if (b.size > 8) return "A value of this type cannot be set.";
            const v = if (std.mem.eql(u8, text, "true")) 1 else if (std.mem.eql(u8, text, "false")) 0 else integer(e, a, at, text) catch |err| return try why(a, err, text);
            const width = if (i.bits) |bits| bits.count else b.size * 8;
            if (!fits(v, width)) return try a.print("{s} does not fit in {d} bits.", .{ text, width });
            std.mem.writeInt(u64, bytes[0..8], v, .little);
            break :size b.size;
        },
        .pointer => |p| size: {
            const v = integer(e, a, at, text) catch |err| return try why(a, err, text);
            if (!fits(v, p.size * 8)) return try a.print("{s} is no address of the program's.", .{text});
            std.mem.writeInt(u64, bytes[0..8], v, .little);
            break :size p.size;
        },
        .enumeration => |n| size: {
            const v = try constant(e, a, i.type, text) orelse integer(e, a, at, text) catch |err| return try why(a, err, text);
            std.mem.writeInt(u64, bytes[0..8], v, .little);
            break :size n.size;
        },
        .array, .structure, .function, .unknown => return "Only a single value can be set: set its parts.",
    };
    if (size > 16) return "A value of this type cannot be set.";
    if (i.bits) |bits| {
        // the other bits of its bytes stay
        const whole: Item = .{ .place = i.place, .type = i.type };
        const old = whole.int(e, size) orelse return "It cannot be read.";
        const m = item.mask(bits.count) << @intCast(bits.at);
        const new = std.mem.readInt(u64, bytes[0..8], .little) << @intCast(bits.at);
        std.mem.writeInt(u64, bytes[0..8], (old & ~m) | (new & m), .little);
    }
    return put(e, at, i, bytes[0..size]);
}

fn why(a: Allocator, err: NumberError, text: []const u8) Error![]const u8 {
    return switch (err) {
        error.OutOfMemory, error.BadText, error.EngineFailed => |x| x,
        error.NotANumber => try a.print("\"{s}\" is not a value it can have.", .{text}),
    };
}

fn put(e: *Engine, at: ?Language.At, i: Item, bytes: []const u8) ?[]const u8 {
    switch (i.place) {
        .memory => |address| return if (e.write(address, bytes) == bytes.len) null else "Its memory cannot be written.",
        .register => |r| {
            const frame = at orelse return "It is in a register, which cannot be set here.";
            if (r.name.len == 0) return "A part of a register cannot be set.";
            if (frame.index != 0) return "A register of a caller cannot be set.";
            if (e.setRegister(frame.thread, r.name, bytes)) return null else |_| return "The register cannot be set.";
        },
        .constant => return "A constant cannot be set.",
        .nowhere => return "It is nowhere in the program at this point.",
    }
}

/// Whether `v`, signed or not, is one of `bits` bits.
fn fits(v: u64, bits: u32) bool {
    if (bits >= 64) return true;
    const high = v >> @intCast(bits - 1);
    return high <= 1 or high == @as(u64, std.math.maxInt(u64)) >> @intCast(bits - 1);
}

test fits {
    const minus_one: u64 = @bitCast(@as(i64, -1));
    const minus_200: u64 = @bitCast(@as(i64, -200));
    try std.testing.expect(fits(255, 8) and fits(minus_one, 8) and fits(minus_200, 16));
    try std.testing.expect(!fits(256, 8) and !fits(minus_200, 8));
}

const NumberError = Error || error{NotANumber};

fn integer(e: *Engine, a: Allocator, at: ?Language.At, text: []const u8) NumberError!u64 {
    if (std.fmt.parseInt(i64, text, 0)) |v| return @bitCast(v) else |_| {}
    if (std.fmt.parseInt(u64, text, 0)) |v| return v else |_| {}
    if (text.len == 3 and text[0] == '\'' and text[2] == '\'') return text[1];
    // the value of another
    const i = path.find(e, a, at, text) catch |err| switch (err) {
        error.OutOfMemory, error.BadText, error.EngineFailed => |x| return x,
        error.NotAPath, error.NotFound, error.Unreadable => return error.NotANumber,
    };
    if (i.kind != .value) return i.int(e, 8) orelse error.NotANumber;
    return switch (e.shape(i.type)) {
        .base => |b| if (b.kind == .int or b.kind == .char) @bitCast(item.signed(i.int(e, b.size) orelse return error.NotANumber, b.size * 8)) else i.int(e, b.size) orelse error.NotANumber,
        .pointer => |p| i.int(e, p.size) orelse error.NotANumber,
        .enumeration => |n| i.int(e, n.size) orelse error.NotANumber,
        .array => switch (i.place) {
            .memory => |address| address,
            .register, .constant, .nowhere => error.NotANumber,
        },
        .structure, .function, .unknown => error.NotANumber,
    };
}

/// The enumeration `t`'s constant called `name`.
fn constant(e: *Engine, a: Allocator, t: Engine.Type, name: []const u8) Error!?u64 {
    return @bitCast(try e.enumValue(a, t, name) orelse return null);
}
