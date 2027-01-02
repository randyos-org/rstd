//! `fft.transformAxes` and `realForwardAxes`: transforms along several axes
//! of an N-d view (`../../linalg/array/__root__.zig`), PocketFFT's `c2c` and `r2c`
//! over `general_nd` and `general_r2c` (`pocketfft_hdronly.h`, cpp branch,
//! commit 4d865cba, BSD-3, LICENSE): a plan per axis, each line along it
//! gathered, transformed and written back, the lines through `io`
//! (`batch.zig`), mixed radix and Bluestein lines a SIMD lane each, so
//! the bits depend on neither the worker count nor the order. As
//! PocketFFT's, the scale for every axis goes in the first pass.

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.kernels.fft;
const complex_plan = @import("plan.zig");
const real_plan = @import("real_plan.zig");
const batch = @import("batch.zig");
const threading = @import("../blas/threading/__root__.zig");
const array = rstd.math.linalg.array;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Complex = std.math.Complex;
const Shape = array.Shape;
const max_rank = array.max_rank;

pub const AxesError = Allocator.Error || Io.Cancelable || error{ AxisOutOfRange, RepeatedAxis };

/// `realForwardAxes`'s: `out`'s shape must be `in`'s with the last axis's
/// `n` as `n / 2 + 1`.
pub const RealAxesError = AxesError || error{ NoAxes, RankMismatch, DimensionMismatch };

/// The DFT along each of `axes` of `v` (an `ArrayView` of complex values) in
/// place, in that order (PocketFFT's `c2c`, NumPy's `fftn` and `ifftn`);
/// `normalization` counts the product of their lengths. No axes: no change.
pub fn transformAxes(allocator: Allocator, io: Io, v: anytype, axes: []const u8, direction: fft.Direction, normalization: fft.Normalization) AxesError!void {
    const T = @FieldType(array.Elem(@TypeOf(v)), "re");
    try check(v.shape, axes);
    if (v.shape.count() == 0) return;
    const fwd = direction == .forward;
    try complexAxes(allocator, io, T, v, axes, fwd, complex_plan.factor(T, lengths(v.shape, axes), fwd, normalization));
}

/// The real forward DFT of `in` (a `ConstArrayView` of reals) along the
/// last of `axes` into `out` (an `ArrayView` of complex values, that axis
/// `n / 2 + 1` long), then the complex DFT of `out` along the others, in
/// their order (PocketFFT's `r2c`, NumPy's `rfftn`). `out` and `in` must not
/// overlap.
pub fn realForwardAxes(allocator: Allocator, io: Io, out: anytype, in: anytype, axes: []const u8, normalization: fft.Normalization) RealAxesError!void {
    const T = array.Elem(@TypeOf(in));
    if (array.Elem(@TypeOf(out)) != Complex(T)) @compileError("rstd.math.kernels.fft.realForwardAxes: out holds Complex(" ++ @typeName(T) ++ ")");
    if (axes.len == 0) return error.NoAxes;
    try check(in.shape, axes);
    if (out.shape.rank != in.shape.rank) return error.RankMismatch;
    const last = axes[axes.len - 1];
    for (0..in.shape.rank) |k| {
        const n = in.shape.dims[k];
        if (out.shape.dims[k] != if (k == last) n / 2 + 1 else n) return error.DimensionMismatch;
    }
    if (in.shape.count() == 0) return;
    const f = complex_plan.factor(T, lengths(in.shape, axes), true, normalization);
    try realPass(allocator, io, T, out, in, last, f);
    try complexAxes(allocator, io, T, out, axes[0 .. axes.len - 1], true, 1);
}

/// Each axis in range, none twice.
fn check(shape: Shape, axes: []const u8) error{ AxisOutOfRange, RepeatedAxis }!void {
    var seen: [max_rank]bool = @splat(false);
    for (axes) |a| {
        if (a >= shape.rank) return error.AxisOutOfRange;
        if (seen[a]) return error.RepeatedAxis;
        seen[a] = true;
    }
}

