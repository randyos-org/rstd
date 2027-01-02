# BLAS

The rstd BLAS is a Zig port of OpenBLAS: its interfaces, drivers, per-core kernel selection and
parameters, with the OpenBLAS per-core assembly converted to Zig and its generic kernels rewritten
on `@Vector`. One build carries kernels for every core the target can run and picks one at run
time, as OpenBLAS `DYNAMIC_ARCH` builds do.

It is a Zig library, not a replacement `libopenblas`: there are no CBLAS (`cblas_*`) or
Fortran-named (`dgemv_`) entry points, no row-major mapping layer and no global error handler. The
routines are Zig functions over column-major data in the Fortran argument order; bad arguments
return named errors.

How the code is structured, and why, is in [`design.md`](../../linalg/design.md).

## Supported

### Element types

| Type | Letters | Notes |
| --- | --- | --- |
| `f32`, `f64` | `s`, `d` | |
| `types.XDouble` | `q` | `f128` with `-Dquad-precision`; else x87 `f80` on x86 and x86_64 outside Windows and UEFI, else `f64` |
| `std.math.Complex` of those | `c`, `z`, `x` | |
| any other float type (`f16`, `f80`, `f128`) and its `Complex` | | portable kernels built for the type |
| `types.BF16`, `types.HF16` | `sb`, `b`, `sh` | the routines under [bfloat16 and half precision](#bfloat16-and-half-precision) |

### Routines

- **Level 1:** `copy`, `swap`, `scal`, `dot`, `dotc`, `dsdot`, `sdsdot`, `nrm2`, `asum`, `sum`,
  the index and value extremes (`i?amax`, `i?amin`, `i?max`, `i?min`, `?amax`, `?amin`, `?max`,
  `?min`), `rot`, `rotm`, `rotg`, `zrotg`, `rotmg`, `axpy`, `axpyc`, `axpby`, `cabs1`. `sumWith`, `asumWith`, `dotWith` and `dotcWith` take a `Summation`, each giving the bits of one worker at any worker count: `.plain`, the default, `f32` in `f64` on every core; `.compensated` (Neumaier's, portable; `blas1/compensated.zig`); or `.fast`, `f32` and `Complex(f32)` in `f32` lanes for speed: `asum`, `sum` and complex `dot` on the kernels of the core itself, the OpenBLAS ones where it has one ([#584](https://github.com/randyos-org/rstd/issues/584)), real `dot` portable (`blas1/fast.zig`). What each promises: [`comparisons.md`](comparisons.md#1-reductions-sdot-dsdot-summation-order).
- **Level 2:** `gemv`, `ger`, `gerc`, `symv`, `hemv`, `trmv`, `trsv`, `tbmv`, `tbsv`, `tpmv`,
  `tpsv`, `gbmv`, `sbmv`, `hbmv`, `spmv`, `hpmv`, `spr`, `spr2`, `syr`, `syr2`, `hpr`, `hpr2`,
  `her`, `her2`, including the OpenBLAS complex symmetric forms and the
  transposed (`HEMVREV`) triangles of `hemv` and `hbmv`.
- **Level 3:** `gemm`, `gemmt`, `symm`, `hemm`, `syrk`, `herk`, `syr2k`, `her2k`, `trmm`,
  `trsm`, real and complex; `gemm3m`, `symm3m` and `hemm3m`, complex, by three real products
  (opt-in: one part of each element is only normwise accurate).
- **bfloat16 and half:** `sbdot`, `bscal`, the conversions, `bgemv`, `sbgemv`, `shgemv`
  (`gemvHalf`), `sbgemm`, `bgemm`, `shgemm` (`gemmHalf`) and `sbgemmt` (`gemmtHalf`).
- **Extensions:** `geadd`, `omatcopy` and `imatcopy` (column-major), the LAPACK `laswp`, and the
  batched gemms (`gemmBatch`, `gemmBatchStrided`, and `gemmHalfBatch`, `gemmHalfBatchStrided`).
- **LAPACK** (`rstd.math.kernels.lapack`): `potrs`, and `potrf`, `potf2` and `pbtrf`, which return
  `error.NotPositiveDefinite` for a leading minor that is not positive definite, a NaN pivot
  included; `sytrf`, `hetrf` and their rook forms, which return the first row of an exactly zero
  block of `D` (0-based), or null; `getrs`; `getrf` and `gbtrf`, which
  complete the factorization and return the first `i` (0-based) of an exactly zero `U(i, i)`,
  or null; `gesv`, `getri`, `potri`, `trtri` and `trtrs`, which return `error.Singular` for a
  zero pivot or a zero on the diagonal; `trti2`, `lauum` and `lauu2`. Ported from faer:
  `geqrf`, `orgqr` (`ungqr`), `ormqr` (`unmqr`), `gels` (`error.Singular` for a rank-deficient
  `A`), `geqp3` (its `jpvt` 0-based on exit), `gesvd`, `gesdd`, `syevd`, `heevd`, `syev`, `heev` and `geev`, which return
  `error.NoConvergence` for the reference `INFO > 0` (`gesvd` and `geev` write that `INFO` to
  their last argument: the unconverged superdiagonals, or the eigenvalues not found). The `geev`
  eigenvectors come from the Reference-LAPACK `xTREVC3`, which scales against overflow. Past
  the upstream size thresholds they thread with the same bits; on macOS `potrf` goes to
  Accelerate.
  From the ReLAPACK recursive algorithms: `sygst`, `hegst`, `pbtrf`, `trsyl` and `tgsyl` (with
  its `dif` estimates; both return `scale` and whether close eigenvalues were perturbed); `sytrf`,
  `hetrf`, `sytrfRook`, `hetrfRook` and `gbtrf` with the Reference-LAPACK loops where those of ReLAPACK
  are wrong ([#242](https://github.com/randyos-org/rstd/issues/242), [#243](https://github.com/randyos-org/rstd/issues/243), [#244](https://github.com/randyos-org/rstd/issues/244)); `getrf` in place of the OpenBLAS one by default, and with `-Drelapack`
  `potrf`, `trtri` and `lauum` too ([#1297](https://github.com/randyos-org/rstd/issues/1297)).
  From Reference-LAPACK, where no other source has its own: `lange`, `gecon` (which returns
  `error.EstimateFailed` for the reference `INFO = 1`), `gebal` (which returns its block `lo..hi`, 0-based, `hi` past the end, as `gebak`, `gehrd`, `orghr` and `hseqr` take it), `gebak`, `trexc` (`ifst`, `ilst` 0-based) and `trsen`
  (`error.SwapRejected` for a swap too ill-conditioned to make) and `gelsy` over the faer `geqp3`;
  and `gelqf`, `orglq`, `ormlq` by the libflame method over the faer reflections.
  And for `inv`, `hess` and `schur` (T123, for the matlab port then, the public layer since M33): `getri` (the faer LU inverse);
  `gehrd`, `orghr`/`unghr` and `hseqr` (the LAPACK interfaces over the faer Hessenberg reduction
  and `lahqr`); `trevc3`/`trevc` (every `SIDE` and `HOWMNY`); `gees` (the `dgees.f` sort, by
  `trsen`; it returns `sdim`); `laset` and `lapy2`.

### Targets

Every target compiles, with the portable kernels at least. Per-core kernels exist for these
cores; which OpenBLAS source each core uses, and what rstd serves in its place, is in the
generated `coverage.md` files (every `blas1/<routine>/` and `blas3/<routine>/`, and `blas2/`),
and which routines each architecture covers is in
[`design.md`](../../linalg/design.md#coverage-by-architecture).

| Architecture | Cores |
| --- | --- |
| x86_64 | `prescott`, `atom`, `core2`, `penryn`, `dunnington`, `nehalem`, `opteron`, `opteron_sse3`, `barcelona`, `nano`, `sandybridge`, `bobcat`, `bulldozer`, `piledriver`, `haswell`, `steamroller`, `excavator`, `zen`, `skylakex`, `cooperlake`, `sapphirerapids` |
| x86 | `katmai`, `coppermine`, `northwood`, `prescott`, `banias`, `atom`, `core2`, `penryn`, `dunnington`, `nehalem`, `athlon`, `opteron`, `opteron_sse3`, `barcelona`, `nano`, `bobcat`, `p5`, `p6`, `viac3`, `yonah`; the AVX cores and Zen run the `nehalem` or `barcelona` kernels, as upstream 32-bit builds do |
| aarch64 | `armv8`, `cortexa53`, `cortexa55`, `cortexa57`, `cortexa72`, `cortexa73`, `falkor`, `thunderx`, `thunderx2t99`, `thunderx3t110`, `tsv110`, `emag8180`, `neoversen1`, `neoversen2`, `neoversev1`, `neoversev2`, `armv8sve`, `a64fx`, `armv9sme`, `vortex`, `vortexm4`, `cortexa76`, `cortexa510`, `cortexa710`, `cortexx1`, `cortexx2`, `ampere1`, `ft2000` |
| arm | `armv6`, `armv7`, `cortexa9`, `cortexa15` |
| powerpc, powerpc64 | `power3`, `power4`, `power5`, `power6`, `power8`, `power9`, `power10`, `ppc970`, `cell`, `ppc440`, `ppc440fp2`, `ppcg4` |
| mips, mips64 | `loongson3r3`, `loongson3r4`, `p5600`, `i6400`, `i6500`, `p6600` |
| loongarch64 | `la64_generic`, `la264`, `la464` |
| riscv64 | `riscv64_zvl128b`, `riscv64_zvl256b`, `x280` |
| s390x | `z13`, `z14` |
| sparc, sparc64 | `sparcv7`, `sparc` |
| wasm32, wasm64 | `wasm128_generic` |

The converted assembly needs the target calling convention to be one it was built for. x32,
MIPS n32 and soft-float ABIs other than the arm one have none; building for them stops unless
`-Dblas-cores=none`.

### Not supported by Zig

These OpenBLAS platforms and cores are not converted; the portable kernels serve them where they
are targets at all.

| Platform or core | Why |
| --- | --- |
| alpha | no Zig backend |
| ia64 | no Zig target |
| csky | The LLVM backend emits neither assembly nor objects (the Zig `src/target.zig`, `hasLlvmSupport`); upstream uses the generic C kernels |
| e2k | no Zig target; upstream uses the generic C kernels |
| POWER BG/P (double FPU) | LLVM cannot assemble the "hummer" instructions (tried: the clang of Zig 0.18.0-dev.751 rejects `fpmadd` and `lfpdx` at `-mcpu=440`, `450` and `a2`) |
| RISC-V C910V | LLVM has no `xtheadvector` (none in the Zig `lib/std/Target/riscv.zig`); upstream builds it for RVV 0.7.1 (`-march=rv64imafdcv0p7_zfh_xtheadc`, <https://github.com/OpenMathLib/OpenBLAS/blob/a690625245c43ea4ea2d4c07ff5b6ada02a9d561/Makefile.riscv64#L2>) |

## Usage

### Calling a routine

Each routine takes its element type as a comptime parameter. Sizes, strides and leading
dimensions are `isize`; a negative stride names the last element of the vector first, as in the
reference. Every routine is `rstd.math.kernels.blas.<routine>` and takes `(allocator, io, T, ...)`,
or `(io, T, ...)` when it needs no scratch space beyond a small stack buffer. Routines that
thread run their workers on `io` ([`threading.md`](threading.md)). `rotg`,
`zrotg`, `rotmg` and `cabs1` work on scalars only and take neither.

Level 1 takes vectors as strided views, `blas.Strided(T)` and `blas.ConstStrided(T)`: a slice, a count and a stride, from `.of(slice)` or `.init(slice, n, stride)`, which refuses a zero stride or a slice too short. The counts of two vectors must agree (`error.LengthMismatch`). A negative stride reads the vector backward in every routine, `scal`, `asum`, `sum` and the extremes too, where the reference does nothing. `index` is 0-based and, like `extreme`, null for an empty vector. Level 2 takes each matrix as a slice and its leading dimension, column-major, and its vectors as views; the sizes come from the views (the `gemv` `m` and `n` from `y` and `x` by `trans`, the order of the square routines from `x`), and a slice too short for its matrix or a leading dimension below its rows is `error.SliceTooShort` or `error.LeadingDimensionTooSmall`. Level 3 takes its matrices the same way, with `m`, `n` and `k` as `usize`, as a slice cannot carry them; a batched group whose lists of `A`, `B` and `C` differ in length is `error.LengthMismatch`. The extensions take their matrices the same way (`omatcopy` refuses `A` and `B` that share memory, `error.Overlap`; a letter one does not take is `error.UnsupportedTranspose`); `laswp` takes its pivots as a view of 0-based row indices (`ConstStrided(usize)`, a backward view undoing the swaps), and a row or pivot outside the matrix is `error.PivotOutOfRange`.

| Level | Shape | Errors |
| --- | --- | --- |
| 1 | `axpy(io, T, alpha, x: ConstStrided(T), y: Strided(T))` | per routine; `Level1Error` for two vectors that may thread |
| 2 | `gemv(allocator, io, T, trans, alpha, a: []const T, lda, x: ConstStrided(T), beta, y: Strided(T))` | `Level2Error` |
| 3 | `gemm(allocator, io, T, transa, transb, m, n, k, alpha, a: []const T, lda, b: []const T, ldb, beta, c: []T, ldc)` | `Level3Error`; `BatchError` for the batched |
| extensions | `omatcopy(io, T, trans, rows, cols, alpha, a: []const T, lda, b: []T, ldb)` | per routine: `GeaddError`, `OmatcopyError`, `ImatcopyError`, `LaswpError` |

Transposes, triangles, diagonals and sides are the letter enums `blas.Trans`, `Uplo`, `Diag` and
`Side`, shared by every level.

```zig
const blas = rstd.math.kernels.blas;

// C := A * B, all f64, column-major
try blas.gemm(allocator, io, f64, .n, .n, m, n, k, 1.0, a, lda, b, ldb, 0.0, c, ldc);
```

A matrix is a column-major slice and its leading dimension (`lda`, `ldb`, `ldc`): the distance from the start of one column to the next, at least the row count, larger when the matrix is a block of a bigger one. The stride of a vector is likewise the distance between its elements.

`blas.kernel(.daxpy_k)` reaches a kernel directly, with the reference kernel arguments.

### Errors

Bad arguments return plain, exact errors: `SliceTooShort` (a slice shorter than its shape needs), `LeadingDimensionTooSmall` (a leading dimension below the row count), `LengthMismatch` (two vectors of different lengths) and `ZeroStride` (from `Strided.init`). The error set of each routine holds only what it can return. Routines that allocate also return `error.OutOfMemory`, and every routine that takes `io` may return `error.Canceled`. Nothing panics on bad input. `laswp` checks that its rows and pivots lie in `A` before it swaps.

`blas.kernel(...)` and the per-level `interface` files keep the reference argument checks, with its names (`InvalidTrans`, `InvalidLda`, ...), for code ported from it.

### Initialization

The first kernel call selects the core and fills the kernel table, reading `OPENBLAS_*` from the
process environment where a library can (Windows, and targets that link libc).
`blas.init(&env_map)` does the same with a map the program passes, which is how the variables
reach other targets; it must come before the first kernel call to count. `blas.shutdown()` goes
back to the portable kernels, and the next call selects again; no kernel call may be running.
`blas.coreName()` names the core whose kernels run.

## Numerical behavior

- **Semantics.** Results follow the reference BLAS: a zero `beta` never reads `y` or `C`, a zero
  `alpha` never reads the other operands, and `scal` with a zero `alpha` turns NaN and
  infinities into NaN. The rank updates (`ger`, `syr`, `her`, their packed and rank-2 forms)
  pass over a column whose factor is zero (both, for rank 2), so a NaN or infinity elsewhere in
  `x` or `y` never meets it. `dsdot` accumulates in `f64`; `rotg` computes in `XDouble`; `zrotg`
  follows the LAPACK `zlartg`.
- **Matrix copies.** `omatcopy` and `imatcopy` store zeros for a zero `alpha` without reading
  `A`, and copy its bits for `alpha` 1, complex too, where the upstream complex kernels multiply
  and turn the partner of an infinite part into NaN; in place or through a buffer, `imatcopy` gives
  the bits of `omatcopy`. A zero `alpha` and `beta` in `geadd` read nothing, as in `axpby`.
- **Tiled and threaded copies.** The real transposed `omatcopy` of `f32` and `f64` goes in 32x32 tiles of 4x4 blocks (`ext/transpose.zig`, the OpenBLAS `domatcopy_t_avx.c` as `@Vector` code, on every target), and `f32` and `f64` `omatcopy` threads from `65536 * 4` elements in bands of the columns of `A`, at least 32 wide where transposed (`omatcopy.c`). Each element is one product, so tiles, bands and workers leave the bits alone.
- **Zero strides.** The level 1 core (`blas1/interface/__root__.zig`, under the public views, which refuse zero strides) keeps the reference sequential meaning: a zero input stride repeats
  `x(1)`, a zero output stride applies `n` updates to one element in turn. `axpy` with both
  strides zero is the OpenBLAS closed form, `y(1) += n*alpha*x(1)`. Level 2 rejects
  a zero stride.
- **Across cores.** Different cores run different kernels, with different fusion, accumulation
  order and blocking, so results may differ in the last bits, as in OpenBLAS; beyond rounding
  they agree (below). Pinning `OPENBLAS_CORETYPE` makes machines that can run that core agree.
- **Reproducibility.** For a given build and core, no result depends on where its operands lie in
  memory, nor on the thread count ([`threading.md`](threading.md)).
- **Denormals.** Rstd never changes the floating-point environment, and denormals are honored on
  every core: where a vector unit flushes them (ARMv7 NEON, pre-VSX AltiVec), `f32` stays out of
  its lanes ([`design.md`](../../linalg/design.md#denormals-and-the-floating-point-environment)).
- **Triangular solves.** `trsv`, `tbsv`, `tpsv` and `trsm` divide by the diagonal, complex by
  Smith's algorithm (`util.cdiv`), as Reference-LAPACK master does; OpenBLAS multiplies by a
  reciprocal, infinite for a denormal diagonal element. Level 2 and level 3 give the same
  quotients, except in an x86 build without SSE2 on a core with it: `trsv` divides on the
  x87, the `trsm` of that core in SSE2.
- **Extended precision.** Wider than `f64`, the reductions and `gemv` sum in the order of
  the OpenBLAS x87 `q`/`x` kernels and give their bits.

### One contract on every core

Some slots never take a converted kernel (`vector.routed`), so their assembly is not converted:
every core runs the portable or `@Vector` kernels there, so what they do beyond rounding does not
depend on the core ([`comparisons.md`](comparisons.md), X1). Where the `@Vector` kernels go is in
[`design.md`](../../linalg/design.md#vector-level-1-and-level-2-kernels).

- **`nrm2`:** `s` and `c` sum the squares in `f64`, where each is exact and none overflows or
  underflows, and round the root once; `d` and `z` take Blue's algorithm, as Reference-LAPACK
  3.10 `dnrm2.f90` (`util.blue`). It is infinite for an infinity and NaN for a NaN. Upstream
  has three algorithms: x86_64 sums in `f64` (`nrm2_sse.S`), x86 and x86_64 in the x87 `f80`
  (`nrm2.S`), the rest scale a one-pass loop, several of them wrong on special values
  ([#226](https://github.com/randyos-org/rstd/issues/226)).
- **The extremes** (`i?amax`, `i?amin`, `i?max`, `i?min` and their values): the first NaN wins,
  its index and NaN for the value, as in Reference-LAPACK master (`50dc1bf`, `b358788`), the BLIS
  `amaxv` and arXiv:2207.09281; else the first extreme. Complex keys are `|re| + |im|`; where one
  overflows for a finite element, the index compares `|re|/4 + |im|/4`, as `izamax.f90` does,
  so an infinite part still wins. The converted kernels pass NaN over, or pick one by vector
  lane.
- **`sdot`:** products and sum in `f64`, rounded once; `dsdot` is the same sum, unrounded.
  The upstream sum in `f32` on most cores and in the x87 `f80` on x86, so the error of the same
  `sdot` differed by core by far more than its last bits; its x86_64 `dsdot` sums 32 products at
  a time in `f32`.
- **`.plain` single-precision `asum`, `sum` and complex `dot`:** summed in `f64` and rounded once
  on every core, by the `@Vector` kernels or the portable ones in the rstd `*_wide_k` slots
  ([#584](https://github.com/randyos-org/rstd/issues/584)). The `f32`-lane kernels of the cores themselves,
  the OpenBLAS ones where converted, stay in the standard slots for `Summation.fast`.
- **No address dependence.** The x86_64 reductions whose converted kernels peel elements until an
  operand is aligned (`vector.peels`: `asum_sse.S`, `asum_sse2.S`, `asum_atom.S`, `zasum_*.S`,
  `zsum_sse*.S`, `dot_sse2.S`, `dot_atom.S`, `ddot_bulldozer.S`, `zdot_*.S` and `dgemv_n*.S`)
  summed the same data otherwise elsewhere in memory. On the cores that use them the `@Vector`
  kernels, which load unaligned and never peel, take their place; the C kernels (`ddot.c` and the
  like) stay. The Haswell `sasum.c` and `dasum.c` blocks peel too; their `@Vector` port does not,
  nor do the ports of the POWER10 `sasum.c`, `dasum.c`, `srot.c` and `drot.c`, whose peel also decides
  which elements `rot` rounds in the block and which it fuses in C.
- **`axpy` with a zero `alpha`** multiplies on every core, so `0 * x` gives NaN for NaN and
  infinities. The interface returns first, as the reference does, but the triangular and banded
  drivers call the kernel with `-x(j)`, which may be zero; kernels that returned at once made
  `trsv` and `tbsv` propagate NaN otherwise on some cores, and are patched or ported without
  that return ([`design.md`](../../linalg/design.md#fixes-to-upstream-sources)).

### bfloat16 and half precision

The kernels are portable Zig, the same on every core; the `@Vector` half `gemv` kernels of
`riscv64_zvl256b`, Cooper Lake, Sapphire Rapids, Neoverse N2, V1 and V2 and POWER8 to 10 give the same bits.

- **Conversions** (`sbtobf16`, `bf16to`): round to nearest even; denormals flush to a signed zero
  and NaNs come out quiet, in both directions.
- **`bscal`:** `x := alpha*x` through `f32`. Its flag is 0 for a zero `alpha` giving zero, 1 for
  it keeping NaN and infinity as NaN; the test is on the bits of `alpha`, so only +0 counts.
- **`sbdot`:** both operands widened to `f32`, the products and their sum in `f64`, returned as
  `f32`. It differs from the reference `sdot` on the widened data, and from the AVX-512 BF16
  kernel, by rounding only.
- **Half `gemv`** (`gemvHalf`: `bgemv`, `sbgemv`, `shgemv`): each result sums `a*x` in `f32` in
  index order, unfused, and rounds once on the store (`alpha*acc + beta*y`; `beta == 0` never
  reads `y`). Without a transpose, rows go in blocks of 256 with the columns outermost, so `A`
  is read down its columns. For `bgemv` the scalars and `y` are bfloat16. Arguments are checked
  as `interface/sbgemv.c` does; `alpha == 0` only scales `y` by `beta`. With `m` or `n` zero the
  kernel yields `beta*y`; the interface returns first.
- **Half `gemm`** (`gemmHalf`: `sbgemm`, `bgemm`, `shgemm`): each element sums `a*b` in `f32` in
  depth order, unfused, over each depth slice of the blocking, and adds `alpha` times that sum to
  `C`, rounded once per slice; for `bgemm`, whose `C` and scalars are bfloat16, `C` is rounded to
  bfloat16 after every slice, as upstream kernel stores it, so its bits follow the `Q` of the core.
  The Cooper Lake `sbgemm` small-matrix path (8, 16 or 32 columns, up to `256^3`) slices the depth
  by 1024 instead, as upstream kernel does; its `vdpbf16ps` rounding is not reproduced.
  `C` is scaled by `beta` first (a zero `beta` never reads it); a zero `alpha` or `k` reads neither
  `A` nor `B`. The scalars count by value, where upstream compares bfloat16 bits
  ([#236](https://github.com/randyos-org/rstd/issues/236)). The bits do not depend on the thread count.
- **`gemmtHalf`** (`sbgemmt`, and the same for the other two types): a half `gemv` per column of
  the triangle, so each element rounds as in `gemvHalf`; a zero `alpha` or `k` only scales the
  triangle by `beta`.
- `sbdot` and the others return at once for `n <= 0`.

## Apple Accelerate

On macOS the public routines over `s`, `d`, `c` and `z` run Apple Accelerate where it has
the routine, bound at run time with no SDK and run single-threaded, so its results stay
reproducible (`apple_accel/__root__.zig`); large calls split into parts by size on the rstd workers
instead ([`threading.md`](threading.md#vendor-backends)). The rstd checks come first, so the errors are the same
everywhere. Where its results differ from the reference on special values, those calls run
the rstd kernels instead, so [one contract](#one-contract-on-every-core) holds there too.
`RSTD_BLAS_ACCELERATE=0` at init, or `blas.useAccelerate(false)`, turns it off. Which routines
and quirks are in [`design.md`](../../linalg/design.md#apple-accelerate).

## Build options

| Option | Values | Effect |
| --- | --- | --- |
| `-Dblas-cores` | `target`, `all`, `none` | which per-core kernel objects are built: only the core the target maps to (that of the host for a native target), every core the target can run, or none (portable kernels only). Default: `target` in debug, `all` otherwise |
| `-Dblas-llvm` | `true`, `false` | builds the kernel objects with LLVM (the default) or the self-hosted backend, which the converted assembly does not build on |

A consumer using `src/buildutils` `addRstd` passes its optimize mode (`RstdOptions.optimize`) so
the default follows it, and may set `RstdOptions.blas_cores`. A core with no object in the build
runs the kernels of the closest linked core, or the portable ones.

## Environment variables

| Variable | Effect |
| --- | --- |
| `OPENBLAS_CORETYPE` | forces a core by name, case-insensitive; one the CPU cannot run is replaced by the closest one it can, and an unknown name leaves detection to decide |
| `OPENBLAS_VERBOSE` | 1 reports fallbacks and unknown names; 2 also the selected core |
| `GET_OPENBLAS_CORETYPE` | POWER: when set, prints the selected core |
| `OPENBLAS_BLOCK_FACTOR` | scales the computed gemm block size, in percent (10 to 200) |
| `OPENBLAS_L2_SIZE` | overrides the detected L2 size used by the blocking rules |
| `OPENBLAS_NUM_THREADS`, `OPENBLAS_DEFAULT_NUM_THREADS` | the thread ceiling, and the LA464 blocking set |
| `GOTO_NUM_THREADS` | the thread ceiling when neither of those is set |
| `LD_HWCAP_MASK` | s390x: masks the hardware capabilities before detection |

`OMP_NUM_THREADS`, `OMP_ADAPTIVE`, `OPENBLAS_THREAD_TIMEOUT`, `GOTO_DEBUG` and
`OPENBLAS_MAIN_FREE`/`GOTOBLAS_MAIN_FREE` are not read: rstd has no OpenMP, thread pool, debug
prints or NUMA buffers. Values longer than 64
bytes are ignored. Details are in [`design.md`](../../linalg/design.md#configuration).

## Tests

| Command | Runs |
| --- | --- |
| `zig build rstd-test` | every test natively; add `-Dblas-cores=all` to test every core the host runs, `-Drstd-test-filter=<name>` to pick tests |
| `zig build qemu-test` | every emulated machine |
| `zig build qemu-test-<machine>` | one machine (`aarch64`, `aarch64-sve`, `aarch64-smp`, `aarch64-quad`, `arm`, `arm-softfp`, `riscv64`, `loongarch64`, `mips64r2el`, `mips64r6el`, `mips32r2el`, `mips32r5el`, `mips64r2`, `mips64r6`, `mips32r2`, `mips32r5`, `i386`, `x86_64`, `x86_64-smp`, `sparc64`, `sparc64-debug`, `powerpc64le`, `powerpc64le-power10`, `powerpc64`, `powerpc`, `powerpc-pseries`, `s390x`, `x86_64-uefi`, `aarch64-uefi`); `-Dqemu-test-filter=<name>` to pick tests, `-Dqemu-test-part=<part>` one image of a rig split in parts |
| `zig build qemu-test-x86_64-whpx` | the host CPU under WHPX (x86_64 Windows hosts): the AVX-512, FMA4 and XOP cores |
| `zig build qemu-test-linux-<machine>` | the full suite under Linux (`aarch64`, `aarch64-sve`, `x86_64`, `arm`, `riscv64`, `powerpc64le`, `powerpc64le-power10`); `qemu-check-linux-<machine>` builds it only |
| `zig build ssh-test-aarch64-macos -Dssh-mac=<ssh alias>` | the full suite on an Apple Silicon Mac |
| `zig build ssh-test-x86_64-macos -Dssh-mac-intel=<ssh alias>` | the x86_64 macOS suite on an Intel Mac; `ssh-test-x86_64-macos-rosetta` runs it on the Apple Silicon Mac under Rosetta 2 |
| `zig build ssh-bench-aarch64-macos -Dopenblas=<checkout>` | the kernel benchmarks on that Mac ([`results-m6.md`](../../../../tools/blasbench/results/results-m6.md)) |
| `tools/blasbench/flyoff.sh zen3 <OpenBLAS dll>`, `flyoff.sh m6` | the flyoff under the timing rule, one command per host ([`readme.md`](../../../../tools/blasbench/readme.md#rerunning-the-flyoff)); `zig build bench-check` compiles the bench for each host |
| `zig build wasm-test` | the OS-free tests under Node, with and without SIMD128 |
| `zig build rstd-check-macho`, `zig build rstd-check-uefi` | build the tests for macOS and UEFI without running them |
| `<zig 0.17.0> build rstd-check-zig017` | build the tests for the zfls targets on Zig 0.17.0 without running them |

Test names follow the file path (`math.kernels.blas._test.blas1.edge.test...`), so a filter can pick
a file. The QEMU of the qemu rigs runs on another machine, `-Dtest-host=<ssh alias>` (`macmini-m6` by
default when rstd is the root project; `-Dtest-host-off` runs it here). `-Dfail-fast` ends a rig
at its first failing test. Rig logs are in `.zig-cache/qemu-test-<machine>.log`. What each rig
covers, and how the tests are built, is in [`design.md`](../../linalg/design.md#verification).

## Further reading

- [`design.md`](../../linalg/design.md): structure, core selection, kernel provenance and the fixes to
  upstream sources, Accelerate, testing.
- [`threading.md`](threading.md): the threading design, the `io: Io` API and its guardrails.
- [`comparisons.md`](comparisons.md): the numerical design decisions against BLIS, the reference
  and the exception-handling proposal.
- [Upstream issues](https://github.com/randyos-org/rstd/labels?q=upstream): problems found in OpenBLAS, Zig, QEMU and other tools, with
  workarounds.
- [`blas1/c_kernels.md`](blas1/c_kernels.md): porting the OpenBLAS C level-1 kernels.
- [`blas2/buffers.md`](blas2/buffers.md): the scratch buffers of the level-2 kernels.
- [`blas3/gemm/notes.md`](blas3/gemm/notes.md): gemm kernel measurements.
- [`results-m6.md`](../../../../tools/blasbench/results/results-m6.md): Zig against converted assembly on
  Apple M6.
