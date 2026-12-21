//! `vortexm4`'s `sgemv_t` and `dgemv_t`: OpenBLAS `kernel/arm64/gemv_t_sme2.c`
//! and `sme2_gemv.h` (`v0.3.34-794-gdbf2c24c9`, BSD-3-Clause, the OpenBLAS
//! Project). From `GVT_SME2_MINM` rows and `GVT_SME2_MIN` products, where the
//! CPU runs SME2, 16 columns at a time sum in ZA (`gvt_sme2`), one `asm`
//! block a call; the other columns, and smaller problems, take `column`,
//! which sums as ZA does: a vector of lanes, row `i` in lane `i mod vl`,
//! padded to whole groups, then `gvt_reduce`'s tree. Upstream's NEON
//! (`gvt_neon`) sums eight lanes instead, so the path, and the worker
//! count, would change the bits (issue #588). A chunk of a threaded call
//! (`dummy1` 1, `blas2/ops.zig`'s `gemvKAs`) takes `column` too: its
//! workers stream faster on their own cores than through the one SME unit
//! (issue #1050). So does a call between a routine's own vector work
//! (`dummy1` `chunk.zig`'s `between`, issue #1467).

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const detect = @import("../../../blas3/gemm/sme2/detect.zig");
const job = @import("../../../blas3/gemm/sme2/job.zig");
const streaming = @import("../../../blas3/gemm/sme2/streaming.zig");

const BlasLong = types.BlasLong;
const line = streaming.line;

/// The smallest `m * n` and `m` for the SME2 path (`GVT_SME2_MIN`,
/// `GVT_SME2_MINM`).
const min_work = 4096;
const min_rows = 48;

