//! Rotation matrices about the coordinate axes. Each turns a column vector
//! by `angle` radians, counterclockwise as seen from the positive end of the
//! axis (right-handed), so `mul(aboutZ(T, a), v)` is `v` turned by `a`. The
//! transpose turns the frame instead of the vector.

const rstd = @import("rstd");
const matrix = rstd.math.linalg.matrix;

pub fn Rotation(comptime T: type) type {
    return matrix.StaticMat(3, 3, T);
}

pub fn aboutX(comptime T: type, angle: T) Rotation(T) {
    const c = @cos(angle);
    const s = @sin(angle);
    return matrix.fromRows(Rotation(T), .{ .{ 1, 0, 0 }, .{ 0, c, -s }, .{ 0, s, c } });
}

pub fn aboutY(comptime T: type, angle: T) Rotation(T) {
    const c = @cos(angle);
    const s = @sin(angle);
    return matrix.fromRows(Rotation(T), .{ .{ c, 0, s }, .{ 0, 1, 0 }, .{ -s, 0, c } });
}

pub fn aboutZ(comptime T: type, angle: T) Rotation(T) {
    const c = @cos(angle);
    const s = @sin(angle);
    return matrix.fromRows(Rotation(T), .{ .{ c, -s, 0 }, .{ s, c, 0 }, .{ 0, 0, 1 } });
}

test {
    _ = @import("_test/rotation.zig");
}
