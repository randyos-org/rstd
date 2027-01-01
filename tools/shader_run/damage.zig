//! Frames drawn only where they changed (#506): a scene's frames, one
//! small change each, drawn on one `gpu.Offscreen` within the box
//! `rgl.drawlist.Damage.region` gives, over the last frame its canvas
//! keeps, and on another whole; the two must have the same pixels, and
//! the last must have the software surface's within `rects.tolerance`.
//! The changes move something under a blur (it blurs again), change
//! something over it (its last result is put back), far from it, and in
//! a clip.

const std = @import("std");
const rstd = @import("rstd");
const rects = @import("rects.zig");

const rgl = rstd.rgl;
const gpu = rgl.vulkan.gpu;
const Bounds = rgl.rect.Bounds;
const Bucket = rgl.drawlist.Bucket;
const RGBAf32 = rgl.color.RGBAf32;
const Allocator = std.mem.Allocator;

const width = 160;
const height = 120;
const frames = 10;

fn box(x0: f32, y0: f32, x1: f32, y1: f32) Bounds {
    return .{ .min = .{ .x = x0, .y = y0 }, .max = .{ .x = x1, .y = y1 } };
}

const dark: RGBAf32 = .{ .r = 0.08, .g = 0.09, .b = 0.11, .a = 1 };
const glass: RGBAf32 = .{ .r = 0.2, .g = 0.5, .b = 0.9, .a = 0.5 };
const white: RGBAf32 = .{ .r = 1, .g = 1, .b = 1, .a = 1 };
const amber: RGBAf32 = .{ .r = 0.9, .g = 0.6, .b = 0.1, .a = 0.8 };

/// Frame `i`: on frames 2 and 3 something moves under the blur, on 4 and 5
/// a row over it, on 6 a mark far from it, on 7 a clip grows; 8 is 7.
fn scene(arena: Allocator, i: usize) !Bucket {
    var b: Bucket = .empty;
    const under: f32 = @floatFromInt(@min(@max(i, 1), 3));
    const row: f32 = @floatFromInt(@min(@max(i, 3), 5) - 3);
    _ = try b.rect(arena, box(0, 0, width, height), dark, 0, 0, 0);
    for (0..8) |k| {
        const y: f32 = @floatFromInt(k * 14 + 4);
        _ = try b.rect(arena, box(6, y, 150, y + 9), glass, 3, 0, 1);
    }
    _ = try b.rect(arena, box(20 + under * 6, 30, 50 + under * 6, 60), amber, 4, 1, 1);
    const mark: f32 = if (i >= 6) 10 else 0;
    _ = try b.rect(arena, box(130 + mark, 100, 140 + mark, 110), white, 2, 0, 0);
    const reach: f32 = if (i >= 7) 60 else 30;
    _ = try b.pushClip(arena, box(0, 90, reach, height));
    _ = try b.rect(arena, box(0, 85, width, height), amber, 0, 0, 0);
    _ = b.popClip();
    // the blur, then what floats over it
    const p = try b.blur(arena, box(30, 20, 110, 80), 8, 0);
    p.corner_radii = @splat(6);
    _ = try b.rect(arena, box(34, 24, 106, 76), glass, 6, 0, 1);
    _ = try b.rect(arena, box(40, 30 + row * 10, 100, 40 + row * 10), white, 2, 0, 0);
    return b;
}

/// `bucket` recorded on `surface` for the device.
fn record(gpa: Allocator, surface: *rgl.Surface, bucket: *const Bucket) !void {
    rgl.vulkan.clearBatches(&surface.impl.vulkan);
    rgl.render.beginFrame(surface, .blank);
    try rgl.drawlist.submit(gpa, surface, bucket);
}

/// The scene's frames both ways; the count of frames that failed.
pub fn run(gpa: Allocator) !u32 {
    var parts: gpu.Offscreen = undefined;
    try parts.init(gpa, "rstd-shader-run");
    defer parts.deinit(gpa);
    var wholes: gpu.Offscreen = undefined;
    try wholes.init(gpa, "rstd-shader-run");
    defer wholes.deinit(gpa);
    var damage: rgl.drawlist.Damage = .empty;
    defer damage.deinit(gpa);
    var surface: rgl.Surface = try .init(gpa, width, height, .{ .vulkan = .{} });
    defer surface.deinit(gpa);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var failed: u32 = 0;
    for (0..frames) |i| {
        _ = arena_state.reset(.retain_capacity);
        const arena = arena_state.allocator();
        var bucket = try scene(arena, @min(i, 8));
        try record(gpa, &surface, &bucket);
        const change = try damage.region(gpa, arena, width, height, &bucket);
        if (change) |c| try parts.drawRegion(gpa, &surface.impl.vulkan, width, height, .{ .part = .{ .box = c.box, .again = c.again } });
        try wholes.draw(gpa, &surface.impl.vulkan, width, height);
        var got = try parts.readback(gpa);
        defer got.deinit(gpa);
        var want = try wholes.readback(gpa);
        defer want.deinit(gpa);
        var differ: usize = 0;
        for (got.data, want.data) |g, w| {
            if (!std.meta.eql(g, w)) differ += 1;
        }
        var drawn: u64 = 0;
        if (change) |c| drawn = @as(u64, c.box.x1 - c.box.x0) * (c.box.y1 - c.box.y0);
        std.debug.print("damage frame {d}: {d} pixels drawn, {d} differ from a whole draw\n", .{ i, drawn, differ });
        if (differ != 0) failed += 1;
        // nothing changes from frame 8 on
        if (i >= 8 and change != null) failed += 1;
        if (i + 1 == frames) {
            var sw: rgl.Surface = try .init(gpa, width, height, .{ .sw = .{ .fill = .blank } });
            defer sw.deinit(gpa);
            try rgl.drawlist.submit(gpa, &sw, &bucket);
            const r = rects.compare(got, sw.impl.sw.target, "damage");
            std.debug.print("damage against software: {d} pixels differ, by {d} at most, {d} by more than {d}\n", .{ r.differing, r.worst, r.failures, rects.tolerance });
            if (r.failures > rects.ties) failed += 1;
        }
    }
    return failed;
}
