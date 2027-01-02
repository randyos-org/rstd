# rstd design

This document specifies the rstd modules beyond those of linear algebra (that is in
[`src/math/linalg/design.md`](src/math/linalg/design.md)): statistics, sorting and sets, the FFT, signal
processing, the N-d arrays and sparse matrices that extend `rstd.math.linalg`, and runtime CPU dispatch. It describes the
code as it is, and says "Planned" where it is not. The work left is in [the issues](https://github.com/randyos-org/rstd/issues).

## Requirements

Shared with the public `rstd.math.linalg` layer ([`design.md`](src/math/linalg/design.md), "Operations over
views"):

- `(allocator, io, ...)` where a function allocates, `(io, ...)` where it only calls the BLAS;
  allocator first. The element type of a slice is an explicit `comptime` parameter after them, as in
  the BLAS (`stats.mean(io, f64, xs)`).
- Types are unmanaged and store no allocator. A new result comes back owned, and each such
  function has an `...Into` form that writes caller storage.
- Error sets are exact and named, with plain error names. Operands are slices, not pointers and
  lengths. Storage is column-major.
- Results are bit-identical for any thread count, as those of the BLAS are
  ([`threading.md`](src/math/kernels/blas/threading.md)).
- Zig-native: no dependencies but Apple Accelerate on macOS, which ships with the OS.

Until a body lands, it returns `error.NotImplemented`, which is in its error set until then, and
its tests skip (the `skip` of each file). Signatures below are abbreviated: `v` is a view, `T` its
element type, `F` a float type.

## Background

### num.zig

A survey of num.zig (<https://github.com/muhammad-fiaz/num.zig>, MIT, v0.0.4, at a43e109) found
the areas it covers that rstd lacks. Only ideas and API shape come from it, no code: its arrays
carry their element type at run time, while rstd dispatches on comptime types. Its files that
informed each section are named there.

### FFT libraries

- **No usable Zig FFT exists:** none in the Zig std, and none on Codeberg or GitHub. The fftiny.zig
  author advises against it, the cliFFTop scope is undocumented, the num.zig one is radix 2 with a DFT
  fallback, and zfft-orchard is abandoned.
- **FFTW is out:** it is GPLv2+, and its `FFTW_MEASURE` planner chooses by timing, so the bits
  can differ from run to run. Its speed comes from `genfft`, an OCaml code generator.
- **PocketFFT** (BSD-3, the FFT of NumPy and SciPy): its C++ header (`pocketfft_hdronly.h`, cpp
  branch, 3,888 lines) has complex and real transforms for any `n` (mixed radix 2, 3, 4, 5, 7,
  11, plus Bluestein), DCT and DST types 1 to 4, transforms over several axes, and threads.
- **pffft** (the marton78 fork, active, single and double precision): the FFTPACK UCAR license, the
  same three conditions as BSD-3. Its SIMD runs within one transform, sizes `2^a 3^b 5^c`, and
  its unordered output speeds up convolution.
- **Accelerate:** the vDSP DFT takes sizes `f 2^n` with `f` in 1, 3, 5, 15; other sizes stay
  native. Its real transforms pack and scale differently, so routing converts to the rstd layout.
- **VkFFT** is a separate library, not part of Vulkan, so it is out.
- **Other references:** lifft (MIT); djbfft (public domain, power-of-two sizes only).

### Licenses

PocketFFT (BSD-3) and pffft (UCAR) are approved as OpenBLAS is: a `LICENSE` section (copyright
notice and license text) with the first ported code, and a provenance line in each ported file.
For sparse matrices, the SuiteSparse orderings (AMD, COLAMD) are BSD-3, but its factorizations
(CHOLMOD, UMFPACK, KLU) and CSparse are LGPL or GPL: direct solvers need a license decision first.

## Design

### Statistics: `rstd.math.stats`

[`src/math/stats/`](src/math/stats/__root__.zig), over slices, on the kernels of [`src/math/kernels/stats/`](src/math/kernels/stats/__root__.zig) (`deviationSums`, `absDeviationSum`, `centralMoments`, `medianAbsDeviation`, `RunningMoments`, `histogramInto`, `uniform`, `normal`; #613, #1145, #1148, #1154). The forms along a dimension are planned with N-d
arrays; `cov` and `corrcoef` with the `ConstView` and `Mat` of the public layer.

```zig
pub const Normalize = enum { sample, population }; // n - 1 (MATLAB's default) or n
pub fn mean(io, xs: []const F) error{ EmptyInput, Canceled }!F
pub fn variance(io, xs, normalize: Normalize) error{ EmptyInput, Canceled }!F
pub fn stdDev(io, xs, normalize: Normalize) error{ EmptyInput, Canceled }!F
pub fn meanAbsDeviation(io, xs) error{ EmptyInput, Canceled }!F // MATLAB's mad(x)
pub fn skewness(io, xs, normalize: Normalize) error{ EmptyInput, Canceled }!F // SciPy's skew
pub fn kurtosis(io, xs, normalize: Normalize) error{ EmptyInput, Canceled }!F // excess, SciPy's
pub fn zscore(allocator, io, xs, normalize: Normalize) error{ ... }![]F // SciPy's, MATLAB's
// meanWith, varianceWith, stdDevWith, meanAbsDeviationWith, skewnessWith, kurtosisWith: with options
pub const MomentOptions = struct { summation: Summation = .plain }; // blas.Summation
pub fn RunningMoments(comptime F: type) type; // streaming mean and variance (Welford's update)
pub fn median(allocator, xs) error{ EmptyInput, OutOfMemory }!F // selects on a copy
pub fn medianAbsDeviation(allocator, xs) error{ EmptyInput, OutOfMemory }!F // SciPy's, scale 1
pub const QuantileMethod = enum {
    inverted_cdf, averaged_inverted_cdf, closest_observation, interpolated_inverted_cdf,
    hazen, weibull, linear, median_unbiased, normal_unbiased,
};
pub const QuantileOptions = struct { method: QuantileMethod = .linear };
pub fn quantile(allocator, xs, p: []const F) error{ ... }![]F
pub fn quantileInto(allocator, out: []F, xs, p: []const F) error{ ... }!void
// quantileWith, quantileIntoWith: the same, with options: QuantileOptions last
pub fn Bins(comptime F: type) type; // union(enum) { count: usize, edges: []const F }
pub fn histogram(allocator, xs, bins: Bins(F)) error{ ... }!Histogram(F) // counts, edges
pub fn histogramInto(counts: []u64, xs, edges: []const F) error{ ... }!void // adds to counts
pub fn uniform(io, rng: *RandomStream, lo: F, hi: F, out: []F) error{Canceled}!void // NumPy's
pub fn normal(io, rng: *RandomStream, mean: F, sd: F, out: []F) error{Canceled}!void
// planned
pub fn cov(allocator, io, x: ConstView(F)) error{ ... }!Mat(F) // columns are variables
pub fn corrcoef(allocator, io, x: ConstView(F)) error{ ... }!Mat(F)
```

- **Quantile methods** are the nine of Hyndman and Fan (The American Statistician 50(4), 1996), under
  the NumPy names; num.zig has five of them. They differ in where `p` falls between neighboring
  sorted values: for `[1, 2, 3, 4]` at 0.25, `linear` (type 7; NumPy, R, Excel `.INC`) gives
  1.75, `hazen` (type 5; MATLAB) 1.5, `weibull` (type 6; SPSS, Excel `.EXC`) 1.25. The gap
  shrinks below one spacing as `n` grows. The default is `.linear`, the modern common choice; a
  caller matching MATLAB calls `quantileWith` with `.{ .method = .hazen }`.
- **NaN** propagates, as in MATLAB. Planned: an option to omit NaNs.
- **Variance** is the corrected two-pass formula (Chan, Golub and LeVeque), `(Σd² − |Σd|²/n) / (n − 1)` for `d = x − mean`: the mean through the BLAS `sum`, then `kernels.stats.deviationSums` takes `Σd` and `Σd²` in one pass, in every `Summation` mode (#605); integers and mixed types sum in order here. A
  sample of one has variance 0 either way, as in MATLAB `var`. `RunningMoments` is the streaming form;
  its bits differ from those of `variance`. `cov` is `syrk` over the centered columns.
- **Skewness and kurtosis** are the SciPy `skew` and excess `kurtosis`: `.population` the biased `m3 / m2^1.5` and `m4 / m2² − 3` (the SciPy defaults), `.sample` its `bias=False` adjustment. `kernels.stats.centralMoments` takes `Σd` to `Σd⁴` about the mean in one pass, in every `Summation` mode, and the binomial expansion of `(d − δ)^p`, `δ = Σd / n`, removes the rounding of the mean: the higher-order form of the variance correction (Pébay, SAND2008-6212). Elements all equal give NaN, as in SciPy (#1145).
- **Histogram:** the last bin includes its right edge, as MATLAB `histcounts` and NumPy do.
  Values outside the edges, and NaNs, are not counted. Errors include `EdgesNotSorted`,
  `ZeroBins` and `SliceTooShort`.
- **Status:** `RunningMoments` is real; the rest are stubs.
- The num.zig files `stats/describe.zig` and `stats/correlate.zig` informed this.

### Sorting and sets: `rstd.sort`

[`src/sort.zig`](src/sort.zig). `std.sort` already has the algorithms (`pdq`, stable `block`,
`lowerBound`, `upperBound`, `partitionPoint`); this module adds what it lacks.

```zig
pub const Direction = enum { ascend, descend };
pub fn order(comptime T: type, comptime direction: Direction) fn (void, T, T) bool
pub fn sort(xs: []T, direction: Direction) void // stable
pub fn argsort(allocator, xs, direction) error{OutOfMemory}![]usize // MATLAB's [~, i] = sort
pub fn searchSorted(xs, x, direction, side: Side) usize // Side = enum { left, right }
pub const Keep = enum { sorted, stable }; // every set operation's output order
pub fn Unique(comptime T: type) type; // values, first, inverse: MATLAB's C, ia, ic
pub fn unique(allocator, xs, keep) error{OutOfMemory}!Unique(T)
pub fn intersect(allocator, a, b, keep) error{OutOfMemory}!Matched(T) // values, a_index, b_index
pub fn setUnion(allocator, a, b, keep) error{OutOfMemory}!Matched(T) // `union` is a keyword
pub fn setDiff(allocator, a, b, keep) error{OutOfMemory}!Selected(T) // values, index into a
pub fn isMember(allocator, a, set) error{OutOfMemory}![]?usize // ismember's; found: != null
```

- **Floats:** `std.sort.asc(f64)` is no strict weak order once a NaN appears, so the result order
  is unspecified. `order` puts NaNs last ascending and first descending, as MATLAB does; -0 and +0
  compare equal and keep their order. `unique` treats each NaN as distinct, as MATLAB does.
- `searchSorted` takes the direction the slice is sorted in. Every set operation takes `Keep`, as
  the MATLAB `'stable'`. `setDiff` has no `b` side, so it returns `Selected(T)`.
- **Status:** `order`, `sort`, `argsort` and `searchSorted` are real, over `block`
  and `partitionPoint` of `std.sort`; the set operations are stubs.
- The num.zig files `sort/ordering.zig` and `sort/search.zig` informed this.

### FFT: `rstd.math.kernels.fft` and `rstd.math.fft`

[`src/math/kernels/fft/__root__.zig`](src/math/kernels/fft/__root__.zig), the plans; [`src/math/fft.zig`](src/math/fft.zig), the NumPy `fft`, `ifft`, `rfft` and `irfft` over them, with `*With` siblings taking `FftOptions` (`.normalization`) ([`src/math/design.md`](src/math/design.md), #611). The PocketFFT algorithms in Zig as the baseline
(its C++ header), the pffft SIMD kernels ported for speed, Accelerate on macOS by default. The use
cases are audio, numerics and images.

```zig
pub const Direction = enum { forward, backward }; // forward is exp(-2πi jk/n), as NumPy and FFTW
pub const Normalization = enum { backward, ortho, forward }; // which way divides by n; ortho: √n both ways
pub const BatchLayout = struct { count: usize = 1, stride: usize = 1, distance: ?usize = null };
pub const BatchLayouts = struct { in: BatchLayout = .{}, out: BatchLayout = .{} }; // out of place

// complex, any n; immutable once built, so one plan serves every thread
pub fn Plan(comptime T: type) type; // init(allocator, n), deinit(allocator), scratchLen()
fn transform(plan, io, data: []Complex(T), scratch: []Complex(T), dir, layout, normalization) !void
fn transformInto(plan, io, out, in: []const Complex(T), scratch, dir, layouts, normalization) !void

// real input: n reals to the n/2 + 1 complex values of the half spectrum (NumPy's rfft)
pub fn RealPlan(comptime T: type) type;
fn forward(plan, io, out: []Complex(T), in: []const T, scratch: []T, layouts, normalization) !void
fn backward(plan, io, out: []T, in: []const Complex(T), scratch: []T, layouts, normalization) !void

// fast convolution in the plan's own order (pffft's), skipping the reordering both ways
fn forwardUnordered(plan, out: []T, in: []const T, scratch) !void
fn convolveAccumulate(plan, acc: []T, a: []const T, b: []const T, scale: T) !void
fn backwardUnordered(plan, out: []T, in: []const T, scratch) !void

// comptime size: factors and twiddles at comptime, unrolled, no allocator; the same calls on .{}
pub fn StaticPlan(comptime n: usize, comptime T: type) type;
pub fn StaticRealPlan(comptime n: usize, comptime T: type) type;

// DCT and DST types 1 to 4; the MDCT (audio codecs) on DCT-IV
pub const TrigTransformKind = enum { dct1, dct2, dct3, dct4, dst1, dst2, dst3, dst4 };
pub fn TrigTransformPlan(comptime T: type) type; // init(allocator, n, kind)
pub fn ModifiedCosineTransform(comptime T: type) type; // init(allocator, n), forward, backward

// several axes of an N-d view (NumPy's fftn, rfftn): a plan per axis, scratch allocated
pub fn transformAxes(allocator, io, v: ArrayView(Complex(T)), axes: []const u8, dir, normalization) AxesError!void
pub fn realForwardAxes(allocator, io, out: ArrayView(Complex(T)), in: ConstArrayView(T), axes, normalization) RealAxesError!void
```

- **Real time:** a transform allocates nothing; the plan and the scratch are made up front.
  `scratchLen()` is per transform, any layout: at least `n` (the PocketFFT ping-pong buffer), more
  for Bluestein. Errors: `SliceTooShort`, `CountMismatch` (out of place), and `Canceled` from
  `io`. The `init` of a plan gives `OutOfMemory` and `ZeroLength`.
- **Layouts:** element `i` of transform `k` is at `k * distance + i * stride`. The `distance` of a side
  defaults to its elements per transform times its stride, so `.{}` is contiguous on both sides
  even where `n` reals become `n / 2 + 1` complex values. Transforms must not overlap.
- **`io`** runs the transforms of a batch concurrently, as many at once as the scratch holds (`scratch.len / scratchLen()`). They are independent, so the bits depend on neither. The mixed radix runs `lanes()` of them as one pass, a SIMD lane each, when the scratch holds that many (the PocketFFT `general_nd`, #152); a lane keeps the bits of its transform. One large transform with a prime factor past 11 (from `2^15`) takes a four-step split, `n1` columns and `n2` rows, the factors fixed by `n` (`split.zig`, #156): the transforms of each step run through `io`, so it takes the threads with the same bits. Sizes on 2, 3, 5 and 7 alone keep the plain plans: on one thread pffft ran 2 to 5 times the split, the mixed radix about as fast. `RealPlan` runs an even `n` whose half the split takes on that complex split of `n / 2` (`half.zig`, #911), and an odd `n` the split takes whose largest prime factor is 127 or more on the split of `n` itself, the reals as complex values (#922): on one thread on the Intel Mac 1.0 to 7 times the plain plans there, 0.63 to 1.1 times for primes from 13 to 61, which keep the mixed radix.
- **Frames:** the unordered forms and the `ModifiedCosineTransform` take no `io` or layout, one frame at a time. It
  leaves windowing to the caller; its scaling makes windowed overlap-add with a
  Princen-Bradley window (sine, KBD) reconstruct the input (TDAC).
- **Element types:** every float type through the portable code, f16 to f128; f32 and f64 at the pffft sizes through its SIMD (below).
- **pffft (f32, f64):** `Plan(f32)` and `Plan(f64)` take the pffft complex kernels at `n = 16 2^a 3^b 5^c`, `RealPlan` its real ones at `n = 32 2^a 3^b 5^c`, both up to `2^26`; other sizes and types stay on PocketFFT. `f64` is the pffft double (`pffft_double.c`, #151): the same algorithm in 4-lane `f64` vectors on every target, its multiply-adds fused with AVX and FMA3 and on aarch64 NEON, as `pf_avx_double.h` and `pf_neon_double.h` (never with SSE2 alone or on arm), matched against PocketFFT within tolerance, not yet bit for bit against the pffft C. Every target runs the pffft 4-lane algorithm: its SSE header on x86, its NEON header on arm and aarch64, its 4xScalar mode elsewhere (the PowerPC 750), so the unordered layout is the same everywhere. Its multiply-adds fuse where those of pffft do: SSE with FMA3, aarch64 NEON, arm NEON with VFPv4. The unordered forms exist only there: `UnsupportedType` for any type but f32 and f64, `UnsupportedSize` for other sizes, never a panic. Matched bit-for-bit with the pffft C on x86_64; the port reads the slices of callers unaligned, where pffft asserts 16-byte alignment.
- **Bits:** the plan depends on `n`, the type and the core only, never on timing. The SIMD
  kernels change the operation order, so bits may differ between cores, as with the BLAS.
  `StaticPlan` and `StaticRealPlan` choose by size alone and never take vDSP, so they give the bits of `Plan` and `RealPlan` wherever those do not route to vDSP.
- **vDSP DCT:** `TrigTransformPlan(f32)` hands its DCTs of types 2 to 4 at the vDSP real lengths to the vDSP DCT on macOS where it ran faster (`vdsp.dctFaster`, #894: x86_64 only so far), doubled to the SciPy scale; vDSP has no DST, DCT-I or `f64` DCT.
- **Tests:** a direct DFT in a wider type (as the BLAS `Wide` reference), round trips,
  Parseval's identity, and every size from 1 to a few hundred (primes take the Bluestein path).
- **Status:** `Plan` is the PocketFFT `cfftp` and `fftblue` (`plan.zig`, `cfftp/`, `bluestein.zig`), `RealPlan` its `rfftp` and the real path of `fftblue` (`real_plan.zig`, `rfftp/`); a batch runs through `io`, as many transforms at once as the scratch holds (`batch.zig`, on the BLAS `threading.forEach`). f32 and f64 at the pffft sizes take the pffft kernels (`pffft/`, N10, #151), with the unordered forms. `StaticPlan` and `StaticRealPlan` (`static_plan.zig`, #154) run the `initOwn` of each plan at comptime with a `ComptimeAllocator` (`ComptimeAllocator.zig`), whose `alloc` is a comptime array, then freeze its tables into constants; the mixed radix passes unroll (`execUnrolled`), the Bluestein and pffft ones run as in the run-time plans. `transformAxes` and `realForwardAxes` (`axes.zig`, #158) are the PocketFFT `c2c` and `r2c`: each line along an axis gathered, transformed by the `Plan` of that axis (`RealPlan` for the last axis of `r2c`, the others complex after it) and written back, the lines through `io`; the scale for every axis goes in the first pass, and any view works, permuted or with negative strides. Errors: `AxisOutOfRange`, `RepeatedAxis`, and for `realForwardAxes` `NoAxes`, `RankMismatch` and `DimensionMismatch` (`out` must be the shape of `in` with the `n` of the real axis as `n / 2 + 1`). The Zig comptime `@sin` and `@cos` gave the run-time bits on x86_64 Windows and macOS, and the tests compare the plans bit for bit. A large `n` costs compile time.

### Signal processing: `rstd.math.signal`

In `src/math/signal/`, built on `rstd.math.kernels.fft`, for audio first:

- **Window functions:** Hann, Hamming, Blackman, Kaiser, and the Princen-Bradley windows the
  `ModifiedCosineTransform` needs (sine, KBD); symmetric or periodic (the MATLAB `'symmetric'`, `'periodic'`). Done (`src/math/kernels/dsp/window.zig`, `rstd.math.kernels.dsp`, re-exported by `rstd.math.signal`; #612): the MATLAB definitions, the SciPy ones for the sine and KBD windows, which are even-length and symmetric only.
- **STFT** and its inverse by weighted overlap-add, over `RealPlan`; hop, window and FFT size
  free.
- **Partitioned convolution:** uniformly partitioned overlap-save (`signal.Convolver`) over the unordered forms, for long
  filters (reverb) in real time: fixed latency, no allocation per block.

### Planned: N-d arrays

In `rstd.math.linalg` beside `Mat(T)`, in two kinds, as the `StaticMat` and
`Mat` of the public layer:

- **`StaticArray`:** the shape, and so the rank, is comptime. It's a value with no allocator,
  loops are unrolled, rank-changing operations get their result types at comptime, and shape
  errors are compile errors.
- **`Array` and its views:** rank and shape are run time, up to `max_rank`, for sizes known only
  at run time, large data and files. Shape errors are errors.

Both give views, the core of every operation takes views, and dispatch is by size alone (design.md,
Dispatch), so the same numbers give the same bits in either. Strides are column-major (the first
index varies fastest), as in MATLAB, LAPACK and `Mat(T)`, so a rank-2 view with a first stride
of 1 is a `View(T)` without a copy.

```zig
pub const max_rank = 8;
pub fn StaticArray(comptime dims: anytype, comptime T: type) type; // .{ 4, 4, 3 }; data: [n]T
pub const Shape = struct { dims: [max_rank]usize, rank: u8 };
pub fn Array(comptime T: type) type; // data: []T, shape; init(allocator, dims), deinit(allocator)
pub fn ArrayView(comptime T: type) type; // data, shape, strides: [max_rank]isize, offset; also Const
pub const Range = struct { start: usize, end: usize, step: isize = 1 };
pub const Index = union(enum) { all, at: usize, range: Range };

// views, no copy
fn slice(v, indices: []const Index) error{ IndexOutOfRange, RankMismatch }!ArrayView(T)
fn permute(v, order: []const u8) error{InvalidPermutation}!ArrayView(T) // MATLAB's permute
fn reshape(v, dims: []const usize) error{ CountMismatch, NotContiguous, RankTooHigh }!ArrayView(T)
fn squeeze(v) ArrayView(T)
fn broadcastTo(v, shape: Shape) error{ RankMismatch, DimensionMismatch }!ArrayView(T) // stride 0
fn asMatrix(v) error{ RankMismatch, NotColumnMajor }!View(T) // rank 2, first stride 1
pub fn broadcastShape(a: Shape, b: Shape) error{ RankMismatch, DimensionMismatch }!Shape

// iteration in column-major order: element offsets into n views over one broadcast shape
pub fn Iterator(comptime n: usize) type;

// copies and element-wise
pub fn copy(allocator, v) error{OutOfMemory}!Array(T) // contiguous; reshape's copying form
pub fn map(out: ArrayView(T), a: anytype, comptime f: anytype) error{DimensionMismatch}!void
pub fn zip(out, a, b, comptime f) error{DimensionMismatch}!void // broadcasts a and b to out
pub fn cat(allocator, dim: u8, parts: []const ConstArrayView(T)) error{ ... }!Array(T)
pub fn repmat(allocator, v, counts: []const usize) error{OutOfMemory}!Array(T)
pub fn sumDim(allocator, io, v, dim: u8) error{ ... }!Array(T) // and prod, max, min, mean
```

- **Broadcasting** needs equal ranks: a dimension of 1 expands to match, and different ranks are
  `error.RankMismatch`, never padded. Reductions keep the reduced dimension as 1 (as MATLAB
  `mean` does), so their results still broadcast back. If padding is ever added, it follows MATLAB
  implicit expansion (trailing 1s, free in column-major), not the NumPy leading 1s.
- **Reductions along a dimension** use the BLAS `sum` where that dimension is contiguous, and fixed
  chunks combined in order elsewhere.
- The num.zig files `core/shape.zig`, `core/iterator.zig`, `ops/broadcast.zig` and `manip/` informed this.

### Sparse matrices

In `rstd.math.linalg.sparse`, with 0-based indices. The kernels landed in T150 ([#84](https://github.com/randyos-org/rstd/issues/84)); the iterative solvers are stubs (N2), and [`src/math/linalg/sparse/`](src/math/linalg/sparse/__root__.zig) is the reference.

```zig
pub fn Csc(comptime T: type) type; // rows, cols: u32, col_start: []u32, row: []u32, value: []T
pub fn Csr(comptime T: type) type; // the row-major twin: a Csc of A is a Csr of Aᵀ, same arrays
pub fn Triplets(comptime T: type) type; // init(rows, cols), append(allocator, i, j, x), toCsc
pub fn Vector(comptime T: type) type; // one column or row: axpy, dot, dotc into dense slices

// Csc(T)'s methods
fn fromDense(allocator, a: ConstView(T), drop_below: Float(T)) Error!Csc(T)
fn toDense(a, allocator) error{OutOfMemory}!Mat(T)
fn mulVec(a, allocator, io, trans: Trans, alpha: T, x: []const T, beta: T, y: []T) MulError!void
fn mulDense(a, allocator, io, b: ConstView(T)) MulError!Mat(T)
fn spgemm(a, allocator, b) SpgemmError!Csc(T) // also spgemmSymbolic, then spgemmNumeric
fn solveTri(a, uplo: Uplo, trans: Trans, diag: Diag, x: []T) TriSolveError!void
fn scal, sub, selectCols, transpose, ctranspose, toCsr, asCsrOfTranspose, col, nonzeros

// iterative solvers, matrix-free: anything with apply
pub fn Operator(comptime T: type) type; // context plus apply(io, x: []const T, y: []T)
pub fn Options(comptime T: type) type; // tol (relative residual), max_iterations, preconditioner
pub const Stats = struct { iterations: usize, residual: f64 };
pub fn cg(allocator, io, comptime T, a: Operator(T), b: []const T, x: []T, options) SolveError!Stats
pub fn gmres(allocator, io, comptime T, a, b, x, options, restart: usize) SolveError!Stats
```

- **Indices:** `u32` throughout (shape, column starts, rows), so under 2³² rows, columns and
  nonzeros; widening is an easy change if ever needed. Reads need no cast (`u32` coerces to
  `usize`); only the constructors narrow, checked (`error.TooLarge`). With `f64` values a nonzero
  costs 12 bytes, not 16, and `A x` is bandwidth-bound.
- **CSC comes first**, as in MATLAB and SuiteSparse. A threaded `A x` on CSC combines per-chunk
  partial vectors in chunk order (the BLAS ordered combine); on CSR the sum of each row stays whole.
- **Errors:** exact sets per operation (`csc.zig`); beyond `OutOfMemory` and `Canceled`,
  `DimensionMismatch`, `TooLarge`, `IndexOutOfRange`, `PatternMismatch` (a numeric `spgemm`
  into the pattern of another product), `Singular`, and the solver errors `NoConvergence` and
  `NotPositiveDefinite` (the CG breakdown).
- The num.zig files `core/sparse.zig` and `linalg/sparse_solve.zig` (CG, restarted GMRES, no
  preconditioner) informed this.

### Runtime CPU dispatch: `rstd.cpu` and `rstdbuild.cpu`

One program, built for the oldest processor it supports, runs its hot functions in the copy built for the best processor it finds, as the Intel compilers do with `-ax`. The BLAS does this for its kernels already (the OpenBLAS `DYNAMIC_ARCH`, [`linalg/design.md`](src/math/linalg/design.md)); this is the same for any module of a library or a program, so that RIPTIDE, zfls and other tools on rstd share it (riptide-editor/riptide#981; N519 to N524). Size is no concern; the build stays simple. Only Windows x64 makes copies and chooses at run time for now (user, 2026-12-30); every other target builds one copy for its target, as today, and the calls compile to plain calls.

- **What Zig 0.17.1 offers:** no per-function target (`target_clones`, `__attribute__((target))`): `std.lang.CallingConvention.CommonOptions` holds only `incoming_stack_alignment`, and no builtin sets CPU features. A target is per module, though: one compilation may hold modules built for different CPUs, and LLVM gives each function the `target-cpu` and `target-features` of its module (checked: a module at `x86_64_v3` imported by a baseline program uses `ymm` registers, and the program does not). A file belongs to one module only ("file exists in modules"), so each copy is a copy of the files. What a copy calls in other modules (std, rstd) is compiled for those modules, the floor of the program, unless it is inlined: `std.mem.findScalar` called from a v3 copy stayed SSE2.
- **Levels:** the x86-64 psABI levels (System V x86-64 psABI, "Micro-architecture levels"), which are the Zig models `x86_64` (v1), `x86_64_v2`, `x86_64_v3` and `x86_64_v4`. v2 adds `cx16`, `sahf`, `popcnt`, `sse3`, `sse4_1`, `sse4_2` (with `crc32`) and `ssse3`; v3 adds `avx`, `avx2`, `bmi`, `bmi2`, `f16c`, `fma`, `lzcnt`, `movbe` and `xsave`; v4 adds `avx512f`, `avx512bw`, `avx512cd`, `avx512dq` and `avx512vl`. A test checks this table against the Zig models, so the copies the build makes and the levels a run detects name the same features; the tuning features of the models (`slow_*`, `fast_*`, `prefer_256_bit` and the like) are not detected. `src/cpu/levels.zig` holds the table, shared by the run and the build.
- **Detection** (`src/cpu/x86.zig`): `cpuid` leaves 1, 7 and 0x80000001, and for AVX and AVX-512 the state the OS saves: OSXSAVE, then XCR0 bits 1 and 2 (XMM, YMM) for v3 and bits 5 to 7 (opmask, ZMM) for v4, as the std `zig/system/x86.zig` and the LLVM `Host.cpp` read them. A pure `levelOf(registers)` decides, so tests feed it recorded registers. The instructions are those of the BLAS (`cpuid` and `xgetbv` of `kernels/blas/cpu/detect/x86.zig`), one copy of the assembly; the std detector itself is not public.
- **The choice** is made once, at the first call, and kept in an atomic: threads that race to make it compute the same level. It is the detected level, capped by `RSTD_CPU_LEVEL` (`v1` to `v4`) when that is set, or by `rstd.cpu.forceLevel`, which a program calls from a setting of its own before the first call. A cap above the detected level gives the detected level; a value that names no level is ignored. `rstd.cpu.level()`, `detected()` and `cap()` report them.
- **The build** (`src/buildutils/cpu.zig`): `rstdbuild.cpu.addMultiversion(b, .{ .name, .dir, .root, .target, .optimize, .imports })` returns the module a program imports. The floor is the files of the folder itself at the target of the program. For each level with a feature the target lacks, the folder is copied (`WriteFiles`) and the copy becomes a module at the model of that level; a generated root names the copies, lowest level first (`copies`, `levels`). Elsewhere than Windows x64 the generated root names the floor alone. The files of a copy import nothing outside the folder but the modules in `.imports`: a type declared in the folder is a different type in each copy, so the types the functions take and return come from those modules, std, or the language.
- **The interface** is three functions over that module. `call` switches on the chosen copy and calls into it directly: an atomic load and a predicted branch, no marshalling, any signature, generic functions included. It belongs around a whole loop, not each element. A copy takes its vector widths from its own `@import("builtin")` (`std.simd.suggestVectorLengthForCpu(T, sysinfo.cpu)`), since the std `suggestVectorLength` answers for the floor.

```zig
const kernels = @import("search_kernels"); // the module addMultiversion made
const n = rstd.cpu.call(kernels, "countLines", .{bytes}); // the chosen copy
const m = rstd.cpu.callAt(kernels, .v3, "countLines", .{bytes}); // that copy; null where this CPU cannot run it
const l = rstd.cpu.chosen(kernels); // the level of the copy `call` runs
```

- **Testing:** `rstd.cpu.runnable(level)` says whether this CPU runs a level. The tests of a module run `callAt` for each of its `levels`, compare each copy with the result of the floor, and print, for each copy the CPU cannot run, that it was skipped and why (`skipped v4: this CPU runs up to v3`). `RSTD_CPU_LEVEL` forces a lower level for a whole run, for tests and bug reports, and a program reports the level, the detected level and the copy of each module with `writeLevels` and `writeCopies` (N525; RIPTIDE: `riptide cpu`).
- **The floor of the program** is the `-Dcpu` of its release build. Windows 11 24H2 requires SSE4.2 and POPCNT, so Windows x86-64 releases are built with `-Dcpu=x86_64_v2` and get v3 and v4 copies. A build for the CPU of the builder itself (the Zig default) gets copies only of the levels that CPU lacks. The copy of a level is built for the model of that level alone, not the extra features of the target.
- **The BLAS** keeps its own choice: it needs model tables, cache sizes and blocking, which levels do not give, and its kernel objects are rooted at `kernels/blas/_kernel.zig`, so its detector cannot import `src/cpu` (an import outside the module path) without moving the object root of every architecture. Later (N523), once that root can reach it, the instruction access moves to `src/cpu`, the BLAS x86 detector reads it there, and `RSTD_CPU_LEVEL` caps the BLAS core as well; the per-core detail stays with the BLAS.
- **Other systems and architectures** (N524) keep this shape. Linux and macOS on x86-64 need only the environment read through `environ`; detection is the same, with the lazy macOS ZMM state taken as saved, as std does. The aarch64 levels would be, for example, `armv8-a`, `armv8.2-a` with dotprod and fp16, and `armv9-a` with SVE2, detected with `HWCAP`s on Linux, `IsProcessorFeaturePresent` on Windows and `sysctl` on macOS, as the BLAS `detect/arm64.zig` and `osinfo.zig` do. The other architectures the BLAS names (arm, power, riscv, s390x, mips, loongarch, sparc, wasm) have one level, `baseline`, until a ladder is defined for them. Where a target has one level, `rstd.cpu.Level` is `enum { baseline }` and `call` is a plain call.
- **C sources:** the hot files of a C library would be compiled once per level with their symbols renamed (`-D` prefixes); not done until a measurement asks for it.
- **Copies in one compilation, not an object per level** (user, 2026-12-30; riptide-editor/riptide#997). An object per level, as the BLAS does it, would compile the folder with std into a separate object per level, so that the std code a copy calls is built for the level too, at the cost of a C ABI boundary (a fixed exported signature, arguments by pointer, errors translated by name, no vectors or comptime parameters across it), one more LLVM compilation per level, and copies that cannot import modules that link C libraries. It stays a possible later opt-in mode of the same helper, with the same interface, for a hot path that measurements show needs std or rstd code at its level for full speed; it is not built.
- **Status:** done (N520 to N522, N525).

## Decisions

By the user, 2026-10-31:

- `rstd.stats`, `rstd.sort` and `rstd.fft` are top-level modules (stats and the FFT moved under `rstd.math` in #613 and #611); N-d arrays and sparse matrices
  go in `rstd.math.linalg`.
- Broadcasting needs equal ranks; MATLAB implicit expansion is the fallback if padding is ever
  added.
- Sparse indices are `u32` throughout.
- Quantiles take `QuantileOptions`, `.linear` by default.
- Arrays come in two kinds, `StaticArray` (comptime shape) and `Array` (run time), as the BLAS
  design has `StaticMat` and `Mat`.
- FFT: Zig-native, PocketFFT as the baseline and pffft to inform the SIMD; Accelerate on macOS
  only; no VkFFT or other dependency. Audio, numerics and images are all in scope: the audio SIMD
  comes first, every other feature gets a stub so it can follow.
- The PocketFFT and pffft licenses are approved as BSD-3 is (Licenses, above).
- The API sketches are approved. N-d arrays and sparse matrices start after the public layer
  (linalg M10), on its real `View(T)` and `Mat(T)`.
- The changes the stubs made to the sketches stand for now (explicit `comptime` element types,
  `stats.quantile`, `sort.Keep`, `Selected(T)`, `[]?usize`, `fft.BatchLayouts`, scratch-bounded
  batches); they may be revisited.
- The FFT comes before statistics and sets.
- The PocketFFT source is its C++ header (cpp branch), pinned to one commit for provenance.
- The Accelerate FFT routing is on by default on macOS, as the BLAS routing is, with a way to force native.
- Kernels follow the BLAS strategy: port the upstream SIMD kernels first, faithfully; native
  rewrites come later and stay only where a benchmark backs them. Where an upstream kernel
  repeats one rstd already has (BLAS, LAPACK), call the rstd one instead of porting it.
- pffft is C intrinsics behind a macro layer, so its faithful port maps each macro to the
  `@Vector` or `@shuffle` form that emits the same instruction, in the pffft order, without fused
  multiply-adds pffft lacks; checked by reading the code generated and by matching the pffft bits.
  The port is a chance to improve the `rstd.math.linalg` APIs for such code: its
  vector primitives (interleave, transpose, half-swap) go in the `Vec` and `StaticMat` code that
  linalg M7 redesigns around `@Matrix`, which also decides the fixed-size kind of the N-d arrays.
- Kernels per platform: those of pffft first (SSE on x86_64, NEON on aarch64 and the Pi 3 32-bit
  arm), then derived or new ones for other tier 1 and 2 targets as needed; where none fits (the
  PowerPC 750 has no AltiVec), generic `@Vector` or `@Matrix` code.
- The bit guarantee is that of the BLAS: identical for any thread count on one machine, or one kind of
  machine. Results may differ between cores.
- `stats` sums through the BLAS and takes its accuracy from there. Compensated summation becomes
  a BLAS option (linalg T138); benchmarks choose the defaults, there and per use case.
- A caller chooses a result type explicitly, as `@as` does for `@floatFromInt`: Zig gives a
  function no access to its result type. So `stats.mean(io, R, xs)` takes the result type `R`,
  and the element type comes from `xs`; for floats the calls of today keep their form. The matlab
  port gets the same (linalg M6).
- Signal processing gets its own module, `rstd.signal` (since #612 `rstd.math.signal`): window functions, the STFT and
  partitioned convolution (Signal processing, above).
- Front ends are type-agnostic, as the BLAS is: any element type, dispatched on it, integers and
  `Complex` included where the operation means something to them.
- Complex values sort in the MATLAB order (by magnitude, then angle), and everything that orders
  them (`sort`, `unique`, the set operations, `median`) uses it.
