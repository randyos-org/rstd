//! `kernel.zig`'s `fused` for contracted complex tiles (#719): the diagonal
//! block and the rest of a whole tile's depths in `contractedTile`'s sums
//! (`gemm/kernel/complex.zig`), in depth order, a lane outside the triangle
//! keeping its sum; then `alpha` times them into `C`, which is not read.

const types = @import("../../types.zig");
const gk = @import("../gemm/kernel/__root__.zig");
const complex_diagonal = @import("complex_diagonal.zig");

pub fn ComplexFused(comptime T: type, comptime geo: gk.Geometry) type {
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
            const same = comptime cj.ofA() == cj.ofB();
            var s: [wn][mv]V = @splat(@splat(@splat(0)));
            const block = if (left) leftBlock else rightBlock;
            if (from) {
                @call(.always_inline, block, .{ from, same, wn, d0, d1, off, pa, pb, &s });
                plain(same, wn, d1, k, pa, pb, &s);
            } else {
                plain(same, wn, 0, d0, pa, pb, &s);
                @call(.always_inline, block, .{ from, same, wn, d0, d1, off, pa, pb, &s });
            }
            const sb = G.signs(cj, lanes);
            const alr: V = @splat(alpha[0]);
            const ali = G.alternate(lanes, -alpha[1], alpha[1]);
            inline for (0..wn) |j| inline for (0..mv) |h| {
                const res = s[j][h] * sb;
                const rs = swap(res);
                // pointer offsets, not `0 * ld + h * vl`: its overflow check is
                // one LLVM miscompiles for MIPS R6 in debug code (issue #487)
                (pc + 2 * j * ld + 2 * h * vl)[0..lanes].* = gk.madd(F, lanes, res, alr, rs * ali);
            };
        }

        /// Depths `lo` to `hi`, every lane kept, as `contractedTile` steps:
        /// B's real parts, then A swapped times its imaginary ones.
        inline fn plain(comptime same: bool, comptime wn: usize, lo: usize, hi: usize, pa: [*]const F, pb: [*]const F, s: *[wn][mv]V) void {
            for (lo..hi) |d| {
                var x: [mv]V = undefined;
                inline for (0..mv) |h| x[h] = pa[2 * (d * mr + h * vl) ..][0..lanes].*;
                inline for (0..wn) |j| {
                    const br: V = @splat(pb[2 * (d * wn + j)]);
                    inline for (0..mv) |h| s[j][h] = G.addSub(same, lanes, x[h], br, s[j][h]);
                }
                inline for (0..mv) |h| x[h] = swap(x[h]);
                inline for (0..wn) |j| {
                    const bi: V = @splat(pb[2 * (d * wn + j) + 1]);
                    inline for (0..mv) |h| s[j][h] = G.addSub(same, lanes, x[h], bi, s[j][h]);
                }
            }
        }

        /// One depth of one sum: `plain`'s two steps.
        inline fn step(comptime same: bool, x: V, xs: V, y: [*]const F, c: V) V {
            return G.addSub(same, lanes, xs, @splat(y[1]), G.addSub(same, lanes, x, @splat(y[0]), c));
        }

        /// Left: row `i` of the tile is row `off + i` of `op(A)`; segments of
        /// `vl` depths as the real `leftBlock`'s.
        fn leftBlock(comptime from: bool, comptime same: bool, comptime wn: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, s: *[wn][mv]V) void {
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
                        const xs = swap(x);
                        inline for (0..wn) |j| {
                            const t = step(same, x, xs, pb + 2 * (d * wn + j), s[j][h]);
                            s[j][h] = if (h == q) @select(F, keep, t, s[j][h]) else t;
                        }
                    };
                }
            }
        }

        /// Right: column `j` of the tile is column `off + j`.
        fn rightBlock(comptime from: bool, comptime same: bool, comptime wn: usize, d0: usize, d1: usize, off: isize, pa: [*]const F, pb: [*]const F, s: *[wn][mv]V) void {
            for (d0..d1) |d| {
                const di: isize = @intCast(d);
                inline for (0..mv) |h| {
                    const x: V = pa[2 * (d * mr + h * vl) ..][0..lanes].*;
                    const xs = swap(x);
                    inline for (0..wn) |j| if (if (from) di >= off + j else di <= off + j) {
                        s[j][h] = step(same, x, xs, pb + 2 * (d * wn + j), s[j][h]);
                    };
                }
            }
        }
    };
}
