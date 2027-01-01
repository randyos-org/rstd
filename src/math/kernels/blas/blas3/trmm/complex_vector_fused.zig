//! `kernel.zig`'s `fused` for complex tiles on vectors of whole elements
//! (#1450): the diagonal block and the rest of a whole tile's depths in
//! `vectorTile`'s two sets of sums (`gemm/kernel/complex.zig`), in depth
//! order, a lane outside the triangle keeping its sums; then `alpha` times
//! them into `C`, which is not read, as upstream's `ztrmm_kernel_4x4.S` stores.

const types = @import("../../types.zig");
const gk = @import("../gemm/kernel/__root__.zig");
const complex_diagonal = @import("complex_diagonal.zig");

pub fn ComplexVectorFused(comptime T: type, comptime geo: gk.Geometry) type {
    const F = types.Float(T);
    const G = gk.Kernels(T, geo);
    const vl = geo.vl;
    const mv = geo.mv;
    const nr = geo.nr;
    const mr = geo.mr();
    const lanes = 2 * vl;
    const D = complex_diagonal.ComplexDiagonal(F, geo);
    return struct {
        const V = D.H;
        const Ix = D.Ix;
        const IV = D.IH;
        const swap = D.swap;
        const clamp = D.clamp;
        /// A's real and imaginary parts times one of B's, per column and vector.
        const Sums = [2][nr][mv]V;

        /// A whole tile, `mr` rows by `wn` columns, `conj` conjugating the
        /// triangle's side; `pa`, `pb`, `pc` and `alpha` as floats.
        pub fn fused(left: bool, from: bool, conj: bool, wn: usize, k: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, pc: [*]F, ld: usize, alpha: [*]const F) void {
            switch (wn) {
                inline 1...nr => |cw| switch (left) {
                    inline else => |l| switch (from) {
                        inline else => |f| switch (conj) {
                            inline else => |c| tile(l, f, c, cw, k, d0, d1, off, pa, pb, pc, ld, alpha),
                        },
                    },
                },
                else => unreachable,
            }
        }

        fn tile(comptime left: bool, comptime from: bool, comptime conj: bool, comptime wn: usize, k: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, pc: [*]F, ld: usize, alpha: [*]const F) void {
            @setEvalBranchQuota(100_000);
            const cj: gk.Conj = if (!conj) .n else if (left) .l else .r;
            var s: Sums = @splat(@splat(@splat(@splat(0))));
            const block = if (left) leftBlock else rightBlock;
            if (from) {
                @call(.always_inline, block, .{ from, wn, d0, d1, off, pa, pb, &s });
                plain(wn, d1, k, pa, pb, &s);
            } else {
                plain(wn, 0, d0, pa, pb, &s);
                @call(.always_inline, block, .{ from, wn, d0, d1, off, pa, pb, &s });
            }
            // as `vectorTile`: (xu, yu) and the swapped (yv, xv), signed by `cj`
            const sb = G.signs(cj, lanes);
            const sa = comptime G.alternate(lanes, 1, -1);
            const alr: V = @splat(alpha[0]);
            const ali = G.alternate(lanes, -alpha[1], alpha[1]);
            inline for (0..wn) |j| inline for (0..mv) |h| {
                const first = if (cj.ofA()) s[0][j][h] * sa else s[0][j][h];
                const res = gk.madd(F, lanes, swap(s[1][j][h]), sb, first);
                // pointer offsets, not `0 * ld + h * vl` (issue #487, MIPS R6)
                (pc + 2 * j * ld + 2 * h * vl)[0..lanes].* = gk.madd(F, lanes, res, alr, swap(res) * ali);
            };
        }

        /// One depth of column `j`'s sums of vector `x`, B's element at `y`.
        inline fn step(x: V, y: [*]const F, s: *Sums, comptime j: usize, comptime h: usize) [2]V {
            return .{ gk.madd(F, lanes, x, @splat(y[0]), s[0][j][h]), gk.madd(F, lanes, x, @splat(y[1]), s[1][j][h]) };
        }

        /// Depths `lo` to `hi`, every lane kept.
        inline fn plain(comptime wn: usize, lo: usize, hi: usize, pa: [*]const F, pb: [*]const F, s: *Sums) void {
            for (lo..hi) |d| {
                var x: [mv]V = undefined;
                inline for (0..mv) |h| x[h] = pa[2 * (d * mr + h * vl) ..][0..lanes].*;
                inline for (0..wn) |j| inline for (0..mv) |h| {
                    const t = step(x[h], pb + 2 * (d * wn + j), s, j, h);
                    s[0][j][h] = t[0];
                    s[1][j][h] = t[1];
                };
            }
        }

        /// Left: row `i` of the tile is row `off + i` of `op(A)`; segments of
        /// `vl` depths as the real `leftBlock`'s.
        fn leftBlock(comptime from: bool, comptime wn: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, s: *Sums) void {
            inline for (0..mv) |q| {
                const base = off + @as(isize, @intCast(q * vl));
                const lo = clamp(base, d0, d1);
                const hi = clamp(base + vl, d0, d1);
                for (lo..hi) |d| {
                    // lane rows against the depth's offset, as the real `leftBlock`
                    const at: IV = @splat(@as(Ix, @intCast(@as(isize, @intCast(d)) - base)));
                    const keep = if (from) D.lane_row <= at else D.lane_row >= at;
                    inline for (0..mv) |h| if (h == q or (if (from) h < q else h > q)) {
                        const x: V = pa[2 * (d * mr + h * vl) ..][0..lanes].*;
                        inline for (0..wn) |j| {
                            const t = step(x, pb + 2 * (d * wn + j), s, j, h);
                            s[0][j][h] = if (h == q) @select(F, keep, t[0], s[0][j][h]) else t[0];
                            s[1][j][h] = if (h == q) @select(F, keep, t[1], s[1][j][h]) else t[1];
                        }
                    };
                }
            }
        }

        /// Right: column `j` of the tile is column `off + j`.
        fn rightBlock(comptime from: bool, comptime wn: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, s: *Sums) void {
            for (d0..d1) |d| {
                const di: isize = @intCast(d);
                inline for (0..mv) |h| {
                    const x: V = pa[2 * (d * mr + h * vl) ..][0..lanes].*;
                    inline for (0..wn) |j| if (if (from) di >= off + j else di <= off + j) {
                        const t = step(x, pb + 2 * (d * wn + j), s, j, h);
                        s[0][j][h] = t[0];
                        s[1][j][h] = t[1];
                    };
                }
            }
        }
    };
}
