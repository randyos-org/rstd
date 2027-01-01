//! pffft's vector macro layer (`src/simd/pf_float.h`, `pf_sse1_float.h`,
//! `pf_neon_float.h`, `pf_scalar_float.h`'s 4xScalar mode and
//! `pf_fma_x86.h`; marton78/pffft efc1dd2d, UCAR and BSD-3, LICENSE) as
//! `@Vector(lanes, f32)` code. SSE on x86, NEON on arm and aarch64, the
//! 4xScalar mode elsewhere, all 4 lanes; with AVX, 8 lanes too (N35), for
//! the sizes the 8-lane steps take (`finalize8.zig`). `f64` as
//! `pffft_double.c` builds it (`pf_double.h`: `pf_avx_double.h`,
//! `pf_sse2_double.h`, `pf_neon_double.h`), 4 lanes everywhere (#151).

const std = @import("std");
const sysinfo = @import("builtin");
const vector = @import("../../../linalg/vector.zig");
const matrix = @import("../../../linalg/matrix/__root__.zig");

const cpu = sysinfo.cpu;
const file = @This();

/// Whether pffft's `VMADD` and `VMSUB` fuse here for `T`: `f32` with SSE
/// and FMA3 (`PFFFT_X86_HAVE_FMA`), NEON on aarch64, NEON with VFPv4 on
/// arm (`__ARM_FEATURE_FMA`); `f64` (`pf_double.h`) with AVX and FMA3,
/// NEON on aarch64 (SSE2's and arm's have none); never in the scalar modes.
pub fn fused(comptime T: type) bool {
    const x86 = std.Target.x86.featureSetHas;
    return switch (cpu.arch) {
        .x86, .x86_64 => x86(cpu.features, if (T == f32) .sse else .avx) and x86(cpu.features, .fma),
        .aarch64, .aarch64_be => std.Target.aarch64.featureSetHas(cpu.features, .neon),
        .arm, .armeb, .thumb, .thumbeb => T == f32 and std.Target.arm.featureSetHas(cpu.features, .neon) and std.Target.arm.featureSetHas(cpu.features, .vfp4d16sp),
        else => false,
    };
}

/// Whether the 8-lane kernels serve: AVX's 256-bit registers.
pub const wide = switch (cpu.arch) {
    .x86, .x86_64 => std.Target.x86.featureSetHas(cpu.features, .avx),
    else => false,
};

/// pffft's `M_PI`, `M_SQRT2` and `M_SQRT1_2`.
pub const m_pi = 3.14159265358979323846;
pub const m_sqrt2 = 1.41421356237309504880;
pub const m_sqrt1_2 = 0.707106781186547524400844362104849039;

/// A C double literal as `T`, `(float)x` for `f32`: rounded twice, as pffft's.
pub fn lit(comptime T: type, comptime x: comptime_float) T {
    return @floatCast(@as(f64, x));
}

/// The macros over `lanes`-wide vectors of `T` (`f32`, or `f64` from
/// `pf_double.h`, 4 lanes).
pub fn For(comptime T: type, comptime lanes: comptime_int) type {
    return struct {
        pub const n = lanes;
        pub const V = @Vector(lanes, T);
        /// pffft's `v4sf *`: callers' slices hold only `T`'s alignment.
        pub const Ptr = [*]align(@alignOf(T)) V;
        pub const ConstPtr = [*]align(@alignOf(T)) const V;
        const fma = fused(T);

        pub inline fn lit(comptime x: comptime_float) T {
            return file.lit(T, x);
        }
        pub const m_pi = file.m_pi;
        pub const m_sqrt2 = file.m_sqrt2;
        pub const m_sqrt1_2 = file.m_sqrt1_2;

        /// `LD_PS1`.
        pub inline fn ld(f: T) V {
            return @splat(f);
        }

        /// `VMADD(a, b, c)`: `a b + c`.
        pub inline fn madd(a: V, b: V, c: V) V {
            return if (fma) @mulAdd(V, a, b, c) else a * b + c;
        }

        /// `VMSUB(a, b, c)`: `c - a b` (`_mm_fnmadd_ps`, `vfmsq_f32`).
        pub inline fn msub(a: V, b: V, c: V) V {
            return if (fma) @mulAdd(V, -a, b, c) else c - a * b;
        }

        /// `SVMUL`.
        pub inline fn smul(f: T, v: V) V {
            return ld(f) * v;
        }

        /// `SVMADD`.
        pub inline fn smadd(f: T, v: V, c: V) V {
            return madd(ld(f), v, c);
        }

        /// `SVMSUB`.
        pub inline fn smsub(f: T, v: V, c: V) V {
            return msub(ld(f), v, c);
        }

        /// `VCPLXMUL`: `(ar, ai) *= (br, bi)`.
        pub inline fn cplxMul(ar: *V, ai: *V, br: V, bi: V) void {
            const tmp = ar.* * bi;
            ar.* = msub(ai.*, bi, ar.* * br);
            ai.* = madd(ai.*, br, tmp);
        }

        /// `VCPLXMULCONJ`: `(ar, ai) *= conj(br, bi)`.
        pub inline fn cplxMulConj(ar: *V, ai: *V, br: V, bi: V) void {
            const tmp = ai.* * bi;
            ai.* = msub(ar.*, bi, ai.* * br);
            ar.* = madd(ar.*, br, tmp);
        }

        /// `INTERLEAVE2`.
        pub inline fn interleave2(a: V, b: V) [2]V {
            return vector.interleave(a, b);
        }

        /// `UNINTERLEAVE2`.
        pub inline fn uninterleave2(a: V, b: V) [2]V {
            return vector.uninterleave(a, b);
        }

        /// `VSWAPHL`.
        pub inline fn swapHL(a: V, b: V) V {
            return vector.swapHalves(a, b);
        }

        /// `VTRANSPOSE4`, and its `lanes`-square kin, in place.
        pub inline fn transpose(x: *[lanes]V) void {
            x.* = matrix.transposeVecs(lanes, T, x.*);
        }

        /// `VTRANSPOSE4`, in place.
        pub inline fn transpose4(x0: *V, x1: *V, x2: *V, x3: *V) void {
            comptime std.debug.assert(lanes == 4);
            var t: [4]V = .{ x0.*, x1.*, x2.*, x3.* };
            transpose(&t);
            x0.* = t[0];
            x1.* = t[1];
            x2.* = t[2];
            x3.* = t[3];
        }

        /// The floats behind `p`, for pffft's `v4sf_union` lane accesses.
        pub inline fn floats(p: Ptr) [*]T {
            return @ptrCast(p);
        }

        pub inline fn constFloats(p: ConstPtr) [*]const T {
            return @ptrCast(p);
        }
    };
}
