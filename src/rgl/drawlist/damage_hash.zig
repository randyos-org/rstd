//! The hashes `Damage` keeps of what reaches each tile: a group's
//! parameters, an instance's fields and the texels it can read, a blur's
//! parameters.

const std = @import("std");
const pass = @import("pass.zig");
const rect = @import("../rect.zig");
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

/// Each texture's hash, made once a frame, for the instances that can read
/// all of it.
pub const Textures = struct {
    arena: Allocator,
    list: std.ArrayList(struct { texture: *const RgbaImage, hash: u64 }) = .empty,

    fn of(self: *Textures, t: *const RgbaImage) Allocator.Error!u64 {
        for (self.list.items) |e| if (e.texture == t) return e.hash;
        const h = Wyhash.hash(0, std.mem.sliceAsBytes(t.data));
        try self.list.append(self.arena, .{ .texture = t, .hash = h });
        return h;
    }
};

/// An instance's fields and, when it is textured, the texels it can read.
pub fn instance(group_hash: u64, g: rect.Group, inst: Instance, textures: *Textures) Allocator.Error!u64 {
    var hasher: Wyhash = .init(group_hash);
    bounds(&hasher, inst.dst);
    bounds(&hasher, inst.src);
    hasher.update(std.mem.asBytes(&[3]f32{ inst.border_thickness, inst.edge_softness, inst.shear }));
    for (inst.colors) |c| hasher.update(std.mem.asBytes(&c.toArray()));
    hasher.update(std.mem.asBytes(&inst.corner_radii));
    hasher.update(&.{@intFromBool(inst.omit_texture)});
    if (g.texture) |t| if (!inst.omit_texture) try texels(&hasher, t, inst.src, textures);
    return hasher.final();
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

/// The texels within a texel of `src`, or the whole texture when that
/// reaches past its edges, where sampling wraps.
fn texels(hasher: *Wyhash, t: *const RgbaImage, src: Bounds, textures: *Textures) Allocator.Error!void {
    hasher.update(std.mem.asBytes(&[2]u32{ t.width, t.height }));
    const lo_x = @floor(@min(src.min.x, src.max.x)) - 1;
    const lo_y = @floor(@min(src.min.y, src.max.y)) - 1;
    const hi_x = @ceil(@max(src.min.x, src.max.x)) + 1;
    const hi_y = @ceil(@max(src.min.y, src.max.y)) + 1;
    const tw: f32 = @floatFromInt(t.width);
    const th: f32 = @floatFromInt(t.height);
    // also false for a NaN
    if (!(lo_x >= 0 and lo_y >= 0 and hi_x <= tw and hi_y <= th)) {
        hasher.update(std.mem.asBytes(&try textures.of(t)));
        return;
    }
    const x0: usize = @intFromFloat(lo_x);
    const x1: usize = @intFromFloat(hi_x);
    for (@as(usize, @intFromFloat(lo_y))..@as(usize, @intFromFloat(hi_y))) |y| {
        hasher.update(std.mem.sliceAsBytes(t.data[y * t.width ..][x0..x1]));
    }
}
