//! Whether a part of a type's bits is nothing's, so that a location may
//! leave it out: a compiler places a record's members and says nothing of
//! what is between them.

const std = @import("std");
const model = @import("../../make/model.zig");

/// Records in records are followed no further than this.
const max_depth = 32;

/// Whether the bits from `min` to `max` of a `ty`, whose members are made,
/// hold none of its values; false where that is not known.
pub fn isPadding(ty: ?*const model.Type, min: u64, max: u64) bool {
    return inside(ty, min, max, 0);
}

fn inside(maybe: ?*const model.Type, min: u64, max: u64, depth: u32) bool {
    const ty = maybe orelse return false;
    if (min >= max or min >= @as(u64, ty.byte_size) * 8) return true;
    if (depth == max_depth) return false;
    switch (ty.kind) {
        .modifier, .alias => return inside(ty.direct_type, min, max, depth + 1),
        .@"struct", .class, .@"union" => {},
        else => return false,
    }
    const udt = ty.udt orelse return false;
    var it = udt.first_member;
    while (it) |m| : (it = m.next) switch (m.kind) {
        .data_field, .base => {
            const mt = m.type orelse return false;
            const at = @as(u64, m.off) * 8;
            const first = if (mt.kind == .bitfield) at + mt.off else at;
            const end = if (mt.kind == .bitfield) first + mt.count else at + @as(u64, mt.byte_size) * 8;
            if (max <= first or end <= min) continue;
            if (mt.kind == .bitfield or !inside(mt, min -| at, max - at, depth + 1)) return false;
        },
        .virtual_base => return false,
        else => {},
    };
    return true;
}
