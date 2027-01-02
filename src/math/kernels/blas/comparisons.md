# rstd BLAS design decisions against BLIS and industry references

Date: 2026-10-22. Research only; nothing in rstd or OpenBLAS was changed.

**Implemented** (2026-10-23, `wip/semantics`): 2 (`nrm2`: `f64` sums for
`s`/`c`, Blue's for `d`/`z`), 3 (first NaN wins in the extremes, NaN from
the value routines, the `nan_lanes` quirk gone), X1 (`sdot` in `f64`, one
`nrm2` and the rule for the extremes on every core, and no zero-`alpha` return in
any `axpy` kernel) and pitfall 1 of 8 (the x86_64 alignment-peeling
reductions routed to `@Vector` kernels). `readme.md`, "One contract on every
core", has the details. Also, 10.2 and 10.3 (2026-10-23, `wip/denormals`):
no `f32` vector lanes where they flush (`util.vectorIeee`). And 10.1
(2026-10-26, `wip/l3`): `trsm` divides by the diagonal, as `trsv` does;
and the `beta` pass of 7, folded into the first depth slice. And 5 (2026-10-29,
`wip/rankskip`): the reference zero skip kept, the strided `x` of `ger` copied
once however many runs.

## Sources and versions

| Source | Where | Version |
| --- | --- | --- |
| rstd | this repository, branch `review` | `72b2efc` |
| rstd design doc | `design.md`, a draft then on branch `wip/blas-docs` | 2026-10-22, since rebased onto `review` |
| rstd arm64 `@Vector` kernels | `vector/__root__.zig`, then on branch `wip/arm64-vector` | `4407e5a`, landed on `review` as `eecfe67` |
| BLIS | <https://github.com/flame/blis> | tag `2.1`, `caf0db6be1202d9c83c79b51e75eceb96aa8b556`, 2026-06-25 |
| OpenBLAS | the checkout the kernels were converted from | `v0.3.34-794-gdbf2c24c9` |
| Reference BLAS (Reference-LAPACK) | <https://github.com/Reference-LAPACK/lapack> | last release v3.12.1 (2025-01-08); `master` as of 2026-10-22 |
| Exception-handling proposal | Demmel, Dongarra, Gates, Henry, Langou, Li, Luszczek, Pereira, Riedy, Rubio-Gonzalez, "Proposed Consistent Exception Handling for the BLAS and LAPACK", <https://arxiv.org/abs/2207.09281> (2022) | v1 |
| Intel oneMKL CNR | <https://www.intel.com/content/www/us/en/docs/onemkl/developer-guide-linux/2025-2/reproducibility-conditions.html>; `MKL_CBWR`: <https://www.intel.com/content/www/us/en/docs/onemkl/developer-guide-linux/2025-2/set-env-var-for-cond-numerical-reproducibility.html> | 2025.2 docs |

BLIS and OpenBLAS paths below are relative to their source trees, rstd paths to
`src/math/kernels/blas/` in the present layout; rstd line numbers are those of the versions named.
"Reference master" means unreleased commits on Reference-LAPACK `master`; they are not in 3.12.1.

Level-3 statements below were made against `wip/blas-docs`, whose every level-3 routine, real
and complex, has since landed on `review` (`0f0bcde`, `ada0a2e`, `078049e`).

## Summary table

