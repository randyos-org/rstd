//! An outline built by pen moves: lines, quadratic and cubic curves, the
//! cubic ones made quadratic (`cubic.zig`). Each contour is closed; a last
//! point on the first is dropped, as svg2ttf drops it.

const std = @import("std");
const types = @import("types.zig");
const cubic = @import("cubic.zig");

const Allocator = std.mem.Allocator;
const V2 = types.V2;
const Point = types.Point;

const Builder = @This();

gpa: Allocator,
/// The largest distance between a cubic curve and its quadratic pieces.
error_bound: f64,
contours: std.ArrayList([]Point) = .empty,
current: std.ArrayList(Point) = .empty,

pub fn init(gpa: Allocator, error_bound: f64) Builder {
    return .{ .gpa = gpa, .error_bound = error_bound };
}

pub fn deinit(self: *Builder) void {
    for (self.contours.items) |c| self.gpa.free(c);
    self.contours.deinit(self.gpa);
    self.current.deinit(self.gpa);
}

/// Starts a contour at `p`, closing the one before.
pub fn moveTo(self: *Builder, p: V2) Allocator.Error!void {
    try self.close();
    try self.current.append(self.gpa, .{ .p = p });
}

pub fn lineTo(self: *Builder, p: V2) Allocator.Error!void {
    try self.start();
    try self.current.append(self.gpa, .{ .p = p });
}

pub fn quadTo(self: *Builder, control: V2, p: V2) Allocator.Error!void {
    try self.start();
    try self.current.append(self.gpa, .{ .p = control, .on_curve = false });
    try self.current.append(self.gpa, .{ .p = p });
}

pub fn cubicTo(self: *Builder, c1: V2, c2: V2, p: V2) Allocator.Error!void {
    try self.start();
    var quads: [cubic.max_quads]cubic.Quad = undefined;
    const n = cubic.toQuads(self.current.items[self.current.items.len - 1].p, c1, c2, p, self.error_bound, &quads);
    for (quads[0..n]) |q| {
        try self.current.append(self.gpa, .{ .p = q.control, .on_curve = false });
        try self.current.append(self.gpa, .{ .p = q.end });
    }
}

/// The pen's place: the current contour's last point, if any.
pub fn last(self: *const Builder) ?V2 {
    if (self.current.items.len == 0) return null;
    return self.current.items[self.current.items.len - 1].p;
}

/// The current contour's first point, if any.
pub fn first(self: *const Builder) ?V2 {
    if (self.current.items.len == 0) return null;
    return self.current.items[0].p;
}

/// Ends the current contour. One of fewer than three points draws nothing
/// and is dropped.
pub fn close(self: *Builder) Allocator.Error!void {
    var items = self.current.items;
    if (items.len > 1 and @reduce(.And, items[0].p == items[items.len - 1].p)) items = items[0 .. items.len - 1];
    if (items.len >= 3) try self.contours.append(self.gpa, try self.gpa.dupe(Point, items));
    self.current.clearRetainingCapacity();
}

/// The outline built, which the caller owns; the builder is left empty.
pub fn finish(self: *Builder) Allocator.Error!types.Outline {
    try self.close();
    return .{ .contours = try self.contours.toOwnedSlice(self.gpa) };
}

/// A curve or line with no move first starts at the origin.
fn start(self: *Builder) Allocator.Error!void {
    if (self.current.items.len == 0) try self.current.append(self.gpa, .{ .p = .{ 0, 0 } });
}
