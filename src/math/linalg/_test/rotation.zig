//! Tests of `../rotation.zig`.

const std = @import("std");
const rstd = @import("rstd");
const matrix = rstd.math.linalg.matrix;
const rotation = rstd.math.linalg.rotation;

const quarter = std.math.pi / 2.0;
const tolerance = 1e-15;

fn expectVec(expected: [3]f64, actual: [3]f64) !void {
    for (expected, actual) |e, a| try std.testing.expectApproxEqAbs(e, a, tolerance);
}

test "rotation: a quarter turn takes each axis to the next" {
    try expectVec(.{ 0, 0, 1 }, matrix.mul(rotation.aboutX(f64, quarter), [3]f64{ 0, 1, 0 }));
    try expectVec(.{ 1, 0, 0 }, matrix.mul(rotation.aboutY(f64, quarter), [3]f64{ 0, 0, 1 }));
    try expectVec(.{ 0, 1, 0 }, matrix.mul(rotation.aboutZ(f64, quarter), [3]f64{ 1, 0, 0 }));
}

test "rotation: the axis stays" {
    try expectVec(.{ 2, 0, 0 }, matrix.mul(rotation.aboutX(f64, 0.7), [3]f64{ 2, 0, 0 }));
    try expectVec(.{ 0, 2, 0 }, matrix.mul(rotation.aboutY(f64, 0.7), [3]f64{ 0, 2, 0 }));
    try expectVec(.{ 0, 0, 2 }, matrix.mul(rotation.aboutZ(f64, 0.7), [3]f64{ 0, 0, 2 }));
}

test "rotation: the transpose turns back" {
    inline for (.{ rotation.aboutX, rotation.aboutY, rotation.aboutZ }) |about| {
        const turn = about(f64, 1.1);
        const both = matrix.mul(matrix.transpose(turn), turn);
        const same = matrix.identity(rotation.Rotation(f64));
        for (both.data, same.data) |got, want| try expectVec(want, got);
    }
}

test "rotation: turns about one axis add" {
    const both = matrix.mul(rotation.aboutZ(f32, 0.25), rotation.aboutZ(f32, 0.5));
    const once = rotation.aboutZ(f32, 0.75);
    for (both.data, once.data) |got, want| for (got, want) |g, w| try std.testing.expectApproxEqAbs(w, g, 1e-6);
}
