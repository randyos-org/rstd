//! Tests: rgl's triangles (#817): the fill rule on a shared edge, depth in
//! both draw orders, near-plane clipping, and perspective-correct texture
//! coordinates against an analytic checkerboard.

const std = @import("std");
const three = @import("../__root__.zig");
const RgbaImage = @import("../../image.zig").RgbaImage;
const RGBA = @import("../../color/__root__.zig").RGBA;
const vector = @import("../../../math/linalg/__root__.zig").vector;

const testing = std.testing;
const V3f32 = vector.V3f32;
const V4f32 = vector.V4f32;
const Vertex = three.Vertex;

const size = 16;

/// A vertex at pixel (x, y) of a `size` square surface, at depth `z`.
fn at(x: f32, y: f32, z: f32) Vertex {
    return .{ .pos = .{ 2 * x / size - 1, 1 - 2 * y / size, z, 1 } };
}

/// Counts each pixel's fragments.
const Counter = struct {
    hits: [size][size]u8 = @splat(@splat(0)),
    min_depth: f32 = std.math.inf(f32),
    max_depth: f32 = -std.math.inf(f32),

    pub fn fragment(c: *Counter, f: three.Fragment) void {
        c.hits[f.y][f.x] += 1;
        c.min_depth = @min(c.min_depth, f.depth);
        c.max_depth = @max(c.max_depth, f.depth);
    }
};

test "rgl 3-D: two triangles sharing an edge draw each pixel once" {
    // a quad whose edges, the diagonal too, pass through pixel centers
    const a = at(2.5, 2.5, 0.5);
    const b = at(12.5, 2.5, 0.5);
    const c = at(12.5, 12.5, 0.5);
    const d = at(2.5, 12.5, 0.5);
    for ([_]three.Cull{ .none, .back }) |cull| {
        var n: Counter = .{};
        // both counterclockwise as seen
        three.rasterize(.{ a, d, c }, cull, size, size, &n);
        three.rasterize(.{ a, c, b }, cull, size, size, &n);
        for (0..size) |y| for (0..size) |x| {
            const in = x >= 2 and x < 12 and y >= 2 and y < 12;
            try testing.expectEqual(@as(u8, @intFromBool(in)), n.hits[y][x]);
        };
    }
    // the same quad wound the other way is a back face
    var back: Counter = .{};
    three.rasterize(.{ a, b, c }, .back, size, size, &back);
    try testing.expectEqual(@as(u8, 0), back.hits[3][10]);
}

fn tri(z: f32, color: V4f32, x0: f32) [3]Vertex {
    var v = [3]Vertex{ at(x0, 2, z), at(x0, 14, z), at(x0 + 10, 8, z) };
    for (&v) |*p| p.color = color;
    return v;
}

test "rgl 3-D: the nearer of two overlapping triangles shows in either draw order" {
    const al = testing.allocator;
    var img = try RgbaImage.init(al, size, size, RGBA.blank);
    defer img.deinit(al);
    var depth: [size * size]f32 = undefined;
    const near = tri(0.3, .{ 1, 0, 0, 1 }, 2);
    const far = tri(0.6, .{ 0, 1, 0, 1 }, 4);
    for ([_][2][3]Vertex{ .{ near, far }, .{ far, near } }) |order| {
        @memset(&depth, 1);
        @memset(img.data, RGBA.blank);
        for (order) |t| try three.drawTriangles(&img, &depth, &t, .{ .cull = .none });
        // in both: red where they overlap, green where only the far one is
        try testing.expect(img.getPixel(6, 8).equals(.{ .r = 255, .g = 0, .b = 0, .a = 255 }));
        try testing.expect(img.getPixel(12, 8).equals(.{ .r = 0, .g = 255, .b = 0, .a = 255 }));
        try testing.expectApproxEqAbs(@as(f32, 0.3), depth[8 * size + 6], 1e-6);
    }
    try testing.expectError(error.IncompleteTriangle, three.drawTriangles(&img, null, near[0..2], .{}));
}

