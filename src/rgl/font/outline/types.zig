//! Glyph outlines as plain data: contours of points on or off the curve,
//! quadratic as TrueType's `glyf` keeps them, in any units.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const V2 = @Vector(2, f64);

pub const Point = struct {
    p: V2,
    on_curve: bool = true,
};

/// Closed contours; two off-curve points in a row imply the on-curve point
/// halfway between them, as in TrueType.
pub const Outline = struct {
    contours: [][]Point = &.{},

    pub fn deinit(self: *Outline, gpa: Allocator) void {
        for (self.contours) |c| gpa.free(c);
        gpa.free(self.contours);
        self.* = .{};
    }
};

/// An axis-aligned box.
pub const Box = struct {
    min: V2,
    max: V2,

    pub fn size(self: Box) V2 {
        return self.max - self.min;
    }

    pub fn center(self: Box) V2 {
        return (self.min + self.max) * @as(V2, @splat(0.5));
    }
};
