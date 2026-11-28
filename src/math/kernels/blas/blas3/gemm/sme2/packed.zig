//! `vortexm4`'s SME2 packed real gemm kernel (`[SD]GEMMKERNEL`): OpenBLAS
//! `kernel/arm64/gemm_kernel_sme2.c` over `sme2_gemm_packed.h`
//! (`v0.3.34-794-gdbf2c24c9`, BSD-3-Clause, the OpenBLAS Project), on the
//! 64-row tile (issue #586). `A` comes in panels of 64 rows, `B` in panels of
//! a streaming vector's columns, each narrower panel past them a power of two
//! (`kernel.panelWidth`), every panel as `p[l * width + i]`: the generic
//! copies' layout, so the `trmm` and `trsm` kernels on this tile reach it
//! through their updates (`kernel.sideKernel`) and keep their own diagonal
//! blocks. Each block of `C` is one `asm` run in streaming mode.

const std = @import("std");
const gk = @import("../kernel.zig");
const job = @import("job.zig");

/// The tile of `F` (`f32`, `f64`): `param.h`'s `VORTEXM4 && __clang__`
/// unrolls, 64 x 16 and 64 x 8, as `nt` streaming vectors by one.
pub fn geometry(comptime F: type) gk.Geometry {
    const S = job.Shape(F);
    return .{ .vl = S.vl, .mv = S.nt, .nr = S.vl, .sme2 = true };
}

/// How a block's `C` comes in (`cm` of `S2P_DEF`): `C += A B`, `C -= A B`,
/// `C += alpha A B`.
const Mode = enum { add, sub, scaled };

/// One block, read by the `asm` from memory: depth `kb`, the `A` panel at
/// `a` (`wm` rows), the `B` panel at `b` (`wn` columns), `C` at `c` with
/// column stride `ldc` bytes, `alpha`'s bits.
const Args = extern struct {
    kb: u64,
    a: u64,
    wm: u64,
    b: u64,
    wn: u64,
    c: u64,
    ldc: u64,
    alpha: u64,
};

