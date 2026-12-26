//! A value of the program's in C's terms: where it is, and its type; and
//! what is part of it.

const std = @import("std");
const Engine = @import("../Engine.zig");
const symbols = @import("../symbols.zig");
const types = @import("../types.zig");

const Allocator = std.mem.Allocator;

pub const Item = struct {
    place: symbols.Place,
    type: Engine.Type,
    bits: ?types.Bits = null,
    /// It is a pointer to `type` that no variable holds: `&x`, or a frame's
    /// register by its number.
    kind: enum { value, address_of, number } = .value,

    /// Its bytes, `size` of them; null where they cannot be read.
    pub fn read(i: Item, e: *Engine, buf: []u8) ?[]u8 {
        switch (i.place) {
            .memory => |at| if (e.read(at, buf) != buf.len) return null,
            .register => |r| {
                if (buf.len > r.bytes.len) return null;
                @memcpy(buf, r.bytes[0..buf.len]);
            },
            .constant => |c| {
                const bytes = std.mem.toBytes(std.mem.nativeToLittle(u64, c));
                if (buf.len > bytes.len) return null;
                @memcpy(buf, bytes[0..buf.len]);
            },
            .nowhere => return null,
        }
        return buf;
    }

    /// Its bits as an unsigned integer of `size` bytes, 8 at most.
    pub fn int(i: Item, e: *Engine, size: u32) ?u64 {
        if (size == 0 or size > 8) return null;
        var bytes: [8]u8 = @splat(0);
        _ = i.read(e, bytes[0..size]) orelse return null;
        const v = std.mem.readInt(u64, &bytes, .little);
        const b = i.bits orelse return v;
        if (b.at > 63 or b.count > 64 - b.at) return null;
        return (v >> @intCast(b.at)) & mask(b.count);
    }

    /// The part of it `offset` bytes in, of type `t`.
    pub fn part(i: Item, offset: u64, t: Engine.Type, bits: ?types.Bits) Item {
        return .{ .type = t, .bits = bits, .place = switch (i.place) {
            .memory => |at| .{ .memory = at +% offset },
            .register => |r| inRegister(r, offset),
            .constant => |c| if (offset < 8) .{ .constant = c >> @intCast(offset * 8) } else .nowhere,
            .nowhere => .nowhere,
        } };
    }
};

pub fn mask(count: u32) u64 {
    return if (count >= 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(count)) - 1;
}

fn inRegister(r: Engine.Register, offset: u64) symbols.Place {
    if (offset >= r.bytes.len) return .nowhere;
    var out = r;
    const from: usize = @intCast(offset);
    out.bytes = @splat(0);
    @memcpy(out.bytes[0 .. r.bytes.len - from], r.bytes[from..]);
    // a part is not the register of that name
    if (offset != 0) out.name = "";
    return .{ .register = out };
}

/// `v` of `size` bytes, its sign kept.
pub fn signed(v: u64, bits: u32) i64 {
    if (bits == 0 or bits >= 64) return @bitCast(v);
    const shift: u6 = @intCast(64 - bits);
    return @as(i64, @bitCast(v << shift)) >> shift;
}
