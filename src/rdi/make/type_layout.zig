//! What of a type's bits hold values, for a location that names parts of a
//! variable: a compiler places a record's members and says nothing of what
//! is between them, and CodeView does not say how large a part is.

const std = @import("std");
const model = @import("model.zig");

/// Types in types are followed no further than this.
const max_depth = 32;

/// Whether the bits from `min` to `max` of a `ty`, whose members are made,
/// hold none of its values; false where that is not known.
pub fn isPadding(ty: ?*const model.Type, min: u64, max: u64) bool {
    return inside(ty, min, max, 0);
}

fn inside(maybe: ?*const model.Type, min: u64, max: u64, depth: u32) bool {
    const ty = maybe orelse return false;
    if (min >= max or min >= bitsOf(ty)) return true;
    if (depth == max_depth) return false;
    switch (ty.kind) {
        .modifier, .alias => return inside(ty.direct_type, min, max, depth + 1),
        // of its 12 or 16 bytes
        .f80 => return min >= 80,
        .array => {
            const element = ty.direct_type orelse return false;
            const size = bitsOf(element);
            if (size == 0) return false;
            // two elements in a row have all there is to an element
            const first = min / size * size;
            const second = first + size;
            if (!inside(element, min - first, @min(max, second) - first, depth + 1)) return false;
            return max <= second or inside(element, 0, @min(max - second, size), depth + 1);
        },
        .@"struct", .class, .@"union" => {},
        else => return false,
    }
    const udt = ty.udt orelse return false;
    var it = udt.first_member;
    while (it) |m| : (it = m.next) switch (m.kind) {
        .data_field, .base => {
            const mt = m.type orelse return false;
            const s = spanOf(m, mt);
            if (max <= s.first or s.end <= min) continue;
            if (mt.kind == .bitfield or !inside(mt, min -| s.first, max - s.first, depth + 1)) return false;
        },
        .virtual_base => return false,
        else => {},
    };
    return true;
}

fn bitsOf(ty: *const model.Type) u64 {
    return @as(u64, ty.byte_size) * 8;
}

const Span = struct { first: u64, end: u64 };

/// The bits of a member of type `mt`.
fn spanOf(m: *const model.UdtMember, mt: *const model.Type) Span {
    const at = @as(u64, m.off) * 8;
    if (mt.kind != .bitfield) return .{ .first = at, .end = at + bitsOf(mt) };
    return .{ .first = at + mt.off, .end = at + mt.off + mt.count };
}

/// Whether a `ty` is one number.
pub fn isScalar(ty: *const model.Type) bool {
    var it = ty;
    for (0..max_depth) |_| switch (it.kind) {
        .modifier, .alias => it = it.direct_type orelse return false,
        .@"struct", .class, .@"union", .array, .complex_f32, .complex_f64, .complex_f80, .complex_f128 => return false,
        .null, .variadic, .void, .function, .method, .incomplete_struct, .incomplete_union, .incomplete_class => return false,
        else => return true,
    };
    return false;
}

/// The number at a place in a type.
pub const Scalar = struct {
    /// The byte after it.
    end: u64,
    is_float: bool = false,

    fn shortest(a: ?Scalar, b: ?Scalar) ?Scalar {
        const x = a orelse return b;
        const y = b orelse return a;
        return if (y.end < x.end) y else x;
    }
};

/// The number that holds byte `off` of a `ty`, the shortest one of a
/// union's; of bitfields all up to where one ends with a byte. Null where
/// there is none, or none that is known.
pub fn scalarAt(ty: ?*const model.Type, off: u64) ?Scalar {
    return scalarIn(ty, off, 0);
}

fn scalarIn(maybe: ?*const model.Type, off: u64, depth: u32) ?Scalar {
    const ty = maybe orelse return null;
    if (off >= ty.byte_size or depth == max_depth) return null;
    switch (ty.kind) {
        .modifier, .alias => return scalarIn(ty.direct_type, off, depth + 1),
        .f16, .f32, .f32pp, .f48, .f64, .f80, .f128 => return .{ .end = ty.byte_size, .is_float = true },
        .array => {
            const element = ty.direct_type orelse return null;
            if (element.byte_size == 0) return null;
            const first = off / element.byte_size * element.byte_size;
            return moved(scalarIn(element, off - first, depth + 1), first);
        },
        .complex_f32, .complex_f64, .complex_f80, .complex_f128 => {
            const half = ty.byte_size / 2;
            return .{ .end = if (off < half) half else ty.byte_size, .is_float = true };
        },
        .@"struct", .class, .@"union" => {},
        .null, .variadic, .void, .function, .method, .incomplete_struct, .incomplete_union, .incomplete_class, .incomplete_enum => return null,
        else => return .{ .end = ty.byte_size },
    }
    const udt = ty.udt orelse return null;
    var best: ?Scalar = null;
    var it = udt.first_member;
    while (it) |m| : (it = m.next) switch (m.kind) {
        .data_field, .base => {
            const mt = m.type orelse return null;
            if (mt.kind == .bitfield) {
                best = .shortest(best, bitfieldsAt(udt, m, mt, off));
            } else if (m.off <= off) best = .shortest(best, moved(scalarIn(mt, off - m.off, depth + 1), m.off));
        },
        .virtual_base => return null,
        else => {},
    };
    return best;
}

fn moved(s: ?Scalar, by: u64) ?Scalar {
    const x = s orelse return null;
    return .{ .end = x.end + by, .is_float = x.is_float };
}

/// The bitfields from byte `off` on, where `m` is one there.
fn bitfieldsAt(udt: *const model.Udt, m: *const model.UdtMember, mt: *const model.Type, off: u64) ?Scalar {
    const s = spanOf(m, mt);
    if (s.first >= (off + 1) * 8 or s.end <= off * 8) return null;
    var end = s.end;
    grow: while (end % 8 != 0) {
        var it = udt.first_member;
        while (it) |n| : (it = n.next) {
            const nt = n.type orelse continue;
            if (nt.kind != .bitfield) continue;
            const next = spanOf(n, nt);
            if (next.first < end + 1 and next.end > end) {
                end = next.end;
                continue :grow;
            }
        }
        break;
    }
    return .{ .end = (end + 7) / 8 };
}
