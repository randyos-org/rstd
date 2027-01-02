//! The hashes `Damage` keeps of what reaches each tile: a group's
//! parameters, an instance's fields and the texels it can read, a blur's
//! parameters.

const std = @import("std");
const rstd = @import("rstd");
const pass = @import("pass.zig");
const rect = rstd.rgl.rect;
const RgbaImage = @import("../image.zig").RgbaImage;

const Allocator = std.mem.Allocator;
const Bounds = rect.Bounds;
const Instance = rect.Instance;
const Wyhash = std.hash.Wyhash;

pub fn group(g: rect.Group) u64 {
    var hasher: Wyhash = .init(1);
    hasher.update(std.mem.asBytes(&g.xform));
    hasher.update(std.mem.asBytes(&g.transparency));
    hasher.update(&.{ @intFromBool(g.clip != null), @backingInt(g.filter) });
    if (g.clip) |c| bounds(&hasher, c);
    return hasher.final();
}

/// The hashes of the texels a frame's instances can read, each made once a
/// frame: of whole textures, and of the parts of them drawn (a glyph is
/// drawn many times). A whole texture whose owner stamps it
/// (`RgbaImage.touch`) has its stamp for a hash.
pub const Textures = struct {
    arena: Allocator,
    list: std.ArrayList(struct { texture: *const RgbaImage, hash: u64 }) = .empty,
    /// The part last hashed at each slot, by its key.
    parts: [1 << slot_bits]?Part = @splat(null),

    const slot_bits = 8;
    const Key = struct { texture: *const RgbaImage, x0: u32, y0: u32, x1: u32, y1: u32 };
    const Part = struct { key: Key, hash: u64 };

    fn of(self: *Textures, t: *const RgbaImage) Allocator.Error!u64 {
        for (self.list.items) |e| if (e.texture == t) return e.hash;
        const h = t.stamp orelse Wyhash.hash(0, std.mem.sliceAsBytes(t.data));
        try self.list.append(self.arena, .{ .texture = t, .hash = h });
        return h;
    }

    fn ofPart(self: *Textures, key: Key) u64 {
        const at = mix(@as(u64, key.x0) << 32 | key.y0, @intFromPtr(key.texture));
        const slot = &self.parts[@as(usize, @intCast(at >> (64 - slot_bits)))];
        if (slot.*) |p| if (std.meta.eql(p.key, key)) return p.hash;
        const t = key.texture;
        var hasher: Wyhash = .init(3);
        for (key.y0..key.y1) |y| hasher.update(std.mem.sliceAsBytes(t.data[y * t.width ..][key.x0..key.x1]));
        const h = hasher.final();
        slot.* = .{ .key = key, .hash = h };
        return h;
    }
};

/// An instance's fields side by side, hashed as one.
const Fields = extern struct { dst: [4]f32, src: [4]f32, colors: [4][4]f32, radii: [4]f32, style: [3]f32, omit_texture: u32 };

/// An instance's fields and, when it is textured, the texels it can read.
pub fn instance(group_hash: u64, g: rect.Group, inst: Instance, textures: *Textures) Allocator.Error!u64 {
    var fields: Fields = .{
        .dst = .{ inst.dst.min.x, inst.dst.min.y, inst.dst.max.x, inst.dst.max.y },
        .src = .{ inst.src.min.x, inst.src.min.y, inst.src.max.x, inst.src.max.y },
        .colors = undefined,
        .radii = inst.corner_radii,
        .style = .{ inst.border_thickness, inst.edge_softness, inst.shear },
        .omit_texture = @intFromBool(inst.omit_texture),
    };
    for (&fields.colors, inst.colors) |*d, c| d.* = c.toArray();
    const h = Wyhash.hash(group_hash, std.mem.asBytes(&fields));
    const t = g.texture orelse return h;
    return if (inst.omit_texture) h else mix(h, try texels(t, inst.src, textures));
}

/// `h` added to a tile's hash `t`.
pub fn mix(t: u64, h: u64) u64 {
    const x = (t ^ h) *% 0x9e3779b97f4a7c15;
    return x ^ (x >> 29);
}

pub fn blur(b: pass.Blur) u64 {
    var hasher: Wyhash = .init(2);
    bounds(&hasher, b.rect);
    hasher.update(std.mem.asBytes(&b.blur_size));
    hasher.update(std.mem.asBytes(&b.corner_radii));
    hasher.update(&.{@intFromBool(b.clip != null)});
    if (b.clip) |c| bounds(&hasher, c);
    return hasher.final();
}

fn bounds(hasher: *Wyhash, b: Bounds) void {
    hasher.update(std.mem.asBytes(&[4]f32{ b.min.x, b.min.y, b.max.x, b.max.y }));
}

/// The hash of the texels within a texel of `src`, or of the whole texture
/// when that reaches past its edges, where sampling wraps; and of its size.
fn texels(t: *const RgbaImage, src: Bounds, textures: *Textures) Allocator.Error!u64 {
    const size = @as(u64, t.width) << 32 | t.height;
    const lo_x = @floor(@min(src.min.x, src.max.x)) - 1;
    const lo_y = @floor(@min(src.min.y, src.max.y)) - 1;
    const hi_x = @ceil(@max(src.min.x, src.max.x)) + 1;
    const hi_y = @ceil(@max(src.min.y, src.max.y)) + 1;
    const tw: f32 = @floatFromInt(t.width);
    const th: f32 = @floatFromInt(t.height);
    // also false for a NaN
    if (!(lo_x >= 0 and lo_y >= 0 and hi_x <= tw and hi_y <= th)) return mix(size, try textures.of(t));
    return mix(size, textures.ofPart(.{ .texture = t, .x0 = @intFromFloat(lo_x), .y0 = @intFromFloat(lo_y), .x1 = @intFromFloat(hi_x), .y1 = @intFromFloat(hi_y) }));
}