/// The product of `axes`' lengths, what `normalization` divides by.
fn lengths(shape: Shape, axes: []const u8) usize {
    var n: usize = 1;
    for (axes) |a| n *= shape.dims[a];
    return n;
}

/// The lines of a view along `axis`: line `k`'s start, the other axes'
/// indices taken from `k` in column-major order.
const Lines = struct {
    shape: Shape,
    strides: [max_rank]isize,
    offset: isize,
    axis: u8,

    fn of(v: anytype, axis: u8) Lines {
        return .{ .shape = v.shape, .strides = v.strides, .offset = @intCast(v.offset), .axis = axis };
    }

    fn count(l: Lines) usize {
        return l.shape.count() / l.shape.dims[l.axis];
    }

    fn stride(l: Lines) isize {
        return l.strides[l.axis];
    }

    fn start(l: Lines, k0: usize) isize {
        var k = k0;
        var p = l.offset;
        for (0..l.shape.rank) |d| {
            if (d == l.axis) continue;
            const dim = l.shape.dims[d];
            p += @as(isize, @intCast(k % dim)) * l.strides[d];
            k /= dim;
        }
        return p;
    }
};

/// Scratch slots for `lines` transforms: one per worker at most.
fn slots(lines: usize) usize {
    return @max(1, @min(lines, threading.cpuCount()));
}

/// The complex DFT along each of `axes` in turn, `f` scaling the first.
fn complexAxes(allocator: Allocator, io: Io, comptime T: type, v: anytype, axes: []const u8, fwd: bool, f0: T) AxesError!void {
    var f = f0;
    for (axes) |a| {
        var plan = complex_plan.Plan(T).init(allocator, v.shape.dims[a]) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            // the data is not empty, and `Plan` has no stub path
            error.ZeroLength, error.NotImplemented => unreachable,
        };
        defer plan.deinit(allocator);
        try complexPass(allocator, io, T, &plan, v.data, Lines.of(v, a), fwd, f);
        f = 1;
    }
}

fn complexPass(allocator: Allocator, io: Io, comptime T: type, plan: *const complex_plan.Plan(T), data: []Complex(T), lines: Lines, fwd: bool, f: T) AxesError!void {
    const P = complex_plan.Plan(T);
    const count = lines.count();
    const sl = plan.scratchLen();
    // a slot group of `lanes` per worker while whole groups are left
    const lanes = plan.lanes();
    const groups = if (lanes > 1) count / lanes else 0;
    const nslots = if (groups > 0) slots(groups) * lanes else slots(count);
    const scratch = try allocator.alloc(Complex(T), nslots * sl);
    defer allocator.free(scratch);
    const Ctx = struct {
        plan: *const P,
        data: []Complex(T),
        lines: Lines,
        scratch: []Complex(T),
        fwd: bool,
        f: T,

        const Me = @This();

        fn one(c: *const Me, k: usize, slot: usize) void {
            const n = c.plan.n;
            const sl_ = c.plan.scratchLen();
            const s = c.scratch[slot * sl_ ..][0..sl_];
            const buf = s[0..n];
            const st = c.lines.stride();
            const p0 = c.lines.start(k);
            for (buf, 0..) |*b, i| b.* = c.data[@intCast(p0 + @as(isize, @intCast(i)) * st)];
            c.plan.exec(buf, s[n..], c.f, c.fwd);
            for (buf, 0..) |b, i| c.data[@intCast(p0 + @as(isize, @intCast(i)) * st)] = b;
        }

        /// Lines `k0 ..` as the lanes of one pass, on slots `slot * vlen ..`.
        fn group(c: *const Me, k0: usize, slot: usize) void {
            const sl_ = c.plan.scratchLen() * P.vlen;
            var g: Group = .{ .c = c, .st = c.lines.stride() };
            for (&g.p0, 0..) |*p, l| p.* = c.lines.start(k0 + l);
            c.plan.execGroup(null, c.scratch[slot * sl_ ..][0..sl_], &g, c.f, c.fwd);
        }

        const Group = struct {
            c: *const Me,
            st: isize,
            p0: [P.vlen]isize = undefined,

            inline fn at(g: *const Group, l: usize, i: usize) usize {
                return @intCast(g.p0[l] + @as(isize, @intCast(i)) * g.st);
            }
            pub inline fn load(g: *const Group, l: usize, i: usize) Complex(T) {
                return g.c.data[g.at(l, i)];
            }
            pub inline fn store(g: *const Group, l: usize, i: usize, x: Complex(T)) void {
                g.c.data[g.at(l, i)] = x;
            }
        };
    };
    const ctx: Ctx = .{ .plan = plan, .data = data, .lines = lines, .scratch = scratch, .fwd = fwd, .f = f };
    if (comptime P.vlen == 1) {
        try batch.run(io, count, nslots, &ctx, Ctx.one);
    } else try batch.runLanes(io, count, nslots, lanes, &ctx, Ctx.group, Ctx.one);
}

