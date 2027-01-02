//! Threaded `trmm` and `trsm` whose parts share the packed `A` (#1435), on one
//! copy or two as on two L3s (#1775), forced at sizes where the size rule
//! would not share, against the serial loops bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const Vtable = rstd.math.kernels.blas.Vtable;
const types = rstd.math.kernels.blas.types;
const driver = @import("../../../blas3/driver/__root__.zig");
const triangular = @import("../../../blas3/triangular/__root__.zig");
const test_io = @import("../../io.zig");
const check = @import("../../check.zig");
const bitwise = @import("../../bitwise.zig");
const th = @import("__root__.zig");
const routines = @import("routines.zig");

const Io = std.Io;
const Blocking = driver.Blocking;
const fill = check.fillMixed;
const scalar = check.val;
const sameBits = bitwise.sameBits;

/// Every option of `trmm` and `trsm` around every block and panel edge of
/// `vt`'s blocking, every second shape as `routines.routineShapes` takes them,
/// shared at 2 to 9 workers against one: on two copies at odd counts.
fn sharedShapes(comptime T: type, vt: *const Vtable, io: Io) !void {
    const al = std.testing.allocator;
    const blk = Blocking.of(T, vt);
    const ns = [_]usize{ 1, blk.un + 1, 2 * blk.p + blk.um + 1, blk.r + 1, 2 * blk.r + 3 };
    const ld = std.mem.max(usize, &ns) + 3;
    const a = try al.alloc(T, ld * ld);
    defer al.free(a);
    const b0 = try al.alloc(T, ld * ld);
    defer al.free(b0);
    const want = try al.alloc(T, ld * ld);
    defer al.free(want);
    const got = try al.alloc(T, ld * ld);
    defer al.free(got);
    fill(T, a, 21);
    fill(T, b0, 22);
    routines.tame(T, a, ld);
    const alpha = scalar(T, -0.75, 0.25);
    const opts: u32 = if (comptime types.isComplex(T)) 32 else 16;
    var x: usize = 0;
    inline for (.{ false, true }) |solve| for (0..opts) |bits| {
        const left = bits & 1 != 0;
        const upper = bits & 2 != 0;
        const trans = bits & 4 != 0;
        const unit = bits & 8 != 0;
        const conj = bits & 16 != 0;
        for (ns) |m| for (ns) |n| {
            x += 1;
            if (x % 2 != 0) continue;
            @memcpy(want, b0);
            try triangular.triangularWith(al, Io.failing, T, vt, solve, left, upper, trans, conj, unit, m, n, alpha, a.ptr, ld, want.ptr, ld, 1, .always);
            for ([_]u32{ 2, 3, 5, 9 }) |w| {
                @memcpy(got, b0);
                try triangular.triangularWith(al, io, T, vt, solve, left, upper, trans, conj, unit, m, n, alpha, a.ptr, ld, got.ptr, ld, w, if (w % 2 == 1) .split else .always);
                if (!sameBits(T, want, got)) {
                    std.debug.print("{s} solve={} bits={d} w={d} m={d} n={d}\n", .{ @typeName(T), solve, bits, w, m, n });
                    return error.TestUnexpectedResult;
                }
            }
        };
    };
}

/// `T`'s shapes on its shrunk core, on each test `Io`.
fn sharedOf(comptime T: type) !void {
    const vt = routines.shrunkCore(T);
    const Run = struct {
        vt: *const Vtable,
        fn f(run: @This(), io: Io) !void {
            try sharedShapes(T, run.vt, io);
        }
    };
    try test_io.eachTestIo(Run{ .vt = &vt }, Run.f);
}

// one test per precision, so a slow rig prints between them (issue #1445)
test "threaded strmm and strsm sharing the packed A keep the serial bits at 2 to 9 workers" {
    try sharedOf(th.precisions[0]);
}

test "threaded dtrmm and dtrsm sharing the packed A keep the serial bits at 2 to 9 workers" {
    try sharedOf(th.precisions[1]);
}

test "threaded ctrmm and ctrsm sharing the packed A keep the serial bits at 2 to 9 workers" {
    try sharedOf(th.precisions[2]);
}

test "threaded ztrmm and ztrsm sharing the packed A keep the serial bits at 2 to 9 workers" {
    try sharedOf(th.precisions[3]);
}