pub fn GemvT(comptime F: type) type {
    const vl = job.Shape(F).vl;
    // rows of one vg1x4 group of ZA (`GV_GL`)
    const gl = 4 * vl;
    const V = @Vector(vl, F);
    return struct {
        pub fn call(m: BlasLong, n: BlasLong, threaded: BlasLong, alpha: F, a: [*]F, lda: BlasLong, x: [*]F, incx: BlasLong, y: [*]F, incy: BlasLong, buffer: [*]F) callconv(.c) i32 {
            if (m < 1 or n < 1 or alpha == 0) return 0;
            const mu: usize = @intCast(m);
            const ld: usize = @intCast(lda);
            var cols: usize = @intCast(n);
            var buf = buffer;
            var xx = x;
            if (incx != 1) {
                xx = buf;
                util.gather(F, mu, x, incx, xx);
                buf += mu;
            }
            var aa = a;
            var yy = y;
            const n16 = cols & ~@as(usize, 15);
            if (n16 > 0 and threaded == 0 and m >= min_rows and m * n >= min_work and detect.usable()) {
                var yc = y;
                if (incy != 1) {
                    yc = buf;
                    util.gather(F, n16, y, incy, yc);
                }
                const args: Args = .{ .m = mu, .n = n16, .a = @intFromPtr(a), .lda = ld * @sizeOf(F), .x = @intFromPtr(xx), .y = @intFromPtr(yc), .alpha = @as(Bits, @bitCast(alpha)) };
                asm volatile (text
                    :
                    : [args] "{x0}" (&args),
                    : streaming.clobbers);
                if (incy != 1) util.scatter(F, n16, yc, y, incy);
                aa += n16 * ld;
                yy = util.off(F, y, @as(BlasLong, @intCast(n16)) * incy);
                cols -= n16;
            }
            var j: usize = 0;
            while (j + 4 <= cols) : (j += 4) {
                const s = columns(4, mu, aa + j * ld, ld, xx);
                inline for (0..4) |q| put(alpha, s[q], yy, @intCast(j + q), incy);
            }
            while (j < cols) : (j += 1) put(alpha, columns(1, mu, aa + j * ld, ld, xx)[0], yy, @intCast(j), incy);
            return 0;
        }

        fn put(alpha: F, s: F, y: [*]F, j: BlasLong, incy: BlasLong) void {
            const p = util.at(F, y, j * incy);
            p.* = @mulAdd(F, s, alpha, p.*);
        }

        /// The sums of `K` columns `ld` apart over a unit-stride `x` of `m`,
        /// as ZA has them: each lane a fused chain, the last vector zero
        /// past `m`, and every lane plus zero where the rows stop short of a
        /// whole group.
        inline fn columns(comptime K: usize, m: usize, a: [*]const F, ld: usize, x: [*]const F) [K]F {
            var acc: [K]V = @splat(@splat(0));
            var i: usize = 0;
            while (i + vl <= m) : (i += vl) {
                const xv: V = x[i..][0..vl].*;
                inline for (0..K) |q| acc[q] = @mulAdd(V, a[q * ld + i ..][0..vl].*, xv, acc[q]);
            }
            if (i < m) {
                var xa: [vl]F = @splat(0);
                for (i..m) |r| xa[r - i] = x[r];
                const xv: V = xa;
                inline for (0..K) |q| {
                    var aa: [vl]F = @splat(0);
                    for (i..m) |r| aa[r - i] = a[q * ld + r];
                    acc[q] = @mulAdd(V, aa, xv, acc[q]);
                }
                i += vl;
            }
            if (i % gl != 0) inline for (0..K) |q| {
                acc[q] += @splat(0);
            };
            var s: [K]F = undefined;
            inline for (0..K) |q| s[q] = tree(acc[q]);
            return s;
        }

        /// `gvt_reduce` on one column's lanes `l`: `f32`'s
        /// `((0 + S0) + S8) + ((0 + S4) + S12)`, `f64`'s `(0 + S0) + S4`,
        /// `Sk` being `(l[k] + l[k+1]) + (l[k+2] + l[k+3])`.
        fn tree(l: V) F {
            const S = struct {
                fn four(v: V, comptime k: usize) F {
                    return (v[k] + v[k + 1]) + (v[k + 2] + v[k + 3]);
                }
            };
            const zero: F = 0;
            if (vl == 8) return (zero + S.four(l, 0)) + S.four(l, 4);
            return ((zero + S.four(l, 0)) + S.four(l, 8)) + ((zero + S.four(l, 4)) + S.four(l, 12));
        }

        const Bits = if (F == f32) u32 else u64;

        /// The `asm`'s operands, read from memory: `n` a multiple of 16,
        /// `lda` in bytes.
        const Args = extern struct { m: u64, n: u64, a: u64, lda: u64, x: u64, y: u64, alpha: u64 };

        const es = if (F == f32) "s" else "d";
        const ld1 = if (F == f32) "ld1w" else "ld1d";
        const st1 = if (F == f32) "st1w" else "st1d";
        const sh = if (F == f32) 2 else 3;

        /// `gvt_chunk` for slice `s`: four columns (`x11` on, `x4` apart)
        /// of the rows from `x10`, strided so each `fmla` takes one row
        /// vector of all four; ZA row `s + 16 k` sums column `4 s + k`.
        fn chunk(comptime s: usize) []const u8 {
            comptime {
                var t: []const u8 = "add x12, x11, x4\nadd x13, x12, x4\nadd x14, x13, x4\n";
                const ptrs = [_][]const u8{ "x11", "x12", "x13", "x14" };
                for (ptrs, 0..) |p, c| t = t ++ line("{s} {{z{d}.{s}, z{d}.{s}, z{d}.{s}, z{d}.{s}}}, pn8/z, [{s}, x10, lsl #{d}]", .{ ld1, 16 + c, es, 20 + c, es, 24 + c, es, 28 + c, es, p, sh });
                t = t ++ "add x11, x14, x4\n";
                for (0..4) |r| t = t ++ line("fmla za.{s}[w8, {d}, vgx4], {{z{d}.{s}-z{d}.{s}}}, z{d}.{s}", .{ es, s, 16 + 4 * r, es, 19 + 4 * r, es, r, es });
                return t;
            }
        }

        /// `(z<a> + z<a+1>) + (z<a+2> + z<a+3>)` into `z<d>`, then `z<d> :=
        /// z<acc> + z<d>`.
        fn sum4(comptime a: usize, comptime d: usize, comptime acc: usize) []const u8 {
            return line("fadd z1.{s}, z{d}.{s}, z{d}.{s}\nfadd z2.{s}, z{d}.{s}, z{d}.{s}\nfadd z1.{s}, z1.{s}, z2.{s}\nfadd z{d}.{s}, z{d}.{s}, z1.{s}", .{ es, a, es, a + 1, es, es, a + 2, es, a + 3, es, es, es, es, d, es, acc, es, es });
        }

        /// `y[at..]` plus `z<t>` times `alpha` (`x7`).
        fn yUpdate(comptime t: usize, comptime at: usize) []const u8 {
            return line("dup z1.{s}, {s}7\n{s} {{z2.{s}}}, p0/z, [x6, #{d}, mul vl]\nfmla z2.{s}, p0/m, z{d}.{s}, z1.{s}\n{s} {{z2.{s}}}, p0, [x6, #{d}, mul vl]", .{ es, if (F == f32) "w" else "x", ld1, es, at, es, t, es, es, st1, es, at });
        }

        /// `gvt_reduce`: the four slices out, into a tile's rows, out again
        /// as its columns (lane `l` of every column), summed in the tree.
        const reduce = blk: {
            @setEvalBranchQuota(100_000);
            // the tile's slices 0, 4, 8 and 12, past the chunks' use of `x12` to `x14`
            var t: []const u8 = "mov w12, #0\nmov w13, #4\nmov w14, #8\nmov w15, #12\n";
            for (0..4) |s| t = t ++ line("mova {{z{d}.d-z{d}.d}}, za.d[w8, {d}, vgx4]", .{ 4 * s, 4 * s + 3, s });
            if (F == f32) {
                for (0..4) |s| t = t ++ line("mova za0h.s[w{d}, 0:3], {{z{d}.s-z{d}.s}}", .{ 12 + s, 4 * s, 4 * s + 3 });
                for (0..4) |s| t = t ++ line("mova {{z{d}.s-z{d}.s}}, za0v.s[w{d}, 0:3]", .{ 16 + 4 * s, 19 + 4 * s, 12 + s });
                t = t ++ "dup z0.s, #0\n" ++ sum4(16, 4, 0) ++ sum4(20, 5, 0) ++ sum4(24, 4, 4) ++ sum4(28, 5, 5) ++ "fadd z4.s, z4.s, z5.s\n" ++ yUpdate(4, 0);
            } else {
                for (0..4) |s| t = t ++ line("mova za{d}h.d[w{d}, 0:3], {{z{d}.d-z{d}.d}}", .{ s / 2, 12 + s % 2, 4 * s, 4 * s + 3 });
                for (0..4) |s| t = t ++ line("mova {{z{d}.d-z{d}.d}}, za{d}v.d[w{d}, 0:3]", .{ 16 + 4 * s, 19 + 4 * s, s / 2, 12 + s % 2 });
                t = t ++ "dup z0.d, #0\n" ++ sum4(16, 4, 0) ++ sum4(20, 4, 4) ++ sum4(24, 5, 0) ++ sum4(28, 5, 5) ++ yUpdate(4, 0) ++ yUpdate(5, 1);
            }
            break :blk t;
        };

        /// `gvt_sme2`. Registers: `x1` the rows, `x2` the columns left, `x3`
        /// the block's `A`, `x4` `lda`, `x5` `x`, `x6` the block's `y`, `x7`
        /// `alpha`, `x10` the chunk's first row; `w8` stays 0.
        const text = blk: {
            @setEvalBranchQuota(1_000_000);
            var t: []const u8 = ".arch_extension sme2\n.arch_extension sme-f64f64\n" ++ line("ldp x1, x2, [x0, #0]\nldp x3, x4, [x0, #16]\nldp x5, x6, [x0, #32]\nldr x7, [x0, #48]", .{}) ++ streaming.enter;
            t = t ++ line("ptrue p0.{s}\nmov w8, #0", .{es});
            t = t ++ "50:\ncbz x2, 90f\nzero {za}\nmov x10, #0\n";
            t = t ++ line("51:\ncmp x10, x1\nb.ge 52f\nwhilelt pn8.{s}, x10, x1, vlx4\n{s} {{z0.{s}-z3.{s}}}, pn8/z, [x5, x10, lsl #{d}]\nmov x11, x3", .{ es, ld1, es, es, sh });
            for (0..4) |s| t = t ++ chunk(s);
            t = t ++ line("add x10, x10, #{d}\nb 51b\n52:", .{gl});
            t = t ++ reduce;
            t = t ++ line("add x3, x3, x4, lsl #4\nadd x6, x6, #{d}\nsub x2, x2, #16\nb 50b\n90:\nsmstop", .{16 * @sizeOf(F)});
            break :blk t;
        };
    };
}
