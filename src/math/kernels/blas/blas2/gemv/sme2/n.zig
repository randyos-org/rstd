//! `vortexm4`'s `sgemv_n` and `dgemv_n`: OpenBLAS `kernel/arm64/gemv_n_sme2.c`
//! and `sme2_gemv.h` (`v0.3.34-794-gdbf2c24c9`, BSD-3-Clause, the OpenBLAS
//! Project). From `GVN_SME2_MINM` rows and `GVN_SME2_MIN` products, where the
//! CPU runs SME2, blocks of `y` sit in ZA and take every column in turn
//! (`gvn_sme2`), one `asm` block a call; below, `vector.zig`'s `gemv_n`.
//! Both make each `y_i` one fused chain over the columns in order, from
//! `alpha x_j` rounded first, so the path, and so the worker count, never
//! changes the bits; upstream's NEON paths sum a row tail's four columns
//! apart (`gvn_neon`, `sgemv_n_neon.c`), which would (issue #588). A call
//! between a routine's own vector work (`dummy` `chunk.zig`'s `between`) takes
//! `vector.zig`'s too (issue #1467).

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const vector = @import("../../../vector/__root__.zig");
const gemv_chunk = @import("../chunk.zig");
const detect = @import("../../../blas3/gemm/sme2/detect.zig");
const job = @import("../../../blas3/gemm/sme2/job.zig");
const streaming = @import("../../../blas3/gemm/sme2/streaming.zig");

const BlasLong = types.BlasLong;
const line = streaming.line;

/// The smallest `m * n` and `m` for the SME2 path (`GVN_SME2_MIN`,
/// `GVN_SME2_MINM`), the streaming mode switch included.
const min_work = 1024;
const min_rows = 16;

