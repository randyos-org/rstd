//! Tests: buckets drawn through `Damage` on a surface kept from frame to
//! frame give the pixels a full `submit` gives on a cleared surface, and
//! only the tiles that changed are drawn.

const std = @import("std");
const draw = @import("../__root__.zig");
const rgl = @import("../../__root__.zig");

const testing = std.testing;
const Bounds = rgl.rect.Bounds;
const Bucket = draw.Bucket;
const Damage = draw.Damage;
const RGBA = rgl.color.RGBA;
const RGBAf32 = rgl.color.RGBAf32;

const w = 100;
const h = 70;
const white: RGBAf32 = .{ .r = 1, .g = 1, .b = 1, .a = 1 };
const glass: RGBAf32 = .{ .r = 0.2, .g = 0.5, .b = 0.9, .a = 0.5 };

fn box(x0: f32, y0: f32, x1: f32, y1: f32) Bounds {
    return .{ .min = .{ .x = x0, .y = y0 }, .max = .{ .x = x1, .y = y1 } };
}

/// Frame `i` of a scene where things move, change color, blur, clip and
/// sample a texture whose texels change.
fn scene(arena: std.mem.Allocator, i: usize, texture: *rgl.RgbaImage) !Bucket {
    var b: Bucket = .empty;
    const f: f32 = @floatFromInt(i);
    _ = try b.rect(arena, box(0, 0, w, h), .{ .r = 0.1, .g = 0.1, .b = 0.12, .a = 1 }, 0, 0, 0);
    // still, then moving
    _ = try b.rect(arena, box(5, 5, 30, 20), glass, 4, 0, 1);
    _ = try b.rect(arena, box(10 + f * 7.5, 30, 40 + f * 7.5, 50), white, 3, 1, 1);
    // a color that changes every other frame
    _ = try b.rect(arena, box(70, 5, 95, 25), if (i % 2 == 0) glass else white, 0, 0, 0);
    // a texture whose texels change on frame 3, the same image
    if (i == 3) texture.setPixel(1, 1, .{ .r = 255, .g = 0, .b = 0, .a = 255 });
    _ = try b.img(arena, box(60, 40, 68, 48), box(0, 0, 4, 4), texture, white, 0, 0, 0);
    // a clip that grows
    _ = try b.pushClip(arena, box(0, 55, 20 + f * 10, 70));
    _ = try b.rect(arena, box(0, 50, w, h), glass, 0, 0, 0);
    _ = b.popClip();
    // a blur over part of it from frame 2, then something sharp over it
    if (i >= 2) {
        const p = try b.blur(arena, box(20, 10, 60, 40), 6, 0);
        p.corner_radii = @splat(4);
        _ = try b.rect(arena, box(30, 15, 45, 25), white, 0, 0, 0);
    }
    return b;
}

test "drawlist damage: each frame's pixels as a full submit's, nothing drawn when nothing changed" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var texture = try rgl.RgbaImage.init(testing.allocator, 4, 4, .{ .r = 0, .g = 255, .b = 0, .a = 128 });
    defer texture.deinit(testing.allocator);

    var kept = try rgl.Surface.init(testing.allocator, w, h, .{ .sw = .{ .fill = RGBA.blank } });
    defer kept.deinit(testing.allocator);
    var damage: Damage = .empty;
    defer damage.deinit(testing.allocator);
    for (0..8) |i| {
        // frames 6 and 7 are the same
        var b = try scene(arena, @min(i, 6), &texture);
        const drawn = try damage.submit(testing.allocator, arena, &kept, &b, .blank);
        var fresh = try rgl.Surface.init(arena, w, h, .{ .sw = .{ .fill = RGBA.blank } });
        try draw.submit(testing.allocator, &fresh, &b);
        try testing.expectEqualSlices(RGBA, fresh.impl.sw.target.data, kept.impl.sw.target.data);
        if (i == 0) try testing.expectEqual(rgl.rect.PixelBox{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }, drawn.?);
        if (i == 7) try testing.expectEqual(null, drawn);
    }
}

