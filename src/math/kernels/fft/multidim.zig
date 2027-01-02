//! `MultiDimPlan`: the complex DFT over every axis of a column-major array,
//! planned once (#1141). A `Plan` per axis; each line along an axis is
//! gathered into the scratch, transformed and written back, the axes in
//! order, as `transformAxes` (`axes.zig`, PocketFFT's `c2c`), with the whole
//! scale in the first axis's pass. It allocates nothing past `init`.

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.kernels.fft;
const complex_plan = @import("plan.zig");
const batch = @import("batch.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Complex = std.math.Complex;

pub fn MultiDimPlan(comptime T: type) type {
    return struct {
        /// The array's dimensions, the first contiguous.
        shape: []const usize,
        /// `plans[k]` for axis `k`.
        plans: []complex_plan.Plan(T),
        scratch_len: usize,

        const Self = @This();

        /// The plans for `shape`; `error.ZeroLength` for an empty axis or none.
        pub fn init(allocator: Allocator, shape: []const usize) fft.InitError!Self {
            if (shape.len == 0) return error.ZeroLength;
            const own = try allocator.dupe(usize, shape);
            errdefer allocator.free(own);
            const plans = try allocator.alloc(complex_plan.Plan(T), shape.len);
            errdefer allocator.free(plans);
            var made: usize = 0;
            errdefer for (plans[0..made]) |*p| p.deinit(allocator);
            var len: usize = 0;
            for (shape, plans) |n, *p| {
                p.* = try complex_plan.Plan(T).init(allocator, n);
                made += 1;
                len = @max(len, p.scratchLen());
            }
            return .{ .shape = own, .plans = plans, .scratch_len = len };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            for (self.plans) |*p| p.deinit(allocator);
            allocator.free(self.plans);
            allocator.free(self.shape);
            self.* = undefined;
        }

        /// Scratch for `transform`: the longest axis's line and its working
        /// space.
        pub fn scratchLen(self: Self) usize {
            return self.scratch_len;
        }

        /// The DFT over every axis of `data` in place (NumPy's `fftn`,
        /// MATLAB's `fftn`), `normalization` counting every element; the
        /// lines one at a time through `io`. `error.SliceTooShort` when
        /// `data` holds fewer than the shape's elements or `scratch` fewer
        /// than `scratchLen()`.
        pub fn transform(self: *const Self, io: Io, data: []Complex(T), scratch: []Complex(T), direction: fft.Direction, normalization: fft.Normalization) fft.TransformError!void {
            var total: usize = 1;
            for (self.shape) |n| total *= n;
            if (data.len < total or scratch.len < self.scratch_len) return error.SliceTooShort;
            const fwd = direction == .forward;
            var f = complex_plan.factor(T, total, fwd, normalization);
            var stride: usize = 1;
            for (self.plans, self.shape) |*p, n| {
                const ctx: Line = .{ .plan = p, .data = data[0..total], .scratch = scratch, .stride = stride, .fwd = fwd, .f = f };
                try batch.run(io, total / n, 1, &ctx, Line.one);
                stride *= n;
                f = 1;
            }
        }

        /// The lines along one axis: line `k` starts at
        /// `(k / stride) stride n + k % stride`.
        const Line = struct {
            plan: *const complex_plan.Plan(T),
            data: []Complex(T),
            scratch: []Complex(T),
            stride: usize,
            fwd: bool,
            f: T,

            fn one(c: *const Line, k: usize, slot: usize) void {
                _ = slot;
                const n = c.plan.n;
                const p0 = (k / c.stride) * c.stride * n + k % c.stride;
                const buf = c.scratch[0..n];
                for (buf, 0..) |*b, i| b.* = c.data[p0 + i * c.stride];
                c.plan.exec(buf, c.scratch[n..c.plan.scratchLen()], c.f, c.fwd);
                for (buf, 0..) |b, i| c.data[p0 + i * c.stride] = b;
            }
        };
    };
}
