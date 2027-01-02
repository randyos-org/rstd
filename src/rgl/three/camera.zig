//! Camera helpers for rgl's 3-D drawing (#817): 4x4 matrices on
//! `linalg.vector`, column-major as GLSL's, a right-handed view looking down
//! -z, and a perspective projection to Vulkan's depth range, near at 0 and
//! far at 1. NDC's y points up; the viewport flips it onto the surface.

const std = @import("std");
const rstd = @import("rstd");
const vector = rstd.math.linalg.vector;

const V3f32 = vector.V3f32;
const V4f32 = vector.V4f32;

/// Columns.
pub const Mat4 = [4]V4f32;

pub const identity: Mat4 = .{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 1 } };

/// `m v`.
pub fn apply(m: Mat4, v: V4f32) V4f32 {
    var r: V4f32 = @splat(0);
    inline for (0..4) |j| r += m[j] * @as(V4f32, @splat(v[j]));
    return r;
}

/// `a b`.
pub fn mul(a: Mat4, b: Mat4) Mat4 {
    var r: Mat4 = undefined;
    for (&r, b) |*c, bc| c.* = apply(a, bc);
    return r;
}

/// The view from `eye` toward `target`, `up` roughly up: the camera at the
/// origin looking down -z. `ZeroVector` if `eye` is `target` or `up` lies
/// along the line of sight.
pub fn lookAt(eye: V3f32, target: V3f32, up: V3f32) error{ZeroVector}!Mat4 {
    const f = try vector.norm(target - eye);
    const s = try vector.norm(vector.cross(f, up));
    const u = vector.cross(s, f);
    return .{
        .{ s[0], u[0], -f[0], 0 },
        .{ s[1], u[1], -f[1], 0 },
        .{ s[2], u[2], -f[2], 0 },
        .{ -vector.dot(s, eye), -vector.dot(u, eye), vector.dot(f, eye), 1 },
    };
}

/// A perspective projection: `fovy` radians top to bottom, `aspect` width
/// over height, and the depth range from `near` to `far` (both positive)
/// mapped to 0 to 1.
pub fn perspective(fovy: f32, aspect: f32, near: f32, far: f32) Mat4 {
    const f = 1 / @tan(fovy / 2);
    const d = near - far;
    return .{
        .{ f / aspect, 0, 0, 0 },
        .{ 0, f, 0, 0 },
        .{ 0, 0, far / d, -1 },
        .{ 0, 0, near * far / d, 0 },
    };
}

/// A clip-space point on a `width` x `height` surface: x and y in pixels
/// (y down), z its depth; null behind the near plane.
pub fn toScreen(clip: V4f32, width: u32, height: u32) ?V3f32 {
    if (!(clip[3] > 0) or clip[2] < 0) return null;
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const inv = 1 / clip[3];
    return .{ (clip[0] * inv + 1) * 0.5 * w, (1 - clip[1] * inv) * 0.5 * h, clip[2] * inv };
}

/// Where `m` (model, view and projection) puts `p` on the surface.
pub fn project(m: Mat4, p: V3f32, width: u32, height: u32) ?V3f32 {
    return toScreen(apply(m, .{ p[0], p[1], p[2], 1 }), width, height);
}

test "a point straight ahead lands mid-surface, at depth 0 on the near plane and 1 on the far one" {
    const view = try lookAt(.{ 0, 0, 5 }, .{ 0, 0, 0 }, .{ 0, 1, 0 });
    const m = mul(perspective(std.math.pi / 2.0, 2, 1, 10), view);
    const near = project(m, .{ 0, 0, 4 }, 200, 100).?;
    try std.testing.expectApproxEqAbs(@as(f32, 100), near[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 50), near[1], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0), near[2], 1e-5);
    const far = project(m, .{ 0, 0, -5 }, 200, 100).?;
    try std.testing.expectApproxEqAbs(@as(f32, 1), far[2], 1e-5);
    // up is up the surface: a smaller y
    try std.testing.expect(project(m, .{ 0, 1, 0 }, 200, 100).?[1] < 50);
    // behind the camera
    try std.testing.expect(project(m, .{ 0, 0, 6 }, 200, 100) == null);
}