test "drawlist damage: a change in one tile draws only that tile" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var kept = try rgl.Surface.init(testing.allocator, w, h, .{ .sw = .{ .fill = RGBA.blank } });
    defer kept.deinit(testing.allocator);
    var damage: Damage = .empty;
    defer damage.deinit(testing.allocator);
    for ([_]RGBAf32{ glass, white }) |c| {
        var b: Bucket = .empty;
        _ = try b.rect(arena, box(0, 0, w, h), glass, 0, 0, 0);
        _ = try b.rect(arena, box(40, 40, 50, 50), c, 0, 0, 0);
        _ = try damage.submit(testing.allocator, arena, &kept, &b, .blank);
    }
    // a pixel outside the tile, changed by hand, stays as it is
    kept.impl.sw.target.setPixel(0, 0, .{ .r = 1, .g = 2, .b = 3, .a = 4 });
    var b: Bucket = .empty;
    _ = try b.rect(arena, box(0, 0, w, h), glass, 0, 0, 0);
    _ = try b.rect(arena, box(40, 40, 50, 50), glass, 0, 0, 0);
    const tile = Damage.tile;
    try testing.expectEqual(rgl.rect.PixelBox{ .x0 = tile, .y0 = tile, .x1 = 2 * tile, .y1 = 2 * tile }, (try damage.submit(testing.allocator, arena, &kept, &b, .blank)).?);
    try testing.expect(kept.impl.sw.target.getPixel(0, 0).equals(.{ .r = 1, .g = 2, .b = 3, .a = 4 }));
    // until invalidated
    damage.invalidate();
    _ = try damage.submit(testing.allocator, arena, &kept, &b, .blank);
    try testing.expect(!kept.impl.sw.target.getPixel(0, 0).equals(.{ .r = 1, .g = 2, .b = 3, .a = 4 }));
}

test "drawlist damage: a new size draws everything" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var damage: Damage = .empty;
    defer damage.deinit(testing.allocator);
    var b: Bucket = .empty;
    _ = try b.rect(arena, box(0, 0, 200, 200), white, 0, 0, 0);
    for ([_][2]u32{ .{ 40, 30 }, .{ 70, 50 } }) |dims| {
        var s = try rgl.Surface.init(arena, dims[0], dims[1], .{ .sw = .{ .fill = RGBA.blank } });
        try testing.expectEqual(rgl.rect.PixelBox{ .x0 = 0, .y0 = 0, .x1 = dims[0], .y1 = dims[1] }, (try damage.submit(testing.allocator, arena, &s, &b, .blank)).?);
    }
}

test "drawlist damage: changed says when a frame differs, nothing drawn (N346)" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var texture = try rgl.RgbaImage.init(testing.allocator, 4, 4, .{ .r = 0, .g = 255, .b = 0, .a = 128 });
    defer texture.deinit(testing.allocator);
    var damage: Damage = .empty;
    defer damage.deinit(testing.allocator);
    // frames 6 and 7 are the same; every other one moves something
    for (0..8) |i| {
        var b = try scene(arena, @min(i, 6), &texture);
        try testing.expectEqual(i != 7, try damage.changed(testing.allocator, arena, w, h, &b));
    }
    var same = try scene(arena, 6, &texture);
    // a new size, then the texture's texels
    try testing.expect(try damage.changed(testing.allocator, arena, w + 1, h, &same));
    try testing.expect(!try damage.changed(testing.allocator, arena, w + 1, h, &same));
    texture.setPixel(2, 2, .{ .r = 1, .g = 2, .b = 3, .a = 255 });
    try testing.expect(try damage.changed(testing.allocator, arena, w + 1, h, &same));
    damage.invalidate();
    try testing.expect(try damage.changed(testing.allocator, arena, w + 1, h, &same));
    try testing.expect(!try damage.changed(testing.allocator, arena, 0, h, &same));
}

/// A bucket with `under` beneath a blur and `over` on it.
fn blurred(arena: std.mem.Allocator, under: Bounds, over: RGBAf32) !Bucket {
    var b: Bucket = .empty;
    _ = try b.rect(arena, box(0, 0, w, h), glass, 0, 0, 0);
    _ = try b.rect(arena, under, white, 2, 0, 1);
    _ = try b.blur(arena, box(30, 20, 60, 40), 4, 0);
    _ = try b.rect(arena, box(70, 50, 90, 60), over, 0, 0, 0);
    return b;
}