| # | Decision | Verdict | Priority |
| --- | --- | --- | --- |
| 2 | Portable `nrm2` algorithm (one-pass scaled loop) | **Change**: f64 sum for `s`/`c`, Blue's algorithm for `d`/`z` | High |
| 3 | `i?amax` NaN rule (NaN only if first) | **Change**: first NaN wins (reference master, BLIS, proposal) | High |
| X1 | Per-core differences in numerical contract (`sdot` precision, `nrm2`, SVE `axpy` zero skip) | **Change**: one contract per routine, enforced above the kernels | High |
| 10 | trsm pre-inverted diagonal; ARMv7 NEON / AltiVec flush to zero in `@Vector` tiles | **Changed**: `trsm` divides; ARMv7 and AltiVec `f32` tiles scalar | Done |
| 5 | Rank updates skip zero columns (`ger`, `syr`, `her`, ...) | **Keep** the reference skip (decided 2026-10-29); the `ger` copies fixed | Done |
| 8 | Reproducibility rule | **Keep**, but close the pitfalls listed | Medium |
| 7 | Level 3: Goto/OpenBLAS driver, `level3_thread.c` protocol | **Keep driver**; BLIS-style threading and fused `beta` done; investigate a small-matrix path | Medium |
| 9 | `@Vector` kernels, unroll, accumulators, prefetch | **Keep**; C-tile prefetch and a larger Apple `KC` tried, no gain ([#126](https://github.com/randyos-org/rstd/issues/126)) | Low-medium |
| 1 | `sdot` in f64 | **Keep** (more accurate than all references by the error bound in 1; not measured), measure cost | Low |
| 6 | alpha = 0 / beta = 0 semantics, `scal` flag | **Keep** | Low |
| 4 | Zero strides | **Keep** | Low |
| 11 | Named errors instead of `xerbla` | **Keep** | Low |
| X2 | trmm sums only the triangle (no packed zeros) | **Keep**; no NaN where BLIS and OpenBLAS give one (read from their source, not run) | n/a |

---

## 1. Reductions: `sdot`, `dsdot`, summation order

**rstd.** Portable `sdot` multiplies in f64 (exact for f32 operands) and sums sequentially in
f64 (`review:blas1/dot/__root__.zig` lines 69-120, `Dot(f32, f64, f32)`). The arm64 `@Vector`
`sdot` does the same with two vector accumulators of `4 * lanes` (`wip/arm64-vector:vector/__root__.zig`,
`Real.dot`, commit `4407e5a`). `dsdot` sums in f64 and returns f64. `sdsdot` adds `alpha` after
the f64 sum, then rounds.

**OpenBLAS.** Inconsistent across kernels:

- `kernel/arm/dot.c` (the generic C): `double dot`, but the product `y[iy] * x[ix]` is computed in
  `FLOAT` (f32) before it is added, unless `DSDOT`.
- `kernel/x86_64/sdot.c:87`: `FLOAT mydot` takes the sum of the block (f32 accumulation, with f32 vector
  microkernels); only the tail and the strided loop sum in `double`.
- `kernel/arm64/dot_kernel_asimd.c:34-46`: `RETURN_TYPE` is `double` only for `DSDOT`; `sdot`
  accumulates in f32 NEON lanes.

**BLIS.** `ref_kernels/1/bli_dotv_ref.c` accumulates in `ctype` (f32 for `s`).
`kernels/zen/1/bli_dotv_zen_int10.c:77-105` keeps ten `__m256` f32 accumulators.
`dsdot`/`sdsdot` are plain scalar double loops in `frame/compat/bla_dot.c:154-211`.

**Reference.** `sdot.f` accumulates in `REAL`; `dsdot.f`/`sdsdot.f` in `DOUBLE PRECISION`
(`sdsdot` seeds the sum with `SB`, then rounds once).

**Assessment.** Accumulating `sdot` in f64 is more accurate than every reference: products are
exact and the error of the f64 sum, `n * 2^-53 * sum|x*y|`, is far below one f32 ulp of the result
unless there is heavy cancellation, so the result is close to correctly rounded. It also makes
results nearly independent of summation order, which helps the reproducibility rule. No
reference requires f32 accumulation; no caller can be hurt by extra accuracy. The cost is real
in cache: widening halves lanes and adds `fcvtl`/`cvtps2pd` work. The M6 table in
`tools/blasbench/results/results-m6.md` (`dot`, `s`, 218 GB/s at 4 KiB for `vec x4`) predates `4407e5a`,
so the f64 `sdot` is unmeasured. Out of cache it should be close to bandwidth either way
(uncertain; not measured).

The real problem is consistency (see X1): x86_64, arm (VFP), POWER and others keep the OpenBLAS
f32 `sdot`, so the accuracy of `sdot` depends on the core, by far more than "the last bits".

**Recommendation: keep** f64 accumulation, and measure it on M6 and Zen. If the in-cache cost
matters, Ogita-Rump-Oishi `Dot2` (error-free `TwoProduct` with `@mulAdd`, compensated sum)
gives similar accuracy in f32 lanes (Ogita, Rump and Oishi, "Accurate Sum and Dot Product", SIAM J.
Sci. Comput. 26(6), 1955-1988, 2005, <https://doi.org/10.1137/030601818>: Algorithm 5.3 and
`TwoProductFMA`); measure before choosing. Summation order (sequential in
the portable kernel, two vector accumulators in `@Vector`): keep; no reference prescribes an
order and none uses pairwise summation. `dsdot`/`sdsdot`: keep. Adding `alpha` after rather than
before the f64 sum differs from `sdsdot.f` only in f64 rounding; harmless.

**Follow-up (T25, 2026-10-29, `wip/vecsum`).**

- **`sum`.** `vector/__root__.zig` has a `@Vector` `sum`, real and complex: `f32` widened to `f64`
  lanes, as the portable kernel sums, and rounded once. Unit stride: float `i` of each `2 * AW`
  into lane `i % AW` of sum `i / AW % 2` (`AW` is `W`, or half of it for `f32` where two accumulators of `W` doubles would fill more than half the vector registers: T21); then the two sums lane by lane, the lanes in order,
  and the floats left in order (`Real.plainSum`). Strided: element `i` into lane `i % 4`, or by
  parts into sum `i % 2` for complex. A test checks those bits against that order written out
  (`blas1/sum/`). Its error bound, `(n / 2AW + 2AW) * 2^-53 * sum|x|`, is below that of the portable
  loop, `n * 2^-53 * sum|x|`. It serves the x86_64 `csum`/`zsum` (routed for alignment
  peeling, which had left them on the scalar loop) and the arm64 C-upstream sum slots.
  Since T192 (#545) also the x86_64 `ssum`/`dsum` on every core (`blas1/sum/x86_64/kernel.zig`:
  the upstream `kernel/arm/sum.c` there is `kernel/simd/intrin.h` vectors, not the plain loop rstd ran),
  the converted `csum` of `vortex` and `vortexm4`, and the same slots on Apple systems, where the rule
  that leaves unrouted slots to Accelerate had left `sum`, which Accelerate lacks, on the portable loop
  (`registry.unaccelerated`). Timings, and the price of the `f64` sums against `f32` lanes:
  [`results-sum.md`](../../../../tools/blasbench/results/results-sum.md).
- **Scalar fallbacks.** arm, mips, sparc and the pre-VSX POWER cores now take the `@Vector`
  kernels in the routed slots (the extremes, `nrm2`, `sdot`, `dsdot`), but `s` and `c` on the ARMv7 NEON
  cores, whose lanes flush (`registry.flushing`). Where a type has no vector unit, LLVM splits
  the vectors into scalar operations. Decided from the generated code (`-OReleaseFast`), since
  this PC was never idle enough to time (below): on SPARC v9 the portable `sdot` adds every
  product into one `faddd` chain, 7 instructions an element, the split `@Vector` one into eight
  independent chains, 3.25 an element; at a 3 to 4-cycle add latency the first is latency-bound.
  The `@max` of the extremes was a call to the libm `fmax` per key on ARMv7 VFP, SPARC, pre-VSX POWER,
  MIPS before release 6 (MSA included) and the x87, 15 a block of 16 keys; there they now
  compare and select (`hasMinMax` in `vector/util.zig`), with the same results (NaN blocks fall back to the
  portable scan). MSA also needed its own `abs` ([#197](https://github.com/randyos-org/rstd/issues/197)).
- **`f64` `sdot` cost.** The flyoff measured it against the OpenBLAS `f32` lanes, one thread: on
  Zen 3 (Windows) 64 against 218 GB/s at `n = 1024`, 75 against 131 at 8192, 27 against 32 out
  of cache; on the M6 (the rstd kernels) 96 against 158 at 1024 and 98 against 123 out of cache
  ([`results-flyoff-windows-x86_64.md`](../../../../tools/blasbench/results/results-flyoff-windows-x86_64.md),
  [`results-flyoff-macos-aarch64.md`](../../../../tools/blasbench/results/results-flyoff-macos-aarch64.md)).
  On Zen 3 the widening (`vcvtps2pd`, one a cycle) bounds it near 2 elements a cycle in cache.
  Kept: the accuracy is the contract; `Dot2` in `f32` lanes stays the option to measure.
- **Not measured.** `tools/blasbench`-style races of the portable against the `@Vector`
  kernels (`sum`, `sdot` in `f64` and `f32` lanes, `nrm2`, the extremes), native and as an x87
  build standing in for a scalar FPU, waited six hours for a window with no other build
  running on this PC and got none. To do.

**`Summation` modes (T198, [#573](https://github.com/randyos-org/rstd/issues/573)).** `sumWith`, `asumWith`, `dotWith` and `dotcWith` take one; the high-level vector and matrix API always sums `.plain`. Every mode gives the same bits at any worker count on a core: the chunks follow the size alone, and their sums fold in chunk order. Timings ([#596](https://github.com/randyos-org/rstd/issues/596)), one thread, `blas_bench compensated` at `dev` after [#584](https://github.com/randyos-org/rstd/issues/584): `.plain` / `.fast`, each as its time over that of OpenBLAS in the same run. Zen 3: Ryzen 7 7730U (core `zen`, Windows, OpenBLAS 0.3.34 x64), whose clock wanders between and within runs, so only ratios hold. i5-8500B: core `haswell`, macOS 15, the nixpkgs OpenBLAS 0.3.33. M6: core `vortexm4`, the SciPy OpenBLAS 0.3.34.481.3 wheel.

| type | n | op | Zen 3 | i5-8500B | M6 |
| --- | -: | --- | -: | -: | -: |
| f32 | 100 | `sum` | 2.82 / 1.49 | 2.55 / 1.34 | 0.74 / 0.39 |
| f32 | 1000 | `sum` | 2.36 / 0.74 | 2.88 / 0.91 | 1.69 / 0.60 |
| f32 | 1000 | `asum` | 2.18 / 0.53 | 2.40 / 1.17 | 1.57 / 0.61 |
| f32 | 1000 | `dot` | 2.62 / 1.02 | 3.27 / 0.88 | 1.57 / 0.66 |
| f32 | 10^6 | `sum` | 1.43 / 0.84 | 1.52 / 1.01 | 1.74 / 0.97 |
| f32 | 10^6 | `asum` | 1.71 / 0.75 | 1.97 / 1.03 | 2.28 / 1.00 |
| f32 | 10^6 | `dot` | 1.24 / 0.94 | 1.43 / 1.02 | 1.37 / 1.02 |
| c32 | 1000 | `sum` | 1.51 / 0.64 | 1.36 / 0.38 | 1.38 / 0.46 |
| c32 | 1000 | `asum` | 2.11 / 0.57 | 1.77 / 0.51 | 2.54 / 0.96 |
| c32 | 1000 | `dot` | 2.20 / 0.98 | 3.19 / 1.07 | 1.80 / 0.65 |
| c32 | 10^6 | `sum` | 0.99 / 0.74 | 1.24 / 0.85 | 0.84 / 0.48 |
| c32 | 10^6 | `dot` | 1.34 / 0.99 | 1.59 / 1.02 | 1.93 / 0.83 |

- **`.plain`**, the default: the sums of the kernels, `f32` in `f64` rounded once, as above, on every core: `asum`, `sum` and complex `dot` in the rstd `*_wide_k` slots since [#584](https://github.com/randyos-org/rstd/issues/584). Error near one `f32` rounding of the result unless the sum cancels heavily. Its price, from the table: 1.4 to 3.3 times the OpenBLAS time in cache (n = 1000), 2 to 4 times that of `.fast`; 0.8 to 2.3 times the OpenBLAS time in memory.
- **`.compensated`**: Neumaier's sum in `f64` for `f32` (`blas1/compensated.zig`), portable and scalar; error about one rounding of the result even under cancellation. 1.4 to 1.9 ns real, 2.4 to 5.3 complex on the i5-8500B before #584: 5 to 35 times `.plain` then, 5 to 18 times it now.
- **`.fast`**: speed over accuracy for single precision, `f32` and `Complex(f32)` added in `f32` lanes. Since [#584](https://github.com/randyos-org/rstd/issues/584), `asum`, `sum` and complex `dot` run the kernel of the core itself: the OpenBLAS one where one is converted (Haswell and Skylake-X `sasum`, the x86_64 complex `dot`, the arm64 `asum` and `sum`), else the `@Vector` kernels in `f32` lanes, so their bits may differ between cores; real `dot` stays on `blas1/fast.zig`. `fast.zig`, for real `dot`: two sums of four native vectors, products fused where an instruction does it, halved to one at the end. Portable `@Vector` code built for the target, so the same on every core of one build, not per core as the kernels are; a baseline x86_64 build (SSE2) gets four lanes and no fusing (not timed). `f64` and wider, and `f32` where its lanes flush denormals (ARMv7 NEON, AltiVec) or are those of the x87, sum as `.plain`. Error up to about `(n / 2W + 2W) * 2^-24 * sum|x|`, `W` four native vectors (`n / 4` strided): for n = 10^6 on AVX2 up to `1e-3` of `sum|x|`, where that of `.plain` is near `2^-24` of the result. Against OpenBLAS (the table): 0.38 to 1.17 of its time at n = 1000, 0.48 to 1.03 in memory, at n = 100 up to 1.49 on x86_64 and 0.39 on the M6. The rows above 1 are the per-call cost of reaching a kernel through its slot ([#594](https://github.com/randyos-org/rstd/issues/594)): the i5-8500B `asum` at n = 1000 (1.17) runs the same converted kernel as OpenBLAS, and `sum` at n <= 1000 is about 20% further from OpenBLAS than `fast.zig` was, fading by n = 10^4.

## 2. `nrm2`

**rstd.**

- Portable kernel (`review:blas1/nrm2/__root__.zig:54-95`): the classic one-pass scaled loop
  (`scale`, `ssq`, two divisions per nonzero element), in `types.Acc(F)`, which is `F` for f32
  and f64. If the result is NaN it rescans for a NaN and otherwise returns `+Inf`. So the
  *semantics* match LAPACK 3.10 (Inf for any Inf, NaN for NaN), but the *algorithm* is the
  pre-3.10 one (old `dnrm2.f`, the old LAPACK `dlassq`), not Blue's.
- arm64 `@Vector` (`wip/arm64-vector:vector/__root__.zig`, `squares`, `root`, `scaledNrm2`): plain sum of
  squares in `F`, accepted when `floatMin/eps * n <= s <= floatMax`, else the scaled loop. The
  acceptance test is sound: squares lost to underflow total at most about `n * floatMin`, which
  the lower bound keeps below `eps * s`.
- Interface: `incx == 0` gives `sqrt(n) * |x[0]|` (`blas1/interface/__root__.zig`, `nrm2`), as
  `interface/nrm2.c` does.
- Converted kernels: x86_64 keeps the OpenBLAS `nrm2_sse.S` (f32 widened to f64, unscaled) and
  `nrm2.S` (x87 f80, unscaled). POWER, Loongson, loongarch64 and SPARC fall back to the portable
  loop because their kernels mishandle Inf, NaN and denormals ([#226](https://github.com/randyos-org/rstd/issues/226)).

**Reference (LAPACK 3.10+).** `BLAS/SRC/dnrm2.f90`
(<https://github.com/Reference-LAPACK/lapack/blob/master/BLAS/SRC/dnrm2.f90>, Anderson,
"Algorithm 978: Safe Scaling in the Level 1 BLAS", ACM TOMS 44(1), 2017,
<https://doi.org/10.1145/3061665>, citing Blue, "A Portable Fortran Program to Find the Euclidean
Norm of a Vector", ACM TOMS 4(1), 15-23, 1978, <https://doi.org/10.1145/355769.355771>). One pass, three accumulators (`asml`, `amed`, `abig`) selected by thresholds
`tsml = 2^-511`, `tbig = 2^486` (double), scaled by constants `ssml = 2^537`, `sbig = 2^-538`;
no divisions in the loop. Inf lands in `abig` and gives Inf; NaN propagates; `incx = 0`
counts `x(1)` `n` times; `incx < 0` walks backwards.

**OpenBLAS.** Per-arch. x86_64 widens (`kernel/x86_64/nrm2_sse.S:72,99`, `cvtss2sd`/`cvtps2pd`;
`kernel/x86_64/KERNEL:257-274` selects it for `snrm2`, x87 `nrm2.S` for `dnrm2`). arm64
ThunderX2 `scnrm2_thunderx2t99.c` also widens with `fcvt`. The others are scaled loops, several
broken on special values ([#226](https://github.com/randyos-org/rstd/issues/226)).

**BLIS.** `frame/util/bli_util_unb_var1.c`: `normfv` calls `sumsqv_unb_var1` (lines
1049-1173), a scalar one-pass scaled loop "mimicking LAPACK's `?lassq()`", with explicit NaN and
Inf handling (NaN sticks; Inf sets `sumsq = Inf, scale = 1`). A faster variant (unscaled `dotv`,
then fall back if `FE_OVERFLOW`/`FE_INVALID` were raised) exists but is disabled under `#if 0`
(lines 312-400, GitHub issue #332). No optimized `normfv` kernel exists in `kernels/`. The BLIS
`nrm2` is therefore accurate on special values but slow.

**Assessment.** The rstd special-value semantics are right. Its portable algorithm is the weakest
of the available choices:

- Speed: two divisions per element and a data-dependent branch; unvectorizable as written. Blue's
  algorithm has no division and vectorizes with three accumulators; the plain sum is faster
  still.
- Accuracy: each step rounds a division, a square and a rescale, so the error bound is worse
  than a plain or Blue's sum (qualitative; not measured here).
- For `s` and `c` there is a strictly better option that OpenBLAS already uses on x86_64: sum the
  squares in f64, unscaled. An f32 square is exact in f64; the largest (`2^256`) and the smallest
  denormal (`2^-298`) squared are inside the f64 normal range, so no scaling is needed for any `n`
  below about `2^767`. One rounding at the end; the result is nearly correctly rounded.

**Recommendation: change.**

1. `snrm2`/`scnrm2` (portable and arm64 `@Vector`): f64 accumulation of exact squares, no
   scaling, no fallback (NaN and Inf propagate naturally: Inf squared is Inf, and two Infs give
   Inf, not NaN).
2. `dnrm2`/`dznrm2` portable: Blue's algorithm as in `dnrm2.f90`, which needs no NaN rescan.
3. Keep the arm64 fast path for `d`/`z`, with Blue's algorithm as its fallback instead of the
   scaled loop.
4. Fix the wording in `readme.md`/`design.md`: "LAPACK 3.10's" applies to the results, not the
   algorithm.

Threading note: Blue's partials are a triple (`asml`, `amed`, `abig`) and combine in chunk order
as easily as `(scale, ssq)`.

## 3. `i?amax` / `i?amin` with NaN

**rstd.** Portable (`review:blas1/extremum.zig`): start at element 0, replace on strict `>`; a
NaN is chosen only if it is first, and then is never replaced. The arm64 `@Vector` `firstMax`
copies that rule. The `?amax` *value* routines follow the same scan, so a NaN after the first
element is ignored. Several converted x86_64, POWER, loongarch64 and arm64 kernels are left as
`nan_lanes` quirks (`_test/blas1/edge/__root__.zig`), so the rule is not uniform across cores. Complex keys
`|re| + |im|` can overflow to Inf for finite elements; nothing handles that.

**Reference 3.12.1 (released).** `idamax.f` replaced on `DABS(DX(I)).GT.DMAX`: the rstd rule.

**Reference master (unreleased).**

- `izamax.f90`/`icamax.f90` rewritten for the exception-handling proposal (`50dc1bf`,
  2025-03-27): first NaN, else first Inf, stated in inline comments only. Finite elements
  whose `|re| + |im|` overflows switch the comparison to `0.25*|re| + 0.25*|im|`.
- `idamax.f`/`isamax.f` (`b358788`, 2026-09-14, merged 2026-10-18 by
  <https://github.com/Reference-LAPACK/lapack/pull/1416>): "make i?amax return the first NaN"; the
  test is now `.NOT.(DABS(DX(I)).LE.DMAX)` plus `DMAX.NE.DMAX`. It also states the contract in the
  Purpose of all four: "If the vector contains a NaN, the index of the first NaN is returned.
  Otherwise, if it contains an Inf or -Inf, the index of the first of those is returned."

**BLIS.** `ref_kernels/1/bli_amaxv_ref.c`: replace if `abs_chi1_max < abs_chi1 ||
(isnan(abs_chi1) && !isnan(abs_chi1_max))`, so the first NaN wins (the comment there says
"smaller than any previously seen", but the code selects the NaN). The Zen kernel
`kernels/zen/1/bli_amaxv_zen_int.c:70-92` implements the same rule in vector lanes. The value
form `normiv` (`frame/util/bli_util_unb_var1.c:449-486`) propagates NaN "to mimic LAPACK's
`?lange()`".

**Proposal (arXiv 2207.09281).** Real: first NaN, else first Inf, else first largest. Complex:
the overflow-safe version in its Appendix A.

**Assessment.** The rstd rule matches only the old reference and the OpenBLAS generic C. The
direction of every maintained source (reference master for all four precisions, BLIS, the
proposal) is "first NaN". It is also cheaper to make order-independent, which matters for
threading: "first NaN, else first max" combines exactly over chunks, as does the rstd rule, but it
removes the position dependence that `b358788` gives as its reason ("the index they returned
depended on where the NaN sat").

**Recommendation: change** to: first NaN; else (complex) first Inf part; else first largest key,
with the `izamax.f90` quarter scaling when a finite key overflows. Make `?amax`/`?amin` values
return NaN if any element is NaN (BLIS `normiv`, LAPACK `lange`). For `i?amin`, the mirror rule
(first NaN) is what the new docs of reference master imply for the max; `i?amin` is an OpenBLAS
extension with no reference, so choose and document. The `nan_lanes` quirk kernels would then
need replacing (the arm64 `@Vector` `i?amax` matched or beat the converted kernel on M6;
x86_64 unmeasured) or a NaN pre-check.

## 4. Zero strides (`incx`/`incy` = 0)

**rstd.**

- `axpy`: both zero gives `y[0] += n*alpha*x[0]` (in `Acc`), as `interface/axpy.c:97-98`;
  otherwise the kernels run sequentially (the converted `swap`/`rot` kernels that batched a block
  before storing were patched to go one element at a time; `design.md`, "Fixes to upstream
  sources").
- `scal`, `asum`, `i?amax`: nothing (or 0) for `incx <= 0`, as the reference.
- `nrm2`: `sqrt(n) * |x[0]|`.
- Level 2 and rank updates: `incx == 0` is `InvalidIncx`, as the reference `xerbla`.

**Reference.** Level-1 loops simply step by `incx`, so a zero input stride broadcasts `x(1)`
and a zero output stride applies `n` sequential updates to one element. `dscal`, `dasum`,
`idamax` return early for `incx <= 0`. Level 2 rejects `incx = 0`.

**BLIS.** The compatibility layer (`frame/include/bli_blas_macro_defs.h:50-75`) only flips negative
strides; zero passes through to kernels, which loop sequentially. `frame/compat/bla_scal.c` has no
`incx <= 0` guard, so BLIS `dscal` with a negative stride scales the vector and with zero
scales `x(1)` `n` times: a deviation from the reference.

**MKL** documents a zero increment on an input vector as all elements equal to `x[0]` (<https://www.intel.com/content/www/us/en/docs/onemkl/developer-reference-c/2025-2/vector-arguments-in-blas.html>).

**BLAS Technical Forum standard (2001).** Its own interface makes a zero increment illegal, on input and output vectors alike: "INCX = 0 is an illegal value" (chapter 2, section 2.5.3, p. 30, <https://www.netlib.org/blas/blast-forum/chapter2.pdf>), and the binding of each routine sets an error flag for `incx` or `incy` equal to zero (DOT, section 2.8.2, p. 38, for one). For the Legacy BLAS it defers to the reference: the C interface "must supply error checking corresponding to that provided by the reference Fortran 77 BLAS implementation" (Annex B, section B.2.9, p. 186, <https://www.netlib.org/blas/blast-forum/cinterface.pdf>), and its sections on arguments (B.2.2 to B.2.10) say nothing of increments. So for the Legacy BLAS rstd implements, the reference sequential semantics is the only definition of a zero stride on an *output* vector.

**Assessment.** rstd follows the reference sequential meaning everywhere but `axpy` with both
strides zero, where it follows the OpenBLAS closed form. That closed form rounds once instead of `n`
times and can overflow (`n*alpha*x`) where the sequential sum would too, so it is a defensible,
documented deviation.

**Recommendation: keep.** Document the `axpy` closed form as an intentional OpenBLAS deviation.
Do not copy the BLIS `scal` behavior.

## 5. Rank updates skipping zero columns

**Decided** (2026-10-29, `wip/rankskip`): keep the reference skip on every routine and core;
the `ger` cost below is gone. Below, the evidence as of that date.

**rstd.** `ger` splits `y` into runs of nonzeroes and calls the kernel once per run
(`blas2/interface.zig`, `gerImpl`); the `syr`, `her`, `spr`, `hpr` drivers skip `x(j) == 0`, the
rank-2 ones `x(j) == y(j) == 0` (`blas2/banded.zig`, `rankColumns`, `rank2Columns`), as reference
BLAS does. The skip is decided above the kernels, and no core has its own `ger` kernel (every
core runs the portable one over its `axpy`), so it is one behavior on every core; a factor that
underflows to zero still multiplies, as the reference `TEMP` does, since no `axpy` kernel
returns for a zero `alpha` (X1).

**Reference.** 3.12.1 and master (checked 2026-10-29) test `Y(JY).NE.ZERO` in `dger.f`/`zgeru.f`/
`zgerc.f`, `X(J).NE.ZERO` in `dsyr.f`, `dspr.f`, `zher.f`, `zhpr.f`, and `X(J).NE.ZERO .OR.
Y(J).NE.ZERO` in `dsyr2.f`, `dspr2.f`, `zher2.f`, `zhpr2.f`; the last change to `dger.f` is cosmetic
(`97b0bed`, "implicit none in BLAS", 2025-08). Master dropped the analogous test from the
triangular routines only: <https://github.com/Reference-LAPACK/lapack/pull/1323> (merged
2026-07-13; `6e7b86c`, `38ccf80`) covers `trmv`,
`trsv`, `tbmv`, `tbsv`, `tpmv`, `tpsv`, `trmm`, `trsm`, because the skip "short-circuits proper
NaN propagations" and "is not done consistently across variants"; it does not mention the rank
updates. `dgemm.f` never skips zero elements of `B`.

**OpenBLAS** (v0.3.34-794) differs by routine and by path:

| Routine | Serial | Threaded (`*_thread.c`) |
| --- | --- | --- |
| `ger`, `zger` | no test (`interface/ger.c`, `kernel/generic/ger.c`); skips only where the `axpy` of the core returns for a zero `alpha` (`kernel/arm/axpy.c`, `riscv64/axpy*.c`, `mips/?axpy_msa.c`, `wasm/axpy.c`, `arm64/axpy_sve.c`) | as serial |
| `syr`, `spr`, `zsyr`, `zspr` | skips `x(i) == 0` (`driver/level2/syr_k.c` and kin, and the small paths in `interface/syr.c`, `spr.c`, `zsyr.c`) | skips |
| `zher`, `zhpr` | no test (`zher_k.c`, `zhpr_k.c`) | skips (`syr_thread.c`, `spr_thread.c`) |
| rank 2, all | no test (`syr2_k.c` and kin, small paths in `interface/syr2.c`, `spr2.c`) | skips each product on its own factor (`syr2_thread.c`, `spr2_thread.c`) |

None of it is commented; the drivers date from the GotoBLAS2 import (`342bbc3`).

**BLIS** (2.1). The typed API returns for a zero `alpha` (`frame/2/bli_l2_tapi.c`), then:
`ger`, `syr` and `her` call `axpyv` per column with `alpha*y(j)` or `alpha*x(j)`, and the
reference `axpyv` (`ref_kernels/1/bli_axpyv_ref.c:57`), the Zen one (`kernels/zen/1/bli_axpyv_zen_int*.c`)
and the SiFive one return for a zero scalar, the Penryn one does not; `her`/`syr` add the diagonal term
`alpha*chi1*conj(chi1)` as a scalar, unconditionally. `syr2` and `her2` call `axpy2v`
(`her2_unf_var1`, `var4`), whose reference and SiFive kernels multiply always. So BLIS skips the
rank-1 updates by composition, kernel-dependently, and never skips rank 2.

**Proposal (arXiv 2207.09281).** "Would allow checking for alpha=0, but not checking for zeros
inside" `x` or `y` for `GER`; calls the `SYR` case a worse inconsistency, upper and lower can
differ: with `x(j) = 0` and `x(i)` infinite, `i > j`, the lower triangle stores `x(i)*x(j)` in
column `j`, which is skipped, the upper in column `i`, which is not and gets NaN.

**Assessment.** OpenBLAS and BLIS do not agree: on `ger` OpenBLAS multiplies and BLIS skips, on
`her` the OpenBLAS serial path multiplies, on rank 2 BLIS multiplies, and where either skips it is
by inheritance (the copy of the reference by Goto) or by the `alpha == 0` return of a kernel, not for a
stated reason. So the "Filling upstream gaps" rule (`design.md`) gives no direction, and rstd
keeps the reference semantics (`readme.md`, "Results follow the reference BLAS"), which T13
ties to the reference: drop the skip when it does. The arguments for dropping it (gemm
consistency, the triangle dependence, the proposal, the reasoning of #1323) stand, but the reference
has not applied them to the rank updates.

**The `ger` cost.** Each run was one kernel call, and the portable kernel (`kernel/generic/ger.c`)
copies a strided `x` into the buffer on every call. With every other `y` zero, each nonzero
column paid a copy (`m` strided reads, `m` writes) beside its `axpy` (`2m` reads, `m` writes),
so the traffic grew by about two thirds, and toward double or more for a long stride, where
every element of `x` is its own cache line. Now the interface copies a strided `x` once, before
the first run, and every run takes the copy at unit stride, so no kernel copies: one copy, as
with no zeros, plus a kernel call per run (a few dozen instructions against `m` multiply-adds
each) and a pass over `y` to find the runs. A `y` of all zeros copies nothing. Not measured.
A threaded `ger` (T01) keeps this: each thread runs the runs within its columns.

**If the reference drops the skip:** remove the run loop in `gerImpl` (one kernel call),
the `isZero` tests in `rankColumns`/`rank2Columns`, the `skip` term of the edge tests'
reference (`_test/blas2/edge/__root__.zig`, `rankRun`), and the Accelerate `ger` route for a non-finite
`x` (`apple_accel/__root__.zig`), which exists only for the skip.

## 6. NaN/Inf propagation for alpha = 0 and beta = 0; the `scal` flag

**rstd.** `gemm`/`gemv`/level 3: `beta == 0` never reads `C`/`y`; `alpha == 0` (or `k == 0`)
returns after scaling by `beta` without touching `A`/`B` (`wip/blas-docs:blas3/driver/__root__.zig:379-381`).
Public `scal` passes flag 1: a zero `alpha` turns NaN and Inf into NaN, finite into 0
(`review:blas1/interface/__root__.zig`, `scal`); internal `beta` scaling passes flag 0 (store zeros).
`axpy` returns for `alpha == 0`.

**Reference.** `dgemm.f` now documents it (master, 2025-01-19): "If alpha is zero, NaNs or Infs
in A or B do not affect the result"; "If both alpha and beta are zero, then a zero matrix is
returned in C"; "If only beta is zero, alpha*op(A)*op(B) is returned". `dscal.f` multiplies
(`DA*DX(I)`), so `0*NaN = NaN`, and returns early only for `DA == 1`. `daxpy.f` returns for
`DA == 0`.

**OpenBLAS.** The flag argument (`interface/scal.c:98` passes 1; `kernel/arm/scal.c:46` tests
`dummy2 == 0`) implements exactly the rstd split.

**BLIS.** `scalv` with `alpha == 0` calls `setv` (`ref_kernels/1/bli_scalv_ref.c:57-66`), so BLIS
`dscal(0, x)` stores zeros over NaN: a deviation from the reference. `gemm` microkernel
overwrites `C` for `beta == 0` (`ref_kernels/3/bli_gemm_ref.c:124-126`). `axpyv` returns for
`alpha == 0`.

**Proposal.** Agrees with "alpha = 0 does not propagate from A/B" and "beta = 0 does not
propagate from C"; it notes `SCAL` does not test `alpha` and proposes no change.

**Recommendation: keep.** rstd matches the documented contract of the reference in every case and is
more faithful than BLIS on `scal`.

## 7. Level 3

**rstd** (`wip/blas-docs`). `blas3/driver/__root__.zig` is `driver/level3/level3.c`: `R`-wide column blocks
(BLIS `NC`), `Q`-deep slices (`KC`), `P`-tall row blocks (`MC`), packed `B` once per slice,
packed `A` once per block, register tile (`MR x NR`) from `geometryFor` in
`blas3/gemm/kernel/__root__.zig`. One driver serves `gemm`, `symm`/`hemm` (pack the symmetric operand
densified), `syrk`/`herk`/`syr2k`/`her2k` (diagonal tiles through a scratch tile). `trsm`/`trmm`
follow `trsm_L.c`, `trsm_R.c`, `trmm_L.c`, `trmm_R.c` with Zig ports of the generic
`trsm_kernel_*.c` (gemm update, then `solve` per tile, pre-inverted diagonal). `beta` is a
separate pass over `C` before the loops (`driver.zig:380`). Complex: native `@Vector` kernel, two
accumulators per element (the `zgemm_kernel_4x2_haswell.S` scheme). Threading (since landed):
the BLIS `jc x ic` ways over a shared packed `B` on `Io.Group.concurrent` (`threading.md`).

**BLIS.**

- Five loops around the microkernel, the same Goto structure (`docs/Multithreading.md:29`;
  Smith et al., "Anatomy of High-Performance Many-Threaded Matrix Multiplication", IPDPS 2014,
  1049-1059, <https://doi.org/10.1109/IPDPS.2014.110>; Goto and van de Geijn, "Anatomy of
  High-Performance Matrix Multiplication", ACM TOMS 34(3), 2008,
  <https://doi.org/10.1145/1356052.1356053>).
- Microkernel contract: `C := beta*C + alpha*A*B` on one `MR x NR` tile with general strides,
  `beta` fused (`ref_kernels/3/bli_gemm_ref.c`); `beta` is applied on the first `KC` slice only,
  so there is no separate pass over `C`.
- Threading by "ways" per loop: `JC` (n), `IC` (m), `JR`, `IR`; the `PC` (k) loop is "Unavailable;
  always 1" (`docs/Multithreading.md:160-172`). Threads in a group pack shared `A` and `B` blocks
  cooperatively and synchronize with barriers.
- Complex: native kernels where a configuration has them (Haswell `c`/`z`), else the **1m**
  method, which reuses the real microkernel by reorganizing packed panels (Van Zee, "Implementing
  High-Performance Complex Matrix Multiplication via the 1m Method", SIAM J. Sci. Comput. 42(5),
  C221-C244, 2020, <https://doi.org/10.1137/19M1282040>). 3m/4m were studied earlier (Van Zee and
  Smith, ACM TOMS 44(1), 2017, <https://doi.org/10.1145/3086466>); 1m superseded them in BLIS,
  which removed 3m and 4m (`CHANGELOG:4674`).
- `trsm`: fused `gemmtrsm` microkernel per tile (`kernels/haswell/3/bli_gemmtrsm_l_haswell_asm_d6x8.c`),
  pre-inverted diagonal by default with `--disable-trsm-preinversion` to divide instead
  (`configure:375-387`); only three of the five loops can be parallelized (`docs/Multithreading.md:29`).
- `herk`/`syrk`: `gemmt` with pruned off-triangle tiles; `her2k`/`syr2k` call `gemmt` twice, `beta`
  only the first time (`frame/3/bli_l3_oapi_ex.c:253-255`).
- Triangular packing writes explicit zeros in the unstored part (`frame/1m/packm/bli_packm_struc_cxk.c:180-190`).
- Small and skinny problems take the "sup" path (unpacked or partly packed kernels, thresholds
  `MT`/`NT`/`KT`, e.g. `config/zen3/bli_cntx_init_zen3.c:244-253`).

**Assessment, item by item.**

- *Driver structure.* The rstd driver and the five BLIS loops are the same algorithm; the single rstd
  driver for every packed routine mirrors the BLIS "everything through gemm/gemmt". **Keep.**
- *Separate `beta` pass.* BLIS fuses `beta` into the kernel call of the first slice; OpenBLAS (and
  rstd) read and write all of `C` once more. `gemm/notes.md` attributes 7-25% of the full-gemm
  loss to packing, the `C` update and edges; for LAPACK-style updates with small `k` the extra
  pass is a larger share. **Change (performance)**: pass `beta` to the kernel for the first `Q`
  slice and 1 afterward; keep the separate pass only for `alpha == 0`/`k == 0`. This also keeps
  `beta == 0` from reading `C`.
  **Done**, in the driver rather than the kernel (whose slot keeps the OpenBLAS signature): each
  block of `C` is scaled just before the kernel call of the first slice on it, while it is in cache,
  and the `alpha` of `trmm` and `trsm` where each part of `B` is first read. The multiplies are those of the
  separate pass, so the bits are too (a test compares the two for every routine); `beta == 0`
  still writes zeros without reading `C`. On this machine (best of three interleaved runs,
  portable kernels), `C` of 2000 x 2000: `dgemm` 0.61x the time at `k = 8`, 0.85x at 32, 0.94x
  at 128; `dsyrk` 0.76x, 0.85x, 0.95x; `zgemm` 0.83x at 8; `C` of 500 x 500, which stays in cache,
  and large `k` within the noise.
- *Threading protocol.* The OpenBLAS flag-based producer/consumer (`level3_thread.c`) has a
  history of races: `Changelog.txt:1703-1715` (0.3.9: "Fixed a race condition in the level3 blas
  code" on POWER, ARMV7, ARMV8), `:250-254` (0.3.31: reverted a 0.3.30 partitioning change "that
  could lead to race conditions and subsequent invalid results in GEMM"), `:7` (0.3.34),
  `:1955-1961` (`USE_SIMPLE_THREADED_LEVEL3` as the known-safe fallback). The BLIS cooperative
  packing plus barriers needs the same "all workers concurrent" guarantee but has a much smaller
  state space, and its `JR`/`IR` ways let threads that share an L2 (Apple clusters, SMT pairs)
  share the packed `A` block too. Neither splits `k`, so both meet the rstd reproducibility rule.
  **Investigate**: prototype BLIS-style `JC x IC` ways with cooperative packing and a futex
  barrier before committing to the flag protocol; the rstd start-barrier design already covers the
  "all or nothing" part.
  **Done**: both prototyped (`threading.md`, Level 3 measurements); the BLIS ways ship in
  `blas3/threaded.zig`.
- *Complex.* The native rstd `@Vector` complex kernel is generated for every core, so the main
  benefit of 1m (no handwritten complex kernels) is already had. 1m could help only where the
  complex tile is weak, and on the `split` (scalar) targets the real kernel is scalar too.
  **Keep native; no 1m.** For `gemm3m`/`symm3m`/`hemm3m` (landed, `design.md`): the imaginary part of 3m is only
  normwise stable (Higham, "Stability of a Method for Multiplying Complex Matrices with Three Real
  Matrix Multiplications", SIAM J. Matrix Anal. Appl. 13(3), 681-687, 1992,
  <https://doi.org/10.1137/0613043>), so keep it opt-in, as
  OpenBLAS does (separate entry points), never the default.
- *trsm.* The rstd per-tile "gemm update then solve" is the same as the fused BLIS `gemmtrsm`.
  **Keep**, except the pre-inversion (see 10).
- *herk/syrk.* Scratch tile for diagonal tiles equals the approach of BLIS `gemmt`. **Keep.**
- *trmm.* See X2: rstd is better than both.
- *Small/skinny.* The OpenBLAS `SMALL_MATRIX_OPT` path is ported (`blas3/gemm/small.zig`,
  `design.md`), its generic kernels on `@Vector`s under the upstream per-core permits; its
  per-core kernels are not. The BLIS sup path is its biggest practical win for small `m, n` or
  small `k`. **Investigate**; level-3 threading has landed.
  **Measured** (T169, [#370](https://github.com/randyos-org/rstd/issues/370)), one thread against OpenBLAS: on Haswell the BLIS 2.0 `haswell` sup path (thresholds 201) ties the OpenBLAS packed path, which rstd runs, at small squares and falls to 0.48 to 0.86 of it on `nn` with `k` = 32 to 64 from n = 512; rstd is at or above BLIS on almost every row. On the M6 the BLIS 2.1 `firestorm` kernels (NEON, sup and packed alike) reach about a tenth of the SME2 real `gemm` OpenBLAS and rstd run, and in complex tie the rstd NEON tiles or lead them by up to about 15%, where both trail the OpenBLAS SME2 complex kernels 2 to 10 times ([#587](https://github.com/randyos-org/rstd/issues/587)). **Not ported** for x86_64 Haswell or arm64; Zen 3 (the `zen3` thresholds above) is unmeasured.

## 8. Threading and reproducibility

**rstd** (`threading.md`). Bit-identical results for any worker count, `Io`, scheduling, and
threaded vs single-threaded builds, for a given core selection. Levels 1 and 2: chunks fixed by
problem size (at most 64), claimed dynamically, partials combined in chunk order. Level 3: each
`C` element owned by one worker, `k` blocking independent of the split.

**References.**

- **MKL CNR**: run-to-run reproducibility requires a fixed thread count (`MKL_DYNAMIC=FALSE`) and a
  pinned code branch (`MKL_CBWR`); only "strict CNR" (`?gemm`, `?symm`, `?hemm`, `?trsm`, AVX2 or
  AVX-512, 64-bit) is bitwise reproducible "even when the number of threads changes", and
  "enabling strict CNR mode can reduce performance" (developer guide, reproducibility conditions,
  URL above). MKL 11.0 required arrays aligned on 16, 32 or 64 bytes (SSE, AVX, AVX2) for CNR
  (Rosenquist and Story, "Using the Intel MKL and Intel Compilers to Obtain Run-to-Run Numerical
  Reproducible Results", <https://www.sc13.supercomputing.org/sites/default/files/WorkshopsArchive/pdfs/wp143s1.pdf>);
  MKL 11.1 dropped it (Rosenquist, "Getting Reproducible Results with Intel MKL", SC13, <https://sc13.supercomputing.org/sites/default/files/WorkshopsArchive/pdfs/wp140s1.pdf>);
  the current page says CNR "fully supports unaligned input and output data").
- **BLIS**: level 1 and 2 are not threaded; level 3 never splits `k` (`docs/Multithreading.md:161`),
  so thread-count invariance holds by construction, though the docs never state it as a guarantee
  (`docs/` never mentions reproducibility).
- **OpenBLAS**: level-1 reductions split by thread count (`kernel/arm64/dot.c:161-199`,
  `kernel/x86_64/ddot.c:173-200`), so bits change with `OPENBLAS_NUM_THREADS`.
- **Literature**: two families. Fixed reduction trees (MKL CNR; the oneTBB
  `parallel_deterministic_reduce`, deterministic with `simple_partitioner` or `static_partitioner`
  and a fixed grain size,
  <https://github.com/uxlfoundation/oneAPI-spec/blob/70993d33d4f180bb7be400b95f15cbc32bc588dc/source/elements/oneTBB/source/algorithms/functions/parallel_deterministic_reduce_func.rst#L48>)
  are cheap but reproducible only for the same tree. Order-independent summation (ReproBLAS, named in
  Demmel, Ahrens and Nguyen, UCB/EECS-2016-121, <https://www2.eecs.berkeley.edu/Pubs/TechRpts/2016/EECS-2016-121.html>;
  Ahrens, Demmel and Nguyen, "Algorithms for Efficient Reproducible Floating Point Summation", ACM
  TOMS 46(3), 2020, <https://doi.org/10.1145/3389360>) is reproducible across trees and machines
  at a higher cost.

**Assessment.** The rstd rule is stronger than the MKL default CNR and equal to the strict CNR
guarantee, without a performance mode switch, which is plausible precisely because the chunks
depend only on `n`. The approach (fixed tree) is the standard one; ReproBLAS is unnecessary for
the stated goal. Pitfalls found:

1. **Alignment-dependent converted kernels.** `kernel/x86_64/asum_sse2.S:75`, `dot_sse2.S:82,93`,
   `nrm2_sse.S:68`, `zdot_sse2.S:97-100` test the alignment of an operand (`testq $SIZE`): the first
   three peel one element when it is one element off, `zdot_sse2.S` takes another loop. That
   changes lane assignment and summation order. Same data in a differently aligned buffer
   gives different bits on cores that use them. This does not break thread-count invariance
   (chunks inherit the base alignment) but breaks the natural reading of "reproducible". State the
   condition, or make chunk sizes multiples of 64 bytes and document "for a given alignment", or
   replace these kernels with `@Vector` ones that do not peel.
2. **Single-threaded builds.** "Threading compiles out under `single_threaded`" must still chunk
   above the threshold, or single-threaded and threaded builds differ. Say so explicitly.
3. **Inputs to chunk sizes.** Chunk sizes and thresholds must not read the CPU count,
   `OPENBLAS_NUM_THREADS` or `Io` limits. Per-core tables (`rule` in `threading/__root__.zig`) are fine.
4. **`Q` must not depend on threads.** `blas3/gemm/params/__root__.zig` picks the LA464 set by
   `env.threads == 1` (`la464_sets`, lines 212-224); today only `P` and `R` differ between the
   single- and multi-thread sets, and `Q` differs only by L3 size, so the rule holds. Add a test
   that `Q` is identical for every thread count, since a future set could break it silently.
5. **Edge tiles under repartitioning.** If thread partitions move tile boundaries, an element can
   move between the full tile and a tail tile. Rounding `M` ranges to `unroll_m` and `N` ranges
   to `unroll_n` avoids it (done); otherwise every path must do identical per-element
   operations (same `k` order, same fusion). The 1-9 worker bitwise tests (`blas3/threaded.zig`)
   catch it where the shapes sweep remainders.
6. **FMA per core.** One core selection serves the whole process, so all threads run the same
   kernels; heterogeneous cores are not a problem unless dispatch ever becomes per thread.
   But the `fma.zig` policy for the *portable* kernels follows the build target, so the same core
   selection can give different bits from builds with different `-mcpu` wherever a portable
   kernel serves. Phrase the guarantee as "for a given build and core selection" (or pin the
   portable policy).

**Recommendation: keep the rule**, and fix or document the six pitfalls. Also see X1: per-core
differences in `sdot` precision exceed "last bits".

## 9. Kernel strategy

**rstd.** One `@Vector` source per routine compiled per core group; level 3 tile from a register
budget (`geometryFor`); arm64 level 1/2 `@Vector` kernels with `U = 4` native vectors per step and
two accumulators for reductions (8 independent chains on NEON); no software prefetch.

**BLIS.** Reference kernels are portable C with `PRAGMA_SIMD`, compiled per sub-configuration
(`ref_kernels/`), and are not expected to be fast; performance comes from handwritten per-arch
inline-assembly microkernels (`kernels/<arch>/3/`). Level-1 Zen kernels unroll ten vectors with
unaligned loads and no prefetch (`kernels/zen/1/bli_axpyv_zen_int10.c:72-101`,
`bli_dotv_zen_int10.c`). gemm microkernels prefetch the `C` tile before the `k` loop and `A`
ahead (`kernels/haswell/3/bli_gemm_haswell_asm_d6x8.c:127-161, 175, 227`; ARMv8
`kernels/armv8a/3/bli_gemm_armv8a_asm_d6x8.c:41-47`, a prefetch fix for unaligned `C` columns).

Tile shapes agree with BLIS where comparable:

| Target | rstd (`notes.md`) | BLIS (`config/*/bli_cntx_init_*.c`) |
| --- | --- | --- |
| AVX2 `s` / `d` | 16 x 6 / 8 x 6 | Haswell 6 x 16 / 6 x 8, row-preferential (same registers) |
| AVX-512 `s` / `d` | 32 x 14 / 16 x 14 | SKX 32 x 12 / 16 x 14 |
| NEON `s` / `d` | 16 x 6 / 8 x 6 | Firestorm 12 x 8 / 8 x 6 |

**Assessment.** The rstd approach is the BLIS reference-kernel idea done with explicit vector types
and a register model, and the measurements (`gemm/notes.md`: about 100% of measured peak on
Zen 3; `results-m6.md`: level 1 at or above the OpenBLAS arm64 assembly) support it. Accumulator
counts are adequate: 8 chains cover the 2 FMA pipes of Zen x 4-cycle latency (AMD, "Software
Optimization Guide for AMD EPYC 7003 Processors", pub. 56665 rev. 3.00, section 2.11), and on
Apple cores dot
is load-bound before it is FMA-bound. The lack of level-1 prefetch in BLIS agrees with the rstd finding
that the prefetch-heavy OpenBLAS arm64 kernels are slower on M6.

**Recommendation: keep.** The two experiments this section suggested, both run on the M6 on the `vortex` kernels ([#126](https://github.com/randyos-org/rstd/issues/126), `kern3` racing the kernel alone and the whole `gemm` in turn), gained nothing:

1. `@prefetch` of the `C` tile (one line per column) at tile entry, as BLIS does: the whole `gemm` kept the same 0.96 to 0.98 (`s`, `d`) of the kernel alone with and without it, and the rates moved only with the clock.
2. Blocking on Apple cores (BLIS Firestorm uses `KC` 4096 for `s` and 3072 for `d`, `MC` 480/256, `config/firestorm/bli_cntx_init_firestorm.c:96-100`, against the OpenBLAS VORTEX `Q` 1024/512, `P` 512/256, the VORTEX block of `param.h`): `Q` at 1.25 and 1.5 times tied or trailed OpenBLAS, and the kernel alone slowed with depth (`s`: 87, 80 and 74 GFLOP/s at `Q` 1024, 1280, 1536). An M1 to M3, with smaller caches, could differ.

The OpenBLAS `param.h` block shared by VORTEX chooses `P`/`Q` by `NUM_CORES > 8` at build time,
but VORTEX and VORTEXM4 always take the large set (`param.h:3625`), as `params_data/arm64.zig` has it.

## 10. Special values and denormals

**rstd.** The library never changes MXCSR/FPCR; tests require that denormals do not flush
(`_test/blas1/edge/__root__.zig`; `pattern.Pattern.denormal` in level 3). Level-2 `trsv` divides by the diagonal for
real types and multiplies by a reciprocal for complex (`blas2/triangular_driver.zig`, `trsv`); level-3
`trsm` packs the reciprocal of the diagonal (`blas3/trsm/kernel.zig:46-72`, the OpenBLAS
`compinv` for complex).

**References.**

- Neither OpenBLAS nor BLIS sets FTZ/DAZ. Whether MKL does is unsourced: its documentation says nothing on it that we found ([#121](https://github.com/randyos-org/rstd/issues/121)), while
  Intel compilers set FTZ and DAZ from `main` at every `-O` level but `-O0`: oneAPI DPC++/C++
  Compiler 2025.2, "ftz, Qftz", <https://www.intel.com/content/www/us/en/docs/dpcpp-cpp-compiler/developer-guide-reference/2025-2/ftz-qftz.html>.
- BLIS `configure:375-387`: pre-inversion is the default, and disabling it improves "numerical
  robustness ... for certain cases involving denormal numbers that would otherwise result in
  overflow in the pre-inverted values".
- Reference master `dtrsm.f` (`e8785e4`, July 2026): "remove all TEMP = ONE/A(J,J) and force
  explicit division".

**Findings.**

1. **Pre-inverted `trsm` diagonal.** `1/d` overflows to Inf for `|d| < 2^-1024` (f64) or
   `2^-128` (f32), and loses accuracy where `1/d` is denormal, so `trsm` can give Inf where the
   reference gives a finite result, and `trsv` and `trsm` disagree on the same system. Each
   multiply-by-reciprocal also adds a rounding.
   **Recommendation: change, or at least guard**: divide in `solve` (the cost is one division per
   row of each diagonal block, `O(n^2)` against `O(n^3)` work), or keep the reciprocal only when
   it is finite and normal and fall back to division for that row. Measure first; the BLIS note itself
   calls the penalty a performance cost, not a prohibitive one.
   **Done**: `solve` divides, real and complex; complex in both `trsm` and `trsv` by Smith's
   algorithm (`util.cdiv`), so they give the same quotients (`trsv` multiplied by a reciprocal
   for complex too). Tests: a tiny diagonal whose reciprocal overflows gives the exact solution,
   and `trsv` and a one-column `trsm` give the same bits. Cost on this Windows x86_64 machine,
   portable kernels at `-mcpu=native`, best of three interleaved runs, `m = n` from 16 to 1024:
   `dtrsm` and `strsm` within the run-to-run noise (-4% to +5%), `ztrsm` +1% to +6% (+14% at 16).
2. **ARMv7 NEON flushes denormals.** The ARMv7 Advanced SIMD unit always runs with the "standard
   FPSCR value" (flush-to-zero and default NaN), regardless of FPSCR (Arm A-profile system
   registers, DDI 0601 2026-03, AArch32 `FPSCR`, FZ and DN: "Advanced SIMD arithmetic always uses
   the Flush-to-zero setting"; the ARMv7-A manual itself not read). Zig emits NEON for `@Vector(4, f32)` there: compiling
   a two-line test for `arm-linux-gnueabihf -mcpu cortex_a15 -OReleaseFast` gives `vmul.f32 q8, q9,
   q8` and `vfma.f32 q8, q10, q9`. `vectorBits` in `blas3/gemm/kernel/__root__.zig` returns 128 for `f32`
   with NEON on arm, so `sgemm`/`cgemm` and every level-3 routine on ARMv7 flush denormal inputs and
   outputs, unlike the scalar VFP level-1/2 kernels. The level-3 `denormal` pattern should fail
   there under the tolerance in `_test/blas1/check.zig:317` (now `_test/pattern.zig`); I did not run the arm rig, and whether QEMU
   applies FZ to AArch32 NEON is unverified. **Investigate**: run the level-3 denormal case on the
   `arm` rig and on hardware; if confirmed, either use scalar VFP for ARMv7 `f32` tiles (as
   the OpenBLAS ARMv7 `sgemm` VFP kernels do) or document flushing as an ARMv7 property.
   **Done**: confirmed on the `arm` and `linux-arm` rigs (the vectors of the portable `saxpy` too, not
   `arm-softfp`, whose vectors are soft-float calls); `f32` tiles and kernels are scalar VFP there.
3. **AltiVec.** Pre-VSX PowerPC (`ppcg4`, `ppc970`) vector float uses AltiVec, which flushes
   denormals in non-Java mode (`VSCR[NJ] = 1`); Linux starts processes with `NJ = 1`
   (<https://github.com/torvalds/linux/blob/adc218676eef25575469234709c2d87185ca223a/arch/powerpc/kernel/process.c#L1995>,
   v6.12). VSX (POWER7+) is IEEE. **Investigate**
   alongside item 2 on the `powerpc` rig.
   **Done**: confirmed on the `powerpc` and `powerpc-pseries` rigs; scalar FPU there, as item 2.
   Neither unit has `f64` lanes (LLVM splits them into scalar IEEE operations). The LLVM auto-vectorizer keeps off NEON `f32` but not AltiVec `f32`, so the objects of the AltiVec cores are built without it (`cpu/corespec.zig`) and target loops pass `f32` results through `util.scalar` (`util.vectorIeee`).
   Clearing `NJ` (Java mode, IEEE denormals) was not taken: it changes the environment of the caller,
   per thread, and the 970FX traps most such denormals to software (VPU assist interrupt at
   0x1700; IBM, "PowerPC 970FX RISC Microprocessor User's Manual", v1.7, section 12.5.1; mirror:
   <https://marcan.st/transf/970FX_user_manual.v1.7.2008MAR14_pub.pdf>).

**Policy recommendation.** Write down "rstd never changes the floating-point environment; results
assume IEEE default modes; denormals are honored except where the hardware's vector unit cannot
(ARMv7 NEON, AltiVec), listed here". That matches every reference and makes items 2 and 3 explicit.

## 11. Error handling

**rstd.** Named errors in the reference `xerbla` argument order; no `xerbla`; out-of-memory as
an error; nothing panics.

**References.** Reference BLAS calls `XERBLA` (prints, stops). OpenBLAS calls `xerbla` and 0.3.34
added an extension to override it (`Changelog.txt:11`). The native BLIS API checks arguments when
the thread-local error-checking level is `BLIS_FULL_ERROR_CHECKING` (default) and then aborts
(`frame/base/bli_error.c:134-163`); its BLAS compatible `xerbla` prints and returns
(`frame/compat/f2c/bla_xerbla.c:83`, abort commented out).

**Assessment.** Returning an error union is the idiomatic Zig equivalent and safer than all three
(no process abort, no silent return). The checks are O(1), so the BLIS "turn checking off" level
has no counterpart worth adding. **Keep.**

---

## X1. Cross-core consistency of the numerical contract

Found while comparing; not one of the listed decisions. rstd selects one core per process and
promises reproducibility per core, but the *semantics* (not just rounding) of some routines depend on
the core whose kernel is installed:

| Routine | Cores | Behavior |
| --- | --- | --- |
| `sdot` | portable, arm64 `@Vector` | f64 accumulation |
| `sdot` | x86_64 (`sdot.c`), arm (`sdot_vfp.S`), POWER (`sdot.c`), ... | f32 accumulation |
| `snrm2` | x86_64 (`nrm2_sse.S`) | f64 unscaled |
| `snrm2` | portable, arm64 `@Vector` | f32 scaled / plain f32 |
| `dnrm2` | x86_64 (`nrm2.S`) | x87 f80 unscaled |
| `dnrm2` | portable | f64 one-pass scaled |
| `axpy` with `alpha == 0` | SVE cores (`blas1/axpy/arm64/sve.zig:52`, from `kernel/arm64/axpy_sve.c:57`) | returns without reading `x` |
| `axpy` with `alpha == 0` | other cores | multiplies (`0 * Inf = NaN`) |
| `i?amax` with NaN | `nan_lanes` quirk cores | depends on lane |

The `axpy` row matters because the level-2 triangular and banded drivers call `axpy_k` with
`-x(j)` (the OpenBLAS `driver/level2` design), so `trsv`/`tbsv` NaN propagation from a zero
solution component differs between SVE and other arm64 cores.

**Recommendation: change.** Pick one contract per routine and enforce it above the kernels:
`sdot` and `snrm2` in f64 everywhere (replace or wrap the f32 kernels; the arm64 `@Vector`
kernels show the replacements can be fast), Blue's or wide accumulation for `dnrm2`, and a
driver-level rule for zero multipliers (call or skip, decided in the driver, not the kernel). The
`threading.md` sentence "across core types, results may differ in the last bits" is not true for
these routines today.

## X2. trmm without packed zeros (rstd ahead)

The rstd `trmm` kernels sum a diagonal block over its triangle only, so an Inf in `B` never meets a
structural zero (`design.md`, Level 3). BLIS writes zeros into the unstored part of a packed
triangular block (`frame/1m/packm/bli_packm_struc_cxk.c:180-190`) and the OpenBLAS tiles multiply
packed zeros (`kernel/generic/trmm_lncopy_4.c:137`), so both produce NaN there; the reference master `dtrmm.f` changes (July 2026) remove
zero *skipping*, but the reference never multiplies by the unstored triangle. **Keep.**

---

## Where BLIS is notably better, per kernel

Worth porting or emulating:

1. **`beta` fused into the first `KC` slice of the gemm microkernel** (`ref_kernels/3/bli_gemm_ref.c`):
   removes a full pass over `C`; matters most for small `k`.
2. **Cooperative packing with barriers and per-loop "ways"** (`docs/Multithreading.md`, IPDPS'14):
   simpler and historically safer than `level3_thread.c`; `JR`/`IR` ways share packed `A` among
   threads on a shared L2.
3. **`i?amax` NaN rule** (`ref_kernels/1/bli_amaxv_ref.c`, vectorized in
   `kernels/zen/1/bli_amaxv_zen_int.c`): first NaN, order independent, cheap in lanes.
4. **`normiv` / max-norm NaN propagation** (`frame/util/bli_util_unb_var1.c:449-486`).
5. **trsm pre-inversion as an option** (`configure:375-387`) with division for robustness.
6. **The sup path for small and skinny gemm** (`frame/3/bli_l3_sup*.c`, thresholds in
   `config/zen3/bli_cntx_init_zen3.c:244-253`); no gain over the OpenBLAS packed path on Haswell or the M6 ([#370](https://github.com/randyos-org/rstd/issues/370)).
7. **C-tile and A-panel prefetch in gemm microkernels**
   (`kernels/haswell/3/bli_gemm_haswell_asm_d6x8.c:127-175`).
8. **Larger `KC` on Apple cores** (`config/firestorm/bli_cntx_init_firestorm.c:99`).

Where BLIS is not better and rstd should not follow it:

- `nrm2`: the BLIS `sumsqv` is a scalarly scaled loop with divisions; Blue's algorithm in LAPACK 3.10
  (and wide accumulation for `s`/`c`) is better.
- `dscal`: BLIS zeroes NaN for `alpha == 0` and scales for `incx <= 0`, both unlike the
  reference.
- `trmm`: BLIS multiplies packed zeros.
- `dsdot`/`sdsdot`: the BLIS ones are unoptimized scalar loops.
- 1m: not needed with a native `@Vector` complex kernel on every core.

## Uncertain points

- f64 `sdot` throughput on M6 and Zen: unmeasured after `4407e5a`.
- ARMv7 NEON and AltiVec flushing: seen on the rigs, not on hardware.
- BLIS level-3 thread-count invariance: true by construction (no `k` split), not documented.
