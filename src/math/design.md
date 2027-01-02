# `rstd.math` design

How the rstd math is organized: one low-level kernel layer, modeled on Intel MKL and Apple Accelerate, under a high-level API with no tuning options. Decided with the user on 2026-11-20 ([#597](https://github.com/randyos-org/rstd/issues/597), [#606](https://github.com/randyos-org/rstd/issues/606)); the moves that get there are [#607](https://github.com/randyos-org/rstd/issues/607) to [#616](https://github.com/randyos-org/rstd/issues/616) and [#618](https://github.com/randyos-org/rstd/issues/618). The details of each domain stay in its own documents: BLAS and LAPACK in [`linalg/design.md`](linalg/design.md), threading in [`threading.md`](kernels/blas/threading.md).

## Goals

- **The API is settled by v0.1.0.** Later work is tuning, benchmarking and smaller changes, not a new shape.
- **The best algorithm for each routine, collected natively.** Rstd is an anthology of the best open-source methods (OpenBLAS, BLIS, ReLAPACK, faer, PocketFFT and so on), and its algorithms are the seed of a later port to Cesium, the language of the user. A clean, correct, well-sourced implementation matters more than the last few percent of speed.
- **Users never tune.** The plain functions give the best answer: accurate, deterministic, fast. Knobs exist for those who want them, one step away, never in the main signatures.
- **One library, every domain.** Linear algebra, FFT, signal processing and statistics share one kernel layer and its infrastructure, as the MKL and Accelerate domains do, rather than each growing its own.

## Layout

```text
rstd.math                  scalar functions (math/scalar.zig)
rstd.math.kernels          the kernel layer: every optimized routine, every knob explicit
  blas                     BLAS levels 1 to 3 and rstd's extensions (sum, axpby, gemmt, batch, bf16)
  lapack                   LAPACK
  sparse                   sparse kernels (products, triangular solves, formats as kernels take them)
  fft                      transform kernels (pffft, PocketFFT's cfftp, rfftp, Bluestein, twiddles)
  elementwise              transcendental functions over arrays (MKL VM, Accelerate's vForce)
  dsp                      vector and signal primitives (vDSP's): scalar ops on vectors, convolution, windows
  stats                    summary-statistics reductions (MKL VS): moments, deviations, histograms
rstd.math.linalg           vectors, matrices, dense and sparse algorithms for users
rstd.math.fft              plans and transforms for users
rstd.math.signal           windows, STFT, convolvers for users
rstd.math.stats            mean, variance, quantiles, covariance for users
```

Each high-level module calls the kernel layer and nothing below it. Random numbers (MKL VS RNG) are in `kernels.stats` and `rstd.math.stats` (#1154): `uniform` and `normal` so far.

Where the MKL and Accelerate domains fall:

| Domain | MKL | Accelerate | rstd |
| --- | --- | --- | --- |
| BLAS | BLAS | BLAS | `kernels.blas` |
| LAPACK | LAPACK | LAPACK | `kernels.lapack` |
| Sparse | Sparse BLAS, PARDISO | Sparse Solvers | `kernels.sparse` |
| FFT | DFTI | vDSP FFTs | `kernels.fft` |
| Elementwise math | VM | vForce | `kernels.elementwise` |
| Vector and signal primitives | VM, VS (in part) | vDSP | `kernels.dsp` |
| Summary statistics | VS | vDSP (in part) | `kernels.stats` |

FFT and statistics are not built on BLAS, in MKL, Accelerate, FFTW or PocketFFT alike: a butterfly or a deviation sum is not a BLAS operation. The domains share infrastructure (below), not each other's kernels. [#607](https://github.com/randyos-org/rstd/issues/607) surveys the MKL and Accelerate routines to name what each `kernels` domain offers for v0.1.0 and what waits in the backlog.

## The kernel layer

- **Every knob is an explicit argument:** the element type, strides, the summation mode (`Summation`), the `Io` that threads it, and the allocator first wherever it allocates. No options structs: the kernel layer is called by code that knows what it wants.
- **Zig-native and column-major:** no CBLAS or Fortran names, no row-major layer (`linalg/design.md`).
- **Each routine states its contract:** what it computes and its source, its accuracy, and that its bits are the same for any worker count on a core, reductions in a fixed, size-determined order.
- **Exact error sets** with plain names; panics only for a broken invariant, documented.
- **Per-core dispatch where it pays:** a routine reaches its kernels through slots (`blas.kernel(.slot)`, `portable.fetch`), filled when a core is selected; a domain without per-core kernels yet uses the portable `@Vector` code.
- **Backends below the signature:** a routine may run the rstd kernels or those of a vendor (below), chosen per process, never per call.

## Kernel API

Every routine and type of `rstd.math.kernels`, with its literal signature ([#607](https://github.com/randyos-org/rstd/issues/607)). Signatures of what exists are taken from the code; the rest are from this design, and the code follows them. Each wrapper here is the only entry point: it runs the rstd kernels or, where the process routes it, those of the vendor.

**Shape.** `name(allocator, io, T, knobs, scalars, inputs, outputs)`, the three shared arguments written bare below: `allocator: Allocator`, `io: Io` and `comptime T: type` (or `F` for a real float). In order: the allocator only where the routine allocates, the `Io` where it may thread, the element type `T` (`f16` to `f128`, `std.math.Complex` of them where the routine takes complex), then the choices of the routine (`Trans`, `Uplo`, a `Summation`), scalars, inputs, outputs. Vectors are `ConstStrided(T)` in and `Strided(T)` out; matrices are a column-major slice with its leading dimension (`a: []const T, lda: usize`) and their dimensions as `usize`. No options structs in this layer. An output aliases an input only where its row says so.

**Errors.** Each routine returns an exact error set named for it (`PotrfError`) or its level (`blas2.Error`): bad input (`SliceTooShort`, `CountMismatch`, `LeadingDimensionTooSmall`) is an error, `error.OutOfMemory` where it allocates, `error.Canceled` where it threads; it panics only for a broken invariant.

**Columns.** "Accelerate" and "MKL" name the vendor routine a wrapper maps to; "(routed)" marks the calls rstd sends to Accelerate today, the rest are mapped when that backend comes ([#617](https://github.com/randyos-org/rstd/issues/617) for MKL). "Source" names what the rstd implementation is ported from, or will be. "v0.1.0": "yes" exists; "stub" has its API and returns `error.NotImplemented`; an issue number is planned for v0.1.0; "backlog" is named here, so the API has room for it; a backlog row names its own issue once one takes it (the per-domain lists, #623 to #628, are done or split into such issues, `sparse` [#624](https://github.com/randyos-org/rstd/issues/624) and `fft` [#625](https://github.com/randyos-org/rstd/issues/625) still open).

**References for what is new:** NumPy and SciPy (names, modes, defaults), MATLAB (argument order), Julia `LinearAlgebra`, `Statistics`, `StatsBase`, `DSP.jl` and `SpecialFunctions.jl` (algorithms, MIT), Fortran intrinsics, Accelerate vDSP and vForce, MKL VM and VS, faer (sparse solvers, MIT), and num.zig by muhammad-fiaz ([github.com/muhammad-fiaz/num.zig](https://github.com/muhammad-fiaz/num.zig), MIT: a starting point for some backlog routines, its algorithms unoptimized).

### Types

Each type the kernel layer defines or takes, after the moves; the high-level option structs are at the end. BLAS and LAPACK keep the historical names of their routines and the four BLAS argument types every BLAS user knows (`Trans`, `Uplo`, `Diag`, `Side`); every type rstd names itself has a descriptive name, and "Today" gives the name in the code now, renamed in the move of its domain (user, 2026-11-20).

| Type | Definition | Today | Module | v0.1.0 |
| --- | --- | --- | --- | --- |
| `Strided(T)`, `ConstStrided(T)` | `struct { data: []T, n: usize, stride: isize }` (`[]const T` for `ConstStrided`): `n` elements, `stride` apart, negative backward | same | `kernels.blas` | yes |
| `BFloat16` | `enum(u16) { _ }`: the bits of a bfloat16 | same | `kernels.blas` | yes |
| `Trans` | `enum { n, t, r, c, o, u, s, d }`: none, transpose, conjugate, conjugate transpose; the rest the OpenBLAS conjugated-`x` letters | same | `kernels.blas` | yes |
| `Uplo` | `enum { u, l, v, m }`: upper, lower; `v`, `m` the OpenBLAS reversed forms | same | `kernels.blas` | yes |
| `Diag` | `enum { u, n }`: unit, non-unit | same | `kernels.blas` | yes |
| `Side` | `enum { l, r }`: left, right | same | `kernels.blas` | yes |
| `Extreme` | `enum { largest_magnitude, smallest_magnitude, largest, smallest }`: by magnitude (`\|re\| + \|im\|`) or by value | same | `kernels.blas` | yes |
| `Summation` | `enum { plain, compensated, fast, reproducible }`: `f32` in `f64`; Neumaier's; `f32` in `f32` lanes; binned (Demmel and Nguyen), the same bits on any machine | same | `kernels.blas` | yes (#574) |
| `ScratchCache` | `struct { child: Allocator, ... }`: the level 3 scratch blocks, kept from one call to the next and freed by `deinit`; one per thread of the caller, its workers drawing on it within a call | new | `kernels.blas` | v0.2.0 (#1481) |
| `Accuracy` | `enum { high, low }`: the path of the plain function; a vector polynomial, faster within a stated bound (MKL `VML_HA`, `VML_LA`) | same | `kernels.elementwise` | v0.2.0 (#1256) |
| `HalfPrecision` | `enum { bf16_to_f32, bf16, f16_to_f32 }`: bfloat16 in, `f32` out; bfloat16 in and out; `f16` in, `f32` out | same | `kernels.blas` | yes |
| `GemmGroup(In, Out)` | `struct { transa: Trans = .n, transb: Trans = .n, m: usize, n: usize, k: usize, alpha: Out, a: []const []const In, lda: usize, b: []const []const In, ldb: usize, beta: Out, c: []const []Out, ldc: usize }`: products of one shape for `gemmBatch` | same | `kernels.blas` | yes |
| `Pivot` | `packed struct(usize) { row: Row, block: enum(u1) { one, two } }`, `Row` the unsigned integer one bit narrower than `usize` (`u63` on 64-bit): a Bunch-Kaufman pivot | same | `kernels.lapack` | yes |
| `GeneralizedProblem` | `enum { ax_equals_lambda_bx, abx_equals_lambda_x, bax_equals_lambda_x }`: `Ax = λBx`, `ABx = λx`, `BAx = λx` | same | `kernels.lapack` | yes |
| `VectorJob` | `enum { none, compute }`: eigenvalues or singular values only, or their vectors too | same | `kernels.lapack` | yes |
| `SingularVectorJob` | `enum { all, leading, overwrite, none }`: all of `U` or `Vᴴ`, the leading `min(m, n)`, those written over `A`, none | same | `kernels.lapack` | yes |
| `NormType` | `enum { max_abs, one, infinity, frobenius }` | same | `kernels.lapack` | yes |
| `Eigenvalues(T)` | `[]T` for complex `T`; `struct { re: []T, im: []T }` for real | same | `kernels.lapack` | yes |
| `EigenvalueSelector(T)` | `*const fn (T) bool` for complex; `*const fn (Float(T), Float(T)) bool` for real: which eigenvalues `gees` sorts first | same | `kernels.lapack` | yes |
| `PairSelector(T)` | `*const fn (T, T) bool` for complex; `*const fn (Float(T), Float(T), Float(T)) bool` for real (`α_re`, `α_im`, `β`): the `gges` one | none | `kernels.lapack` | yes |
| `SchurJob` | `enum { eigenvalues, schur_form }` | same | `kernels.lapack` | yes |
| `SchurVectors` | `enum { none, from_identity, accumulate }`: Schur vectors not computed, computed from the identity, or applied to the given `Z` | same | `kernels.lapack` | yes |
| `ReorderVectors` | `enum { none, update }`: whether reordering a Schur form updates `Q` | same | `kernels.lapack` | yes |
| `EigenvectorSide` | `enum { right, left, both }` | same | `kernels.lapack` | yes |
| `EigenvectorSelection` | `enum { all, back_transformed, selected }` | same | `kernels.lapack` | yes |
| `Balancing` | `enum { none, permute, scale, both }` | same | `kernels.lapack` | yes |
| `BalancedRange` | `struct { lo: usize, hi: usize }`: the rows and columns balancing left to reduce | same | `kernels.lapack` | yes |
| `ConditionJob` | `enum { none, eigenvalues, subspace, both }`: which condition numbers reordering computes | same | `kernels.lapack` | yes |
| `ReorderedSchur(T)` | `struct { selected: usize, eigenvalue_condition: ?Float(T) = null, subspace_separation: ?Float(T) = null }` | same | `kernels.lapack` | yes |
| `SylvesterSolution(F)` | `struct { scale: F, perturbed: bool }`: `X` was scaled by `scale`; `perturbed` when eigenvalues were nudged apart | same | `kernels.lapack` | yes |
| `GeneralizedSylvesterSolution(F)` | `struct { scale: F, separation: ?F = null, perturbed: bool }` | same | `kernels.lapack` | yes |
| `SpectrumRange(F)` | `union(enum) { all, values: struct { lo: F, hi: F }, indices: struct { first: usize, last: usize } }`: which eigenvalues or singular values | same | `kernels.lapack` | yes |
| `SpectrumOrder` | `enum { ascending, by_block }`: the `stebz` order, all ascending or by split block | same | `kernels.lapack` | yes |
| `BisectedEigenvalues` | `struct { count: usize, blocks: usize, unconverged: bool = false, incomplete: bool = false }`: what `stebz` found, the reference `M`, `NSPLIT` and `INFO` 1 to 3 | same | `kernels.lapack` | yes |
| `SelectedEigenpairs` | `struct { count: usize, unconverged: usize = 0, values_unconverged: bool = false, incomplete: bool = false }`: what `syevx` found, the reference `M` and `INFO > 0` | same | `kernels.lapack` | yes |
| `MatrixShape` | `enum { upper, lower, general }`: `JOBA` of `gesvj`, `A` triangular or not | same | `kernels.lapack` | yes |
| `LeftJob(F)` | `union(enum) { none, compute, compute_tol: F }`: `JOBU` of `gesvj`, `U` into `A`, with the factor of the convergence tolerance given (`'C'`) | same | `kernels.lapack` | yes |
| `RotationJob` | `enum { none, compute, apply }`: `JOBV` of `gesvj`, `V` itself or the rotations applied to a given `V` | same | `kernels.lapack` | yes |
| `Jacobi(F)` | `struct { scale: F, rank: usize, safe: usize, sweeps: usize, mxaapq: F, mxsinj: F, converged: bool }`: what `gesvj` reports, the reference `WORK(1)` to `WORK(6)` and `INFO` | same | `kernels.lapack` | yes |
| `Accuracy` | `enum { c, e, f, g, a, r }`: `JOBA` of `gejsv`, how the rank is cut and what is estimated | same | `kernels.lapack` | yes |
| `LeftVectors`, `RightVectors` | `enum { thin, full, workspace, none }`, `enum { compute, accumulate, workspace, none }`: `JOBU` and `JOBV` of `gejsv` | same | `kernels.lapack` | yes |
| `Preconditioned(F)` | `struct { scale_num: F, scale_den: F, sconda: F, condr1: F, condr2: F, entra: F, entrat: F, rank: usize, numrank: usize, warning: bool, transposed: bool }`: what `gejsv` reports, the reference `WORK(1..7)` and `IWORK(1..3)` (`transposed` the `IWORK(4)` of `zgejsv.f`) | same | `kernels.lapack` | yes |
| `MrrrEigenpairs` | `struct { count: usize, relative: bool }`: what `stemr` found, the reference `M` and `TRYRAC` on return | same | `kernels.lapack` | yes |
| `FactorizationInput` | `enum { factor, factored, equilibrate_and_factor }`: `gesvx` factors `A`, takes its given factor, or equilibrates first | same | `kernels.lapack` | yes |
| `Equilibration` | `enum { none, rows, columns, both }`: what `laqge` and `gesvx` scaled | none | `kernels.lapack` | yes |
| `LuSolveReport(F)` | `struct { rcond: F, pivot_growth: F, singular: ?usize = null, ill_conditioned: bool = false }`: what `gesvx` reports besides `X`, the reference `RCOND`, `RPVGRW` and `INFO > 0` | same | `kernels.lapack` | yes |
| `CompressedColumns(T)`, `CompressedRows(T)` | `struct { rows: u32, cols: u32, col_start: []u32, row: []u32, value: []T }` (rows: `row_start`, `col`): compressed sparse columns and rows | same | `kernels.sparse` | yes |
| `Triplets(T)` | `struct { rows: u32, cols: u32, i: ArrayList(u32), j: ArrayList(u32), x: ArrayList(T) }`: assembly | same | `kernels.sparse` | yes |
| `SparseVector(T)` | `struct { len: usize, index: []const u32, value: []const T }`: a sparse column or row | same | `kernels.sparse` | yes |
| `LinearOperator(T)` | `struct { ctx: *const anyopaque, apply: *const fn (ctx: *const anyopaque, io: Io, x: []const T, y: []T) Io.Cancelable!void }`: `y ← Ax` (SciPy `LinearOperator`) | same | `kernels.sparse` | yes |
| `SolveReport` | `struct { iterations: usize, residual: f64 }`: the result of an iterative solve | same | `kernels.sparse` | yes |
| `SparseCholesky(T)`, `SparseLdlt(T)`, `SparseLu(T)`, `SparseQr(T)` | `struct { perm: []u32, parent: []u32, l: CompressedColumns(T) }` (fill-reducing order, elimination tree, factor); `SparseLdlt` adds `d: []T`; `SparseLu`: `struct { row_perm: []u32, col_perm: []u32, l: CompressedColumns(T), u: CompressedColumns(T) }`; `SparseQr`: `struct { col_perm: []u32, v: CompressedColumns(T), tau: []T, r: CompressedColumns(T) }`. Analyzed once from the pattern, refactored per values | none | `kernels.sparse` | backlog (#624) |
| `JacobiPreconditioner(T)`, `IncompleteLu(T)` | `struct { inv_diag: []T }`; `struct { lu: CompressedRows(T), diag: []u32 }`: each with `operator(self) LinearOperator(T)` | none | `kernels.sparse` | yes (#1134, #1135) |
| `Direction` | `enum { forward, backward }` | same | `kernels.fft` | yes |
| `Normalization` | `enum { backward, ortho, forward }`: which direction scales by `1/n`; `ortho` scales both by `1/√n` | same | `kernels.fft` | yes |
| `BatchLayout`, `BatchLayouts` | `struct { count: usize = 1, stride: usize = 1, distance: ?usize = null }`; `struct { in: BatchLayout = .{}, out: BatchLayout = .{} }`: the shape of a batch in memory | same | `kernels.fft` | yes |
| `Plan(T)`, `RealPlan(T)` | `struct { n: usize, scratch_len: usize, kind: Kind }`: a complex or real transform of length `n`, immutable, shared by threads | same | `kernels.fft` | yes |
| `StaticPlan(n, T)`, `StaticRealPlan(n, T)` | `struct {}`: `Plan` with `n` fixed at compile time, no allocation | same | `kernels.fft` | done ([#154](https://github.com/randyos-org/rstd/issues/154)) |
| `TrigTransformKind`, `TrigTransformPlan(T)` | `enum { dct1, dct2, dct3, dct4, dst1, dst2, dst3, dst4 }`; `struct { n: usize, kind: TrigTransformKind, scratch_len: usize }`: the discrete cosine and sine transforms of types I to IV | same | `kernels.fft` | done ([#153](https://github.com/randyos-org/rstd/issues/153)) |
| `ModifiedCosineTransform(T)` | `struct { n: usize, scratch_len: usize }`: the MDCT of audio codecs | same | `kernels.fft` | done ([#153](https://github.com/randyos-org/rstd/issues/153)) |
| `MultiDimPlan(T)` | `struct { shape: []const usize, plans: []Plan(T), scratch_len: usize }`: complex transforms over every axis | none | `kernels.fft` | yes (#1141) |
| `Window`, `Symmetry` | `union(enum) { hann, hamming, blackman, kaiser: f64, sine, kbd: f64 }`; `enum { symmetric, periodic }` | same | `kernels.dsp` | yes |
| `ConvolutionMode` | `enum { full, same, valid }`: the NumPy `convolve` modes | none | `kernels.dsp` | yes (#1188) |
| `BiquadSection(T)` | `struct { b0: T, b1: T, b2: T, a1: T, a2: T }`: one second-order section, `a0` 1 (SciPy `sos` row) | none | `kernels.dsp` | yes (#1186) |
| `DecibelScale` | `enum { power, amplitude }`: `10·log10` or `20·log10` | none | `kernels.dsp` | yes (#1182) |
| `Nan` | `enum { include, omit }`: whether NaNs count, the MATLAB "includenan" and "omitnan" | same | `kernels.stats` | yes (#160) |
| `DeviationSums(T)` | `struct { sum: T, sum_sq: Float(T), count: usize }`: `Σ(x − m)` and `Σ\|x − m\|²` over `count` elements | same | `kernels.stats` | yes (#605, #160) |
| `CentralMomentSums(F)` | `struct { sum: F, m2: F, m3: F, m4: F, count: usize }`: `Σ(x − m)`, `Σ(x − m)²`, `Σ(x − m)³`, `Σ(x − m)⁴` over `count` elements | none | `kernels.stats` | yes (#1145) |
| `AbsDeviationSum(T)` | `struct { sum: Float(T), count: usize }`: `Σ\|x − m\|` over `count` elements | none | `kernels.stats` | yes (#1152) |
| `RunningMoments(F)` | `struct { count: u64 = 0, avg: F = 0, m2: F = 0 }`: the state of Welford's method | same | `kernels.stats` | yes |
| `Bins(F)`, `Histogram(F)` | `union(enum) { count: usize, edges: []const F }`; `struct { counts: []u64, edges: []F }` | same | `kernels.stats` | yes |
| `RandomStream` | `struct { state: std.Random.Xoshiro256 }`: one stream; the stream of a chunk is that of the seed jumped by its index, and the chunks of a call follow from its length alone, so the bits depend on neither the worker count nor the core | none | `kernels.stats` | yes (#1154) |
| `Fraction(F)` | `struct { numerator: F, denominator: F }` | same | `rstd.math` | yes |
| `MomentOptions` | `struct { summation: Summation = .plain, nan: Nan = .include }`: `meanWith`, `varianceWith`, `stdDevWith`, `meanAbsDeviationWith`, `skewnessWith`, `kurtosisWith`, `zscoreWith`, `zscoreIntoWith` | same | `rstd.math.stats` | yes (#605, #160, #1145) |
| `QuantileOptions` | `struct { method: QuantileMethod = .linear, nan: Nan = .include }`: `quantileWith`; `QuantileMethod` the nine of NumPy | same | `rstd.math.stats` | yes (#613, #160) |
| `MedianOptions` | `struct { nan: Nan = .include }`: `medianWith`, `medianAbsDeviationWith` | same | `rstd.math.stats` | yes (#160, #1148) |
| `FftOptions` | `struct { normalization: Normalization = .backward }`: the `*With` transforms | same | `rstd.math.fft` | yes (#611) |

### `kernels.blas`

The BLAS levels 1 to 3 and the rstd extensions, as `src/math/kernels/blas/` has them today. Every routine is generic over `T` (`f16` to `f128`, and complex); a CBLAS or MKL name with `?` stands for its letters (`s`, `d`, `c`, `z`).

#### Level 1

| Signature | Computes | Accelerate | MKL |
| --- | --- | --- | --- |
| `copy(io, T, x: ConstStrided(T), y: Strided(T)) PairError!void` | `y ← x` | `cblas_?copy` (routed) | `cblas_?copy` |
| `swap(io, T, x: Strided(T), y: Strided(T)) PairError!void` | `x ↔ y` | `cblas_?swap` (routed) | `cblas_?swap` |
| `scal(io, T, alpha: T, x: Strided(T)) Io.Cancelable!void` | `x ← αx` | `cblas_?scal` (routed) | `cblas_?scal` |
| `scalReal(io, T, alpha: Float(T), x: Strided(T)) Io.Cancelable!void` | `x ← αx`, real `α`, complex `x` | `cblas_csscal`, `cblas_zdscal` (routed) | `cblas_csscal`, `cblas_zdscal` |
| `axpy(io, T, alpha: T, x: ConstStrided(T), y: Strided(T)) PairError!void` | `y ← αx + y` | `cblas_?axpy` (routed) | `cblas_?axpy` |
| `axpyc(io, T, alpha: T, x: ConstStrided(T), y: Strided(T)) PairError!void` | `y ← α·conj(x) + y` | none | none |
| `axpby(io, T, alpha: T, x: ConstStrided(T), beta: T, y: Strided(T)) LengthError!void` | `y ← αx + βy` | `catlas_?axpby` (routed) | `cblas_?axpby` |
| `dot(io, T, x: ConstStrided(T), y: ConstStrided(T)) PairError!T` | `Σ xᵢ·yᵢ` | `cblas_?dot`, `cblas_?dotu_sub` (routed) | `cblas_?dot`, `cblas_?dotu_sub` |
| `dotc(io, T, x: ConstStrided(T), y: ConstStrided(T)) PairError!T` | `Σ conj(xᵢ)yᵢ` | `cblas_?dotc_sub` (routed) | `cblas_?dotc_sub` |
| `dotWith(io, T, x: ConstStrided(T), y: ConstStrided(T), s: Summation) PairError!T` | `dot`, summed as `s` says | none | none |
| `dotcWith(io, T, x: ConstStrided(T), y: ConstStrided(T), s: Summation) PairError!T` | `dotc`, summed as `s` says | none | none |
| `dsdot(io, x: ConstStrided(f32), y: ConstStrided(f32)) PairError!f64` | `Σ xᵢ·yᵢ` of `f32`, in `f64` | `cblas_dsdot` (routed) | `cblas_dsdot` |
| `sdsdot(io, alpha: f32, x: ConstStrided(f32), y: ConstStrided(f32)) PairError!f32` | `α + Σ xᵢ·yᵢ` in `f64`, rounded to `f32` | `cblas_sdsdot` (routed) | `cblas_sdsdot` |
| `nrm2(io, T, x: ConstStrided(T)) Float(T)` | `‖x‖₂`, without overflow or underflow | `cblas_?nrm2` (routed) | `cblas_?nrm2` |
| `asum(io, T, x: ConstStrided(T)) Io.Cancelable!Float(T)` | `Σ (\|re xᵢ\| + \|im xᵢ\|)` | `cblas_?asum` (routed) | `cblas_?asum` |
| `sum(io, T, x: ConstStrided(T)) Io.Cancelable!Float(T)` | `Σ xᵢ` (complex: `Σ (re xᵢ + im xᵢ)`, the OpenBLAS `?sum`) | none | none |
| `asumWith(io, T, x: ConstStrided(T), s: Summation) Io.Cancelable!Float(T)` | `asum`, summed as `s` says | none | none |
| `sumWith(io, T, x: ConstStrided(T), s: Summation) Io.Cancelable!Float(T)` | `sum`, summed as `s` says | none | none |
| `index(io, T, comptime which: Extreme, x: ConstStrided(T)) Io.Cancelable!?usize` | position of the `which` extreme, the first on ties; null when `x` is empty | `cblas_i?amax` (not routed: the rstd NaN rule) | `cblas_i?amax`, `cblas_i?amin` |
| `extreme(io, T, comptime which: Extreme, x: ConstStrided(T)) Io.Cancelable!?Float(T)` | value of the `which` extreme; null when `x` is empty | none | none |
| `rot(io, T, x: Strided(T), y: Strided(T), c: Float(T), s: Float(T)) PairError!void` | applies the plane rotation `(c, s)` to `(x, y)` | `cblas_?rot` (routed) | `cblas_?rot` |
| `rotm(io, T, x: Strided(T), y: Strided(T), param: *const [5]T) LengthError!void` | applies the modified Givens rotation `param` | `cblas_?rotm` (routed) | `cblas_?rotm` |
| `rotg(T, a: *T, b: *T, c: *T, s: *T) void` | the rotation zeroing `b`: `c`, `s`, and `r` in `a` | `cblas_?rotg` (not routed) | `cblas_?rotg` |
| `zrotg(T, a: *T, b: T, c: *Float(T), s: *T) void` | `rotg` for complex | `cblas_?rotg` (not routed) | `cblas_?rotg` |
| `rotmg(T, d1: *T, d2: *T, x1: *T, y1: T, param: *[5]T) void` | the modified Givens rotation zeroing `y1` | `cblas_?rotmg` (not routed) | `cblas_?rotmg` |
| `cabs1(T, z: T) Float(T)` | `\|re z\| + \|im z\|` | none | none |
| `sbdot(io, x: ConstStrided(BFloat16), y: ConstStrided(BFloat16)) LengthError!f32` | `Σ xᵢ·yᵢ` of bfloat16, in `f32` | none | none |
| `bscal(io, alpha: BFloat16, x: Strided(BFloat16)) void` | `x ← αx`, bfloat16 | none | none |
| `sbtobf16(io, F, in: ConstStrided(F), out: Strided(BFloat16)) LengthError!void` | `f32` or `f64` to bfloat16, rounded to nearest even | none | none |
| `bf16to(io, F, in: ConstStrided(BFloat16), out: Strided(F)) LengthError!void` | bfloat16 to `f32` or `f64` | none | none |

#### Level 2

| Signature | Computes | Accelerate | MKL |
| --- | --- | --- | --- |
| `gemv(allocator, io, T, trans: Trans, alpha: T, a: []const T, lda: usize, x: ConstStrided(T), beta: T, y: Strided(T)) Error!void` | `y ← α·op(A)x + βy` | `cblas_?gemv` (routed) | `cblas_?gemv` |
| `gemvHalf(io, comptime kind: HalfPrecision, trans: Trans, alpha: kind.Out(), a: []const kind.In(), lda: usize, x: ConstStrided(kind.In()), beta: kind.Out(), y: Strided(kind.Out())) HalfError!void` | `gemv` with `f16` or bfloat16 `A` and `x` (`kind`) | none | none |
| `gbmv(allocator, io, T, trans: Trans, kl: usize, ku: usize, alpha: T, a: []const T, lda: usize, x: ConstStrided(T), beta: T, y: Strided(T)) Error!void` | `gemv` for band `A` (`kl`, `ku`) | `cblas_?gbmv` (routed) | `cblas_?gbmv` |
| `ger(allocator, io, T, alpha: T, x: ConstStrided(T), y: ConstStrided(T), a: []T, lda: usize) Error!void` | `A ← α·x·yᵀ + A` | `cblas_?ger`, `cblas_?geru` (routed) | `cblas_?ger`, `cblas_?geru` |
| `gerc(allocator, io, T, alpha: T, x: ConstStrided(T), y: ConstStrided(T), a: []T, lda: usize) Error!void` | `A ← α·x·yᴴ + A` | `cblas_?gerc` (routed) | `cblas_?gerc` |
| `symv(allocator, io, T, uplo: Uplo, alpha: T, a: []const T, lda: usize, x: ConstStrided(T), beta: T, y: Strided(T)) Error!void` | `y ← αAx + βy`, symmetric `A` | `cblas_?symv`, real (routed) | `cblas_?symv`, real |
| `hemv(allocator, io, T, uplo: Uplo, alpha: T, a: []const T, lda: usize, x: ConstStrided(T), beta: T, y: Strided(T)) Error!void` | `y ← αAx + βy`, Hermitian `A` | `cblas_?hemv` (routed) | `cblas_?hemv` |
| `sbmv(allocator, io, T, uplo: Uplo, k: usize, alpha: T, a: []const T, lda: usize, x: ConstStrided(T), beta: T, y: Strided(T)) Error!void` | `symv` for symmetric band `A` | `cblas_?sbmv`, real (routed) | `cblas_?sbmv` |
| `hbmv(allocator, io, T, uplo: Uplo, k: usize, alpha: T, a: []const T, lda: usize, x: ConstStrided(T), beta: T, y: Strided(T)) Error!void` | `hemv` for Hermitian band `A` | `cblas_?hbmv` (routed) | `cblas_?hbmv` |
| `spmv(allocator, io, T, uplo: Uplo, alpha: T, ap: []const T, x: ConstStrided(T), beta: T, y: Strided(T)) Error!void` | `symv` for packed `A` | `cblas_?spmv`, real (routed) | `cblas_?spmv` |
| `hpmv(allocator, io, T, uplo: Uplo, alpha: T, ap: []const T, x: ConstStrided(T), beta: T, y: Strided(T)) Error!void` | `hemv` for packed `A` | `cblas_?hpmv` (routed) | `cblas_?hpmv` |
| `trmv(allocator, io, T, uplo: Uplo, trans: Trans, diag: Diag, a: []const T, lda: usize, x: Strided(T)) Error!void` | `x ← op(A)x`, triangular `A` | `cblas_?trmv` (routed) | `cblas_?trmv` |
| `trsv(allocator, io, T, uplo: Uplo, trans: Trans, diag: Diag, a: []const T, lda: usize, x: Strided(T)) Error!void` | `x ← op(A)⁻¹x` | `cblas_?trsv` (routed) | `cblas_?trsv` |
| `tbmv(allocator, io, T, uplo: Uplo, trans: Trans, diag: Diag, k: usize, a: []const T, lda: usize, x: Strided(T)) Error!void` | `trmv` for triangular band `A` | `cblas_?tbmv` (routed) | `cblas_?tbmv` |
| `tbsv(allocator, io, T, uplo: Uplo, trans: Trans, diag: Diag, k: usize, a: []const T, lda: usize, x: Strided(T)) Error!void` | `trsv` for triangular band `A` | `cblas_?tbsv` (routed) | `cblas_?tbsv` |
| `tpmv(allocator, io, T, uplo: Uplo, trans: Trans, diag: Diag, ap: []const T, x: Strided(T)) Error!void` | `trmv` for packed `A` | `cblas_?tpmv` (routed) | `cblas_?tpmv` |
| `tpsv(allocator, io, T, uplo: Uplo, trans: Trans, diag: Diag, ap: []const T, x: Strided(T)) Error!void` | `trsv` for packed `A` | `cblas_?tpsv` (routed) | `cblas_?tpsv` |
| `syr(allocator, io, T, uplo: Uplo, alpha: T, x: ConstStrided(T), a: []T, lda: usize) Error!void` | `A ← α·x·xᵀ + A`, symmetric | `cblas_?syr`, real (routed) | `cblas_?syr` |
| `her(allocator, io, T, uplo: Uplo, alpha: Float(T), x: ConstStrided(T), a: []T, lda: usize) Error!void` | `A ← α·x·xᴴ + A`, Hermitian, real `α` | `cblas_?her` (routed) | `cblas_?her` |
| `spr(allocator, io, T, uplo: Uplo, alpha: T, x: ConstStrided(T), ap: []T) Error!void` | `syr` for packed `A` | `cblas_?spr`, real (routed) | `cblas_?spr` |
| `hpr(allocator, io, T, uplo: Uplo, alpha: Float(T), x: ConstStrided(T), ap: []T) Error!void` | `her` for packed `A` | `cblas_?hpr` (routed) | `cblas_?hpr` |
| `syr2(allocator, io, T, uplo: Uplo, alpha: T, x: ConstStrided(T), y: ConstStrided(T), a: []T, lda: usize) Error!void` | `A ← α·x·yᵀ + α·y·xᵀ + A` | `cblas_?syr2`, real (routed) | `cblas_?syr2` |
| `her2(allocator, io, T, uplo: Uplo, alpha: T, x: ConstStrided(T), y: ConstStrided(T), a: []T, lda: usize) Error!void` | `A ← α·x·yᴴ + conj(α)yxᴴ + A` | `cblas_?her2` (routed) | `cblas_?her2` |
| `spr2(allocator, io, T, uplo: Uplo, alpha: T, x: ConstStrided(T), y: ConstStrided(T), ap: []T) Error!void` | `syr2` for packed `A` | `cblas_?spr2`, real (routed) | `cblas_?spr2` |
| `hpr2(allocator, io, T, uplo: Uplo, alpha: T, x: ConstStrided(T), y: ConstStrided(T), ap: []T) Error!void` | `her2` for packed `A` | `cblas_?hpr2` (routed) | `cblas_?hpr2` |

#### Level 3

Each routine that allocates takes its packing space from `allocator` per call; on an allocator that hands such blocks back to the OS (`smp_allocator`, the Windows heap from 1 MiB, glibc past its mmap threshold) every call faults in fresh pages, 2 to 3 times the time of f32 `trsm` at n = 80 to 256 on Zen 3 ([#1032](https://github.com/randyos-org/rstd/issues/1032)). Give the plain calls a caching allocator, or repeated calls a `ScratchCache` through the `*With` forms ([#1481](https://github.com/randyos-org/rstd/issues/1481)), as OpenBLAS keeps a buffer pool.

| Signature | Computes | Accelerate | MKL |
| --- | --- | --- | --- |
| `gemm(allocator, io, T, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void` | `C ← α·op(A)op(B) + βC` | `cblas_?gemm` (routed) | `cblas_?gemm` |
| `gemm3m(allocator, io, T, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void` | `gemm` for complex, three real products | none | `cblas_?gemm3m` |
| `gemmt(allocator, io, T, uplo: Uplo, transa: Trans, transb: Trans, m: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void` | `gemm`, only the `uplo` triangle of `C` | none | `cblas_?gemmt` |
| `gemmHalf(allocator, io, comptime kind: HalfPrecision, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: kind.Out(), a: []const kind.In(), lda: usize, b: []const kind.In(), ldb: usize, beta: kind.Out(), c: []kind.Out(), ldc: usize) Error!void` | `gemm` with `f16` or bfloat16 inputs (`kind`) | none | `cblas_hgemm`, `cblas_gemm_bf16bf16f32` |
| `gemmtHalf(io, comptime kind: HalfPrecision, uplo: Uplo, transa: Trans, transb: Trans, m: usize, k: usize, alpha: kind.Out(), a: []const kind.In(), lda: usize, b: []const kind.In(), ldb: usize, beta: kind.Out(), c: []kind.Out(), ldc: usize) HalfError!void` | `gemmt` with `f16` or bfloat16 inputs | none | none |
| `symm(allocator, io, T, side: Side, uplo: Uplo, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void` | `C ← αAB + βC` or `αBA + βC`, symmetric `A` | `cblas_?symm` (routed) | `cblas_?symm` |
| `hemm(allocator, io, T, side: Side, uplo: Uplo, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void` | `symm`, Hermitian `A` | `cblas_?hemm` (routed) | `cblas_?hemm` |
| `symm3m(allocator, io, T, side: Side, uplo: Uplo, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void` | `symm` for complex, three real products | none | none |
| `hemm3m(allocator, io, T, side: Side, uplo: Uplo, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void` | `hemm` for complex, three real products | none | none |
| `syrk(allocator, io, T, uplo: Uplo, trans: Trans, n: usize, k: usize, alpha: T, a: []const T, lda: usize, beta: T, c: []T, ldc: usize) Error!void` | `C ← α·op(A)op(A)ᵀ + βC`, one triangle | `cblas_?syrk` (routed) | `cblas_?syrk` |
| `herk(allocator, io, T, uplo: Uplo, trans: Trans, n: usize, k: usize, alpha: Float(T), a: []const T, lda: usize, beta: Float(T), c: []T, ldc: usize) Error!void` | `C ← α·op(A)op(A)ᴴ + βC`, real `α`, `β` | `cblas_?herk` (routed) | `cblas_?herk` |
| `syr2k(allocator, io, T, uplo: Uplo, trans: Trans, n: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: T, c: []T, ldc: usize) Error!void` | `C ← α·op(A)op(B)ᵀ + α·op(B)op(A)ᵀ + βC` | `cblas_?syr2k` (routed) | `cblas_?syr2k` |
| `her2k(allocator, io, T, uplo: Uplo, trans: Trans, n: usize, k: usize, alpha: T, a: []const T, lda: usize, b: []const T, ldb: usize, beta: Float(T), c: []T, ldc: usize) Error!void` | `C ← α·op(A)op(B)ᴴ + conj(α)·op(B)op(A)ᴴ + βC` | `cblas_?her2k` (routed) | `cblas_?her2k` |
| `trmm(allocator, io, T, side: Side, uplo: Uplo, transa: Trans, diag: Diag, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []T, ldb: usize) Error!void` | `B ← α·op(A)B` or `α·B·op(A)`, triangular `A` | `cblas_?trmm` (routed) | `cblas_?trmm` |
| `trsm(allocator, io, T, side: Side, uplo: Uplo, transa: Trans, diag: Diag, m: usize, n: usize, alpha: T, a: []const T, lda: usize, b: []T, ldb: usize) Error!void` | `B ← α·op(A)⁻¹B` or `α·B·op(A)⁻¹` | `cblas_?trsm` (routed) | `cblas_?trsm` |
| `gemmBatch(allocator, io, T, groups: []const GemmGroup(T, T)) BatchError!void` | `gemm` over every product of every `Group` | none | `cblas_?gemm_batch` |
| `gemmHalfBatch(allocator, io, comptime kind: HalfPrecision, groups: []const GemmGroup(kind.In(), kind.Out())) BatchError!void` | `gemmBatch` with `f16` or bfloat16 inputs | none | none |
| `gemmBatchStrided(allocator, io, T, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: T, a: []const T, lda: usize, stride_a: usize, b: []const T, ldb: usize, stride_b: usize, beta: T, c: []T, ldc: usize, stride_c: usize, count: usize) Error!void` | `gemm` over `count` products at fixed strides | none | `cblas_?gemm_batch_strided` |
| `gemmHalfBatchStrided(allocator, io, comptime kind: HalfPrecision, transa: Trans, transb: Trans, m: usize, n: usize, k: usize, alpha: kind.Out(), a: []const kind.In(), lda: usize, stride_a: usize, b: []const kind.In(), ldb: usize, stride_b: usize, beta: kind.Out(), c: []kind.Out(), ldc: usize, stride_c: usize, count: usize) Error!void` | `gemmBatchStrided` with `f16` or bfloat16 inputs | none | none |
| `gemmWith(cache: *ScratchCache, io, T, ...)` and the like: a `*With` form of each routine above that takes `allocator` | that routine, its scratch from `cache` | as the routine | as the routine |

#### Extensions

| Signature | Computes | Accelerate | MKL |
| --- | --- | --- | --- |
| `geadd(io, T, m: usize, n: usize, alpha: T, a: []const T, lda: usize, beta: T, c: []T, ldc: usize, transa: Trans, transc: Trans) GeaddError!void` | `C ← α·op(A) + β·op(C)` | none | `mkl_?omatadd` |
| `omatcopy(io, T, trans: Trans, rows: usize, cols: usize, alpha: T, a: []const T, lda: usize, b: []T, ldb: usize) OmatcopyError!void` | `B ← α·op(A)`, out of place | none | `mkl_?omatcopy` |
| `imatcopy(allocator, io, T, trans: Trans, rows: usize, cols: usize, alpha: T, a: []T, lda: usize, ldb: usize) ImatcopyError!void` | `A ← α·op(A)`, in place | none | `mkl_?imatcopy` |
| `laswp(io, T, m: usize, n: usize, a: []T, lda: usize, first: usize, ipiv: ConstStrided(usize)) LaswpError!void` | swaps rows `first` to `first + len(ipiv)` of `A` as `ipiv` says | LAPACK `?laswp` | LAPACK `?laswp` |

### `kernels.lapack`

As `src/math/kernels/lapack/` has it today. Accelerate (the macOS 13.3 `$NEWLAPACK$ILP64`) and MKL have every routine under its LAPACK name; rstd routes only `potrf` to Accelerate so far.

Each routine below that takes `allocator` and `io` also has a `*With` form, `getrfWith(cache: *ScratchCache, io, T, ...)` and so on, which takes its scratch from a caller-owned `ScratchCache` and passes it to its level-3 calls, as the level 3 forms do ([#1482](https://github.com/randyos-org/rstd/issues/1482)).

#### Cholesky

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `potrf(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize) PotrfError!void` | `A = UᴴU` or `LLᴴ`, blocked | `?potrf` (Accelerate: routed) | OpenBLAS `interface/lapack/potrf.c`; ReLAPACK with `-Drelapack` |
| `potf2(T, uplo: Uplo, n: usize, a: []T, lda: usize) Potf2Error!void` | `potrf`, unblocked | `?potf2` | OpenBLAS `potf2.c` |
| `potrs(allocator, io, T, uplo: Uplo, n: usize, nrhs: usize, a: []const T, lda: usize, b: []T, ldb: usize) PotrsError!void` | solves `AX = B` from the `potrf` factor | `?potrs` | Reference-LAPACK `dpotrs.f` |
| `posv(allocator, io, T, uplo: Uplo, n: usize, nrhs: usize, a: []T, lda: usize, b: []T, ldb: usize) PosvError!void` | `potrf`, then `potrs` | `?posv` | Reference-LAPACK `dposv.f` (v0.2.0) |
| `pocon(allocator, io, T, uplo: Uplo, n: usize, a: []const T, lda: usize, anorm: Float(T)) PoconError!Float(T)` | reciprocal condition number from the `potrf` factor | `?pocon` | Reference-LAPACK `dpocon.f` (v0.2.0) |
| `potri(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize) PotriError!void` | `A⁻¹` from the `potrf` factor | `?potri` | OpenBLAS `potri.c` |
| `pbtrf(allocator, io, T, uplo: Uplo, n: usize, kd: usize, ab: []T, ldab: usize) PbtrfError!void` | `potrf` for band `A` (`kd`) | `?pbtrf` | the ReLAPACK recursive `pbtrf` |
| `pbtrs(allocator, io, T, uplo: Uplo, n: usize, kd: usize, nrhs: usize, ab: []const T, ldab: usize, b: []T, ldb: usize) PbtrsError!void` | solves from the `pbtrf` factor | `?pbtrs` | Reference-LAPACK `dpbtrs.f` (v0.2.0) |
| `pptrf(allocator, io, T, uplo: Uplo, n: usize, ap: []T) PptrfError!void` | `potrf` for packed `A` | `?pptrf` | Reference-LAPACK `dpptrf.f` (v0.2.0) |
| `pptrs(allocator, io, T, uplo: Uplo, n: usize, nrhs: usize, ap: []const T, b: []T, ldb: usize) PptrsError!void` | solves from the `pptrf` factor | `?pptrs` | Reference-LAPACK `dpptrs.f` (v0.2.0) |
| `pstrf(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize, piv: []usize, tol: Float(T)) PstrfError!usize` | `Pᵀ·A·P = UᴴU` or `LLᴴ`, complete pivoting, blocked; returns the rank | `?pstrf` | Reference-LAPACK `dpstrf.f`, `?pstf2` as its single block |

#### LU

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `getrf(allocator, io, T, m: usize, n: usize, a: []T, lda: usize, ipiv: []usize) GetrfError!?usize` | `PA = LU`, partial pivoting; the first zero `U(i, i)`, if any | `?getrf` | ReLAPACK `dgetrf.c` (#1297); OpenBLAS `getrf_single.c`, `getrf_parallel.c` by `algorithms.zig` |
| `getrs(allocator, io, T, trans: Trans, n: usize, nrhs: usize, a: []const T, lda: usize, ipiv: []const usize, b: []T, ldb: usize) GetrsError!void` | solves `op(A)X = B` from the `getrf` factor | `?getrs` | OpenBLAS `getrs` |
| `gesv(allocator, io, T, n: usize, nrhs: usize, a: []T, lda: usize, ipiv: []usize, b: []T, ldb: usize) GesvError!void` | `getrf`, then `getrs` | `?gesv` | OpenBLAS `gesv` |
| `gerfs(allocator, io, T, trans: Trans, n: usize, nrhs: usize, a: []const T, lda: usize, af: []const T, ldaf: usize, ipiv: []const usize, b: []const T, ldb: usize, x: []T, ldx: usize, ferr: []Float(T), berr: []Float(T)) GerfsError!void` | refines the `X` of `getrs` by `af`, the `getrf` factor, with the backward error and forward bound of each column (`lacn2`) | `?gerfs` | Reference-LAPACK `dgerfs.f`, `zgerfs.f` (v0.2.0) |
| `gesvx(allocator, io, T, fact: FactorizationInput, trans: Trans, n: usize, nrhs: usize, a: []T, lda: usize, af: []T, ldaf: usize, ipiv: []usize, equed: *Equilibration, r: []Float(T), c: []Float(T), b: []T, ldb: usize, x: []T, ldx: usize, ferr: []Float(T), berr: []Float(T)) GesvxError!LuSolveReport(Float(T))` | `gesv` with equilibration (`geequ`, `laqge`), refinement (`gerfs`) and error bounds; reports `rcond` (`gecon`), the pivot growth and a singular or ill-conditioned `A` | `?gesvx` | Reference-LAPACK `dgesvx.f`, `zgesvx.f` (v0.2.0) |
| `getri(allocator, io, T, n: usize, a: []T, lda: usize, ipiv: []const usize) GetriError!void` | `A⁻¹` from the `getrf` factor | `?getri` | Reference-LAPACK `dgetri.f` |
| `gbtrf(T, m: usize, n: usize, kl: usize, ku: usize, ab: []T, ldab: usize, ipiv: []usize) GbtrfError!?usize` | `getrf` for band `A` (`kl`, `ku`) | `?gbtrf` | Reference-LAPACK `dgbtf2.f` |
| `gbtrs(allocator, io, T, trans: Trans, n: usize, kl: usize, ku: usize, nrhs: usize, ab: []const T, ldab: usize, ipiv: []const usize, b: []T, ldb: usize) GbtrsError!void` | solves from the `gbtrf` factor | `?gbtrs` | Reference-LAPACK `dgbtrs.f` (v0.2.0) |
| `gbsv(allocator, io, T, n: usize, kl: usize, ku: usize, nrhs: usize, ab: []T, ldab: usize, ipiv: []usize, b: []T, ldb: usize) GbsvError!void` | `gbtrf`, then `gbtrs` | `?gbsv` | Reference-LAPACK `dgbsv.f` (v0.2.0) |
| `getrfComplete(io, T, m: usize, n: usize, a: []T, lda: usize, ipiv: []usize, jpiv: []usize) GetrfCompleteError!usize` | `PAQ = LU`, complete pivoting, unblocked, its trailing updates threaded; returns the rank | none (the LAPACK `?getc2` perturbs small pivots) | faer `lu/full_pivoting/factor.rs` (v0.2.0) |
| `getrsComplete(allocator, io, T, trans: Trans, n: usize, nrhs: usize, a: []const T, lda: usize, ipiv: []const usize, jpiv: []const usize, b: []T, ldb: usize) GetrsCompleteError!void` | solves `op(A)X = B` from the `getrfComplete` factor | none | faer `lu/full_pivoting/solve.rs` (v0.2.0) |

#### Triangular

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `trtri(allocator, io, T, uplo: Uplo, diag: Diag, n: usize, a: []T, lda: usize) TrtriError!void` | `A⁻¹`, triangular, blocked | `?trtri` | OpenBLAS `trtri.c`; ReLAPACK with `-Drelapack` |
| `trti2(T, uplo: Uplo, diag: Diag, n: usize, a: []T, lda: usize) ArgError!void` | `trtri`, unblocked | `?trti2` | OpenBLAS `trti2.c` |
| `lauum(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize) LauumError!void` | `UUᴴ` or `LᴴL`, blocked | `?lauum` | OpenBLAS `lauum.c`; ReLAPACK with `-Drelapack` |
| `lauu2(T, uplo: Uplo, n: usize, a: []T, lda: usize) ArgError!void` | `lauum`, unblocked | `?lauu2` | OpenBLAS `lauu2.c` |
| `trtrs(allocator, io, T, uplo: Uplo, trans: Trans, diag: Diag, n: usize, nrhs: usize, a: []const T, lda: usize, b: []T, ldb: usize) TrtrsError!void` | solves `op(A)X = B`, triangular `A` | `?trtrs` | OpenBLAS `trtrs.c` |
| `trcon(allocator, io, T, norm: NormType, uplo: Uplo, diag: Diag, n: usize, a: []const T, lda: usize) TrconError!Float(T)` | reciprocal condition number of triangular `A` | `?trcon` | Reference-LAPACK `dtrcon.f` (v0.2.0) |

#### Symmetric indefinite

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `sytrf(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize, ipiv: []Pivot) SytrfError!?usize` | `A = U·D·Uᵀ` or `L·D·Lᵀ`, Bunch-Kaufman; the first zero pivot, if any | `?sytrf` | Reference-LAPACK `dsytrf.f` |
| `hetrf(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize, ipiv: []Pivot) SytrfError!?usize` | `sytrf` for Hermitian `A` | `?hetrf` | Reference-LAPACK `zhetrf.f` |
| `sytrfRook(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize, ipiv: []Pivot) SytrfError!?usize` | `sytrf` with rook pivoting | `?sytrf_rook` | Reference-LAPACK `dsytrf_rook.f` |
| `hetrfRook(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize, ipiv: []Pivot) SytrfError!?usize` | `hetrf` with rook pivoting | `?hetrf_rook` | Reference-LAPACK `zhetrf_rook.f` |
| `sytrs(T, uplo: Uplo, n: usize, nrhs: usize, a: []const T, lda: usize, ipiv: []const Pivot, b: []T, ldb: usize) SytrsError!void`, `hetrs`, `sytrsRook` | solves from the `sytrf` (`sytrfRook`) factor | `?sytrs`, `?hetrs`, `?sytrs_rook` | Reference-LAPACK `dsytrs.f`, `dsytrs_rook.f` (v0.2.0) |
| `sysv(allocator, io, T, uplo: Uplo, n: usize, nrhs: usize, a: []T, lda: usize, ipiv: []Pivot, b: []T, ldb: usize) SysvError!void`, `hesv` | `sytrf` (`hetrf`), then `sytrs` (`hetrs`) | `?sysv`, `?hesv` | Reference-LAPACK `dsysv.f`, `zhesv.f`, over `?SYTRS` (v0.2.0) |
| `sytri(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize, ipiv: []const Pivot) SytriError!void` | `A⁻¹` from the `sytrf` factor | `?sytri`, `?hetri` | Reference-LAPACK `dsytri.f`, `zhetri.f` (v0.2.0) |
| `sygst(allocator, io, T, problem: GeneralizedProblem, uplo: Uplo, n: usize, a: []T, lda: usize, b: []const T, ldb: usize) SygstError!void` | reduces `Ax = λBx` (and the other `problem`s) to standard form, `B` from `potrf` | `?sygst` | the ReLAPACK recursive `sygst` |
| `hegst(allocator, io, T, problem: GeneralizedProblem, uplo: Uplo, n: usize, a: []T, lda: usize, b: []const T, ldb: usize) SygstError!void` | `sygst` for Hermitian `A` | `?hegst` | the ReLAPACK recursive `hegst` |

#### QR and LQ

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `geqrf(allocator, io, T, m: usize, n: usize, a: []T, lda: usize, tau: []T) GeqrfError!void` | `A = QR`, `Q` as reflectors and `tau` | `?geqrf` | the faer v0.24.4 staircase QR |
| `orgqr(allocator, io, T, m: usize, n: usize, k: usize, a: []T, lda: usize, tau: []const T) OrgqrError!void` | forms `Q` from the `geqrf` reflectors | `?orgqr` | faer v0.24.4 |
| `ungqr(allocator, io, T, m: usize, n: usize, k: usize, a: []T, lda: usize, tau: []const T) OrgqrError!void` | `orgqr` for complex | `?ungqr` | faer v0.24.4 |
| `ormqr(allocator, io, T, side: Side, trans: Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmqrError!void` | `C ← op(Q)C` or `C·op(Q)` | `?ormqr` | faer v0.24.4 |
| `unmqr(allocator, io, T, side: Side, trans: Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmqrError!void` | `ormqr` for complex | `?unmqr` | faer v0.24.4 |
| `gelqf(allocator, io, T, m: usize, n: usize, a: []T, lda: usize, tau: []T) GelqfError!void` | `A = LQ` | `?gelqf` | libflame 5.2.0 `FLA_LQ_UT` |
| `orglq(allocator, io, T, m: usize, n: usize, k: usize, a: []T, lda: usize, tau: []const T) OrglqError!void` | forms `Q` from the `gelqf` reflectors | `?orglq` | libflame 5.2.0 |
| `unglq(allocator, io, T, m: usize, n: usize, k: usize, a: []T, lda: usize, tau: []const T) OrglqError!void` | `orglq` for complex | `?unglq` | libflame 5.2.0 |
| `ormlq(allocator, io, T, side: Side, trans: Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmlqError!void` | `C ← op(Q)C` or `C·op(Q)`, the LQ `Q` | `?ormlq` | libflame 5.2.0 |
| `unmlq(allocator, io, T, side: Side, trans: Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmlqError!void` | `ormlq` for complex | `?unmlq` | libflame 5.2.0 |
| `gerqf(allocator, io, T, m: usize, n: usize, a: []T, lda: usize, tau: []T) GerqfError!void` | `A = RQ` | `?gerqf` | `gelqf` on `A` reversed (v0.2.0) |
| `orgrq(allocator, io, T, m: usize, n: usize, k: usize, a: []T, lda: usize, tau: []const T) OrgrqError!void` | forms `Q` from the `gerqf` reflectors | `?orgrq` | `orglq` reversed (v0.2.0) |
| `ungrq(allocator, io, T, m: usize, n: usize, k: usize, a: []T, lda: usize, tau: []const T) OrgrqError!void` | `orgrq` for complex | `?ungrq` | `orglq` reversed (v0.2.0) |
| `ormrq(allocator, io, T, side: Side, trans: Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmrqError!void` | `C ← op(Q)C` or `C·op(Q)`, the RQ `Q` | `?ormrq` | `ormlq` reversed (v0.2.0) |
| `unmrq(allocator, io, T, side: Side, trans: Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmrqError!void` | `ormrq` for complex | `?unmrq` | `ormlq` reversed (v0.2.0) |
| `ggqrf(allocator, io, T, n: usize, m: usize, p: usize, a: []T, lda: usize, taua: []T, b: []T, ldb: usize, taub: []T) GgqrfError!void` | `A = QR`, `B = QTZ` | `?ggqrf` | Reference-LAPACK `dggqrf.f` (v0.2.0) |
| `ggrqf(allocator, io, T, m: usize, p: usize, n: usize, a: []T, lda: usize, taua: []T, b: []T, ldb: usize, taub: []T) GgrqfError!void` | `A = RQ`, `B = ZTQ` | `?ggrqf` | Reference-LAPACK `dggrqf.f` (v0.2.0) |
| `geqp3(allocator, io, T, m: usize, n: usize, a: []T, lda: usize, jpvt: []usize, tau: []T) Geqp3Error!void` | `AP = QR`, column pivoting | `?geqp3` | the faer v0.24.4 pivoted QR |

#### Least squares

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `gels(allocator, io, T, trans: Trans, m: usize, n: usize, nrhs: usize, a: []T, lda: usize, b: []T, ldb: usize) GelsError!void` | the least-squares or minimum-norm solution, full rank, by QR or LQ | `?gels` | faer v0.24.4 `qr/no_pivoting/solve.rs` |
| `gelsy(allocator, io, T, m: usize, n: usize, nrhs: usize, a: []T, lda: usize, b: []T, ldb: usize, jpvt: []usize, rcond: Float(T)) GelsyError!usize` | the least-squares solution, any rank, by pivoted QR; returns the rank | `?gelsy` | Reference-LAPACK `dgelsy.f` over the faer pivoted QR |
| `gelss(allocator, io, T, m: usize, n: usize, nrhs: usize, a: []T, lda: usize, b: []T, ldb: usize, s: []Float(T), rcond: Float(T)) GelssError!usize` | `gelsd` by QR iteration | `?gelss` | Reference-LAPACK `dgelss.f` over the rstd SVD (v0.2.0) |
| `gelsd(allocator, io, T, m: usize, n: usize, nrhs: usize, a: []T, lda: usize, b: []T, ldb: usize, s: []Float(T), rcond: Float(T)) GelsdError!usize` | the least-squares solution, any rank, by SVD (divide and conquer); returns the rank | `?gelsd` | Reference-LAPACK `dgelsd.f` over the rstd divide-and-conquer SVD (v0.2.0) |
| `gglse(allocator, io, T, m: usize, n: usize, p: usize, a: []T, lda: usize, b: []T, ldb: usize, c: []T, d: []T, x: []T) GglseError!void` | the least-squares solution with equality constraints `Bx = d` | `?gglse` | Reference-LAPACK `dgglse.f` over `ggrqf` (v0.2.0) |
| `ggglm(allocator, io, T, n: usize, m: usize, p: usize, a: []T, lda: usize, b: []T, ldb: usize, d: []T, x: []T, y: []T) GgglmError!void` | general Gauss-Markov linear model | `?ggglm` | Reference-LAPACK `dggglm.f` over `ggqrf` (v0.2.0) |

#### Symmetric eigenproblems

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `syevd(allocator, io, T, jobz: VectorJob, uplo: Uplo, n: usize, a: []T, lda: usize, w: []Float(T)) SyevError!void` | eigenvalues, and vectors if `jobz`, of symmetric `A`, divide and conquer | `?syevd` | Reference-LAPACK `dsyevd.f` arguments over `sytrd`, `stebr` |
| `heevd(allocator, io, T, jobz: VectorJob, uplo: Uplo, n: usize, a: []T, lda: usize, w: []Float(T)) SyevError!void` | `syevd` for Hermitian `A` | `?heevd` | Reference-LAPACK `zheevd.f` |
| `syev(allocator, io, T, jobz: VectorJob, uplo: Uplo, n: usize, a: []T, lda: usize, w: []Float(T)) SyevError!void` | `syevd` by QR iteration | `?syev` | Reference-LAPACK `dsyev.f` |
| `heev(allocator, io, T, jobz: VectorJob, uplo: Uplo, n: usize, a: []T, lda: usize, w: []Float(T)) SyevError!void` | `syev` for Hermitian `A` | `?heev` | Reference-LAPACK `zheev.f` |
| `sygv(allocator, io, T, problem: GeneralizedProblem, jobz: VectorJob, uplo: Uplo, n: usize, a: []T, lda: usize, b: []T, ldb: usize, w: []Float(T)) SygvError!void`, `sygvd`, `hegv`, `hegvd` | the Hermitian definite pencil by `potrf`, `sygst` and `syev` (`syevd`) | `?sygv`, `?sygvd`, `?hegv`, `?hegvd` | Reference-LAPACK `dsygv.f`, `dsygvd.f` (v0.2.0) |
| `sytrd(allocator, io, T, uplo: Uplo, n: usize, a: []T, lda: usize, d: []Float(T), e: []Float(T), tau: []T) SytrdError!void`, `hetrd` | `Qᴴ·A·Q = T` tridiagonal, blocked | `?sytrd`, `?hetrd` | Reference-LAPACK `dsytrd.f` (v0.2.0) |
| `ormtr(allocator, io, T, side: Side, uplo: Uplo, trans: Trans, m: usize, n: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmtrError!void`, `unmtr` | `C ← op(Q)C` or `C·op(Q)` with the `Q` of `sytrd` | `?ormtr`, `?unmtr` | Reference-LAPACK `dormtr.f` over `ormqr` and a QL `ormql` by reversal (v0.2.0) |
| `stebz(allocator, F, range: SpectrumRange(F), order: SpectrumOrder, d: []const F, e: []const F, abstol: F, w: []F, iblock: []usize, isplit: []usize) StebzError!BisectedEigenvalues` | selected eigenvalues of a symmetric tridiagonal by bisection, with their split blocks | `?stebz` | Reference-LAPACK `dstebz.f`, `dlaebz.f` (v0.2.0) |
| `stein(allocator, io, T, d: []const Float(T), e: []const Float(T), w: []const Float(T), iblock: []const usize, isplit: []const usize, z: []T, ldz: usize, ifail: []usize) SteinError!usize` | eigenvectors of a symmetric tridiagonal for the eigenvalues of `stebz` by inverse iteration; returns how many did not converge, listed in `ifail` | `?stein` | Reference-LAPACK `dstein.f`, `zstein.f` (v0.2.0) |
| `stemr(allocator, T, jobz: VectorJob, range: SpectrumRange(Float(T)), n: usize, d: []Float(T), e: []Float(T), w: []Float(T), z: []T, ldz: usize, isuppz: [][2]usize, tryrac: bool) StemrError!MrrrEigenpairs` | selected eigenvalues and vectors of a symmetric tridiagonal by MRRR (`larre`, `larrv`), to high relative accuracy where `T` warrants it (`larrr`); real or complex `Z` | `?stemr` | Reference-LAPACK `dstemr.f`, `zstemr.f` (v0.2.0) |
| `syevx(allocator, io, T, jobz: VectorJob, range: SpectrumRange(Float(T)), uplo: Uplo, n: usize, a: []T, lda: usize, abstol: Float(T), w: []Float(T), z: []T, ldz: usize, ifail: []usize) SyevxError!SelectedEigenpairs`, `heevx` | selected eigenvalues and vectors by bisection and inverse iteration (`stebz`, `stein`), or every one by the QR algorithm | `?syevx`, `?heevx` | Reference-LAPACK `dsyevx.f`, `zheevx.f` (v0.2.0) |
| `syevr(allocator, io, T, jobz: VectorJob, range: SpectrumRange(Float(T)), uplo: Uplo, n: usize, a: []T, lda: usize, abstol: Float(T), w: []Float(T), z: []T, ldz: usize, isuppz: [][2]usize) SyevrError!SelectedEigenpairs`, `heevr` | selected eigenvalues and vectors: every one by MRRR (`stemr`), a range (or a failure of MRRR) by bisection and inverse iteration as `syevx` | `?syevr`, `?heevr` | Reference-LAPACK `dsyevr.f`, `zheevr.f` (v0.2.0) |

#### Nonsymmetric eigenproblems

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `geev(allocator, io, T, jobvl: VectorJob, jobvr: VectorJob, n: usize, a: []T, lda: usize, w: Eigenvalues(T), vl: []T, ldvl: usize, vr: []T, ldvr: usize, unconverged: ?*usize) GeevError!void` | eigenvalues, and left or right vectors, of general `A` | `?geev` | the faer v0.24.4 Schur form, behind the `dgeev.f` arguments |
| `geevx(allocator, io, T, job: Balancing, jobvl: VectorJob, jobvr: VectorJob, n: usize, a: []T, lda: usize, w: Eigenvalues(T), vl: []T, ldvl: usize, vr: []T, ldvr: usize, scale: []Float(T), rconde: ?[]Float(T), rcondv: ?[]Float(T), unconverged: ?*usize) GeevxError!BalancedEigenproblem(Float(T))` | `geev` with a balancing job, `ABNRM` and the condition numbers (`SENSE` by which of `rconde`, `rcondv` are given) | `?geevx` | Reference-LAPACK `dgeevx.f`, `zgeevx.f` over the `geev` pipeline and `trsna` (v0.2.0) |
| `hseqr(io, T, job: SchurJob, compz: SchurVectors, n: usize, lo: usize, hi: usize, h: []T, ldh: usize, w: Eigenvalues(T), z: []T, ldz: usize, unconverged: ?*usize) HseqrError!void` | Schur form of a Hessenberg matrix | `?hseqr` | the faer v0.24.4 QR iterations |
| `gees(allocator, io, T, jobvs: VectorJob, select: ?EigenvalueSelector(T), n: usize, a: []T, lda: usize, w: Eigenvalues(T), vs: []T, ldvs: usize, unconverged: ?*usize) GeesError!usize` | Schur form `A = Z·T·Zᴴ`, sorted by `select`; returns the count selected | `?gees` | Reference-LAPACK `dgees.f` |
| `trevc3(allocator, io, T, side: EigenvectorSide, howmny: EigenvectorSelection, select: ?[]bool, n: usize, t: []T, ldt: usize, vl: []T, ldvl: usize, vr: []T, ldvr: usize, mm: usize) Trevc3Error!usize` | eigenvectors of a Schur form | `?trevc3` | Reference-LAPACK `dtrevc3.f` |
| `trevc(allocator, io, T, side: EigenvectorSide, howmny: EigenvectorSelection, select: ?[]bool, n: usize, t: []T, ldt: usize, vl: []T, ldvl: usize, vr: []T, ldvr: usize, mm: usize) Trevc3Error!usize` | `trevc3` | `?trevc` | Reference-LAPACK `dtrevc3.f` |
| `gebal(io, T, job: Balancing, n: usize, a: []T, lda: usize, scale: []Float(T)) GebalError!BalancedRange` | balances `A`; returns the block `lo..hi` | `?gebal` | Reference-LAPACK `dgebal.f` |
| `gebak(io, T, job: Balancing, side: Side, n: usize, lo: usize, hi: usize, scale: []const Float(T), m: usize, v: []T, ldv: usize) GebakError!void` | undoes `gebal` on eigenvectors | `?gebak` | Reference-LAPACK `dgebak.f` |
| `gehrd(allocator, io, T, n: usize, lo: usize, hi: usize, a: []T, lda: usize, tau: []T) GehrdError!void` | `A = Q·H·Qᴴ`, Hessenberg | `?gehrd` | faer v0.24.4 `evd/hessenberg.rs` |
| `orghr(allocator, io, T, n: usize, lo: usize, hi: usize, a: []T, lda: usize, tau: []const T) OrghrError!void` | forms `Q` from `gehrd` | `?orghr` | faer v0.24.4 |
| `unghr(allocator, io, T, n: usize, lo: usize, hi: usize, a: []T, lda: usize, tau: []const T) OrghrError!void` | `orghr` for complex | `?unghr` | faer v0.24.4 |
| `trexc(io, T, compq: ReorderVectors, n: usize, t: []T, ldt: usize, q: []T, ldq: usize, ifst: *usize, ilst: *usize) TrexcError!void` | moves one block of a Schur form | `?trexc` | Reference-LAPACK `dtrexc.f` |
| `trsen(allocator, io, T, job: ConditionJob, compq: ReorderVectors, select: []const bool, n: usize, t_in: []T, ldt: usize, q: []T, ldq: usize, w: Eigenvalues(T)) TrsenError!ReorderedSchur(T)` | reorders a Schur form by `select`, with condition numbers | `?trsen` | Reference-LAPACK `dtrsen.f` |
| `trsna(allocator, io, T, job: TrsnaJob, select: ?[]const bool, n: usize, t: []const T, ldt: usize, vl: []const T, ldvl: usize, vr: []const T, ldvr: usize, s: []Float(T), sep: []Float(T)) TrsnaError!usize` | condition numbers of selected eigenvalues and eigenvectors of a Schur form | `?trsna` | Reference-LAPACK `dtrsna.f`, `ztrsna.f` (v0.2.0) |
| `trsyl(allocator, io, T, trana: Trans, tranb: Trans, isgn: isize, m: usize, n: usize, a: []const T, lda: usize, b: []const T, ldb: usize, c: []T, ldc: usize) TrsylError!SylvesterSolution(Float(T))` | solves `op(A)X ± X·op(B) = scale·C` | `?trsyl` | ReLAPACK `dtrsyl.c` |
| `tgsyl(allocator, io, T, trans: Trans, ijob: usize, m: usize, n: usize, a: []const T, lda: usize, b: []const T, ldb: usize, c: []T, ldc: usize, d: []const T, ldd: usize, e: []const T, lde: usize, f: []T, ldf: usize) TgsylError!GeneralizedSylvesterSolution(Float(T))` | the generalized Sylvester equation, with its `dif` estimate | `?tgsyl` | ReLAPACK `dtgsyl.c` |
| `gghrd(T, compq: SchurVectors, compz: SchurVectors, n: usize, lo: usize, hi: usize, a: []T, lda: usize, b: []T, ldb: usize, q: []T, ldq: usize, z: []T, ldz: usize) GghrdError!void` | `(A, B)` to Hessenberg-triangular form | `?gghrd` | faer v0.24.4, unblocked (v0.2.0) |
| `hgeqzComplex(T, job: SchurJob, compq: SchurVectors, compz: SchurVectors, n: usize, lo: usize, hi: usize, h: []T, ldh: usize, t: []T, ldt: usize, alpha: []T, beta: []T, q: []T, ldq: usize, z: []T, ldz: usize) HgeqzError!void`, `hgeqzReal(io, T, ...)` (`alphar`, `alphai`) | the QZ iteration: the generalized Schur form | `?hgeqz` | faer v0.24.4 with the `?hgeqz.f` ranges (v0.2.0) |
| `ggevComplex(allocator, io, T, jobvl: VectorJob, jobvr: VectorJob, n: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: []T, beta: []T, vl: []T, ldvl: usize, vr: []T, ldvr: usize) GgevError!void`, `ggevReal(...)` (`alphar`, `alphai`) | generalized eigenvalues `α/β`, and vectors | `?ggev` | the faer v0.24.4 driver (v0.2.0) |
| `ggesComplex(allocator, io, T, jobvsl: VectorJob, jobvsr: VectorJob, n: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: []T, beta: []T, vsl: []T, ldvsl: usize, vsr: []T, ldvsr: usize) GgevError!void`, `ggesReal(...)` | the generalized Schur form, unordered | `?gges` | faer v0.24.4 (v0.2.0) |
| `gges(allocator, io, T, jobvsl: VectorJob, jobvsr: VectorJob, select: ?PairSelector(T), n: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: Eigenvalues(T), beta: []T, vsl: []T, ldvsl: usize, vsr: []T, ldvsr: usize) GgesError!usize` | `ggesComplex` or `ggesReal` sorted by `select`; returns the count selected | `?gges` | Reference-LAPACK `dgges.f`, `zgges.f` over `tgsen` (v0.2.0) |
| `tgexc(allocator, io, T, compq: ReorderVectors, compz: ReorderVectors, n: usize, a: []T, lda: usize, b: []T, ldb: usize, q: []T, ldq: usize, z: []T, ldz: usize, ifst: *usize, ilst: *usize) TgexcError!void` | moves one block of a generalized Schur form | `?tgexc` | Reference-LAPACK `dtgexc.f` (v0.2.0) |
| `tgsen(allocator, io, T, job: TgsenJob, compq: ReorderVectors, compz: ReorderVectors, select: []const bool, n: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: Eigenvalues(T), beta: []T, q: []T, ldq: usize, z: []T, ldz: usize) TgsenError!ReorderedPencil(Float(T))` | reorders a generalized Schur form by `select`, with condition estimates | `?tgsen` | Reference-LAPACK `dtgsen.f` (v0.2.0) |

#### SVD

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `gesvd(allocator, io, T, jobu: SingularVectorJob, jobvt: SingularVectorJob, m: usize, n: usize, a: []T, lda: usize, s: []Float(T), u: []T, ldu: usize, vt: []T, ldvt: usize, unconverged: ?*usize) GesvdError!void` | `A = U·Σ·Vᴴ`, by the arguments of QR iteration | `?gesvd` | the faer v0.24.4 SVD (bidiagonal divide and conquer, the Reference-LAPACK `bdsqr` as its QR iteration), behind the `dgesvd.f` arguments, jobs and scaling |
| `gesdd(allocator, io, T, jobz: SingularVectorJob, m: usize, n: usize, a: []T, lda: usize, s: []Float(T), u: []T, ldu: usize, vt: []T, ldvt: usize) GesddError!void` | `gesvd` with the arguments of the divide-and-conquer driver | `?gesdd` | the faer v0.24.4 SVD, behind the `dgesdd.f` arguments, jobs and scaling |
| `gesvdx(allocator, io, T, jobu: VectorJob, jobvt: VectorJob, range: SpectrumRange(Float(T)), m: usize, n: usize, a: []T, lda: usize, s: []Float(T), u: []T, ldu: usize, vt: []T, ldvt: usize) GesvdxError!usize` | selected singular values and vectors; returns the count | `?gesvdx` | Reference-LAPACK `dgesvdx.f` arguments and scaling over the faer v0.24.4 reduction and `bdsvdx` (v0.2.0) |
| `gesvj(allocator, io, T, shape: MatrixShape, jobu: LeftJob(Float(T)), jobv: RotationJob, m: usize, n: usize, a: []T, lda: usize, sva: []Float(T), mv: usize, v: []T, ldv: usize) GesvjError!Jacobi(Float(T))` | the SVD by one-sided Jacobi (`n <= m`), `scale * sva` the singular values, `U` over `A`; real and complex | `?gesvj` | Reference-LAPACK `dgesvj.f`, `dgsvj0.f`, `dgsvj1.f`, `zgesvj.f`, `zgsvj0.f`, `zgsvj1.f` (v0.2.0) |
| `gejsv(allocator, io, T, joba: Accuracy, jobu: LeftVectors, jobv: RightVectors, options: JacobiOptions, m: usize, n: usize, a: []T, lda: usize, sva: []Float(T), u: []T, ldu: usize, v: []T, ldv: usize) GejsvError!Preconditioned(Float(T))` | the SVD by preconditioned Jacobi (`n <= m`), high relative accuracy; `options` the reference `JOBR`, `JOBT`, `JOBP`; real and complex | `?gejsv` | Reference-LAPACK `dgejsv.f`, `zgejsv.f` (v0.2.0) |
| `ggsvd3(allocator, io, T, jobu: VectorJob, jobv: VectorJob, jobq: VectorJob, m: usize, n: usize, p: usize, a: []T, lda: usize, b: []T, ldb: usize, alpha: []Float(T), beta: []Float(T), u: []T, ldu: usize, v: []T, ldv: usize, q: []T, ldq: usize, order: []usize) Ggsvd3Error!GsvdRanks` | generalized SVD of `(A, B)`; `order` the reference `IWORK` | `?ggsvd3` | Reference-LAPACK `dggsvd3.f`, `zggsvd3.f` over `ggsvp3` and `tgsja` (v0.2.0) |

#### Auxiliary

| Signature | Computes | LAPACK name (Accelerate, MKL) | rstd source |
| --- | --- | --- | --- |
| `lange(allocator, io, T, norm: NormType, m: usize, n: usize, a: []const T, lda: usize) LangeError!Float(T)` | `‖A‖` by `norm`: max, one, infinity or Frobenius | `?lange` | Reference-LAPACK `dlange.f` |
| `lansy(allocator, io, T, norm: NormType, uplo: Uplo, n: usize, a: []const T, lda: usize) LansyError!Float(T)`, `lanhe` | `lange` for symmetric (Hermitian) `A` from one triangle | `?lansy`, `?lanhe` | Reference-LAPACK `dlansy.f`, `zlanhe.f` (v0.2.0) |
| `lantr(allocator, io, T, norm: NormType, uplo: Uplo, diag: Diag, m: usize, n: usize, a: []const T, lda: usize) LantrError!Float(T)` | `lange` for trapezoidal `A` | `?lantr` | Reference-LAPACK `dlantr.f` (v0.2.0) |
| `gecon(allocator, io, T, norm: NormType, n: usize, a: []const T, lda: usize, anorm: Float(T)) GeconError!Float(T)` | reciprocal condition number from the `getrf` factor | `?gecon` | Reference-LAPACK `dgecon.f` |
| `geequ(T, m: usize, n: usize, a: []const T, lda: usize, r: []Float(T), c: []Float(T)) GeequError!Scaling(Float(T))` | row and column factors that equilibrate `A`, with `rowcnd`, `colcnd`, `amax`; a zero row or column is an error | `?geequ` | Reference-LAPACK `dgeequ.f` |
| `laqge(T, m: usize, n: usize, a: []T, lda: usize, r: []const Float(T), c: []const Float(T), scaling: Scaling(Float(T))) LaqgeError!Equilibration` | applies the `geequ` factors where they matter; returns what it scaled | `?laqge` | Reference-LAPACK `dlaqge.f` |
| `laset(T, uplo: ?Uplo, m: usize, n: usize, alpha: T, beta: T, a: []T, lda: usize) LasetError!void` | off-diagonal `alpha`, diagonal `beta` | `?laset` | Reference-LAPACK `dlaset.f` |
| `lapy2(F, x: F, y: F) F` | `sqrt(x² + y²)` without overflow | `?lapy2` | Reference-LAPACK `dlapy2.f` |

#### Backlog ([#623](https://github.com/randyos-org/rstd/issues/623))

Each in Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/`, as OpenBLAS ships it; modified BSD), the source of its port, and in the Accelerate and MKL LAPACK under the name shown. Complex forms take the same signature (`he` for `sy` where LAPACK names them so).

| Signature | Computes | LAPACK name (Accelerate, MKL) |
| --- | --- | --- |

### `kernels.sparse`

The routines are methods of the formats. Since [#610](https://github.com/randyos-org/rstd/issues/610) the iterative solvers take their options as arguments, in place of an `Options(T)` struct, and the methods rstd names itself have descriptive names: `toCompressedColumns`, `toCompressedRows`, `asColumnsOfTranspose`, `asRowsOfTranspose` and `solveTriangular` for the former `toCsc`, `toCsr`, `asCscOfTranspose`, `asCsrOfTranspose` and `solveTri`.

| Signature | Computes | Accelerate | MKL | Source | v0.1.0 |
| --- | --- | --- | --- | --- | --- |
| `CompressedColumns(T)`: `alloc(allocator, rows: u32, cols: u32, nnz: usize) Allocator.Error!Self`, `deinit(self: *Self, allocator) void`, `nonzeros(self: Self) usize`, `col(self: Self, j: usize) SparseVector(T)` | storage | `SparseMatrix_Double` | `mkl_sparse_?_create_csc` | rstd | yes |
| `CompressedColumns(T)`: `fromDense(allocator, a: []const T, lda: usize, rows: u32, cols: u32, drop_below: Float(T)) FromDenseError!Self`, `toDense(self: Self, a: []T, lda: usize) ToDenseError!void` | conversion from and to dense, dropping `\|aᵢⱼ\| ≤ drop_below` | `SparseConvertFromCoordinate` | `mkl_sparse_convert_*` | rstd | yes; takes a slice and `lda` (#610) |
| `CompressedColumns(T)`: `toCompressedRows(self: Self, allocator) Allocator.Error!CompressedRows(T)`, `asRowsOfTranspose(self: Self) CompressedRows(T)`; `CompressedRows(T)`: `toCompressedColumns(self: Self, allocator) Allocator.Error!CompressedColumns(T)`, `asColumnsOfTranspose(self: Self) CompressedColumns(T)`, `row(self: Self, i: usize) SparseVector(T)` | format changes; the `as` forms reuse the arrays | none | `mkl_sparse_convert_csr` | rstd | yes |
| `CompressedColumns(T)`: `transpose(self: Self, allocator) Allocator.Error!Self`, `ctranspose(self: Self, allocator) Allocator.Error!Self` | `Aᵀ`, `Aᴴ` | `SparseGetTranspose` | `mkl_sparse_convert_csr` with `SPARSE_OPERATION_TRANSPOSE` | rstd | yes |
| `CompressedColumns(T)`: `scal(self: Self, alpha: T) void`, `sub(self: Self, allocator, i: usize, j: usize, rows: usize, cols: usize) SubError!Self`, `selectCols(self: Self, allocator, cols: []const u32) SelectError!Self` | scaling, a block, chosen columns | none | none | rstd | yes |
| `CompressedColumns(T)`, `CompressedRows(T)`: `mulVec(self: Self, allocator, io, trans: Trans, alpha: T, x: []const T, beta: T, y: []T) MulError!void` | `y ← α·op(A)x + βy` | `SparseMultiplyAdd` | `mkl_sparse_?_mv` | rstd | yes |
| `CompressedColumns(T)`: `mulDense(self: Self, allocator, io, b: []const T, ldb: usize, cols: usize, c: []T, ldc: usize) MulError!void` | `C ← AB`, dense `B` | `SparseMultiply` | `mkl_sparse_?_mm` | rstd | yes (#610) |
| `CompressedColumns(T)`: `spgemmSymbolic(self: Self, allocator, b: Self) SpgemmError!Self`, `spgemmNumeric(self: Self, allocator, b: Self, c: Self) NumericError!void`, `spgemm(self: Self, allocator, b: Self) SpgemmError!Self` | `C ← AB`, sparse `B`: the pattern, the values, both | none | `mkl_sparse_sp2m` | rstd (Gustavson) | yes |
| `CompressedColumns(T)`: `solveTriangular(self: Self, uplo: Uplo, trans: Trans, diag: Diag, x: []T) TriSolveError!void` | `x ← op(A)⁻¹x`, triangular `A` | `SparseSolve` (triangular) | `mkl_sparse_?_trsv` | rstd | yes |
| `Triplets(T)`: `init(rows: usize, cols: usize) error{TooLarge}!Self`, `deinit(self: *Self, allocator) void`, `append(self: *Self, allocator, row: usize, col: usize, value: T) (Allocator.Error \|\| error{IndexOutOfRange})!void`, `toCompressedColumns(self: Self, allocator) Error!CompressedColumns(T)` | assembly, duplicates summed | `SparseConvertFromCoordinate` | `mkl_sparse_?_create_coo` | rstd | yes |
| `SparseVector(T)`: `axpy(x: Self, alpha: T, y: []T) VectorError!void`, `dot(x: Self, y: []const T) VectorError!T`, `dotc(x: Self, y: []const T) VectorError!T` | sparse level 1 | none | `cblas_?axpyi`, `cblas_?doti`, `cblas_?dotci` | rstd | yes |
| `cg(allocator, io, T, a: LinearOperator(T), preconditioner: ?LinearOperator(T), tol: Float(T), max_iterations: usize, b: []const T, x: []T) SolveError!SolveReport` | conjugate gradients, symmetric positive definite `A` | `SparseConjugateGradient` | RCI ISS `dcg` | faer | yes; #161 (#610) |
| `gmres(allocator, io, T, a: LinearOperator(T), preconditioner: ?LinearOperator(T), tol: Float(T), max_iterations: usize, restart: usize, b: []const T, x: []T) SolveError!SolveReport` | restarted GMRES | `SparseGMRES` | RCI ISS `dfgmres` | SciPy | yes; #161 (#610) |
| `bicgstab(allocator, io, T, a: LinearOperator(T), preconditioner: ?LinearOperator(T), tol: Float(T), max_iterations: usize, b: []const T, x: []T) SolveError!SolveReport` | BiCGSTAB, right preconditioned | none | none | faer | yes; #162 |
| `minres(allocator, io, T, a: LinearOperator(T), preconditioner: ?LinearOperator(T), tol: Float(T), max_iterations: usize, b: []const T, x: []T) SolveError!SolveReport` | MINRES, Hermitian `A`, definite or not | none | none | SciPy | yes; #162 |
| `CompressedColumns(T)`: `add(self: Self, allocator, alpha: T, b: Self, beta: T) AddError!Self` | `αA + βB` | none | `mkl_sparse_?_add` | rstd (the two row lists of each column merged) | yes (#1128) |
| `SparseCholesky(T)`: `analyze(allocator, a: CompressedColumns(T), uplo: Uplo) AnalyzeError!Self`, `factor(self: *Self, allocator, io, a: CompressedColumns(T)) FactorError!void`, `solve(self: Self, io, b: []T) SolveError!void`, `deinit(self: *Self, allocator) void` | sparse `A = LLᴴ`: AMD ordering and elimination tree, then values, then solves | `SparseFactor(SparseFactorizationCholesky)` | PARDISO (`mtype` 2, 4) | faer v0.24.4 `sparse/linalg/cholesky.rs`, `amd.rs` (MIT) | backlog |
| `SparseLdlt(T)`: as `SparseCholesky(T)` | sparse `A = L·D·Lᴴ` | `SparseFactorizationLDLT` | PARDISO (`mtype` -2) | faer v0.24.4 (MIT) | backlog |
| `SparseLu(T)`: as `SparseCholesky(T)`, `analyze` without `uplo` | sparse `PAQ = LU` | none | PARDISO (`mtype` 11, 13) | faer v0.24.4 `sparse/linalg/lu.rs` (MIT) | backlog |
| `SparseQr(T)`: as `SparseLu(T)`, `solve` minimizing `‖Ax − b‖₂` | sparse `AP = QR` | `SparseFactorizationQR` | `mkl_sparse_?_qr` | faer v0.24.4 `sparse/linalg/qr.rs` (MIT) | backlog |
| `lsmr(allocator, io, T, a: LinearOperator(T), at: LinearOperator(T), damp: Float(T), atol: Float(T), btol: Float(T), max_iterations: usize, b: []const T, x: []T) SolveError!SolveReport` | the least-squares solution by LSMR | `SparseLSMR` | none | SciPy `sparse/linalg/_isolve/lsmr.py` (BSD-3) | yes (#1132) |
| `JacobiPreconditioner(T)`: `init(allocator, a: CompressedColumns(T)) JacobiError!Self`, `operator(self: *const Self) LinearOperator(T)`, `deinit(self: *Self, allocator) void` | diagonal preconditioner | `SparsePreconditionerDiagonal` | none | Saad, *Iterative Methods for Sparse Linear Systems*, 10.2 | yes (#1134) |
| `IncompleteLu(T)`: as `JacobiPreconditioner(T)` | incomplete LU without fill | none | `dcsrilu0` | Saad, algorithm 10.4 | yes (#1135) |

### `kernels.fft`

Since [#611](https://github.com/randyos-org/rstd/issues/611) the transforms take the normalization as their last argument in place of an `Options` struct; the `*With` siblings in `rstd.math.fft` take the struct.

| Signature | Computes | Accelerate | MKL | Source | v0.1.0 |
| --- | --- | --- | --- | --- | --- |
| `Plan(T)`: `init(allocator, n: usize) InitError!Self`, `deinit(self: *Self, allocator) void`, `scratchLen(self: Self) usize` | plans a complex transform of length `n` | `vDSP_DFT_zop_CreateSetup` (routed, #155) | `DftiCreateDescriptor`, `DftiCommitDescriptor` | PocketFFT `cfftp`, Bluestein; pffft for `f32` and `f64` | yes |
| `Plan(T)`: `transform(self: *const Self, io, data: []Complex(T), scratch: []Complex(T), direction: Direction, layout: BatchLayout, normalization: Normalization) TransformError!void` | in place, a batch by `layout` | `vDSP_DFT_Execute` (routed), `vDSP_fft_zip` | `DftiComputeForward`, `DftiComputeBackward` | as above | yes (#611) |
| `Plan(T)`: `transformInto(self: *const Self, io, out: []Complex(T), in: []const Complex(T), scratch: []Complex(T), direction: Direction, layouts: BatchLayouts, normalization: Normalization) TransformIntoError!void` | out of place | `vDSP_DFT_Execute` | `DftiComputeForward` | as above | yes (#611) |
| `RealPlan(T)`: `init(allocator, n: usize) InitError!Self`, `deinit(self: *Self, allocator) void`, `scratchLen(self: Self) usize` | plans a real transform | `vDSP_DFT_zrop_CreateSetup` (routed, #155) | `DftiCreateDescriptor` (real) | PocketFFT `rfftp`; pffft | yes |
| `RealPlan(T)`: `forward(self: *const Self, io, out: []Complex(T), in: []const T, scratch: []T, layouts: BatchLayouts, normalization: Normalization) TransformIntoError!void`, `backward(self: *const Self, io, out: []T, in: []const Complex(T), scratch: []T, layouts: BatchLayouts, normalization: Normalization) TransformIntoError!void` | real to half-spectrum and back | `vDSP_DFT_Execute` (routed), `vDSP_fft_zrip` | `DftiComputeForward` | as above | yes (#611) |
| `RealPlan(T)`: `forwardUnordered(self: *const Self, out: []T, in: []const T, scratch: []T) UnorderedError!void`, `backwardUnordered(self: *const Self, out: []T, in: []const T, scratch: []T) UnorderedError!void`, `convolveAccumulate(self: *const Self, acc: []T, a: []const T, b: []const T, scale: T) UnorderedError!void` | the spectrum in the order of the transform itself, and `acc += scale·a⊙b` in it: fast convolution | none | none | pffft `pffft_zconvolve_accumulate` | yes |
| `StaticPlan(n, T)`: `scratchLen(_: Self) usize`, `transform(self: Self, io, data: []Complex(T), scratch: []Complex(T), direction: Direction, layout: BatchLayout, normalization: Normalization) TransformError!void`, `transformInto(self: Self, io, out: []Complex(T), in: []const Complex(T), scratch: []Complex(T), direction: Direction, layouts: BatchLayouts, normalization: Normalization) TransformIntoError!void` | `Plan` with `n` at compile time, its bits but never vDSP | none | none | PocketFFT, unrolled | done ([#154](https://github.com/randyos-org/rstd/issues/154)) |
| `StaticRealPlan(n, T)`: `scratchLen(_: Self) usize`, `forward(self: Self, io, out: []Complex(T), in: []const T, scratch: []T, layouts: BatchLayouts, normalization: Normalization) TransformIntoError!void`, `backward(self: Self, io, out: []T, in: []const Complex(T), scratch: []T, layouts: BatchLayouts, normalization: Normalization) TransformIntoError!void`, and the unordered forms of `RealPlan` | `RealPlan` with `n` at compile time, as `StaticPlan` | none | none | PocketFFT, unrolled | done ([#154](https://github.com/randyos-org/rstd/issues/154)) |
| `TrigTransformPlan(T)`: `init(allocator, n: usize, kind: TrigTransformKind) TrigInitError!Self`, `deinit(self: *Self, allocator) void`, `scratchLen(self: Self) usize`, `transform(self: *const Self, io, data: []T, scratch: []T, layout: BatchLayout, normalization: Normalization) TransformError!void` | DCT and DST types I to IV | `vDSP_DCT_CreateSetup` (II, III, IV; `f32`, routed where it ran faster: x86_64, [#894](https://github.com/randyos-org/rstd/issues/894), and aarch64, [#904](https://github.com/randyos-org/rstd/issues/904)) | trigonometric transforms (`d_init_trig_transform`) | PocketFFT C++ `pocketfft_hdronly.hpp` `T_dcst4`, `T_dct1` (BSD-3) | done ([#153](https://github.com/randyos-org/rstd/issues/153)) |
| `ModifiedCosineTransform(T)`: `init(allocator, n: usize) MdctInitError!Self`, `deinit(self: *Self, allocator) void`, `scratchLen(self: Self) usize`, `forward(self: *const Self, out: []T, in: []const T, scratch: []T) FrameError!void`, `backward(self: *const Self, out: []T, in: []const T, scratch: []T) FrameError!void` | modified DCT of `2n` samples to `n` (`n` even) and back, by a DCT-IV | none | none | Princen-Bradley via `TrigTransformPlan(.dct4)` | done ([#153](https://github.com/randyos-org/rstd/issues/153)) |
| `MultiDimPlan(T)`: `init(allocator, shape: []const usize) InitError!Self`, `deinit(self: *Self, allocator) void`, `scratchLen(self: Self) usize`, `transform(self: *const Self, io, data: []Complex(T), scratch: []Complex(T), direction: Direction, normalization: Normalization) TransformError!void` | complex transform over every axis, column-major | `vDSP_fft2d_zip` (powers of two) | DFTI, multidimensional | PocketFFT C++ `c2c` over axes (BSD-3) | yes (#1141) |
| `transformAxes(allocator, io, v: ArrayView(Complex(T)), axes: []const u8, direction: Direction, normalization: Normalization) AxesError!void` | complex transform along several axes of an N-d view, in place | none | DFTI, multidimensional | PocketFFT C++ `c2c` over `general_nd` (BSD-3) | done ([#158](https://github.com/randyos-org/rstd/issues/158)) |
| `realForwardAxes(allocator, io, out: ArrayView(Complex(T)), in: ConstArrayView(T), axes: []const u8, normalization: Normalization) RealAxesError!void` | real transform along the last of `axes`, then complex along the others | none | DFTI, multidimensional | PocketFFT C++ `r2c` over `general_r2c` (BSD-3) | done ([#158](https://github.com/randyos-org/rstd/issues/158)) |
| `binFrequencies(T, n: usize, d: T, out: []T) LengthError!void`, `realBinFrequencies(T, n: usize, d: T, out: []T) LengthError!void` | the frequencies of the bins | none | none | NumPy `numpy.fft.fftfreq`, `rfftfreq` | yes (#1139) |
| `centerZeroFrequency(T, x: []T) void`, `uncenterZeroFrequency(T, x: []T) void` | moves the zero frequency to the middle and back | none | none | NumPy `numpy.fft.fftshift` | yes (#1139) |

### `kernels.elementwise`

`Error = LengthError || Io.Cancelable` for all. One input: `y[i] = f(x[i])`, `y` may be `x`; two: `z[i] = f(x[i], y[i])`, `z` may be either. Each states its accuracy: the v0.1.0 set ([#614](https://github.com/randyos-org/rstd/issues/614)) is the Zig vector builtins, the accuracy of the Zig `std.math` (the musl algorithms), or exact. Real floats throughout; complex for the arithmetic, `abs`, `angle`, `conjugate` and `exp` ([#1175](https://github.com/randyos-org/rstd/issues/1175)).

The `*With` forms take an `Accuracy` last ([#1255](https://github.com/randyos-org/rstd/issues/1255)): `.high` is the plain function, bit for bit; `.low` a vector polynomial from the `la/` forms of Arm optimized-routines (MIT), within the bound its row states, for `f32` and `f64` where the target fuses multiply-adds (not the x86_64 baseline); elsewhere the `.high` path. The bits of each element are the same in a `@Vector` block, a tail or a strided view, so at any worker count.

| Signature | Computes | Accelerate | MKL | Source | v0.1.0 |
| --- | --- | --- | --- | --- | --- |
| `add(io, T, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void` | `x + y`, exact rounding | `vDSP_vadd`, `vDSP_zvadd` | `v?Add` | `@Vector` | yes (#614) |
| `sub(io, T, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void` | `x − y` | `vDSP_vsub` (operands swapped: vDSP subtracts its first from its second) | `v?Sub` | `@Vector` | yes (#614) |
| `mul(io, T, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void` | `x · y` | `vDSP_vmul`, `vDSP_zvmul` | `v?Mul` | `@Vector` | yes (#614) |
| `div(io, T, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void` | `x / y` | `vvdiv`, `vDSP_zvdiv` | `v?Div` | `@Vector` | yes (#614) |
| `sqrt(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `√x`, correctly rounded | `vvsqrt` | `v?Sqrt` | `@sqrt` | yes (#614) |
| `exp(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `eˣ`; complex as `std.math.complex.exp` (#1175) | `vvexp` | `v?Exp` | `@exp` | yes (#614) |
| `expWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `exp`; `.low` within 1.99 ulp (`f32`), 2.4 (`f64`) | `vvexp` | `v?Exp` (`VML_LA`) | Arm `la/exp.c`, `la/expf.c` | v0.2.0 (#1256) |
| `exp2(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `2ˣ` | `vvexp2` | `v?Exp2` | `@exp2` | yes (#614) |
| `exp2With(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `exp2`; `.low` within 1.99 ulp (`f32`), 1.65 (`f64`) | `vvexp2` | `v?Exp2` (`VML_LA`) | Arm `la/exp2.c`, `la/exp2f.c` | v0.2.0 (#1264) |
| `log(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `ln x` | `vvlog` | `v?Ln` | `@log` | yes (#614) |
| `logWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `log`; `.low` within 3.35 ulp (`f32`), 2.17 (`f64`) | `vvlog` | `v?Ln` (`VML_LA`) | Arm `la/log.c`, `la/logf.c` | v0.2.0 (#1258) |
| `log2(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `log₂ x` | `vvlog2` | `v?Log2` | `@log2` | yes (#614) |
| `log2With(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `log2`; `.low` within 2.49 ulp (`f32`), 2.59 (`f64`) | `vvlog2` | `v?Log2` (`VML_LA`) | Arm `la/log2.c`, `la/log2f.c` | v0.2.0 (#1265) |
| `log10(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `log₁₀ x` | `vvlog10` | `v?Log10` | `@log10` | yes (#614) |
| `log10With(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `log10`; `.low` within 3.31 ulp (`f32`), 2.47 (`f64`) | `vvlog10` | `v?Log10` (`VML_LA`) | Arm `la/log10.c`, `la/log10f.c` | v0.2.0 (#1266) |
| `sin(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `sin x` | `vvsin` | `v?Sin` | `@sin` | yes (#614) |
| `sinWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `sin`; `.low` within 1.92 ulp (`f32`), 3.23 (`f64`) | `vvsin` | `v?Sin` (`VML_LA`) | Arm `la/sin.c`, `la/sinf.c` | v0.2.0 (#1260) |
| `cos(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `cos x` | `vvcos` | `v?Cos` | `@cos` | yes (#614) |
| `cosWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `cos`; `.low` within 2.19 ulp (`f32`), 3.28 (`f64`) | `vvcos` | `v?Cos` (`VML_LA`) | Arm `la/cos.c`, `la/cosf.c` | v0.2.0 (#1261) |
| `tan(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `tan x` | `vvtan` | `v?Tan` | `@tan` | yes (#614) |
| `tanWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `tan`; `.low` within 3.46 ulp (`f32`), 3.49 (`f64`) | `vvtan` | `v?Tan` (`VML_LA`) | Arm `la/tan.c`, `la/tanf.c` | v0.2.0 (#1263) |
| `abs(io, T, x: ConstStrided(T), y: Strided(Float(T))) Error!void` | `\|x\|`; complex: the modulus, without overflow | `vvfabs`, `vDSP_zvabs` | `v?Abs` | `@abs`; complex by `std.math.hypot` | yes (#614) |
| `floor(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `⌊x⌋` | `vvfloor` | `v?Floor` | `@floor` | yes (#614) |
| `ceil(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `⌈x⌉` | `vvceil` | `v?Ceil` | `@ceil` | yes (#614) |
| `trunc(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | toward zero | `vvint` | `v?Trunc` | `@trunc` | yes (#614) |
| `round(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | to nearest, ties away from zero (Fortran `ANINT`) | none (`vvnint` ties to even) | `v?Round` | `@round` | yes (#614) |
| `inverseSqrt(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `1/√x` | `vvrsqrt` | `v?InvSqrt` | `1 / @sqrt` | yes (#1164) |
| `reciprocal(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `1/x` | `vvrec` | `v?Inv` | `@Vector` | yes (#1164) |
| `cbrt(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `∛x` | none | `v?Cbrt` | `std.math.cbrt` (from musl) | yes (#1164) |
| `hypot(io, T, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void` | `√(x² + y²)`, without overflow | none | `v?Hypot` | `std.math.hypot` | yes (#1164) |
| `hypotWith(io, T, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T), acc: Accuracy) Error!void` | `hypot`; `.low` within 1.21 ulp | none | `v?Hypot` (`VML_LA`) | Arm `la/hypot.c`, `la/hypotf.c` | v0.2.0 (#1275) |
| `expm1(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `eˣ − 1`, accurate near 0 | `vvexpm1` | `v?Expm1` | `std.math.expm1` (from musl) | yes (#1166) |
| `expm1With(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `expm1`; `.low` within 1.63 ulp (`f32`), 2.06 (`f64`) | `vvexpm1` | `v?Expm1` (`VML_LA`) | Arm `la/expm1.c`, `la/expm1f.c` | v0.2.0 (#1257) |
| `log1p(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `ln(1 + x)`, accurate near 0 | `vvlog1p` | `v?Log1p` | `std.math.log1p` | yes (#1166) |
| `log1pWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `log1p`; `.low` within 1.70 ulp (`f32`), 2.45 (`f64`) | `vvlog1p` | `v?Log1p` (`VML_LA`) | Arm `la/log1p.c`, `la/log1pf.c` | v0.2.0 (#1259) |
| `pow(io, T, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void` | `xʸ` | `vvpow` | `v?Pow` | `std.math.pow` | yes (#1166) |
| `powWith(io, T, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T), acc: Accuracy) Error!void` | `pow`; `.low` within 2.58 ulp (`f32`), 1.05 (`f64`) | `vvpow` | `v?Pow` (`VML_LA`) | Arm `la/pow.c`, `la/powf.c` | v0.2.0 (#1274) |
| `powScalar(io, T, b: T, x: ConstStrided(T), y: Strided(T)) Error!void` | `xᵇ`, one exponent | `vvpows` | `v?Powx` | `std.math.pow` | yes (#1166) |
| `powScalarWith(io, T, b: T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `powScalar`; `.low` as `powWith` | `vvpows` | `v?Powx` (`VML_LA`) | Arm `la/pow.c`, `la/powf.c` | v0.2.0 (#1274) |
| `sincos(io, T, x: ConstStrided(T), s: Strided(T), c: Strided(T)) Error!void` | `sin x` and `cos x` in one pass, the bits of `sin` and `cos` | `vvsincos` | `v?SinCos` | `@sin`, `@cos` | yes (#1168) |
| `sincosWith(io, T, x: ConstStrided(T), s: Strided(T), c: Strided(T), acc: Accuracy) Error!void` | `sincos`; `.low` within 1.92 ulp (`sin`), 1.93 (`cos`) for `f32`, 3.18 and 3.19 for `f64` | `vvsincos` | `v?SinCos` (`VML_LA`) | Arm `la/sincos.c`, `la/sincosf.c` | v0.2.0 (#1262) |
| `asin(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `arcsin x` | `vvasin` | `v?Asin` | `std.math.asin` | yes (#1168) |
| `asinWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `asin`; `.low` within 2.41 ulp (`f32`), 2.70 (`f64`) | `vvasin` | `v?Asin` (`VML_LA`) | Arm `la/asin.c`, `la/asinf.c` | v0.2.0 (#1270) |
| `acos(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `arccos x` | `vvacos` | `v?Acos` | `std.math.acos` | yes (#1168) |
| `acosWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `acos`; `.low` within 1.32 ulp (`f32`), 1.50 (`f64`) | `vvacos` | `v?Acos` (`VML_LA`) | Arm `la/acos.c`, `la/acosf.c` | v0.2.0 (#1271) |
| `atan(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `arctan x` | `vvatan` | `v?Atan` | `std.math.atan` | yes (#1168) |
| `atanWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `atan`; `.low` within 2.12 ulp (`f32`), 2.45 (`f64`) | `vvatan` | `v?Atan` (`VML_LA`) | Arm `la/atan.c`, `la/atanf.c` | v0.2.0 (#1272) |
| `atan2(io, T, y: ConstStrided(T), x: ConstStrided(T), z: Strided(T)) Error!void` | the angle of `(x, y)`, the Fortran `ATAN2(Y, X)` order | `vvatan2` | `v?Atan2` | `std.math.atan2` | yes (#1168) |
| `atan2With(io, T, y: ConstStrided(T), x: ConstStrided(T), z: Strided(T), acc: Accuracy) Error!void` | `atan2`; `.low` within 2.13 ulp (`f32`), 1.97 (`f64`) | `vvatan2` | `v?Atan2` (`VML_LA`) | Arm `la/atan2.c`, `la/atan2f.c` | v0.2.0 (#1273) |
| `sinh(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `sinh x` | `vvsinh` | `v?Sinh` | `std.math.sinh` | yes (#1170) |
| `sinhWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `sinh`; `.low` within 2.26 ulp (`f32`), 2.53 (`f64`) | `vvsinh` | `v?Sinh` (`VML_LA`) | Arm `la/sinh.c`, `la/sinhf.c` | v0.2.0 (#1267) |
| `cosh(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `cosh x` | `vvcosh` | `v?Cosh` | `std.math.cosh` | yes (#1170) |
| `coshWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `cosh`; `.low` within 2.39 ulp (`f32`), 2.63 (`f64`) | `vvcosh` | `v?Cosh` (`VML_LA`) | Arm `la/cosh.c`, `la/coshf.c` | v0.2.0 (#1268) |
| `tanh(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `tanh x` | `vvtanh` | `v?Tanh` | `std.math.tanh` | yes (#1170) |
| `tanhWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `tanh`; `.low` within 2.59 ulp (`f32`), 2.71 (`f64`) | `vvtanh` | `v?Tanh` (`VML_LA`) | Arm `la/tanh.c`, `la/tanhf.c` | v0.2.0 (#1269) |
| `asinh(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `arsinh x` | `vvasinh` | `v?Asinh` | `std.math.asinh` | yes (#1170) |
| `asinhWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `asinh`; `.low` within 2.60 ulp (`f32`), 2.87 (`f64`) | `vvasinh` | `v?Asinh` (`VML_LA`) | Arm `la/asinh.c`, `la/asinhf.c` | v0.2.0 (#1276) |
| `acosh(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `arcosh x` | `vvacosh` | `v?Acosh` | `std.math.acosh` | yes (#1170) |
| `acoshWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `acosh`; `.low` within 3.22 ulp (`f32`), 3.03 (`f64`) | `vvacosh` | `v?Acosh` (`VML_LA`) | Arm `la/acosh.c`, `la/acoshf.c` | v0.2.0 (#1277) |
| `atanh(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `artanh x` | `vvatanh` | `v?Atanh` | `std.math.atanh` | yes (#1170) |
| `atanhWith(io, T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void` | `atanh`; `.low` within 2.94 ulp (`f32`), 3.31 (`f64`) | `vvatanh` | `v?Atanh` (`VML_LA`) | Arm `la/atanh.c`, `la/atanhf.c` | v0.2.0 (#1278) |
| `erf(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | the error function | none | `v?Erf` | openlibm `s_erf.c` (BSD), as SpecialFunctions.jl calls it; num.zig `erf` | backlog; the license of the source awaits #1173 |
| `erfc(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `1 − erf x`, accurate for large `x` | none | `v?Erfc` | openlibm `s_erf.c` | backlog; the license of the source awaits #1173 |
| `lgamma(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `ln \|Γ(x)\|` | none | `v?LGamma` | `std.math.lgamma` (musl `lgamma_r.c`) | yes (#1172) |
| `tgamma(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `Γ(x)` | none | `v?TGamma` | `std.math.gamma` (musl `tgamma.c`; Fortran `GAMMA`) | yes (#1172) |
| `angle(io, T, x: ConstStrided(T), y: Strided(Float(T))) Error!void` | the angle of complex `x` | `vDSP_zvphas` | `v?Arg` | `std.math.complex.arg`, `atan2(im, re)` | yes (#1175) |
| `conjugate(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | complex conjugate, exact | `vDSP_zvconj` | `v?Conj` | `std.math.Complex.conjugate` | yes (#1175) |

### `kernels.dsp`

`Error` as in `elementwise`.

| Signature | Computes | Accelerate | MKL | Source | v0.1.0 |
| --- | --- | --- | --- | --- | --- |
| `window(T, out: []T, kind: Window, symmetry: Symmetry) WindowError!void` | a window of `out.len` points | `vDSP_hann_window`, `vDSP_hamm_window`, `vDSP_blkman_window` | none | MATLAB `hann`, `hamming`, `blackman`, `kaiser` | yes |
| `addScalar(io, T, alpha: T, x: ConstStrided(T), y: Strided(T)) Error!void` | `x + α` | `vDSP_vsadd` | none | `@Vector` | yes (#1178) |
| `divideByScalar(io, T, alpha: T, x: ConstStrided(T), y: Strided(T)) Error!void` | `x / α` | `vDSP_vsdiv` | none | `@Vector` | yes (#1178) |
| `multiplyAdd(io, T, a: ConstStrided(T), b: ConstStrided(T), c: ConstStrided(T), d: Strided(T)) Error!void` | `a·b + c`, fused where the core has an instruction | `vDSP_vma` | `v?Fma` | `@mulAdd` | yes (#1180) |
| `fill(io, T, alpha: T, y: Strided(T)) Io.Cancelable!void` | every element `α` | `vDSP_vfill` | none | NumPy `full` | yes (#1180) |
| `ramp(io, T, start: T, step: T, y: Strided(T)) Io.Cancelable!void` | `start + i·step`, each computed, not accumulated | `vDSP_vramp` | none | NumPy `arange` | yes (#1180) |
| `linspace(io, T, start: T, stop: T, y: Strided(T)) Io.Cancelable!void` | `y.n` points from `start` to `stop`, both included | `vDSP_vgen` | none | NumPy `linspace` (2.3.5) | yes (#1180) |
| `negate(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `−x` | `vDSP_vneg` | none | `@Vector` | yes (#1178) |
| `clip(io, T, lo: T, hi: T, x: ConstStrided(T), y: Strided(T)) Error!void` | `x` held to `[lo, hi]`; NaN stays NaN | `vDSP_vclip` | none | NumPy `clip` | yes (#1178) |
| `reverse(io, T, x: ConstStrided(T), y: Strided(T)) Error!void` | `y[i] = x[n − 1 − i]`; in place when `y` is `x` | `vDSP_vrvrs` | none | NumPy `flip` | yes (#1180) |
| `convolve(io, T, mode: ConvolutionMode, x: ConstStrided(T), h: ConstStrided(T), y: Strided(T)) ConvolveError!void`, `convolutionLength(mode, n, m) usize`, `convolutionStart(mode, corr: bool, n, m) usize` | `y = x ∗ h`, `y.n` by `mode`: `n + m − 1`, `max(n, m)`, `max(n, m) − min(n, m) + 1`; `convolutionStart`, where the window starts in the full result | `vDSP_conv` (`h` reversed) | `vslsConvExec` | NumPy `convolve`; direct (`rstd.math.signal.convolve` takes the FFT past a size, #1189) | yes (#1188, #1189) |
| `correlate(io, T, mode: ConvolutionMode, x: ConstStrided(T), h: ConstStrided(T), y: Strided(T)) ConvolveError!void` | cross-correlation, the NumPy conjugation of `h` | `vDSP_conv` | `vslsCorrExec` | NumPy `correlate` | yes (#1188) |
| `biquad(T, sections: []const BiquadSection(T), state: []T, x: []const T, y: []T) BiquadError!void` | cascaded second-order sections, direct form II transposed; `state` two per section, kept across calls | `vDSP_biquad` | none | SciPy `sosfilt` | yes (#1186) |
| `decimate(io, T, factor: usize, filter: []const T, x: ConstStrided(T), y: Strided(T)) DecimateError!void`, `decimateOutputs(n, m, factor) usize` | FIR filter, then every `factor`th sample | `vDSP_desamp` | none | SciPy `upfirdn` | yes (#1186) |
| `upfirdn(io, T, up: usize, down: usize, filter: []const T, x: ConstStrided(T), y: Strided(T)) UpfirdnError!void`, `upfirdnOutputs(n, m, up, down) usize` | upsample, FIR filter, downsample; `decimate` is its `up = 1` | none | none | SciPy `upfirdn` | yes (#1198) |
| `cumulativeSum(T, x: []const T, y: []T) LengthError!void` | running sums, in order | `vDSP_vrsum` | none | NumPy `cumsum`, MATLAB `cumsum` | yes (#1184) |
| `evaluatePolynomial(io, T, coeffs: []const T, x: ConstStrided(T), y: Strided(T)) Error!void` | polynomial at each `x`, coefficients highest first, by Horner | `vDSP_vpoly` | none | NumPy `polyval`; num.zig `poly.val` | yes (#1184) |
| `interpolateLinear(io, T, xp: []const T, fp: []const T, x: ConstStrided(T), y: Strided(T)) InterpolateError!void` | linear interpolation of `(xp, fp)` at `x`, ends held | none | `dfdInterpolate1D` | NumPy `interp` | yes (#1184) |
| `absSquared(io, T, x: ConstStrided(Complex(T)), y: Strided(T)) Error!void` | `\|x\|²`, a power spectrum; phases are `elementwise.angle` | `vDSP_zvmags` | none | Julia `abs2` | yes (#1182) |
| `toDecibels(io, T, scale: DecibelScale, reference: T, x: ConstStrided(T), y: Strided(T)) Error!void` | `10·log10(x/ref)` or `20·log10(x/ref)` | `vDSP_vdbcon` | none | librosa `power_to_db` | yes (#1182) |
| `splitComplex(io, T, z: ConstStrided(Complex(T)), re: Strided(T), im: Strided(T)) Error!void`, `joinComplex(io, T, re: ConstStrided(T), im: ConstStrided(T), z: Strided(Complex(T))) Error!void` | interleaved complex to split and back | `vDSP_ctoz`, `vDSP_ztoc` | none | element by element | yes (#1182) |

### `kernels.stats`

| Signature | Computes | Accelerate | MKL | Source | v0.1.0 |
| --- | --- | --- | --- | --- | --- |
| `kernels.blas.sum`, `sumWith`, `index`, `extreme` | sums and extremes: those of the BLAS, not copies | `vDSP_sve`, `vDSP_maxv`, `vDSP_minv` | VS | rstd | yes |
| `deviationSums(io, T, s: Summation, nan: Nan, m: T, x: ConstStrided(T)) Io.Cancelable!DeviationSums(T)` | `Σ(x − m)` and `Σ\|x − m\|²` in one pass, NaNs counted or omitted; the same bits at any worker count | none | `vsldSSCompute` (`VSL_SS_2C_MOM`) | the corrected two-pass of Chan, Golub and LeVeque; the rstd `fast.zig` lanes | yes (#605) |
| `centralMoments(io, T, s: Summation, nan: Nan, m: T, x: ConstStrided(T)) Io.Cancelable!CentralMomentSums(T)` | `Σ(x − m)` to `Σ(x − m)⁴` of real `x` in one pass, for skewness and kurtosis, NaNs counted or omitted; the same bits at any worker count | none | `vsldSSCompute` (`VSL_SS_4C_MOM`) | SciPy `stats.moment`; StatsBase `moment`; the rstd `fast.zig` lanes | yes (#1145) |
| `absDeviationSum(io, T, s: Summation, nan: Nan, m: T, x: ConstStrided(T)) Io.Cancelable!AbsDeviationSum(T)` | `Σ\|x − m\|` in one pass, the complex magnitude by `hypot`, NaNs counted or omitted; the same bits at any worker count | none | `vsldSSCompute` (`VSL_SS_MNAD`) | MATLAB `mad(x, 0)`; the rstd `fast.zig` lanes | yes (#1152) |
| `RunningMoments(F)`: `push(self: *Self, x: F) void`, `mean(self: Self) error{EmptyInput}!F`, `variance(self: Self, normalize: Normalize) error{EmptyInput}!F` | Welford's running mean and variance | none | VS streaming | Welford 1962 | yes (#613) |
| `RunningMoments(F)`: `merge(self: *Self, other: Self) void` | combines two runs (Chan's formula), for threads | none | none | Chan, Golub and LeVeque 1979 | yes (#1157) |
| `histogramInto(T, edges: []const T, x: ConstStrided(T), counts: []u64) HistogramIntoError!void` | counts into the bins `edges` bound, the NumPy half-open bins, the last closed | `vImageHistogramCalculation` in part | none | NumPy `histogram` | yes (#613: `ConstStrided` in place of `anytype`, arguments in the kernel order) |
| `selectNth(T, x: []T, k: usize) SelectError!T` | the `k`th smallest, `x` partitioned around it, in O(n); NaNs last | none | `vsldSSCompute` (`VSL_SS_QUANTS`) | NumPy `partition` (introselect); Rust `select_nth_unstable` (MIT) | yes (#1158); `median`, `quantile` and `medianAbsDeviation` select through `selectEach`, several indices at once (#1163); `median` and `quantile` sort their copy below a size measured per target and per count of probabilities, and set a selected zero to the one a stable sort puts there (#1252) |
| `medianAbsDeviation(allocator, T, nan: Nan, x: []const T) MadError!T` | `median(\|x − median(x)\|)` by two selections on one copy, the median and then the median of the deviations; on Apple arm64 below 320 elements, one sorted copy and a merge walk (#1240) | none | `vsldSSCompute` (`VSL_SS_MDAD`) | SciPy `stats.median_abs_deviation` | yes (#1148, #1163, #1240) |
| `RandomStream`: `init(seed: u64) RandomStream`, `jump(self: *RandomStream, chunks: u64) void`, `random(self: *RandomStream) std.Random` | a stream and the stream of its chunk (2^128 draws on) | none | `vslNewStream`, `vslSkipAheadStream` | Zig `std.Random.Xoshiro256` (MIT) | yes (#1154) |
| `uniform(io, T, rng: *RandomStream, lo: T, hi: T, y: Strided(T)) Io.Cancelable!void` | uniform on `[lo, hi)`, `f32` and `f64`; chunks of at least 2^14 elements | none | `v?RngUniform` | NumPy `Generator.uniform`; num.zig `random.uniform` | yes (#1154) |
| `normal(io, T, rng: *RandomStream, mean: T, sd: T, y: Strided(T)) Io.Cancelable!void` | normal, by the ziggurat, as `uniform` | none | `v?RngGaussian` | Zig `std.Random.floatNorm` (Marsaglia and Tsang) | yes (#1154) |

### `rstd.math` (scalar)

| Signature | Computes | Source | v0.1.0 |
| --- | --- | --- | --- |
| `floor(x: anytype) @TypeOf(x)` | `⌊x⌋`; `@floor`, but exact for `f64` on the x87 (`x87_f64`) | rstd | yes (#608) |
| `ceil(x: anytype) @TypeOf(x)` | `⌈x⌉`, as `floor` | rstd | yes (#608) |
| `round(x: anytype) @TypeOf(x)` | to nearest, ties away from zero, as `floor` | rstd | yes (#608) |
| `sin(x: anytype) @TypeOf(x)` | `sin x`; `@sin`, but right for `f32` and `f64` (and vectors of them) on the x87, where the compiler-rt argument reduction keeps fraction bits past about 9π/4 ([#481](https://github.com/randyos-org/rstd/issues/481)): there the call runs with the x87 at double precision, which gives the x86_64 bits | rstd | v0.2.0 (#1868) |
| `cos(x: anytype) @TypeOf(x)` | `cos x`, as `sin` | rstd | v0.2.0 (#1868) |
| `tan(x: anytype) @TypeOf(x)` | `tan x`, as `sin` | rstd | v0.2.0 (#1868) |
| `rationalApprox(x: anytype, tol: ?@TypeOf(x)) Fraction(@TypeOf(x))` | the continued fraction of `x` within `tol` (MATLAB `rat`) | MATLAB `rat` | yes (#608) |
| `x87_f64: bool` | whether `f64` math runs on the x87 (32-bit x86 without SSE2), where the compiler-rt `f64` `@floor`, `@ceil` and `@round` keep fraction bits ([#264](https://github.com/randyos-org/rstd/issues/264)) | rstd | yes (#608) |

## The high-level API

- **A plain function with the best defaults and no options:** `stats.variance(io, xs, normalize)`, `fft` transforms, `Matrix` operations.
- **For advanced users, a sibling ending in `With`, taking a struct of options:** `stats.varianceWith(io, xs, normalize, .{ .summation = .compensated })`. Each field defaults to what the plain function uses, so a caller names only what they change; a field takes the type of the kernel layer itself (`blas.Summation`) and passes it through unchanged, so a user reaches the knobs without calling the kernel layer themselves.
- **No options on the plain function** (user, 2026-11-20): nobody passes `.{}` just to ask for the default behavior. That struct belongs only to the sibling ending in `With`. The `Options` of `fft` (`.norm`) and the `QuantileOptions` of `stats.quantile` (`.method`) move from the plain functions to new `*With` siblings in their moves ([#611](https://github.com/randyos-org/rstd/issues/611), [#613](https://github.com/randyos-org/rstd/issues/613)); the current `meanWith`, `varianceWith` and `stdDevWith` take a struct in place of their `Summation` argument ([#605](https://github.com/randyos-org/rstd/issues/605)). Build-time settings a root declares once (`rstd_linalg_options`) are not call options and stay.
- **No switch on a kernel option:** a high-level function that would have to switch on the summation mode or a method itself is a sign the algorithm belongs in a kernel ([#597](https://github.com/randyos-org/rstd/issues/597)): the deviation pass of variance became a `kernels.stats` reduction ([#605](https://github.com/randyos-org/rstd/issues/605)).

## High-level functions

What users call: plain functions with the best defaults, and `*With` siblings taking an options struct where a knob is worth exposing ([The high-level API](#the-high-level-api)). Existing functions are given by their literal signatures, the shared arguments bare as in the Kernel API (`allocator`, `io`; `a: anytype` takes a `Mat`, `View`, `ConstView`, `StaticMat` or slice of the element type); functions that will exist are named; capabilities not yet designed are bullets, spec to be decided. Each module moves under `rstd.math` in its issue ([#611](https://github.com/randyos-org/rstd/issues/611) to [#615](https://github.com/randyos-org/rstd/issues/615)).

### `rstd.math.linalg`

MATLAB names and argument order where MATLAB has the routine; NumPy ones where it does not.

#### The `linalg` types

| Type | What | v0.1.0 |
| --- | --- | --- |
| `Mat(T)` | an owned column-major matrix: `init`, `zeros`, `deinit`, `at`, `col`, `sub`, `view`, `constView` | yes |
| `View(T)`, `ConstView(T)` | a strided window on a matrix, writable or not | yes |
| `StaticMat(R, C, T)`, `Vec(N, T)` | compile-time shapes, on the Zig `@Matrix` where the compiler has it (`_matrix/`) | yes |
| `Array(T)`, `StaticArray(dims, T)`, `ArrayView(T)`, `ConstArrayView(T)` | N-d arrays, column-major: `init`, `deinit`, `view`, `slice`, `reshape`, `permute`, `squeeze`, `broadcastTo`, `asMatrix`, `at`, `count`; `Iterator`, `copy`, `map`, `zip`, `cat`, `repmat`, `sumDim`, `meanDim`, `prodDim`, `maxDim`, `minDim` | yes (#157, #897) |
| `Lu(T)`, `Qr(T)`, `Svd(T)`, `Eig(T)`, `Hess(T)`, `Schur(T)`, `Rref(T)` | results of factorizations, each with `deinit` (`Lu` with `l` and `u`) | yes |
| `QrMode`, `SvdMode`, `MatrixNorm`, `VectorNorm` | economy or full factors; which norm | yes |
| `Options` | build-time `rstd_linalg_options` (`inline_limit`: up to which size the inline kernels run) | yes |

#### The `linalg` functions

The last column is `yes` for what v0.1.0 has, or the release that added the row.

| Signature | Computes | v0.1.0 |
| --- | --- | --- |
| `dot(io, x: anytype, y: anytype) VectorError!ElementOf(@TypeOf(x))` | `xᴴy` | yes |
| `norm(io, x: anytype) VectorError!Real(ElementOf(@TypeOf(x)))` | `‖x‖₂` | yes |
| `vectorNorm(io, x: anytype, which: VectorNorm) VectorNormError!Real(ElementOf(@TypeOf(x)))` | `‖x‖ₚ`, MATLAB `vecnorm` | yes |
| `sum(io, x: anytype) VectorError!ElementOf(@TypeOf(x))` | `Σ xᵢ` | yes |
| `max(io, x: anytype) VectorError!ElementOf(@TypeOf(x))`, `min(io, x: anytype) VectorError!ElementOf(@TypeOf(x))` | the largest, the smallest | yes |
| `axpy(io, a: anytype, x: anytype, y: anytype) VectorError!void`, `scale(a: anytype, x: anytype) void` | `y ← ax + y`; `x ← ax` | yes |
| `mul(allocator, io, a: anytype, b: anytype) MulError!Mat(ElementOf(@TypeOf(a)))`, `mulInto(allocator, io, out: anytype, a: anytype, b: anytype) MulError!void` | `AB` | yes |
| `transpose(allocator, io, a: anytype) (Allocator.Error \|\| Io.Cancelable)!Mat(ElementOf(@TypeOf(a)))`, `ctranspose(...)`, `transposeInto(io, out: anytype, a: anytype) TransposeError!void`, `ctransposeInto(...)` | `Aᵀ`, `Aᴴ` | yes |
| `add(allocator, a: anytype, b: anytype) ElementwiseError!Mat(ElementOf(@TypeOf(a)))`, `sub`, `times`, `rdivide`, and their `*Into(out: anytype, a: anytype, b: anytype) ElementwiseIntoError!void` | elementwise `+`, `−`, `.*`, `./` (MATLAB names) | yes |
| `map(allocator, a: anytype, f: anytype) Allocator.Error!Mat(ElementOf(@TypeOf(a)))`, `mapInto(out: anytype, a: anytype, f: anytype) ElementwiseIntoError!void` | `f` of each element | yes |
| `prod(a: anytype) ElementOf(@TypeOf(a))` | `Π aᵢⱼ` | yes |
| `realPart(allocator, a: anytype) Allocator.Error!Mat(Real(ElementOf(@TypeOf(a))))`, `imagPart(...)`, `conj(allocator, a: anytype) Allocator.Error!Mat(ElementOf(@TypeOf(a)))` | `real`, `imag`, `conj` | yes |
| `det(allocator, io, a: anytype) DetError!ElementOf(@TypeOf(a))` | `det(A)` | yes |
| `inv(allocator, io, a: anytype) InvError!Mat(ElementOf(@TypeOf(a)))`, `invInto(allocator, io, out: anytype, a: anytype) InvIntoError!void` | `A⁻¹` | yes |
| `solve(allocator, io, a: anytype, b: anytype) SolveError!Mat(ElementOf(@TypeOf(a)))`, `solveInto(allocator, io, out: anytype, a: anytype, b: anytype) SolveError!void` | `A \ B`: square by its structure (triangular, Cholesky, LU), else least squares | yes |
| `lu(allocator, io, a: anytype) (Allocator.Error \|\| Io.Cancelable)!Lu(ElementOf(@TypeOf(a)))` | `PA = LU` | yes |
| `luComplete(allocator, io, a: anytype) (Allocator.Error \|\| Io.Cancelable)!LuComplete(ElementOf(@TypeOf(a)))` | `PAQ = LU` with complete pivoting and its rank (Eigen `FullPivLU`) | v0.2.0 |
| `chol(allocator, io, a: anytype) CholError!Mat(ElementOf(@TypeOf(a)))` | `A = RᴴR` | yes |
| `qr(allocator, io, a: anytype, mode: QrMode) (Allocator.Error \|\| Io.Cancelable)!Qr(ElementOf(@TypeOf(a)))` | `A = QR` | yes |
| `svd(allocator, io, a: anytype, mode: SvdMode) SvdError!Svd(ElementOf(@TypeOf(a)))` | `A = U·Σ·Vᴴ` | yes |
| `eig(allocator, io, a: anytype, want_vectors: bool) EigError!Eig(ElementOf(@TypeOf(a)))` | eigenvalues, and vectors; Hermitian `A` by the symmetric path | yes |
| `hess(allocator, io, a: anytype) HessError!Hess(ElementOf(@TypeOf(a)))` | `A = Q·H·Qᴴ` | yes |
| `schur(allocator, io, a: anytype) SchurError!Schur(ElementOf(@TypeOf(a)))`, `schurComplex(...)` | real or complex Schur form | yes |
| `ldl(allocator, io, a: anytype) LdlError!Ldl(ElementOf(@TypeOf(a)))` | `A = L·D·Lᴴ` by Bunch and Kaufman (MATLAB `ldl`) | v0.2.0 |
| `cholupdate(allocator, r: anytype, x: anytype, op: CholupdateOp) CholupdateError!Mat(ElementOf(@TypeOf(r)))` | `R1ᴴR1 = RᴴR ± xxᴴ` (MATLAB `cholupdate`) | v0.2.0 |
| `lsqminnorm(allocator, io, a: anytype, b: anytype) LsqminnormError!Mat(ElementOf(@TypeOf(a)))`, `lsqminnormWith(..., options: LsqminnormOptions(...))` | the minimum-norm least-squares solution | v0.2.0 |
| `balance(allocator, io, a: anytype, mode: BalanceMode) BalanceError!Balance(ElementOf(@TypeOf(a)))` | `T⁻¹AT` balanced (MATLAB `balance`) | v0.2.0 |
| `eigGeneralized(allocator, io, a: anytype, b: anytype, want_vectors: bool) EigGeneralizedError!Eig(ElementOf(@TypeOf(a)))` | `eig(A, B)`: a Hermitian definite pencil by `sygvd`, any other by `ggev` | v0.2.0 |
| `qz(allocator, io, a: anytype, b: anytype) QzError!Qz(ElementOf(@TypeOf(a)))`, `qzComplex(...)` | `QAZ = AA`, `QBZ = BB` (MATLAB `qz`) | v0.2.0 |
| `ordschur(allocator, io, u: anytype, t: anytype, select: OrdschurSelect) OrdschurError!Schur(ElementOf(@TypeOf(t)))`, `ordqz(allocator, io, aa: anytype, bb: anytype, q: anytype, z: anytype, select: OrdschurSelect) OrdqzError!Qz(ElementOf(@TypeOf(aa)))` | a Schur or generalized Schur form reordered by a mask, a region (`lhp`, `rhp`, `udi`, `udo`) or clusters | v0.2.0 |
| `sylvester(allocator, io, a: anytype, b: anytype, c: anytype) SylvesterError!Mat(ElementOf(@TypeOf(a)))`, `lyap(allocator, io, a: anytype, q: anytype)`, `lyapSylvester(allocator, io, a, b, c)`, `lyapGeneralized(allocator, io, a, q, e)` | `AX + XB = C`; `AX + XAᴴ + Q = 0`, `AX + XB + C = 0`, `AXEᴴ + EXAᴴ + Q = 0` | v0.2.0 |
| `matrixNorm(allocator, io, a: anytype, which: MatrixNorm) MatrixNormError!Real(ElementOf(@TypeOf(a)))` | `norm(A, p)` | yes |
| `cond(allocator, io, a: anytype) SvdError!Real(ElementOf(@TypeOf(a)))`, `rcond(allocator, io, a: anytype) RcondError!Real(ElementOf(@TypeOf(a)))` | the 2-norm condition number; its one-norm reciprocal estimate | yes |
| `rank(allocator, io, a: anytype, tol: ?Real(ElementOf(@TypeOf(a)))) SvdError!usize` | numerical rank | yes |
| `pinv(allocator, io, a: anytype, tol: ?Real(ElementOf(@TypeOf(a)))) SvdError!Mat(ElementOf(@TypeOf(a)))` | the pseudoinverse | yes |
| `orth(allocator, io, a: anytype, tol: ?Real(...)) SvdError!Mat(ElementOf(@TypeOf(a)))`, `nullSpace(...)` | bases of the range and the null space (MATLAB `orth`, `null`) | yes |
| `expm(allocator, io, a: anytype) ExpmError!Mat(ElementOf(@TypeOf(a)))`, `logm`, `sqrtm` | matrix exponential, logarithm, square root | yes |
| `powm(allocator, io, a: anytype, p: f64) PowmError!Mat(ElementOf(@TypeOf(a)))` | `A^p` | yes |
| `funm(allocator, io, a: anytype, f: Derivatives(...)) FunmError!Mat(...)`, `cosm`, `sinm`, `atanm` | a matrix function by Schur-Parlett | yes |
| `identity(allocator, T, rows: usize, cols: usize) Allocator.Error!Mat(T)`, `ones(...)` | `eye`, `ones` | yes |
| `tril(allocator, T, a: ConstView(T), k: isize) Allocator.Error!Mat(T)`, `triu(...)`, `diagMatrix(allocator, T, v: []const T, k: isize) Allocator.Error!Mat(T)`, `diagonal(allocator, T, a: ConstView(T), k: isize) Allocator.Error![]T`, `kron(allocator, T, a: ConstView(T), b: ConstView(T)) Allocator.Error!Mat(T)` | `tril`, `triu`, `diag` both ways, `kron` | yes |
| `rref(allocator, T, a: ConstView(T), tol: ?Real(T)) Allocator.Error!Rref(T)` | reduced row echelon form | yes |
| `roots(allocator, io, T, c: []const T) RootsError![]Complex(T)`, `poly(allocator, T, r: []const T) Allocator.Error![]T`, `charPoly(allocator, io, T, a: ConstView(T)) CharPolyError![]T` | polynomial roots, the polynomial of given roots, the characteristic polynomial | yes |
| `magic(allocator, T, n: usize) Allocator.Error!Mat(T)`, `hilbert`, `invHilbert`; `uniform(allocator, T, rows: usize, cols: usize, rnd: std.Random) Allocator.Error!Mat(T)`, `normal`, `fillUniform(T, v: View(T), rnd: std.Random) void`, `fillNormal` | the MATLAB gallery and random matrices | yes |
| `trace(a: anytype) TraceError!T`, `logDet(allocator, io, a: anytype) DetError!LogDet(T)`, `cross(a: anytype, b: anytype) CrossError![3]T`, `outer(allocator, a: anytype, b: anytype) OuterError!Mat(T)` | `trace`; `log(det)` without overflow as in NumPy `slogdet` (`{ sign, log_abs }`); `cross` of 3-vectors; `abᴴ` | yes (#1201) |
| `sumWith(io, x: anytype, options: ReductionOptions) VectorError!T`, `dotWith(io, x, y, options)`, `normWith(io, x, options) VectorError!Real(T)` | the reductions with `.{ .summation = ... }`: `.plain` the bits of the plain functions, the other modes the BLAS `sumWith` and `dotcWith`; `normWith` falls back to `nrm2` where `Σ\|x\|²` leaves the range | yes (#1203) |
| `svdGeneralized` | the generalized SVD over `kernels.lapack.ggsvd3`; the shape of its result awaits [#1205](https://github.com/randyos-org/rstd/issues/1205) | named |
| `poly.polyfit(allocator, io, T, x: []const T, y: []const T, deg: usize) PolyfitError![]T`, `poly.polyval(allocator, io, T, p: []const T, x: []const T) PolyvalError![]T`, `poly.polyvalInto` | the NumPy least-squares `polyfit` (scaled Vandermonde, `lsqminnorm`); evaluation over `kernels.dsp.evaluatePolynomial` | yes (#1193) |

- N-d arrays beyond storage: indexing, broadcasting, reductions along a dimension. Spec to be decided.
- A sparse matrix type for users over `CompressedColumns`, with `mul`, `solve` and the iterative solvers behind one call. Spec to be decided.
- Partial eigenvalues and singular values of large and sparse matrices (MATLAB `eigs`, `svds`). Spec to be decided.
- Which routines take a `*With` sibling, and its options, beyond the reductions. Spec to be decided; algorithm choices stay out (#554).

### `rstd.math.fft`

The plans (`Plan`, `RealPlan` and the stubs) are in `kernels.fft`; this layer, new in [#611](https://github.com/randyos-org/rstd/issues/611), plans per call. Errors: `FftError` (`OutOfMemory`, `ZeroLength`, `Canceled`), and `IrfftError` adds `LengthMismatch`.

| Signature | Computes | v0.1.0 |
| --- | --- | --- |
| `fft(allocator, io, T, x: []const Complex(T)) FftError![]Complex(T)`, `ifft` the same | complex transform of a vector and its inverse, allocating the result (NumPy `fft.fft`, MATLAB `fft`) | yes |
| `rfft(allocator, io, T, x: []const T) FftError![]Complex(T)`, `irfft(allocator, io, T, n: usize, x: []const Complex(T)) IrfftError![]T` | real input to the `n / 2 + 1` values of the half spectrum and back | yes |
| `fftWith`, `ifftWith`, `rfftWith`, `irfftWith` | the same with `options: FftOptions` last (`.normalization`) | yes |
| `binFrequencies`, `realBinFrequencies`, `centerZeroFrequency`, `uncenterZeroFrequency` | `fftfreq`, `rfftfreq`, `fftshift`, `ifftshift` | yes (#1139) |
| `dct`, `idct`, `dst`, `idst`, `mdct`, `imdct`, `dctWith`, `idctWith`, `dstWith`, `idstWith` | the trigonometric transforms over `TrigTransformPlan` and `ModifiedCosineTransform`, the SciPy defaults; the `*With` siblings take `TrigOptions` (`.type`, `.normalization`) | yes (#1143) |

- Whether the plain functions plan each call or keep a plan per length (a cache, or a plan the caller holds) for speed. Spec to be decided.
- 2-D and N-d transforms (`fft2`, `fftn`) over `kernels.fft.MultiDimPlan`. Spec to be decided (#625).

### `rstd.math.signal`

| Signature | Computes | v0.1.0 |
| --- | --- | --- |
| `window(T, out: []T, kind: Window, symmetry: Symmetry) WindowError!void` | a window, from `kernels.dsp` | yes |
| `Stft(T)`: `init(allocator, window: []const T, hop: usize, nfft: usize) InitError!Self`, `deinit(self: *Self, allocator) void`, `bins(self: Self) usize`, `frames(self: Self, len: usize) usize`, `scratchLen(self: Self) usize`, `forward(self: *const Self, io, out: []Complex(T), in: []const T, scratch: []T) Error!void`, `inverse(self: *const Self, io, out: []T, in: []const Complex(T), frame_count: usize, scratch: []T) Error!void` | the short-time Fourier transform and its inverse (overlap-add) | yes |
| `Convolver(T)`: `init(allocator, filter: []const T, block: usize) InitError!Self`, `deinit(self: *Self, allocator) void`, `reset(self: *Self) void`, `process(self: *Self, out: []T, in: []const T) Error!void` | streaming convolution with a long filter, uniformly partitioned | yes |
| `convolve(allocator, io, T, x: []const T, h: []const T) ConvolveError![]T`, `correlate`, and `convolveWith`, `correlateWith` (`ConvolveOptions`: `.mode`, default `.full`) | whole-signal convolution and correlation, allocating, over `kernels.dsp.convolve` and `correlate`: direct sums, or where their work passes `fft_min` (16) times `n + m`, overlap-add in the unordered spectra of `fft.RealPlan`, a complex operand as its two parts (SciPy `oaconvolve`) | yes (#1191, #1189) |
| `filter(allocator, T, sections: []const BiquadSection(T), x: []const T) FilterError![]T`, `filterWith(..., options: FilterOptions(T))` (`.state`, the SciPy `zi` and `zf`) | IIR filtering by second-order sections (SciPy `sosfilt`, over `kernels.dsp.biquad`) | yes (#1196) |
| `spectrogram` | power spectra of a short-time Fourier transform, in decibels; its scaling awaits [#1200](https://github.com/randyos-org/rstd/issues/1200) | named |
| `resample(allocator, io, T, x: []const T, up: usize, down: usize) ResampleError![]T` | rational resampling, the SciPy `resample_poly` with its defaults (a Kaiser-windowed `firwin` low-pass, kept private), over `kernels.dsp.upfirdn` | yes (#1198) |

- Filter design (Butterworth, Chebyshev, FIR windows: SciPy `butter`, `firwin`). Spec to be decided.

### `rstd.math.stats`

| Signature | Computes | v0.1.0 |
| --- | --- | --- |
| `mean(io, R: type, xs: anytype) MomentError!R` | the mean, of any integer, float or complex elements, as `R` | yes |
| `meanWith(io, R: type, xs: anytype, options: MomentOptions) MomentError!R` | the mean with a `Summation` | yes (#605) |
| `variance(io, R: type, xs: anytype, normalize: Normalize) MomentError!R`, `varianceWith(io, R: type, xs: anytype, normalize: Normalize, options: MomentOptions) MomentError!R` | the corrected two-pass variance (#605) | yes (#605) |
| `stdDev(io, R: type, xs: anytype, normalize: Normalize) MomentError!R`, `stdDevWith(...)` | its square root | yes (#605) |
| `RunningMoments(F)`: `push(self: *Self, x: F) void`, `mean(self: Self) error{EmptyInput}!F`, `variance(self: Self, normalize: Normalize) error{EmptyInput}!F` | a running mean and variance | yes (#613) |
| `median(allocator, R: type, xs: anytype) MedianError!R` | the median; NaN if any | yes |
| `medianWith(allocator, R: type, xs: anytype, options: MedianOptions) MedianError!R` | the median, NaNs omitted if `options` says | yes (#160) |
| `quantile(allocator, R: type, xs: anytype, p: []const R) QuantileError![]R`, `quantileInto(allocator, R: type, out: []R, xs: anytype, p: []const R) QuantileIntoError!void` | quantiles at `p`, the NumPy `linear` | yes (#613: options moved to `quantileWith`) |
| `quantileWith(allocator, R: type, xs: anytype, p: []const R, options: QuantileOptions) QuantileError![]R`, `quantileIntoWith(allocator, R: type, out: []R, xs: anytype, p: []const R, options: QuantileOptions) QuantileIntoError!void` | quantiles by any of the nine NumPy methods | yes (#613) |
| `histogram(allocator, F: type, xs: anytype, bins: Bins(F)) HistogramError!Histogram(F)`, `histogramInto(F: type, counts: []u64, xs: anytype, edges: []const F) HistogramIntoError!void` | counts into bins | yes |
| `cov(allocator, io, x: anytype) CovError!Mat(...)`, `corrcoef(allocator, io, x: anytype) CovError!Mat(...)` | covariance and correlation of the columns of a matrix (MATLAB `cov`, `corrcoef`) | yes |
| `skewness(io, R: type, xs: anytype, normalize: Normalize) MomentError!R`, `skewnessWith(..., options: MomentOptions)` | the SciPy `skew`: biased (`.population`, its default) or adjusted (`.sample`), over the central moments corrected for the rounding of the mean (Pébay) | yes (#1145) |
| `kurtosis(io, R: type, xs: anytype, normalize: Normalize) MomentError!R`, `kurtosisWith(..., options: MomentOptions)` | the SciPy excess `kurtosis`, biased (`.population`) or adjusted (`.sample`) | yes (#1145) |
| `meanAbsDeviation(io, R: type, xs: anytype) MomentError!R`, `meanAbsDeviationWith(..., options: MomentOptions)` | the MATLAB `mad(x)`: `mean(\|x − mean(x)\|)`, real or complex | yes (#1152) |
| `medianAbsDeviation(allocator, R: type, xs: anytype) MedianError!R`, `medianAbsDeviationWith(..., options: MedianOptions)` | the SciPy `median_abs_deviation` (`scale=1.0`), MATLAB `mad(x, 1)` | yes (#1148) |
| `zscore(allocator, io, R: type, xs: anytype, normalize: Normalize) ZscoreError![]R`, `zscoreInto(io, R: type, out: []R, xs: anytype, normalize: Normalize) ZscoreIntoError!void`, and their `*With` siblings (`MomentOptions`) | `(x − mean) / stdDev`, the SciPy and MATLAB `zscore`; NaN where the elements are all equal | yes (#1156) |
| `uniform(io, R: type, rng: *RandomStream, lo: R, hi: R, out: []R) Io.Cancelable!void`, `normal(io, R: type, rng: *RandomStream, mean: R, sd: R, out: []R) Io.Cancelable!void` | random samples into a slice, over `kernels.stats.RandomStream`; `RandomStream` re-exported | yes (#1154) |

- Weighted statistics, and statistics along a dimension of a matrix or N-d array. Spec to be decided.
- Distributions (probability densities, cumulative and inverse distribution functions: SciPy `stats.norm` and the like). Spec to be decided.

### Scalar functions

`floor`, `ceil`, `round`, `sin`, `cos`, `tan`, `rationalApprox`, `Fraction` and `x87_f64`, as in the last table of the Kernel API; the scalar functions users call directly.

## Shared infrastructure

Today inside `blas`; it moves up to `rstd.math.kernels` when a second domain uses it:

- **CPU detection and core selection** (`blas/cpu/`): one detected core per process, its kernels per domain.
- **Threading** (`blas/threading/`, `threading.zig`): worker teams sized per call, chunks by size alone, results folded in order, so bits do not depend on the worker count.
- **Vector lanes** (`blas/vector/`, `blas1/fast.zig`): the `@Vector` accumulation patterns the reductions share, first needed outside `blas` by [#605](https://github.com/randyos-org/rstd/issues/605).
- **Configuration** (`Config.zig`): the settings of the environment, read once.

## Backends

- **The rstd kernels, everywhere.** The RandyOS targets (bare-metal x86_64 and aarch64, UEFI, 32-bit Arm, the PowerPC 750) and Linux have no vendor library, and the kernels are the source of the port.
- **Accelerate, the default on macOS:** part of the OS, and the only full access to the Apple matrix hardware. Routed in `blas/apple_accel/__root__.zig` today; vDSP and vForce are not bound yet.
- **MKL and Arm Performance Libraries: backlog** ([#617](https://github.com/randyos-org/rstd/issues/617)). Each is one more entry in the wrappers that already switch between the rstd kernels and Accelerate, loaded at run time (`dll.zig`), never shipped.
- **A vendor backend keeps the reproducibility rule:** verified to give the same bits for any worker count, or run single-threaded.

## Tuning bar

- Slower than the reference (OpenBLAS, or that of the domain) on a target core is milestone work only where no vendor backend covers the platform. On macOS Accelerate covers Apple Silicon, so the SME2 kernels moved to the backlog ([#586](https://github.com/randyos-org/rstd/issues/586) to [#589](https://github.com/randyos-org/rstd/issues/589)).
- Work is on tiers 1 and 2 only for now ([`support.md`](../../support.md), [#603](https://github.com/randyos-org/rstd/issues/603)).
- The converted kernels and derived tables are maintained by hand; nothing is regenerated from OpenBLAS ([#618](https://github.com/randyos-org/rstd/issues/618)).

## Getting there

In the order of the Open work list of the `dev` to `main` pull request:

1. This document ([#606](https://github.com/randyos-org/rstd/issues/606)), then the API survey against MKL and Accelerate ([#607](https://github.com/randyos-org/rstd/issues/607)).
2. Retire `tools/blas_asm` ([#618](https://github.com/randyos-org/rstd/issues/618)).
3. `rstd.math` with the scalar functions ([#608](https://github.com/randyos-org/rstd/issues/608)); `blas` and `lapack` into `kernels` ([#609](https://github.com/randyos-org/rstd/issues/609)); `sparse`, `fft` and `signal` split into kernels and high-level parts ([#610](https://github.com/randyos-org/rstd/issues/610) to [#612](https://github.com/randyos-org/rstd/issues/612)).
4. The deviation reduction in `kernels.stats` ([#605](https://github.com/randyos-org/rstd/issues/605)); `stats` split ([#613](https://github.com/randyos-org/rstd/issues/613)); `kernels.elementwise` ([#614](https://github.com/randyos-org/rstd/issues/614)); the high-level `linalg` ([#615](https://github.com/randyos-org/rstd/issues/615)); rgui and RandyOS follow ([#616](https://github.com/randyos-org/rstd/issues/616)).

Each move changes paths, not code: test names change with them, so the rig filters in `build/qemu/machines/__root__.zig` follow in the same commit.
