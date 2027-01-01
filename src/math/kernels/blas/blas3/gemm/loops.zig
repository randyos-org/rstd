//! The real gemm kernel's loops, `C += alpha * A * B` on real `A` packed in
//! panels of `mr` and `B` in panels of `nr`, shared by the real kernel and
//! 3M's (`../gemm3m/kernel.zig`), which differ only in how a sum meets `C`.

const sysinfo = @import("builtin");
const types = @import("../../types.zig");
const gk = @import("kernel/__root__.zig");

const Geometry = gk.Geometry;
const Lanes = gk.Lanes;
const madd = gk.madd;
const splat = gk.splat;
const tails = gk.tails;
const panelWidth = gk.panelWidth;

/// The loops over real `T` with tile `geo`, ending in `Out`'s store:
/// - `C`, the type of `C`'s elements, `scale` of them per tile element;
/// - `Alpha`, and `prep(lanes, alpha)`, `alpha` as one tile's stores take it;
/// - `put(p, sum, alpha)`, one scalar sum into `C` at `p`;
/// - `putLanes(lanes, p, sums, prepped)`, `lanes` sums into `C` at `p`.
pub fn Loops(comptime T: type, comptime geo: Geometry, comptime Out: type) type {
    const vl = geo.vl;
    // `f16` sums in `f32`; vectors are only ever `f32` or `f64`, summed as is
    const A = types.Acc(T);
    if (A != T and vl > 1) @compileError("a widened sum needs scalar lanes");
    const mr = geo.mr();
    const nr = geo.nr;
    const C = Out.C;
    const s: usize = Out.scale;
    return struct {
        /// Columns outermost, so a B panel stays in L1 while the A panels
        /// stream from L2.
        pub inline fn run(m: usize, n: usize, k: usize, alpha: Out.Alpha, ba: [*]const T, bb: [*]const T, c: [*]C, ld: usize) void {
            cols(false, 0, m, n, k, alpha, ba, bb, c, ld);
        }

        /// `run` on `m` rows of one row panel packed `width` rows wide, `ba`
        /// at the first of them (`gemm_kernel_rows`).
        pub inline fn runIn(width: usize, m: usize, n: usize, k: usize, alpha: Out.Alpha, ba: [*]const T, bb: [*]const T, c: [*]C, ld: usize) void {
            cols(true, width, m, n, k, alpha, ba, bb, c, ld);
        }

        /// The loops, on panels of their own widths, or with `in` on rows of
        /// one panel `width` wide.
        inline fn cols(comptime in: bool, width: usize, m: usize, n: usize, k: usize, alpha: Out.Alpha, ba: [*]const T, bb: [*]const T, c: [*]C, ld: usize) void {
            if (vl == 1) return scalarPanels(in, width, m, n, k, alpha, ba, bb, c, ld);
            var q0: usize = 0;
            while (q0 + nr <= n) : (q0 += nr) rows(in, nr, width, m, k, alpha, ba, bb + q0 * k, c + s * q0 * ld, ld);
            inline for (comptime tails(nr)) |w| {
                if ((n - q0) & w != 0) {
                    rows(in, w, width, m, k, alpha, ba, bb + q0 * k, c + s * q0 * ld, ld);
                    q0 += w;
                }
            }
        }

        /// Without vectors: the whole tiles unrolled, every partial one through
        /// one tile shaped by values, so debug builds of wide scalar tiles
        /// (SPARC's `2 x 14`) stay small.
        fn scalarPanels(comptime in: bool, width: usize, m: usize, n: usize, k: usize, alpha: Out.Alpha, ba: [*]const T, bb: [*]const T, c: [*]C, ld: usize) void {
            var q0: usize = 0;
            while (q0 < n) {
                const wn = panelWidth(n - q0, nr);
                var r0: usize = 0;
                while (r0 < m) {
                    const wm = panelWidth(m - r0, mr);
                    const p = c + s * (r0 + q0 * ld);
                    if (wm == mr and wn == nr) {
                        tile(in, mr, nr, width, k, alpha, rowsAt(in, ba, r0, k), bb + q0 * k, p, ld);
                    } else {
                        partTile(wm, wn, if (in) width else wm, k, alpha, rowsAt(in, ba, r0, k), bb + q0 * k, p, ld);
                    }
                    r0 += wm;
                }
                q0 += wn;
            }
        }

        /// A partial scalar tile, `wm x wn` of the tile's most, `A`'s depths
        /// `step` apart.
        fn partTile(wm: usize, wn: usize, step: usize, k: usize, alpha: Out.Alpha, pa: [*]const T, pb: [*]const T, c: [*]C, ld: usize) void {
            var acc: [nr][mr]A = @splat(@splat(0));
            var a = pa;
            var b = pb;
            for (0..k) |_| {
                for (0..wn) |j| {
                    const y: A = b[j];
                    for (0..wm) |i| acc[j][i] = madd(A, 1, @as(A, a[i]), y, acc[j][i]);
                }
                a += step;
                b += wn;
            }
            for (0..wn) |j| for (0..wm) |i| Out.put(c + s * (i + j * ld), acc[j][i], alpha);
        }

        /// Every row panel against one B panel of width `wn`: the full tile
        /// inline, each row tail an unrolled tile of its own, as OpenBLAS's
        /// edge tiles are.
        fn rows(comptime in: bool, comptime wn: usize, width: usize, m: usize, k: usize, alpha: Out.Alpha, ba: [*]const T, pb: [*]const T, c: [*]C, ld: usize) void {
            var r0: usize = 0;
            while (r0 + mr <= m) : (r0 += mr) @call(.always_inline, tile, .{ in, mr, wn, width, k, alpha, rowsAt(in, ba, r0, k), pb, c + s * r0, ld });
            inline for (comptime tails(mr)) |w| {
                if ((m - r0) & w != 0) {
                    @call(.never_inline, tile, .{ in, w, wn, width, k, alpha, rowsAt(in, ba, r0, k), pb, c + s * r0, ld });
                    r0 += w;
                }
            }
        }

        /// Where row `r0` starts: in its own panel, or with `in` in the one panel.
        inline fn rowsAt(comptime in: bool, ba: [*]const T, r0: usize, k: usize) [*]const T {
            return if (in) ba + r0 else ba + r0 * k;
        }

        /// One `wm x wn` tile: `wm / lanes` vectors per column in registers
        /// over all of `k`, then each into `C` through `Out`; with `in`, rows
        /// of a panel `width` wide.
        fn tile(comptime in: bool, comptime wm: usize, comptime wn: usize, width: usize, k: usize, alpha: Out.Alpha, pa: [*]const T, pb: [*]const T, c: [*]C, ld: usize) void {
            @setEvalBranchQuota(100_000);
            const lanes = @min(vl, wm);
            const nv = wm / lanes;
            const V = Lanes(A, lanes);
            var acc: [wn][nv]V = undefined;
            inline for (0..wn) |j| inline for (0..nv) |v| {
                acc[j][v] = splat(A, lanes, 0);
            };
            // AArch64: a broadcast of `B` per column is an `ld1r`, which takes a
            // vector-pipe slot from the multiply-adds on the N2 (issue #1462)
            const by_lane = comptime (sysinfo.target.cpu.arch == .aarch64 or sysinfo.target.cpu.arch == .aarch64_be) and A == T and lanes > 1;
            var a = pa;
            var b = pb;
            for (0..k) |_| {
                var av: [nv]V = undefined;
                // x86: `A` fetched 512 bytes ahead, as OpenBLAS's
                // `dgemm_kernel_4x8_haswell.S` does (`A_PR1`; #1231)
                if (comptime sysinfo.target.cpu.arch.isX86()) @prefetch(a + 512 / @sizeOf(T), .{ .locality = 3 });
                inline for (0..nv) |v| av[v] = wide(lanes, a + v * lanes);
                if (by_lane) {
                    // `B` in whole vectors, each column by lane (`fmla .s[i]`)
                    inline for (0..(wn + lanes - 1) / lanes) |q| {
                        const w = @min(lanes, wn - q * lanes);
                        const bq = gk.load(T, w, b + q * lanes);
                        inline for (0..w) |i| {
                            const bv = splat(A, lanes, if (w == 1) bq else bq[i]);
                            inline for (0..nv) |v| acc[q * lanes + i][v] = madd(A, lanes, av[v], bv, acc[q * lanes + i][v]);
                        }
                    }
                } else inline for (0..wn) |j| {
                    const bv = splat(A, lanes, b[j]);
                    inline for (0..nv) |v| acc[j][v] = madd(A, lanes, av[v], bv, acc[j][v]);
                }
                a += if (in) width else wm;
                b += wn;
            }
            const al = Out.prep(lanes, alpha);
            inline for (0..wn) |j| inline for (0..nv) |v| {
                // column 0 without `0 * ld + v * lanes`: its overflow check is one LLVM
                // miscompiles for MIPS R6 in debug code (issue #487)
                const at = if (j == 0) v * lanes else j * ld + v * lanes;
                Out.putLanes(lanes, c + s * at, acc[j][v], al);
            };
        }

        /// `lanes` elements at `p` as `A`.
        pub inline fn wide(comptime lanes: usize, p: [*]const T) Lanes(A, lanes) {
            return if (A == T) gk.load(T, lanes, p) else p[0];
        }
    };
}