test "drawlist damage: region gives the box that changed and which blurs blur again (#506)" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var damage: Damage = .empty;
    defer damage.deinit(testing.allocator);
    const tile = Damage.tile;
    var b = try blurred(arena, box(35, 25, 45, 35), white);
    const first = (try damage.region(testing.allocator, arena, w, h, &b)).?;
    try testing.expectEqual(rgl.rect.PixelBox{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }, first.box);
    try testing.expectEqualSlices(bool, &.{true}, first.again);
    try testing.expectEqual(null, try damage.region(testing.allocator, arena, w, h, &b));
    // a change away from what the blur reads: its result is put back
    b = try blurred(arena, box(35, 25, 45, 35), glass);
    const over = (try damage.region(testing.allocator, arena, w, h, &b)).?;
    try testing.expectEqual(rgl.rect.PixelBox{ .x0 = 2 * tile, .y0 = tile, .x1 = 3 * tile, .y1 = 2 * tile }, over.box);
    try testing.expectEqualSlices(bool, &.{false}, over.again);
    // a change under it: it blurs again, all it reads in the box
    b = try blurred(arena, box(36, 25, 46, 35), glass);
    const under = (try damage.region(testing.allocator, arena, w, h, &b)).?;
    try testing.expectEqualSlices(bool, &.{true}, under.again);
    try testing.expectEqual(rgl.rect.PixelBox{ .x0 = 0, .y0 = 0, .x1 = 2 * tile, .y1 = 2 * tile }, under.box);
    // no area, nothing
    try testing.expectEqual(null, try damage.region(testing.allocator, arena, 0, h, &b));
}

test "drawlist damage: a texel changed in a part drawn twice changes both, one beside it neither" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var texture = try rgl.RgbaImage.init(testing.allocator, 32, 32, .{ .r = 0, .g = 255, .b = 0, .a = 128 });
    defer texture.deinit(testing.allocator);
    var b: Bucket = .empty;
    _ = try b.img(arena, box(2, 2, 10, 10), box(4, 4, 12, 12), &texture, white, 0, 0, 0);
    _ = try b.img(arena, box(70, 40, 78, 48), box(4, 4, 12, 12), &texture, white, 0, 0, 0);
    _ = try b.img(arena, box(40, 2, 48, 10), box(20, 20, 28, 28), &texture, white, 0, 0, 0);
    var damage: Damage = .empty;
    defer damage.deinit(testing.allocator);
    _ = try damage.region(testing.allocator, arena, w, h, &b);
    try testing.expectEqual(null, try damage.region(testing.allocator, arena, w, h, &b));
    texture.setPixel(16, 16, .blank);
    try testing.expectEqual(null, try damage.region(testing.allocator, arena, w, h, &b));
    // the tiles of the first two, from (0, 0) and up to (96, 64)
    texture.setPixel(8, 8, .blank);
    const change = (try damage.region(testing.allocator, arena, w, h, &b)).?;
    try testing.expectEqual(rgl.rect.PixelBox{ .x0 = 0, .y0 = 0, .x1 = 96, .y1 = 64 }, change.box);
    // the third's alone
    texture.setPixel(24, 24, .blank);
    const third = (try damage.region(testing.allocator, arena, w, h, &b)).?;
    try testing.expectEqual(rgl.rect.PixelBox{ .x0 = 32, .y0 = 0, .x1 = 64, .y1 = 32 }, third.box);
}

test "drawlist damage: a texture drawn to its edges changes with its stamp, where it has one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var texture = try rgl.RgbaImage.init(testing.allocator, 32, 32, .blank);
    defer texture.deinit(testing.allocator);
    texture.touch();
    var b: Bucket = .empty;
    _ = try b.img(arena, box(2, 2, 10, 10), box(0, 0, 32, 32), &texture, white, 0, 0, 0);
    var damage: Damage = .empty;
    defer damage.deinit(testing.allocator);
    try testing.expect(try damage.changed(testing.allocator, arena, w, h, &b));
    try testing.expect(!try damage.changed(testing.allocator, arena, w, h, &b));
    texture.setPixel(3, 3, .{ .r = 1, .g = 2, .b = 3, .a = 255 });
    texture.touch();
    try testing.expect(try damage.changed(testing.allocator, arena, w, h, &b));
}