pub fn GemvN(comptime F: type) type {
    const vl = job.Shape(F).vl;
    // rows of one vg1x4 group of ZA (`GV_GL`) and of a block of 16 (`GV_G`)
    const gl = 4 * vl;
    const block = 16 * gl;
    // columns of one 128-bit quad of `x` (`GVN_NQ`)
    const nq = 16 / @sizeOf(F);
    return struct {
        pub fn call(m: BlasLong, n: BlasLong, dummy: BlasLong, alpha: F, a: [*]F, lda: BlasLong, x: [*]F, incx: BlasLong, y: [*]F, incy: BlasLong, buffer: [*]F) callconv(.c) i32 {
            if (m < 1 or n < 1 or alpha == 0) return 0;
            if (dummy == gemv_chunk.between or m < min_rows or m * n < min_work or !detect.usable()) return vector.Real(F, 4).gemv_n(m, n, dummy, alpha, a, lda, x, incx, y, incy, buffer);
            const mu: usize = @intCast(m);
            const nu: usize = @intCast(n);
            var buf = buffer;
            var xx = x;
            if (incx != 1) {
                xx = buf;
                util.gather(F, nu, x, incx, xx);
                buf += nu;
            }
            var yy = y;
            if (incy != 1) {
                yy = buf;
                util.gather(F, mu, y, incy, yy);
            }
            const args: Args = .{ .m = mu, .n = nu, .a = @intFromPtr(a), .lda = @as(usize, @intCast(lda)) * @sizeOf(F), .x = @intFromPtr(xx), .y = @intFromPtr(yy), .alpha = @as(Bits, @bitCast(alpha)) };
            asm volatile (text
                :
                : [args] "{x0}" (&args),
                : streaming.clobbers);
            if (incy != 1) util.scatter(F, mu, yy, y, incy);
            return 0;
        }

        const Bits = if (F == f32) u32 else u64;

        /// The `asm`'s operands, read from memory: `lda` in bytes.
        const Args = extern struct { m: u64, n: u64, a: u64, lda: u64, x: u64, y: u64, alpha: u64 };

        const es = if (F == f32) "s" else "d";
        const ld1 = if (F == f32) "ld1w" else "ld1d";
        const st1 = if (F == f32) "st1w" else "st1d";
        const sh = if (F == f32) 2 else 3;
        const log_gl = if (F == f32) 6 else 5;

        /// `y`'s ZA groups `w8` (`x16` its first row) from `0` to the last,
        /// `x11`, which takes `pn9`; `body` is one group's code, run with
        /// `pn8` (whole) or `pn9`.
        fn groups(comptime label: usize, comptime body: fn (comptime []const u8) []const u8) []const u8 {
            return line("mov w8, #0\nmov x16, #0\n{d}:\ncmp x8, x11\nb.ge {d}f", .{ label, label + 1 }) ++ body("pn8") ++
                line("add w8, w8, #1\nadd x16, x16, #{d}\nb {d}b\n{d}:", .{ gl, label, label + 1 }) ++ body("pn9");
        }

        fn yIn(comptime pn: []const u8) []const u8 {
            return line("{s} {{z4.{s}-z7.{s}}}, {s}/z, [x6, x16, lsl #{d}]\nmova za.d[w8, 0, vgx4], {{z4.d-z7.d}}", .{ ld1, es, es, pn, sh });
        }

        fn yOut(comptime pn: []const u8) []const u8 {
            return line("mova {{z4.d-z7.d}}, za.d[w8, 0, vgx4]\n{s} {{z4.{s}-z7.{s}}}, {s}, [x6, x16, lsl #{d}]", .{ st1, es, es, pn, sh });
        }

        /// The column pointers of a quad: `x12`, `x14`, `x15`, `x19`.
        const cols = [_][]const u8{ "x12", "x14", "x15", "x19" };

        /// `nq` columns (`z0`'s lanes) into one group (`GVN_LANES`), in order.
        fn quad(comptime pn: []const u8) []const u8 {
            comptime {
                var t: []const u8 = "";
                for (0..nq) |c| t = t ++ line("{s} {{z{d}.{s}-z{d}.{s}}}, {s}/z, [{s}, x16, lsl #{d}]", .{ ld1, 4 + 4 * c, es, 7 + 4 * c, es, pn, cols[c], sh });
                for (0..nq) |c| t = t ++ line("fmla za.{s}[w8, 0, vgx4], {{z{d}.{s}-z{d}.{s}}}, z0.{s}[{d}]", .{ es, 4 + 4 * c, es, 7 + 4 * c, es, es, c });
                return t;
            }
        }

        fn single(comptime pn: []const u8) []const u8 {
            return line("{s} {{z4.{s}-z7.{s}}}, {s}/z, [x12, x16, lsl #{d}]\nfmla za.{s}[w8, 0, vgx4], {{z4.{s}-z7.{s}}}, z0.{s}[0]", .{ ld1, es, es, pn, sh, es, es, es, es });
        }

        /// `gvn_sme2`. Registers: `x1` the rows left, `x2` the columns, `x3`
        /// the block's `A`, `x4` `lda`, `x5` `x`, `x6` the block's `y`, `x9`
        /// its rows, `x11` its last group, `x12` the column, `x13` the
        /// columns left, `x17` their `x`; `z31` `alpha`, `z0` `alpha x_j`.
        const text = blk: {
            @setEvalBranchQuota(1_000_000);
            var t: []const u8 = ".arch_extension sme2\n.arch_extension sme-f64f64\n" ++ line("ldp x1, x2, [x0, #0]\nldp x3, x4, [x0, #16]\nldp x5, x6, [x0, #32]\nldr x7, [x0, #48]", .{}) ++ streaming.enter;
            t = t ++ line("ptrue p0.{s}\nptrue pn8.{s}\ndup z31.{s}, {s}7", .{ es, es, es, if (F == f32) "w" else "x" });
            // a block of rows: its last group's predicate, `y` into ZA
            t = t ++ line("10:\ncmp x1, #0\nb.le 90f\nmov x9, #{d}\ncmp x1, x9\ncsel x9, x1, x9, lt", .{block});
            t = t ++ line("sub x11, x9, #1\nlsr x11, x11, #{d}\nlsl x10, x11, #{d}\nwhilelt pn9.{s}, x10, x9, vlx4", .{ log_gl, log_gl, es });
            t = t ++ groups(11, yIn);
            // the columns, a quad of `x` at a time, `alpha` on each
            t = t ++ "mov x12, x3\nmov x17, x5\nmov x13, x2\n";
            t = t ++ line("20:\ncmp x13, #{d}\nb.lt 30f\nld1rq{s} {{z0.{s}}}, p0/z, [x17]\nfmul z0.{s}, z0.{s}, z31.{s}", .{ nq, if (F == f32) "w" else "d", es, es, es, es });
            t = t ++ "add x14, x12, x4\n";
            if (nq == 4) t = t ++ "add x15, x14, x4\nadd x19, x15, x4\n";
            t = t ++ groups(21, quad);
            t = t ++ line("add x12, {s}, x4\nadd x17, x17, #16\nsub x13, x13, #{d}\nb 20b", .{ cols[nq - 1], nq });
            // the last columns one at a time
            t = t ++ line("30:\ncbz x13, 40f\nld1r{s} {{z0.{s}}}, p0/z, [x17]\nfmul z0.{s}, z0.{s}, z31.{s}", .{ if (F == f32) "w" else "d", es, es, es, es });
            t = t ++ groups(31, single);
            t = t ++ line("add x12, x12, x4\nadd x17, x17, #{d}\nsub x13, x13, #1\nb 30b", .{@sizeOf(F)});
            // `y` out, the next block
            t = t ++ "40:\n" ++ groups(41, yOut);
            t = t ++ line("add x3, x3, x9, lsl #{d}\nadd x6, x6, x9, lsl #{d}\nsub x1, x1, x9\nb 10b\n90:\nsmstop", .{ sh, sh });
            break :blk t;
        };
    };
}