test "rgl 3-D: a triangle crossing the near plane draws only its part in front" {
    const proj = three.perspective(std.math.pi / 2.0, 1, 1, 10);
    // a floor triangle from behind the camera to in front of it
    const pts = [3]V3f32{ .{ -1, -1, 2 }, .{ 1, -1, 2 }, .{ 0, -1, -5 } };
    var v: [3]Vertex = undefined;
    for (&v, pts) |*p, q| p.* = .{ .pos = three.apply(proj, .{ q[0], q[1], q[2], 1 }) };
    try testing.expect(v[0].pos[2] < 0 and v[2].pos[2] > 0);
    var n: Counter = .{};
    three.rasterize(v, .none, size, size, &n);
    var total: usize = 0;
    for (n.hits) |row| for (row) |h| {
        try testing.expect(h <= 1);
        total += h;
    };
    try testing.expect(total > 0);
    try testing.expect(n.min_depth >= 0 and n.max_depth <= 1);
    // the floor lies below the horizon: nothing in the upper half
    for (n.hits[0 .. size / 2]) |row| for (row) |h| try testing.expectEqual(@as(u8, 0), h);
    // just below the middle, where the clipped part reaches the near plane
    try testing.expectEqual(@as(u8, 1), n.hits[size - 1][size / 2]);
}

test "rgl 3-D: texture coordinates are perspective-correct on a receding floor" {
    const al = testing.allocator;
    const w = 64;
    const h = 64;
    var img = try RgbaImage.init(al, w, h, RGBA.blank);
    defer img.deinit(al);
    // a checkerboard of 8 x 8 texels, one per cell
    var tex = try RgbaImage.init(al, 8, 8, RGBA.blank);
    defer tex.deinit(al);
    const white: RGBA = .{ .r = 255, .g = 255, .b = 255, .a = 255 };
    const black: RGBA = .{ .r = 0, .g = 0, .b = 0, .a = 255 };
    for (0..8) |ty| for (0..8) |tx| tex.setPixel(@intCast(tx), @intCast(ty), if ((tx + ty) % 2 == 0) white else black);

    // the floor y = -1 from z = -1 to -9, x from -2 to 2; u along x, v along -z
    const fovy: f32 = std.math.pi / 2.0;
    const proj = three.perspective(fovy, 1, 0.5, 20);
    const corner = struct {
        fn f(m: three.Mat4, x: f32, z: f32) Vertex {
            return .{ .pos = three.apply(m, .{ x, -1, z, 1 }), .uv = .{ (x + 2) / 4, (-z - 1) / 8 } };
        }
    }.f;
    const p00 = corner(proj, -2, -1);
    const p10 = corner(proj, 2, -1);
    const p11 = corner(proj, 2, -9);
    const p01 = corner(proj, -2, -9);
    try three.drawTriangles(&img, null, &.{ p00, p10, p11, p00, p11, p01 }, .{ .cull = .none, .texture = &tex });

    // each pixel's center cast onto the floor gives its texture coordinates
    const f = 1 / @tan(fovy / 2);
    var checked: usize = 0;
    for (0..h) |py| for (0..w) |px| {
        const nx = (@as(f32, @floatFromInt(px)) + 0.5) / w * 2 - 1;
        const ny = 1 - (@as(f32, @floatFromInt(py)) + 0.5) / h * 2;
        if (ny >= 0) continue;
        const t = -f / ny;
        const x = t * nx / f;
        const z = -t;
        if (x <= -2 or x >= 2 or z >= -1 or z <= -9) continue;
        const u = (x + 2) / 4 * 8;
        const v = (-z - 1) / 8 * 8;
        // away from a cell's border, where rounding may pick either side
        if (@abs(u - @round(u)) < 0.05 or @abs(v - @round(v)) < 0.05) continue;
        const cell = @as(usize, @intFromFloat(@floor(u))) + @as(usize, @intFromFloat(@floor(v)));
        const want = if (cell % 2 == 0) white else black;
        try testing.expect(img.getPixel(@intCast(px), @intCast(py)).equals(want));
        checked += 1;
    };
    try testing.expect(checked > 500);
}