/// The kernel of `F` (`f32`, `f64`).
pub fn Packed(comptime F: type) type {
    const S = job.Shape(F);
    const vl = S.vl;
    const nt = S.nt;
    const Bits = if (F == f32) u32 else u64;
    return struct {
        pub const unroll_m: usize = S.nr;
        pub const unroll_n: usize = vl;

        /// `C += alpha A B`, `A` packed `m x k`, `B` packed `k x n`
        /// (`s2p_drive`); each element one fused chain over the depth.
        pub fn gemm(m: usize, n: usize, k: usize, alpha: F, sa: [*]const F, sb: [*]const F, c: [*]F, ldc: usize) void {
            if (k == 0) return;
            const mode: Mode = if (alpha == 1) .add else if (alpha == -1) .sub else .scaled;
            var args: Args = .{ .kb = k, .a = 0, .wm = 0, .b = 0, .wn = 0, .c = 0, .ldc = ldc * @sizeOf(F), .alpha = @as(Bits, @bitCast(alpha)) };
            var jb: usize = 0;
            while (jb < n) {
                const wn = gk.panelWidth(n - jb, vl);
                var ib: usize = 0;
                while (ib < m) {
                    const wm = gk.panelWidth(m - ib, unroll_m);
                    args.a = @intFromPtr(sa + ib * k);
                    args.wm = wm;
                    args.b = @intFromPtr(sb + jb * k);
                    args.wn = wn;
                    args.c = @intFromPtr(c + ib + jb * ldc);
                    switch (mode) {
                        inline else => |md| switch ((wm + vl - 1) / vl) {
                            inline 1...nt => |tn| if (wn == vl) block(tn, md, true, &args) else block(tn, md, false, &args),
                            else => unreachable,
                        },
                    }
                    ib += wm;
                }
                jb += wn;
            }
        }

        /// One block of `tn` tiles (`s2p_blk`); `full`: `B`'s panel is a
        /// whole vector wide (`BFULL`).
        fn block(comptime tn: usize, comptime mode: Mode, comptime full: bool, args: *const Args) void {
            asm volatile (text(tn, mode, full)
                :
                : [args] "{x0}" (args),
                : .{ .x1 = true, .x2 = true, .x3 = true, .x4 = true, .x5 = true, .x6 = true, .x7 = true, .x8 = true, .x9 = true, .x10 = true, .x11 = true, .x12 = true, .x13 = true, .x14 = true, .x15 = true, .z0 = true, .z1 = true, .z2 = true, .z3 = true, .z4 = true, .z5 = true, .z6 = true, .z7 = true, .z8 = true, .z9 = true, .z10 = true, .z11 = true, .z12 = true, .z13 = true, .z14 = true, .z15 = true, .z16 = true, .z17 = true, .z18 = true, .z19 = true, .z20 = true, .z21 = true, .z22 = true, .z23 = true, .z24 = true, .z25 = true, .z26 = true, .z27 = true, .z28 = true, .z29 = true, .z30 = true, .z31 = true, .d8 = true, .d9 = true, .d10 = true, .d11 = true, .d12 = true, .d13 = true, .d14 = true, .d15 = true, .p0 = true, .p1 = true, .p2 = true, .p3 = true, .p4 = true, .p5 = true, .p6 = true, .p7 = true, .p8 = true, .p9 = true, .p10 = true, .p11 = true, .p12 = true, .p13 = true, .p14 = true, .p15 = true, .ffr = true, .nzcv = true, .fpsr = true, .memory = true });
        }

        const es = if (F == f32) "s" else "d";
        const ld1 = if (F == f32) "ld1w" else "ld1d";
        const st1 = if (F == f32) "st1w" else "st1d";
        const shift = if (F == f32) 2 else 3;

        fn line(comptime fmt: []const u8, a: anytype) []const u8 {
            return std.fmt.comptimePrint(fmt ++ "\n", a);
        }

        /// Tile `q`'s rows: all lanes (`p0`) but the last tile's (`p1`).
        fn pred(comptime tn: usize, comptime q: usize) usize {
            return if (q + 1 == tn) 1 else 0;
        }

        /// The `asm` of `block`. Registers: `x1` the depth left, `x2` `A`,
        /// `x3` its rows, `x4` `B`, `x5` its columns, `x6` `C`, `x7` `ldc`,
        /// `x10` the column of `C`, `w12` the ZA slice; `p2` `B`'s lanes;
        /// `z16` to `z19` `B`, `z20` and up `A`, `z31` `alpha`. ZA's slice `j`
        /// holds column `j` of `C`, tile `q` its rows `q * vl` on.
        fn text(comptime tn: usize, comptime mode: Mode, comptime full: bool) []const u8 {
            comptime {
                @setEvalBranchQuota(100_000);
                var t: []const u8 = ".arch_extension sme2\n.arch_extension sme-f64f64\n";
                t = t ++ "ldp x1, x2, [x0, #0]\nldp x3, x4, [x0, #16]\nldp x5, x6, [x0, #32]\nldp x7, x8, [x0, #48]\n";
                t = t ++ za_enter;
                t = t ++ line("ptrue p0.{s}", .{es}) ++ line("ptrue pn8.{s}", .{es}) ++ line("mov x9, #{d}", .{(tn - 1) * vl}) ++ line("whilelt p1.{s}, x9, x3", .{es}) ++
                    line("whilelt p2.{s}, xzr, x5", .{es}) ++ line("dup z31.{s}, {s}8", .{ es, if (F == f32) "w" else "x" });
                // `C` in (`s2_c_load`), or zero
                if (mode == .add or mode == .sub) {
                    t = t ++ "mov w12, #0\nmov x10, x6\n1:\n";
                    for (0..tn) |q| t = t ++ line("{s} {{z{d}.{s}}}, p{d}/z, [x10, #{d}, mul vl]", .{ ld1, q, es, pred(tn, q), q });
                    for (0..tn) |q| t = t ++ line("mova za{d}h.{s}[w12, 0], p0/m, z{d}.{s}", .{ q, es, q, es });
                    t = t ++ "add x10, x10, x7\nadd w12, w12, #1\ncmp x12, x5\nb.lt 1b\n";
                } else t = t ++ "zero {za}\n";
                const op = if (mode == .sub) "fmops" else "fmopa";
                // four steps of a whole `B` panel at once (`s2p_mac`'s `BFULL` loop)
                if (full) {
                    t = t ++ "5:\ncmp x1, #4\nb.lt 6f\n" ++ line("{s} {{z16.{s}-z19.{s}}}, pn8/z, [x4]", .{ ld1, es, es }) ++ "addvl x4, x4, #4\n";
                    for (0..4) |u| {
                        for (0..tn) |q| t = t ++ line("{s} {{z{d}.{s}}}, p{d}/z, [x2, #{d}, mul vl]", .{ ld1, 20 + q, es, pred(tn, q), q });
                        t = t ++ line("add x2, x2, x3, lsl #{d}", .{shift});
                        for (0..tn) |q| t = t ++ line("{s} za{d}.{s}, p0/m, p0/m, z{d}.{s}, z{d}.{s}", .{ op, q, es, 16 + u, es, 20 + q, es });
                    }
                    t = t ++ "sub x1, x1, #4\nb 5b\n6:\n";
                }
                // a step: `B`'s row as ZA's rows, `A`'s column as its columns
                t = t ++ "cbz x1, 3f\n2:\n" ++ line("{s} {{z16.{s}}}, p2/z, [x4]", .{ ld1, es }) ++ line("add x4, x4, x5, lsl #{d}", .{shift});
                for (0..tn) |q| t = t ++ line("{s} {{z{d}.{s}}}, p{d}/z, [x2, #{d}, mul vl]", .{ ld1, 20 + q, es, pred(tn, q), q });
                t = t ++ line("add x2, x2, x3, lsl #{d}", .{shift});
                for (0..tn) |q| t = t ++ line("{s} za{d}.{s}, p0/m, p0/m, z16.{s}, z{d}.{s}", .{ op, q, es, es, 20 + q, es });
                t = t ++ "subs x1, x1, #1\nb.ne 2b\n3:\n";
                // `C` out (`s2_c_store`, `s2_c_store_alpha`)
                t = t ++ "mov w12, #0\nmov x10, x6\n4:\n";
                for (0..tn) |q| t = t ++ line("mova z{d}.{s}, p0/m, za{d}h.{s}[w12, 0]", .{ q, es, q, es });
                for (0..tn) |q| {
                    const p = pred(tn, q);
                    // the register stored: the tile's, or `C` plus it times `alpha`
                    var r = q;
                    if (mode == .scaled) {
                        r = 8 + q;
                        t = t ++ line("{s} {{z{d}.{s}}}, p{d}/z, [x10, #{d}, mul vl]", .{ ld1, r, es, p, q }) ++ line("fmla z{d}.{s}, p0/m, z{d}.{s}, z31.{s}", .{ r, es, q, es, es });
                    }
                    t = t ++ line("{s} {{z{d}.{s}}}, p{d}, [x10, #{d}, mul vl]", .{ st1, r, es, p, q });
                }
                t = t ++ "add x10, x10, x7\nadd w12, w12, #1\ncmp x12, x5\nb.lt 4b\nsmstop\n";
                return t;
            }
        }
    };
}

/// A caller's ZA under a lazy save goes to its buffer first (AAPCS64's SME
/// support routine `__arm_tpidr2_save`), then streaming mode with ZA on;
/// uses `x12` to `x15`.
const za_enter = "mrs x13, tpidr2_el0\ncbz x13, 91f\nldr x14, [x13]\nldrh w15, [x13, #8]\ncbz x14, 92f\nmov w12, #0\n93:\ncmp w12, w15\nb.hs 92f\nstr za[w12, 0], [x14]\naddsvl x14, x14, #1\nadd w12, w12, #1\nb 93b\n92:\nmsr tpidr2_el0, xzr\n91:\nsmstart\n";