/// `RealPlan`'s forward along `axis`, from `in` to `out`'s half spectra.
fn realPass(allocator: Allocator, io: Io, comptime T: type, out: anytype, in: anytype, axis: u8, f: T) AxesError!void {
    const P = real_plan.RealPlan(T);
    const n = in.shape.dims[axis];
    var plan = P.init(allocator, n) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.ZeroLength, error.NotImplemented => unreachable,
    };
    defer plan.deinit(allocator);
    const lin = Lines.of(in, axis);
    const count = lin.count();
    const sl = plan.scratchLen();
    // a slot group of `lanes` per worker while whole groups are left
    const lanes = plan.lanes();
    const groups = if (lanes > 1) count / lanes else 0;
    const nslots = if (groups > 0) slots(groups) * lanes else slots(count);
    const scratch = try allocator.alloc(T, nslots * sl);
    defer allocator.free(scratch);
    const Ctx = struct {
        plan: *const P,
        out: []Complex(T),
        in: []const T,
        lout: Lines,
        lin: Lines,
        scratch: []T,
        f: T,

        const Me = @This();

        fn one(c: *const Me, k: usize, slot: usize) void {
            const m = c.plan.n;
            const sl_ = c.plan.scratchLen();
            const s = c.scratch[slot * sl_ ..][0..sl_];
            const buf = s[0..m];
            c.load(k, buf);
            c.plan.run(buf, s[m..], c.f, true);
            c.store(k, buf);
        }

        /// Lines `k0 ..` as the lanes of one pass, on slots `slot * vlen ..`.
        fn group(c: *const Me, k0: usize, slot: usize) void {
            const sl_ = c.plan.scratchLen() * P.vlen;
            c.plan.execGroup(null, c.scratch[slot * sl_ ..][0..sl_], Group{ .c = c, .k0 = k0 }, c.f, true);
        }

        fn load(c: *const Me, k: usize, buf: []T) void {
            const si = c.lin.stride();
            const pi = c.lin.start(k);
            for (buf, 0..) |*b, i| b.* = c.in[@intCast(pi + @as(isize, @intCast(i)) * si)];
        }

        fn store(c: *const Me, k: usize, buf: []const T) void {
            const so = c.lout.stride();
            const po = c.lout.start(k);
            for (0..buf.len / 2 + 1) |j| c.out[@intCast(po + @as(isize, @intCast(j)) * so)] = real_plan.halfValue(T, buf, j);
        }

        const Group = struct {
            c: *const Me,
            k0: usize,

            pub inline fn load(g: Group, l: usize, buf: []T) void {
                g.c.load(g.k0 + l, buf);
            }
            pub inline fn store(g: Group, l: usize, buf: []const T) void {
                g.c.store(g.k0 + l, buf);
            }
        };
    };
    const ctx: Ctx = .{ .plan = &plan, .out = out.data, .in = in.data, .lout = Lines.of(out, axis), .lin = lin, .scratch = scratch, .f = f };
    if (comptime P.vlen == 1) {
        try batch.run(io, count, nslots, &ctx, Ctx.one);
    } else try batch.runLanes(io, count, nslots, lanes, &ctx, Ctx.group, Ctx.one);
}
