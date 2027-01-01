//! The complex diagonal block of a whole trmm tile in vectors (#719): the
//! scalar loop's (`kernel.zig`'s `diagonalScalar`) operations lane by lane,
//! an element's real and imaginary parts side by side, so the bits are the
//! same. Left, the block's depths go in segments of `vl` rows, as the real
//! kernel's: the halves past the triangle are skipped, the one it cuts masked.

const std = @import("std");
const gk = @import("../gemm/kernel/__root__.zig");

pub fn ComplexDiagonal(comptime F: type, comptime geo: gk.Geometry) type {
    const vl = geo.vl;
    const mv = geo.mv;
    const nr = geo.nr;
    const mr = geo.mr();
    return struct {
        /// Half `h` of a tile column: `vl` complex rows, parts interleaved.
        pub const H = @Vector(2 * vl, F);
        pub const Ix = if (@bitSizeOf(F) == 64) i64 else i32;
        pub const IH = @Vector(2 * vl, Ix);
        const lanes = std.simd.iota(Ix, 2 * vl);
        /// The tile row each lane is part of, from the half's first.
        pub const lane_row = @divTrunc(lanes, @as(IH, @splat(2)));
        const pair_swap = blk: {
            var m: [2 * vl]i32 = undefined;
            for (&m, 0..) |*x, l| x.* = @intCast(l ^ 1);
            break :blk m;
        };
        const conj_sign = blk: {
            var m: [2 * vl]F = undefined;
            for (&m, 0..) |*x, l| x.* = if (l % 2 == 0) 1 else -1;
            break :blk m;
        };
        /// -1 on the real lanes: `a + b * real_neg` is `a - b` there exactly
        /// and `a + b` elsewhere, with no select.
        const real_neg: H = -@as(H, conj_sign);

        pub fn swap(x: H) H {
            return @shuffle(F, x, undefined, pair_swap);
        }

        /// `x y` for each element of `x` and the scalar `y`, as the scalar
        /// loop has it: `xr yr - xi yi` and `xr yi + xi yr`; one add, not a
        /// subtract, an add and a select (31% of M6 `ctrmm` at n = 64, #1450).
        fn product(x: H, yr: F, yi: F) H {
            return x * @as(H, @splat(yr)) + swap(x) * (@as(H, @splat(yi)) * real_neg);
        }

        /// As the real `diagonal`, `conj` conjugating the triangle's side;
        /// `pa`, `pb`, `pc` and `alpha` as floats, parts interleaved.
        pub fn diagonal(left: bool, from: bool, conj: bool, wn: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, pc: [*]F, ld: usize, alpha: [*]const F) void {
            // unrolled, so the sums stay in registers (#1429)
            switch (wn) {
                inline 1...nr => |cw| switch (left) {
                    inline else => |l| switch (from) {
                        inline else => |f| switch (conj) {
                            inline else => |c| tile(l, f, c, cw, d0, d1, off, pa, pb, pc, ld, alpha),
                        },
                    },
                },
                else => unreachable,
            }
        }

        fn tile(comptime left: bool, comptime from: bool, comptime conj: bool, comptime wn: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, pc: [*]F, ld: usize, alpha: [*]const F) void {
            @setEvalBranchQuota(100_000);
            var s: [wn][mv]H = @splat(@splat(@splat(0)));
            if (left) leftBlock(from, conj, wn, d0, d1, off, pa, pb, &s) else rightBlock(from, conj, wn, d0, d1, off, pa, pb, &s);
            inline for (0..wn) |j| inline for (0..mv) |h| {
                const c = pc + 2 * j * ld + 2 * h * vl;
                const ra = s[j][h] * @as(H, @splat(alpha[0]));
                const ia = swap(s[j][h]) * (@as(H, @splat(alpha[1])) * real_neg);
                c[0 .. 2 * vl].* = @as(H, c[0 .. 2 * vl].*) + (ra + ia);
            };
        }

        /// Left: row `i` of the tile is row `off + i` of `op(A)`.
        inline fn leftBlock(comptime from: bool, comptime conj: bool, comptime wn: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, s: *[wn][mv]H) void {
            inline for (0..mv) |q| {
                const base = off + @as(isize, @intCast(q * vl));
                const lo = clamp(base, d0, d1);
                const hi = clamp(base + vl, d0, d1);
                for (lo..hi) |d| {
                    // lane rows against the depth's offset, as the real `leftBlock`
                    const at: IH = @splat(@as(Ix, @intCast(@as(isize, @intCast(d)) - base)));
                    const keep = if (from) lane_row <= at else lane_row >= at;
                    inline for (0..mv) |h| if (h == q or (if (from) h < q else h > q)) {
                        var x: H = pa[2 * (d * mr + h * vl) ..][0 .. 2 * vl].*;
                        if (conj) x *= conj_sign;
                        inline for (0..wn) |j| {
                            const y = pb + 2 * (d * wn + j);
                            const t = s[j][h] + product(x, y[0], y[1]);
                            s[j][h] = if (h == q) @select(F, keep, t, s[j][h]) else t;
                        }
                    };
                }
            }
        }

        /// Right: column `j` of the tile is column `off + j`. Depth `d` reaches
        /// columns `j <= d - off` (`from`), else `j >= d - off`: all of them
        /// past the tile's corner, none before, so only the `wn - 1` depths
        /// between test each column (a test per column and depth, #1450).
        inline fn rightBlock(comptime from: bool, comptime conj: bool, comptime wn: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, s: *[wn][mv]H) void {
            const last: isize = @intCast(wn - 1);
            for (d0..d1) |d| {
                const di: isize = @intCast(d);
                const t = di - off;
                if (if (from) t < 0 else t > last) continue;
                if (if (from) t >= last else t <= 0) {
                    inline for (0..mv) |h| {
                        const x: H = pa[2 * (d * mr + h * vl) ..][0 .. 2 * vl].*;
                        inline for (0..wn) |j| {
                            const y = pb + 2 * (d * wn + j);
                            s[j][h] += product(x, y[0], if (conj) -y[1] else y[1]);
                        }
                    }
                    continue;
                }
                inline for (0..mv) |h| {
                    const x: H = pa[2 * (d * mr + h * vl) ..][0 .. 2 * vl].*;
                    inline for (0..wn) |j| if (if (from) di >= off + @as(isize, @intCast(j)) else di <= off + @as(isize, @intCast(j))) {
                        const y = pb + 2 * (d * wn + j);
                        s[j][h] += product(x, y[0], if (conj) -y[1] else y[1]);
                    };
                }
            }
        }

        pub fn clamp(v: isize, lo: usize, hi: usize) usize {
            return @intCast(std.math.clamp(v, @as(isize, @intCast(lo)), @as(isize, @intCast(hi))));
        }
    };
}
