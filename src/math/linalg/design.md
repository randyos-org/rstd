# Linear algebra design

This document specifies how linear algebra in rstd is structured. Most of it is the BLAS: its
requirements, the layers from the public interface down to the per-core kernels, how a core is
detected and selected, where every kernel comes from, and how all of it is tested. Then LAPACK,
the audit of the matlab port, the planned public `rstd.math.linalg` layer and sparse matrices, and the
decisions behind all of them. It describes the code as it is, and says "Planned" where it is not. BLAS usage is in
[`readme.md`](../kernels/blas/readme.md), threading in [`threading.md`](../kernels/blas/threading.md), problems in other
projects in [the upstream issues](https://github.com/randyos-org/rstd/labels?q=upstream), and the numerical decisions measured against BLIS and the
reference in [`comparisons.md`](../kernels/blas/comparisons.md).

How linear algebra fits with FFT, signal processing and statistics, as one kernel layer under one high-level API (`rstd.math`), is in [`math/design.md`](../design.md).

Upstream references are to the OpenBLAS checkout the kernels were converted from, v0.3.34-794
(commit dbf2c24c9), unless a file names another. Paths are relative to `src/math/kernels/blas/` unless
they start with `build/`, `tools/`, `test/` or `src/`. The toolchain is Zig 0.18.0-dev.751.

## Requirements

- **A Zig-native surgical port.** The OpenBLAS structure is kept where it carries meaning: the
  `gotoblas_t` dispatch table, the `interface/` checks, the `driver/level2` and `driver/level3`
  loops, the per-core kernel selection of `kernel/<arch>/KERNEL.<core>`, and the parameters of
  `param.h`. Everything around it is Zig: no C sources, no build-time code generation, no
  `common.h` macros.
- **Generic, type-dispatched interfaces.** One function per routine takes the element type as a
  comptime parameter (`gemm(allocator, f64, ...)`), not one per precision letter. Any float type
  and its `std.math.Complex` works; the types with vtable slots run the kernels of the selected core,
  the others a portable kernel built for the type.
- **Eager per-core install.** Selecting a core fills the whole vtable at once, before the first
  kernel runs. No routine checks or patches the table lazily; a kernel call is one indirect call
  through a slot.
- **Per-core code only where `@Vector` cannot match it.** A kernel of its own for one core
  exists where a generic `@Vector` kernel is measurably slower or cannot express the
  instructions (SVE, MMA, AMX, SME). The level-3 kernels are one `@Vector` source for every core
  ([`blas3/gemm/notes.md`](../kernels/blas/blas3/gemm/notes.md),
  [`results-m6.md`](../../../tools/blasbench/results/results-m6.md)).
- **No CBLAS or Fortran ABI.** There are no `cblas_*` or `dgemv_` symbols, no row-major layer
  and no `xerbla` callback. Bad arguments return named errors. This is a decision, so the audit
  gaps for those layers are closed by it, not by code.
- **One numerical contract per routine.** Every core gives the results of a routine the same meaning;
  cores differ in rounding only ([`readme.md`](../kernels/blas/readme.md#one-contract-on-every-core)).
- **Bit-exactness only against converted code.** A Zig kernel standing in for a converted kernel
  of the same core (an x87 `q`/`x` reduction, a C driver around a microkernel, an intrinsics
  block) gives the bits of that kernel. Everything else is held to the reference semantics within a
  stated tolerance, not to the OpenBLAS accumulation order.
- **Reproducibility.** For a given build and core, results depend neither on scheduling, the
  number of threads, nor where the operands lie in memory ([`threading.md`](../kernels/blas/threading.md)).
- **Errors, never panics.** Argument errors and `error.OutOfMemory` return to the caller.
  Nothing allocates in secret or retries on failure.
- **Allocator conventions.** A routine that needs scratch beyond a small stack buffer takes a
  `std.mem.Allocator`; nothing uses a global allocator.
- **Every target.** The same source serves hosted, freestanding, UEFI and WebAssembly targets.
  A target with no per-core kernels runs the portable ones, with no special cases in callers.
- **Zig 0.17.1 as well as 0.18.** Zfls vendors rstd and builds it on Zig 0.17.1 for x86_64 and
  aarch64 Linux, macOS 11 and Windows (its `.github/workflows/ci.yml`). A shim for a 0.17
  difference detects the API (`@hasDecl`, `@hasField`, `zig_backend`), and checks the version
  only for a std bug with nothing to detect (`threading.Evented`, [#203](https://github.com/randyos-org/rstd/issues/203), [#211](https://github.com/randyos-org/rstd/issues/211); `Io.Uring` in 0.17.1 still
  does not compile). `rstd-check-zig017`, run with 0.17.1, builds the unit tests for those
  targets with the kernels of every core.

## Background

OpenBLAS splits a call into four parts:

- `interface/<routine>.c` checks arguments (calling `xerbla` with the number of the first bad
  argument), handles quick returns and negative strides, and picks a driver;
- `driver/level2/*.c` and `driver/level3/level3.c` loop over kernels, blocking and packing the
  operands;
- `kernel/<arch>/` holds the kernels, one source per routine and precision for each core,
  chosen by `KERNEL.<core>`, then the `KERNEL` of the architecture, then `kernel/Makefile.L1`, `L2`
  and `L3`;
- `gotoblas_t` (`common_param.h`) is the table the drivers call kernels through. A
  `DYNAMIC_ARCH` build compiles the kernel tree once per core with the flags of that core, and
  `driver/others/dynamic*.c` picks one table at load time. `kernel/setparam-ref.c` fills the
  blocking parameters of each table from `param.h`.

## Design

### Layers

```text
caller
  |
  v
interface      blas1/interface.zig, blas2/interface.zig, blas2/triangular.zig,
               blas2/banded.zig, blas3/interface.zig
               checks, quick returns, negative strides, scratch buffers
  |
  v
drivers        blas2 (triangular, banded, symmetric), blas3/driver.zig
               loops, blocking, packing
  |
  v
dispatch       portable.kernel / portable.fetch, blas.kernel
               element type -> vtable slot, or a portable kernel for types without slots
  |
  v
Vtable         one slot per gotoblas_t kernel, filled when a core is selected
  |
  +--> portable kernels    in the main library (portable.install)
  |
  +--> per-core kernels    in per-core objects (build/blaskern.zig, _kernel.zig):
                           converted assembly, ported C drivers, @Vector kernels
```

Level 1 has no driver: the interface calls the kernel. Every level-3 routine reaches its kernels
through `blas3/driver/__root__.zig`.

### Public interface

The routines are Zig functions over column-major data, in the Fortran argument order:

| Level | File | Routines |
| --- | --- | --- |
| 1 | `blas1/interface/__root__.zig` | `copy`, `swap`, `scal`, `scalReal`, `dot`, `dotc`, `dsdot`, `sdsdot`, `nrm2`, `asum`, `sum`, `index`, `extreme`, `rot`, `rotm`, `axpy`, `axpyc`, `axpby`, `rotg`, `zrotg`, `rotmg`, `cabs1`, `sbdot`, `bscal`, `sbtobf16`, `bf16to` |
| 2 | `blas2/interface.zig` | `gemv`, `gemvHalf`, `ger`, `gerc`, `symv`, `hemv` |
| 2 | `blas2/triangular.zig` | `trmv`, `trsv`, `tbmv`, `tbsv`, `tpmv`, `tpsv` |
| 2 | `blas2/banded.zig` | `gbmv`, `sbmv`, `hbmv`, `spmv`, `hpmv`, `spr`, `syr`, `hpr`, `her`, `spr2`, `syr2`, `hpr2`, `her2` |
| 3 | `blas3/interface.zig` | `gemm`, `gemmt`, `symm`, `hemm`, `syrk`, `herk`, `syr2k`, `her2k`, `trmm`, `trsm` |
| 3 | `blas3/half.zig` | `gemmHalf`, `gemmtHalf` |
| 3 | `blas3/batch.zig` | `gemmBatch`, `gemmBatchStrided`, `gemmHalfBatch`, `gemmHalfBatchStrided` |
| extensions | `ext/interface.zig` | `geadd`, `omatcopy`, `imatcopy`, `laswp` |

Conventions shared by every interface:

- **Element type.** `T` is a comptime parameter: any float type or its `std.math.Complex`
  (`types.Float(T)` must be a float). `BF16` and the mixed half routines have their own entry
  points (`sbdot`, `bscal`, `gemvHalf`, `gemmHalf`, `gemmtHalf`).
- **Sizes.** Sizes, strides and leading dimensions are `isize`, not the reference Fortran
  `INTEGER` (`blasint`), since there is no Fortran ABI; `types.BlasLong`, the kernel index
  type, is `isize` too.
- **Negative strides.** A negative stride names the last element of the vector first: the interface
  moves the pointer to it and the kernel walks back from there, as the reference interfaces do.
- **Zero strides.** Level 1 keeps the sequential meaning of the reference: a zero input stride
  repeats `x(1)`, a zero output stride applies `n` updates to one element in turn. `axpy` with
  both strides zero is the OpenBLAS closed form, `y(1) += n*alpha*x(1)`. Level 2
  rejects a zero stride (`InvalidIncx`).
- **Errors.** Each file has an `ArgError` set named after the `xerbla` arguments of the reference
  (`InvalidTrans`, `InvalidLda`, `InvalidIncx`, ...), checked in the reference order, so the
  first bad argument wins. The `Error` of each level adds `Allocator.Error` where it allocates and
  `Io.Cancelable` everywhere; the root exports that of the extensions as `ExtError`. The
  public routines of level 1 (`blas1/api.zig`, Z8) take strided
  views over this core and return exact sets: `error.LengthMismatch` for two vectors, and
  `error.Canceled` where they thread. Those of level 2 (`blas2/api.zig`, Z9; the core gathered in
  `blas2/core.zig`) take matrices as a slice and leading dimension and vectors as views, the
  sizes from the views; `Level2Error` adds `SliceTooShort` and `LeadingDimensionTooSmall`.
  Those of level 3 (`blas3/api.zig`, Z10; `blas3/core.zig`) take matrices the same way, sizes as
  `usize`, every slice checked by `util.holds`; `Level3Error` has those two errors, and the
  `BatchError` of the batched routines adds `LengthMismatch` for lists that differ in length. Those
  of the extensions (`ext/api.zig`, Z11) likewise, with `UnsupportedTranspose` for a letter one
  does not take and `Overlap` for the `A` and `B` of `omatcopy` sharing memory; `laswp` takes
  0-based pivots (user, 2026-11-15), as the LU routines and the row-swap kernel do inside
  (H159, [#398](https://github.com/randyos-org/rstd/issues/398)).
  A vector or matrix that could not fit the address space (`util.fits`, `util.fitsMatrix`)
  returns the error for its stride or leading dimension, so no index computation overflows.
- **Letters.** Transposes, triangles, sides and diagonals are one set of letter enums for every
  level (`types.zig`). Real `r` and `c` transposes mean `n` and `t`. `Trans` has the complex
  forms `o`, `u`, `s` and `d` (conjugated `x`), and `Uplo` the `v` and `m` forms of `hemv`
  and `hbmv` (`HEMVREV`). A letter a routine does not take is an error: `InvalidTrans` for `o`
  to `d` outside complex `gemv` and `gbmv`, `t` for `herk` and `c` for complex `syrk`;
  `InvalidUplo` for `v` and `m` outside `hemv` and `hbmv`, the only routines whose Fortran
  interface takes them upstream (`hpmv`, `her`, `hpr`, `her2` and `hpr2` get them from
  row-major CBLAS alone).
- **Leading dimensions.** Level 3 checks them against `max(1, rows)`, as the reference BLAS
  does; OpenBLAS lets `0` through for empty matrices.
- **Quick returns.** Empty problems return before any kernel call; kernels assume `n >= 1`.
  Level 3 does not forward one-column problems to `gemv`.
- **Argument order.** Every routine takes `(allocator, io, T, ...)`, or `(io, T, ...)` without
  an allocator (level 1, `gemvHalf`), as [`threading.md`](../kernels/blas/threading.md) specifies; the routines
  that thread run their workers on it. `rotg`, `zrotg` and `rotmg` compute from scalars, never
  thread, and take `(T, ...)` and return `void`; `cabs1` takes `(T, z)` and returns
  `|re| + |im|`.

`__root__.zig` re-exports every routine flat (`blas.dot`, `blas.gemv`, `blas.gemm`), with the
argument enums and error sets, beside the setup and dispatch API: `init`, `shutdown`, `vtable`,
`table`, `kernel`, `coreType`, `coreName`, `config`, `Config`, `Vtable`, `Slot`, `types`, `cpu`,
and `vector` for `tools/blasbench`. The interface files stay where they are.

### Planned: a Zig-idiomatic interface

Decided (2026-10-26), not yet implemented; the interface above has the shape of the reference, which
users are not assumed to know. Part of the codebase-wide pass to make rstd more Zig-idiomatic.
For the BLAS and LAPACK alike, one group of routines at a time (user, 2026-11-15): the signatures
of each group take every change below at once, so none changes twice. [Z7](https://github.com/randyos-org/rstd/issues/308) adds the views and the shared error pieces; Z8 to Z18 ([#309](https://github.com/randyos-org/rstd/issues/309) to [#319](https://github.com/randyos-org/rstd/issues/319)) move the groups: levels 1, 2 and 3 (with batched and half), the extensions, then LAPACK by family.

- **Slices.** Matrices are slices (`[]const T`, `[]T`), not many-pointers, so a short buffer is
  caught instead of overrun, with their sizes and leading dimension. Vectors are views,
  `blas.Strided(T)` and `blas.ConstStrided(T)` (`blas/strided.zig`, user, 2026-11-13): the
  slice, the element count and the stride, from `of(slice)` (contiguous, the length of the slice)
  or `init(slice, n, stride)`, which refuses a zero stride or a slice too short. The count is
  never inferred from the slice, so spare elements cannot change it. Each routine checks that
  its slices cover what its sizes and strides need.
- **Errors, not panics, for bad input.** A wrong length, size or stride, or a letter the routine
  does not take, is an input error the caller can fix and retry: it returns an error.
- **Panics only when unrecoverable.** A broken invariant found mid-calculation, or a state
  where memory may be corrupt (above all from converted assembly kernels), panics. The doc
  comment of each routine says whether it panics explicitly; callees need not be traced. Z4
  (#57, 2026-11-17) found two in `linalg`, the name lookups of `corespec` (a broken core table,
  met at build time), and four internal assertions, each now documented.
- **Exact error sets.** The error set of a routine holds only what it can return: its own argument
  errors; `error.OutOfMemory` only if it allocates; `error.Canceled` only if it can be
  canceled. Sets are named and per routine or routine family, built from shared pieces,
  rather than one set per level.
- **Plain names.** Errors say what is wrong in words, not as Fortran argument names: for
  example `SliceTooShort`, `NegativeSize`, `ZeroStride`, `LeadingDimensionTooSmall`,
  `UnsupportedTranspose`, instead of `InvalidM`, `InvalidLda`, `InvalidIncx`. The checks no
  longer need to run in the reference order.
- **Docs.** User-facing docs explain in plain terms and do not lean on BLAS jargon (`xerbla`,
  `LDA`, `INCX`).

### Types

`types.zig` defines the element and index types:

| Type | Definition | Precision letters |
| --- | --- | --- |
| `f32`, `f64` | native | `s`, `d` |
| `XDouble` | `c_longdouble` (x87 `f80`) with `exprecision`, `f128` with `quad_precision`, else `f64` | `q` |
| `Complex32`, `Complex64`, `ComplexXD` | `std.math.Complex` of the above | `c`, `z`, `x` |
| `BF16` | `enum(u16) { _ }`: a storage format, widened to `f32` for arithmetic | `sb`, `b` |
| `HF16` | `f16` | `sh` |
| `BlasLong` | `isize`, the kernel `BLASLONG` | |

- **`exprecision`** is on for x86 and x86_64 with an x87 unit whose `long double` is 80 bits,
  except on Microsoft-ABI targets (Windows, UEFI), which the reference never builds it for
  (`exprecisionOn`; `Makefile.system:490` sets `NO_EXPRECISION` on `WINNT`). It assumes the extended precision of the x87 control word, as Linux and x64
  UEFI leave it (0x037F: Linux v6.12 `arch/x86/kernel/fpu/core.c`, `fpstate_init_fxstate`;
  UEFI Specification 2.10, section 2.3.4,
  <https://uefi.org/specs/UEFI/2.10/02_Overview.html>). Elsewhere, `q`/`x` alias `d`/`z`, as in the reference; `blas_types` is a
  membership list for that reason, since a `switch` cannot hold one type twice.
- **`quad_precision`** (`-Dquad-precision`, the OpenBLAS `QUAD_PRECISION`, off by default
  as in `Makefile.rule:214`) makes `XDouble` the Zig `f128` (compiler-rt arithmetic) on every
  target, kernel objects included (the `blas_options` module), and turns `exprecision` off.
  The `aarch64-quad` rig runs with it, the only place the edge and level-3 driver tests meet
  an extended type off x86 (T19).
- **`f80` size.** `f80` keeps the native Zig size (16 bytes on x86_64, 12 on x86), where the
  reference GCC builds pass `-m128bit-long-double` (`Makefile.system:605`, `:630`). Buffer formulas count bytes and round up to
  whole elements; the gemm blocking keeps the 16-byte figures of the reference.
- **Complex results.** Kernels that return a complex value use `CComplex(F)`, an
  `extern struct`, since `std.math.Complex` has automatic layout. At `f80` that struct returns
  through a hidden pointer on SysV rather than in `st(0)`/`st(1)` as the x87 `xdotu`/`xdotc`
  do, so only Zig kernels fill those slots.
- **Helpers.** `isComplex`, `Float` (the part type), `hasSlots` (`f32`, `f64`, `XDouble`),
  `kernelCc` (C convention for types with slots, the Zig convention otherwise), `Acc` (`f32` for types
  narrower than 32 bits) and `isExtended` (wider than `f64`).

### The vtable

`Vtable.zig` began as the OpenBLAS `gotoblas_t`, translated from `common_param.h`, and is maintained by hand since #618: 816 kernel
slots, 76 of its integer parameters, the rstd `symv_p` and the `init` hook. The 38 slots nothing fills and the 11 parameters nothing reads went in [#696](https://github.com/randyos-org/rstd/issues/696). It leaves out the 47 slots only row-major data
or CBLAS reaches (`?gerv_k`, `?gerd_k`, the `*_direct*` kernels, `?omatcopy_k_r*`,
`?imatcopy_k_r*`) and the `sbger_k`, `sbsymv_L` and `sbsymv_U` that nothing upstream calls
(`kernel/setparam-ref.c:112-113` fills them with `sger_k`, `ssymv_L` and `ssymv_U`); its doc comment lists them (`unused/`, below). The reference guards fields behind `BUILD_*`,
`EXPRECISION`, `ARCH_*` and `SMALL_MATRIX_OPT`; here every field is always present, kernels as
optional pointers that stay `null` where nothing applies. Slots use the C calling convention and
the kernel ABI of the reference (`daxpy_k(n, dummy, dummy, alpha, x, incx, y, incy, dummy,
dummy)`), so a converted kernel installs as is.

`Vtable.zig` imports nothing outside `src/math/kernels/blas/`, since the per-core objects compile it
on their own; its test lives in `__root__.zig`.

### Initialization

`__root__.zig` keeps one global `Vtable`, the `Config` it was built from, and the selected core.

- **Before selection** the table is `generic_vtable`: the portable kernels and the blocking
  of the generic target, built at comptime.
- **`blas.init(env)`** selects the core and fills the table, once; it returns whether this call
  did it. The first kernel call does the same with the process environment where a library can
  read one (`processEnv`: the Windows PEB, the libc `environ`, `_NSGetEnviron()` on Darwin) and
  with none elsewhere, so `blas.init` is how `OPENBLAS_*` reaches freestanding and non-libc
  builds. It must come before the first kernel call to count. Values are copied, so `env` may go
  away after.
- **Handshake.** `phase` moves `uninit` to `running` by compare-exchange; the winner builds the
  table while any other caller spins until it publishes `ready`. A mutex would bring threading
  support into freestanding builds.
- **Building the table.** `cpu.choose` picks the core (below); `cpu.vtableFromCoreType`
  (`cpu.Arch`) runs `portable.install`, then `blas3/gemm/params.installCore` for the
  blocking and `dtb_entries` of the core, then `cpu.kernel.install` for its kernels, then
  `portable.finish`. A non-null `init` slot runs last.
- **Access.** A routine fetches the table once per call (`blas.vtable()`, which selects first if
  needed, or `blas.kernel(.slot)` for one kernel); code below it reads `blas.table()`, which
  asserts the table is ready.
- **`blas.shutdown()`** returns to `generic_vtable` and the unset state; the next kernel call or
  `init` selects again. No kernel call may be running, as for the reference `gotoblas_quit`.
- **Tests** replace the table with `testUse`/`testRestore`, without selecting a core.

### Type dispatch and the portable kernels

`portable.zig` connects element types to slots:

- `portable.Op` names a kernel less its precision letter (`axpy_k`, `gemv_n`, `trsm_kernel_LT`).
- `slot(T, op)` builds the slot name from `letter(T)` (`saxpy_k`, `isamax_k`, complex `csrot_k`).
  A type with slots that lacks one is a compile error, except where the reference has no
  extended-precision slot (`no_extended_slot`: `axpby`), which runs the portable kernel.
- `kernel(T, vt, op)` returns the vtable kernel for a type with slots and the portable kernel
  built for `T` otherwise; `fetch(T, op, getter)` does the same with the table from
  `blas.vtable` or `blas.table`.
- `install` fills a vtable with the portable kernels of every level (`installGeneric` of `blas1`,
  `blas2`, `blas3`) and the blocking of the generic target; `finish` runs after the installation of any core:
  it aliases the bfloat16-named slots to the `f32` kernels (`alias` in `ext/bf16/kernel.zig`) and
  restores the unrolls of the portable gemm kernels where those kernels stayed
  (`settle` in `blas3/kernels.zig`).

The portable kernels are Zig algorithms with the documented semantics of the reference, not copies of
its C. What they compute is the contract every core keeps
([`readme.md`](../kernels/blas/readme.md#one-contract-on-every-core)):

- `sdot` and `dsdot` multiply and sum in `f64`; the portable `dot` sums sequentially, not in
  the unrolled order of `generic/dot.c`.
- `nrm2` sums the squares in `f64` for `s` and `c`, and takes Blue's algorithm for `d` and `z`
  (`util.blue`, after `dnrm2.f90` from Reference-LAPACK 3.10); its results on special values are
  those of LAPACK 3.10. Sources: J. L. Blue, "A Portable Fortran Program to Find the Euclidean Norm of
  a Vector", ACM TOMS 4(1), 15-23, 1978, <https://doi.org/10.1145/355769.355771>; E. Anderson,
  "Algorithm 978: Safe Scaling in the Level 1 BLAS", ACM TOMS 44(1), 1-28, 2017,
  <https://doi.org/10.1145/3061665>, as the header of `dnrm2.f90` cites them.
- The flag argument of `scal` keeps NaN and infinity for a zero `alpha` when set.
- In the extremes (`i?amax`, `i?amin`, `i?max`, `i?min` and their values) the first NaN wins,
  else the first extreme; complex keys that overflow compare at a quarter, as `izamax.f90` does
  (Reference master, 0234cae25ceb01807a9b84333b732756559be4aa; not in 3.12.1).
- `rotg` computes in `XDouble`, where the reference uses `long double` on x86
  (`interface/rotg.c:26`); `zrotg` follows
  the LAPACK `zlartg`, since the scaled branches of `zrotg.c` are wrong ([#241](https://github.com/randyos-org/rstd/issues/241)).
- Wider than `f64`, the reductions and `gemv` take the order of the x87 `q`/`x` kernels and give
  their bits: `extendedDot` and `extendedZdot` in `blas1/dot/__root__.zig`, `util.extendedSum`
  for `asum` and `nrm2`, and `extendedGemv` and `extendedZgemv` in `blas2/gemv/__root__.zig`
  (`installExtendedCore` sets the x86 per-core column block).

Not reproduced, by design: the reference accumulation order elsewhere (`generic/dot.c`,
`sum.c`), its signed-zero handling for `axpby` with a zero `alpha`, its threading, and
the internals of `zrotg.c`.

### Contraction

`fma.zig` decides whether a multiply-add fuses, the way the reference compile flags decide it:

- **The setting.** The `std_float_options.fuse_mul_add_bits` of the root (decision 15): floats of
  at most that width may fuse; the BLAS fuses them only where an instruction does
  (`fusible`), so the setting at 128 never makes a software `fma` call there.
- **Hardware.** The default, `fusedMulAddBits`, by width: x86 with FMA, AArch64, ARM with
  VFPv4, PowerPC, RISC-V D, LoongArch D and s390x to `f64`; single-precision VFPv4, RISC-V F and
  LoongArch F to `f32`; MIPS release 6 to `f64` (its scalars take `maddf.fmt` by inline asm, as `@mulAdd` is a libm `fma` call there: [#195](https://github.com/randyos-org/rstd/issues/195)), but none with MSA under LLVM. Not on SPARC (its FMA extension of SPARC64 VI and `sparc4`, Oracle Solaris Studio 12.4 Fortran guide, `-xarch`, <https://docs.oracle.com/cd/E37069_01/html/E37076/aevia.html>, is left off, as the OpenBLAS gcc builds take `-mcpu=v9` without `-mfmaf`, `Makefile.sparc:7`), WebAssembly
  or earlier MIPS, whose `madd` rounds the product (that of Loongson 3A fuses, and LLVM uses it for a
  plain `a*b + c`: [#196](https://github.com/randyos-org/rstd/issues/196)). The WebAssembly `relaxed_simd` madd is not used: `@mulAdd` there
  is a software `fma` per lane.
- **Loongson 3A.** The `loongson3r3` and `loongson3r4` objects fuse (`Spec.fuse_fma`), and on MIPS
  before release 6 that means `madd.fmt` fuses (`fused_madd`): their multiply-adds are inline
  `madd.s`/`madd.d`, `@mulAdd` being a libm `fma` call there, and the vectors of `loongson3r4` MSA
  `fmadd` by inline asm, past the swapped operands of LLVM. The `madd.fmt` LLVM emits for a plain `a*b + c`
  fuses there too.
- **MSA cores.** The `p5600`, `i6400`, `i6500` and `p6600` objects fuse too, as the reference GCC build contracts the vectors of their MSA kernels into `fmadd` ([#136](https://github.com/randyos-org/rstd/issues/136)): whole MSA registers take `fmadd` by inline asm (`msa_asm`). Their scalars stay unfused: the P5600 `madd.fmt` rounds the product, and the `maddf.fmt` of the release 6 cores, which GCC takes, waits on [#1289](https://github.com/randyos-org/rstd/issues/1289), as LLVM aborts on its asm beside MSA. QEMU cannot tell fused from unfused here, so this rests on the GCC output. Other MIPS objects and the main library never take the asm.
- **Soft float.** A soft-float ABI (the Zig `eabi`, `gnueabi` and the like, which compute every
  float in software) never fuses: `@mulAdd` there is the compiler-rt `fma`, several soft
  operations, and the `-msoft-float` of a C compiler has no fused instruction to contract to. On the
  `powerpc-750` rig the driver beta-folding test took 754 s fused and 188 s not (build
  included), and the full Debug run outran the one-hour watchdog in one test.
- **Per-core policy.** The roots of the per-core objects (`_kernel.zig`) set `std_float_options`
  from the `Spec.fuse_fma` of the core: 64 bits where it is true, 0 where false. The FMA3/FMA4 features of the AMD cores
  exist so that the assembler accepts their microkernels; their flags leave contraction off
  (`kernel/Makefile:105` adds no `-mfma` for the Bulldozer family).
- **Width.** In the BLAS, floats wider than `f64` never fuse (`fuseFor`): `@mulAdd(f80)` is a
  soft `fmal` call, and the x87 kernels never fuse. `linalg.vector.mulAdd` (`fma.mulAdd`) follows the
  setting alone, as the `@Matrix` products of the fork do.
- **Expression rule.** Contraction follows that of a C compiler within one expression (the clang
  `-ffp-contract=on`, "fusion in the same statement", Clang User's Manual,
  <https://clang.llvm.org/docs/UsersManual.html>): `a*b + c*d` is `fma(a, b, c*d)`, a longer chain fuses each product into
  the running sum from the left, and a product in its own statement, or converted before the
  add, stays rounded. `linalg.vector.mulAdd` delegates here.

The portable kernels follow the policy of the build target, so two builds for different CPUs may
round a portable kernel differently; reproducibility is per build and core.

### Denormals and the floating-point environment

Rstd never changes the floating-point environment of the caller (MXCSR, FPCR, FPSCR, `VSCR`) and
assumes IEEE default modes. Its worker threads adopt the control state of the caller (`blas/FpState.zig`:
the x87 control word, MXCSR, FPCR, FPSCR, `frm`, FCSR, FPC, FSR; not `VSCR`), so a threaded call
rounds as its serial path does under any modes ([`threading.md`](../kernels/blas/threading.md#guardrails)).
Denormals are honored everywhere: where a vector unit flushes `f32` denormals
(ARMv7 NEON, pre-VSX AltiVec, whose `VSCR[NJ]` Linux sets: v6.12
`arch/powerpc/kernel/process.c`, `start_thread`), `util.vectorIeee` is false, and no kernel puts `f32` in its lanes.

- The portable `saxpy` takes its scalar loop there; `vector/__root__.zig` has no `s` or `c` roles there.
- The level-3 `f32` tiles are scalar there (`vectorBits` in `blas3/gemm/kernel/__root__.zig`).
- The LLVM loop and SLP vectorizers would still put scalar `f32` code in AltiVec lanes, so the
  objects of the AltiVec cores are built without AltiVec (`without` in `cpu/corespec.zig`), and the
  portable loops pass each `f32` result they store or accumulate through `util.scalar`, an empty
  asm they cannot widen, compiled out everywhere else ([#188](https://github.com/randyos-org/rstd/issues/188)). The ARMv7
  vectorizers keep off the NEON `f32` lanes themselves (LLVM 21.1.0
  `llvm/lib/Target/ARM/ARMTargetTransformInfo.h:118`, `isFPVectorizationPotentiallyUnsafe`, true
  but on Darwin and MVE; checked by `Transforms/Vectorize/SLPVectorizer.cpp:9214` and `LoopVectorize.cpp:10042`).

[`comparisons.md`](../kernels/blas/comparisons.md) (10) records how this was found and measured.

### Per-core kernel objects

OpenBLAS compiles its kernel tree once per core with the flags of that core. Rstd does the same with
one object per group of cores whose flags are equal:

```text
cpu/corespec.zig ----------------------------+
  Spec per core: model or features, fuse_fma  |
                                              v
build/blaskern.zig: kernelCores(arch), runsOn(target cpu), group by Spec.eql
  |  one b.addObject per group, root _kernel.zig, .optimize = .fast, LLVM
  |  blaskernel_options: cores, fuse_fma_set, fuse_fma
  |  blaskern_linked: cores linked, fallback core
  v
_kernel.zig: kernels.ForArch(arch).exportCore(core) for each core
  |  exports blaskern_<slot>_<core>, hidden
  v
kernels/<arch>.zig: modules = the routines with kernels on this arch
  |  install(vt, core) -> registry.install -> @extern each symbol
  v
cpu.Arch(family): vtableFromCoreType(core)
```

- **Spec.** `cpu/corespec.zig` is the single description of the compile flags of each core: a CPU
  model where the reference passes `-march`/`-mcpu`, else the baseline plus features, from
  `Makefile.<arch>`, the `HAVE_*` tables of `getarch.c` and `kernel/Makefile`; `without` takes
  features out of a model. Only the ISA is described; `-mtune` has no counterpart. The build and
  the runtime both read it, and a test checks every named model and feature exists. A target
  short of some of the baseline ISA replaces the baseline (`objectQuery`): an x86 one without
  SSE2 (the Zig baseline is the Pentium 4), a macOS one older than Nehalem, a SPARC V9 without
  VIS (the baselines `pentium4`, `nehalem` and `ultrasparc`: Zig `lib/std/Target.zig:2188-2202`). So the objects of a Pentium III build compute `f64` on the x87, as its main library does, and
  run on the cores they serve.
- **ISA check.** `machine` (`cpu/machine.zig`) is what the CPUs of each core have, from the hardware
  (the LLVM model of the CPU a core is named for, or of the weakest part it covers, plus what
  `runnable` requires), apart from the spec. `excess` is what an object uses beyond that and
  beyond the target; the build stops on any (`checkIsa` in `build/blaskern.zig`), and a test
  tries every architecture with its baselines and the CPU of each core as targets. The check sees
  compiler-chosen instructions only: x86 inline assembly is not held to the target features.
- **Groups.** `build/blaskern.zig` takes `corespec.kernelCores(arch)` (the cores with kernels,
  derived from the registries and checked by a test in `cpu/__root__.zig`), keeps those whose
  kernels run on the target CPU (`corespec.runsOn`), and groups equal specs into one object.
- **Build mode.** The objects always build `-OReleaseFast`, with LLVM (`build/blaskern.zig`: the
  self-hosted x86_64 assembler rejects the register memory operands of the converted assembly and
  VEX/EVEX mnemonics, the self-hosted wasm backend emits invalid SIMD, and the other
  architectures have no self-hosted backend that covers them). `-Dblas-llvm` overrides it. They
  link with LLD, except on Mach-O, which the Zig LLD driver cannot write (`src/link/Lld.zig` in Zig
  at 069480a1a takes COFF, ELF and wasm only); the self-hosted linker misplaced
  SPARC symbols when tried (calls landed in zeroed `.text`; our observation, b8f875b, not
  reproduced since and not filed as an issue).
- **Selection of objects.** `-Dblas-cores` (`BlasCores` in `src/buildutils/rstd.zig`): `target`
  builds only the group the target maps to (the detected core of the host for a native target, else
  the group with the most features the target has), `all` every group the target can run,
  `none` no objects. The default follows the optimize mode of consumer: `target` in debug, `all`
  otherwise. `blaskern_linked` tells the runtime which cores are linked and which one the build
  picked as a fallback.
- **ABI variants.** `abi.zig` picks the build variant of the converted assembly from the C
  calling convention of the target, not its OS: x86_64 `sysv` or `win` (so x86_64 UEFI takes `win`), arm `hf`
  or `sf`, POWER `32`, `32le`, `64` and `64be`, SPARC `32` and `64`. A target with kernels but no
  matching variant (x32, MIPS n32, a soft-float ABI anywhere but arm) stops the build unless
  `-Dblas-cores=none`. `registry.Kernels.exportCore` fails to compile for a core that lacks
  the variant, so the generator and `abi.zig` cannot drift apart.
- **Symbols.** Each kernel is exported as `blaskern_<slot>_<core>` (`util.kernelSymbol`) with
  hidden visibility, so none leaves a shared library rstd is built into. COFF has no visibility;
  a DLL exports nothing without `dllexport`.
- **Install.** `registry.install` points each slot at `@extern` of the symbol. A core with no
  object in the build is served by another (`served`, below). Every kernel is keyed by its
  `Slot`; a rule without a vtable field (`sdsdot_k`) is not converted, nor is one whose slot no
  core would take it for (the `roles.zig` `skip` of the retired converter, below).
- **Isolation.** The objects compile `_kernel.zig` alone, so everything they reach imports
  nothing outside `src/math/kernels/blas/`: `Vtable.zig`, `types.zig`, `util.zig`, `fma.zig`,
  `vector/__root__.zig`, `cpu/coretypes.zig`, the registries and the kernels. `kernels/__root__.zig`
  repeats the choice of registry in `cpu.GetCpuArch` for that reason; the two are kept in step.

### Kernel kinds

A slot holds one of six kinds of kernel:

| Kind | Where | Built into |
| --- | --- | --- |
| Portable | the `__root__.zig` of each routine (`Portable(T)`), `blas1/extremum.zig`, `blas2/symmetric.zig`, `ext/bf16/kernel.zig`, `blas3/gemm/kernel/__root__.zig` | main library |
| Converted assembly | `<routine>/<arch>/asm/*.zig`, generated | per-core object |
| Ported C driver around a converted microkernel | `<routine>/kernel.zig` (driver), `<routine>/<arch>/uk/*.zig` (generated blocks), `uk_block.zig` | per-core object |
| Ported intrinsics or vector C | `<routine>/<arch>/kernel.zig` and siblings (`axpy/arm64/sve.zig`, `axpy/riscv64/rvv.zig`, `axpy/mips/msa.zig`), shared drivers (`blas2/symv/driver.zig`), `vector.ported` | per-core object |
| `@Vector` level 1 and 2 | `vector/__root__.zig` | per-core object |
| `@Vector` level-3 tile | `blas3/gemm/kernel/__root__.zig`, `blas3/symm/kernel.zig`, `blas3/trmm/kernel.zig`, `blas3/trsm/kernel.zig` | main library and every per-core object |

A converted source may call the kernel of another routine (upstream, the `loongarch64` `cnrm2`/`snrm2`
in `lsx` and `lasx` call `camax_k`/`samax_k`; those are skipped now). The generator preprocesses
with `-DDYNAMIC_ARCH`, so the call names the kernel of one core (`camax_k_LA264`) rather than the
dispatch trampoline, and `arch.nakedLines` rewrites that to `blaskern_camax_la264`, which the
same per-core object exports.

[`blas1/c_kernels.md`](../kernels/blas/blas1/c_kernels.md) specifies the C-driver ports: the parts, what the
generator converts, the driver rules (order, contraction, mixed types, block ABI) and how to add
a routine.

### `@Vector` level-1 and level-2 kernels

`vector/__root__.zig` holds plain `@Vector` kernels, `U` native vectors a step (four in every object),
for `axpy`, `axpyc`, `dot`, `dotu`, `dotc`, `scal`, `nrm2`, `asum`, `sum`, the extremes, `copy`,
`swap`, `rot` and every `gemv` form, over `s`, `d`, `c` and `z`. Unit strides take the vectors;
other strides a scalar loop. Special values, strides and flags are those of the portable kernels.
`nrm2` sums plain squares, and for `d` and `z` takes Blue's algorithm only where they could have
overflowed or underflowed. They need no FMA unit. `registry.Vector` exports them from the
per-core objects; like the tiles, they never make a core need an object of its own.

- **Routed slots** (`vector.routed`): the extremes, `nrm2`, `sdot`, `dsdot` (the sum of `sdot` unrounded,
  so the chunks of a threaded `sdot` are those of its own kernel, T101), and on x86_64 the reductions
  whose upstream assembly peels elements until an operand is aligned (`vector.peels`). No core
  takes a converted kernel there, so none was converted (the `roles.zig` `skip` of the converter,
  below; `registry.Kernels` stops the build if a routed slot is converted), and the registry
  of an architecture puts the `@Vector` kernels in where its vector unit is IEEE, else the
  portable ones serve. Where x86_64 routes a peeling slot by core, the generated index lists
  the cores of the assembly it left out (`skipped`).
- **x86_64, x86, loongarch64, mips, sparc, power:** the routed slots (on x86_64 the peeling
  ones only on the cores whose converted kernels peel; their C kernels elsewhere stay). The
  objects of the AltiVec cores are built without AltiVec, so theirs are scalar.
- **arm:** the routed slots, but `s` and `c` on the NEON cores (`cortexa9`, `cortexa15`), whose
  lanes flush `f32` (`registry.flushing`).
- **arm64:** the routed slots on every core; on `vortex` and `vortexm4` every slot but `rot`
  and `sum` (unmeasured), where they match or beat the converted assembly on the M6
  ([`results-m6.md`](../../../tools/blasbench/results/results-m6.md)), so their objects there leave those
  converted kernels out (`registry.displacing`); elsewhere every slot no converted kernel fills
  (below). On Apple systems, where Accelerate serves most routines, only the routed slots.
- **riscv64:** on the vector cores (`riscv64_zvl128b`, `riscv64_zvl256b`, `x280`) every slot of
  theirs no port fills (`Rule.unfilled_on`); `axpy` keeps its `asm` port. The object of each core
  builds them at its own guaranteed VLEN (`zvl128b`, `zvl256b`, `zvl512b`), where upstream
  `vsetvl` loops read VLEN at run time; on a wider machine they use part of each register, which
  the race in T20 weighs. The cores without the ratified vector extension have no object.
- **s390x, wasm:** none.

`vector.ported` holds `@Vector` kernels no `Registry` routes, which the hand ports of an architecture
(`.written = .vector`) name where upstream has intrinsics for them: `axpby`, `rotm`,
`symv`, `hemv`, and the half-precision `gemv`s in the bits of the portable kernels (`vector.Half`).
riscv64 uses them; `installAll` puts them in the table of the native tests too.

Without a vector unit for the type (SPARC, the ARMv7 `f64`, pre-VSX POWER, MIPS without MSA, the
x87) LLVM splits the vectors into scalar operations. The reductions keep their eight independent
sums, against one in the portable loop, and the extremes compare and select where `@max` would
call the libm `fmax` per element (`hasMinMax` in `vector/util.zig`, MSA included); [`comparisons.md`](../kernels/blas/comparisons.md)
(1) has the measurements. On MSA, `@abs` clears sign bits through a mask LLVM cannot fold back
into `fmax_a` ([#197](https://github.com/randyos-org/rstd/issues/197)).

On arm64 these fill the slots whose upstream kernel is C, which the portable scalar loop served
before; their converted kernels stay, unmeasured:

| Cores | Slots with no converted kernel |
| --- | --- |
| all but `tsv110` | `sdot` |
| all | `cdotu`, `cdotc`, `zdotu`, `zdotc` (on `armv8`, `cortexa53`, `cortexa55`, `cortexa57`, `cortexa72`, `cortexa73`, `cortexa76` and `cortexx1` upstream non-PGI builds take `zdot.S`, but a slot a make conditional leaves two sources for was not converted, by `gen.zig:589` of the retired converter) |
| `thunderx` | `ddot` |
| `thunderx2t99`, `thunderx3t110` | `ddot`, `?nrm2`, `?asum`, `?copy`, `i?amax` |
| `neoversen1`, `ampere1`, `vortex`, `vortexm4` | `ddot`, `?asum`, `?copy`, `i?amax`, `sgemv_n`, `ssum`, `dsum`, `zsum` |
| `neoversen2`, `neoversev2` | `ddot`, `?asum`, `?copy`, `i?amax`, `sgemv_n`, `sgemv_t`, `dgemv_n`, `dgemv_t` |
| SVE: `neoversev1`, `armv8sve`, `a64fx`, `armv9sme` | those, and `sswap`, `dswap`, `srot`, `drot`, `zsum` |
| SVE: `cortexa510`, `cortexa710`, `cortexx2` | the same |

### Coverage by architecture

The registries (`kernels/<arch>.zig`) list the routines with per-core kernels; the routed slots
above are not among them:

| Architecture | Level 1 | Level 2 | Level 3 | `@Vector` |
| --- | --- | --- | --- | --- |
| x86_64 | `axpy`, `dot`, `rot`, `scal` (C drivers and assembly); `asum` (`@Vector` ports), `copy`, `sum`, `swap` | `gemv` (C drivers, assembly, the Skylake-X `sgemv_n`), `symv` (assembly, `@Vector` ports), `hemv`, `ger`, `sbgemv` (`@Vector` ports) | tile | routed |
| x86 | `axpy`, `asum`, `copy`, `dot`, `rot`, `scal`, `sum`, `swap` | `gemv` | tile | routed |
| arm | `axpy`, `asum`, `dot`, `rot`, `sum`, `swap` | `gemv` | tile | routed, `d` and `z` on NEON |
| arm64 | `axpy` (assembly, SVE, ThunderX), `asum`, `copy`, `dot`, `rot`, `scal`, `sum`, `swap` | `gemv`; `symv`, `sbgemv`, `bgemv` (`@Vector` ports) | tile | routed and more |
| loongarch64 | `axpy`, `asum`, `axpby`, `copy`, `dot`, `rot`, `scal`, `sum`, `swap` | `gemv`, `symv` | tile | routed |
| mips, mips64 | `axpy` (MSA on 32- and 64-bit), `asum`, `copy`, `dot`, `scal`, `sum`, `swap` | | tile | routed |
| power | `axpy` (assembly, microkernels, C), `asum`, `copy`, `dot`, `rot`, `scal`, `sum`, `swap` | `gemv` | tile | routed |
| sparc | `axpy`, `asum`, `copy`, `dot`, `rot`, `sum`, `swap` | `gemv` | | routed |
| riscv64 | `axpy` (RVV), `axpby`, `rotm` (`@Vector` ports) | `symv`, `hemv`, `sbgemv`, `shgemv` (`@Vector` ports) | tile | vector cores |
| s390x | `axpy` (microkernels) | | tile | |
| wasm | `axpy` | | tile | |

Everywhere else, and for every routine not listed, the portable kernels serve: `ger`, the
triangular, banded and packed level-2 routines (drivers over level-1 kernels), the bfloat16 and
half-precision kernels (but the half `gemv` ports above), and the `q`/`x` slots,
which no core replaces (a test in `__root__.zig` checks this). SPARC exports no level-3 tiles: no SPARC feature changes them, so an object would
only repeat the portable kernels.

### Level 2

- **Interface.** `blas2/interface.zig` holds the checks, `beta` scaling and pointer set-up of
  `interface/{gemv,zgemv,ger,zger,symv,zsymv,zhemv}.c`. `triangular.zig` and `banded.zig` hold
  those of the triangular, banded, packed and rank-update routines with their
  `driver/level2/*.c` loops, which run over the level-1 and `gemv` kernels (`portable.kernel`).
  The complex symmetric forms (`zsbmv`, `zspmv`, `zspr`, `zspr2`, `zsyr`, `zsyr2`) are OpenBLAS
  extensions and are included.
- **Rank updates.** The rank-update drivers skip a column whose factor is zero, as reference
  BLAS does (the OpenBLAS `zher_k.c`, `zhpr_k.c` and the rank-2 drivers do not). `ger` calls the
  kernel once per run of nonzero `y`, which is one call when `y` has no zero, and copies a
  strided `x` once for all the runs. The skip is decided above the kernels, so every core
  gives it; [`comparisons.md`](../kernels/blas/comparisons.md) (5) has why it stays. At unit stride and small
  `n` (`syr`, `spr`, `syr2` below 100; `spr2`, `zsyr` below 50: `interface/syr.c:174`,
  `spr.c:172`, `syr2.c:175`, `spr2.c:173`, `zsyr.c:175`) the OpenBLAS interfaces run the columns of the driver
  themselves; the rstd driver takes a unit-stride vector as it is, so it is that path,
  keeping the skip (the OpenBLAS `syr2`/`spr2` paths have none).
- **symv and hemv.** `blas2/symmetric.zig` holds the portable kernels, the `kernel/generic`
  `symv_k.c`, `zsymv_k.c` and `zhemv_k.c`, which compose the copy and `gemv` kernels of the
  running core with the same blocking (`SYMV_P`, the vtable `symv_p`). `symmetric.Auto`
  runs them where the `gemv` of the core is its own, from the order `composeFrom` sets on (32 to 64 on
  `vortexm4`, 16 and 24 on `haswell`, 24 to 40 on `zen`, #127), else plain loops. `blas2/symv/driver.zig`
  ports the real C drivers of x86_64 (`?symv_[LU].c`) and arm64 (`symv_[LU]_asimd_4x4.c`),
  their 4x4 blocks on `@Vector`s in the widths of each core, fusing and reductions (`Shape`).
  The arm64 SVE drivers (`symv_[LU]_sve_v1x4.c`) are not ported.
- **Buffers.** The kernels take a scratch `buffer`. The interfaces size it as the reference
  `STACK_ALLOC` does, on the stack up to `interface.stack_bytes` (2048, 32-aligned, the
  reference `MAX_STACK_ALLOC`: `Makefile.system:576`, `common_stackalloc.h:58`), else from
  the allocator, 4096-aligned (the kernels round to 4096-byte boundaries in it, `kernel/generic/symv_k.c:51`).
  [`blas2/buffers.md`](../kernels/blas/blas2/buffers.md) lists what every kernel does with it.
- **Threading.** `gemv`, `ger`, the rank updates and transposed `gbmv` split `y` or the
  columns of `A` into serial kernel calls. The symmetric, triangular, banded and packed products and
  untransposed `gbmv` split their columns into chunks fixed by the size, each into a partial
  vector of its own, folded in chunk order; the triangular ones port the `*_thread.c` kernels
  ([`threading.md`](../kernels/blas/threading.md#levels-1-and-2-fixed-chunks-dynamic-claiming-ordered-combine)).

### Level 3

`gemm`, `symm`, `hemm`, `syrk`, `herk`, `syr2k`, `her2k`, `trmm` and `trsm` are ported, real and
complex, for every float type, through the same code.

- **Interface.** `blas3/interface.zig` checks the arguments in `xerbla` order, returns for empty
  problems, and calls the drivers with the table for `T` (a type without slots never reads it).
- **Drivers.** `blas3/driver/__root__.zig` is `driver/level3/level3.c`: `C` in `R`-wide column blocks,
  the depth in `Q`-deep slices, the rows in `P`-tall blocks; each slice of `op(B)` is packed
  once (`sb`), each block of `op(A)` once per slice (`sa`). One set of loops serves every
  product of two packed operands (`Desc`): `gemm`; `symm` and `hemm`, which pack the symmetric
  operand whole from its triangle (`symm_k.c`, `zhemm_k.c`); and the rank-k updates, which keep
  one triangle of `C` (`level3_syrk.c`, `level3_syr2k.c`). Tiles across the diagonal go through
  a scratch tile and add the part of the triangle (`syrk_kernel.c`), each computing only the rows the triangle keeps, widened to whole vectors (`gemm_kernel_rows`, [#1442](https://github.com/randyos-org/rstd/issues/1442)); the shared
  `sa`/`sb` path of the reference, which needs `unroll_m == unroll_n`, is not taken. `trmm` and `trsm` follow
  `trmm_L.c`, `trmm_R.c`, `trsm_L.c` and `trsm_R.c` loop for loop.
- **SME2.** On `vortexm4`, real `gemm` goes first to `blas3/gemm/sme2/` where the CPU has FEAT_SME2 and 512-bit streaming vectors, as the upstream `interface/gemm.c` sends it to `SME_SGEMM_KERNEL` and `SME_DGEMM_KERNEL` (`sme2_gemm_impl.h`): plain loops under 3000 multiply-adds, else a Goto nest of its own on `C^T` over ZA micro-kernels in the object, one part per SME unit from 2^22 multiply-adds ([#585](https://github.com/randyos-org/rstd/issues/585)). Each `asm` block enters and leaves streaming mode itself. The `sme_sgemm_kernel` and `sme_dgemm_kernel` slots take one part (`sme2/job.zig`), on a workspace from the allocator of the caller; the bits are the same for any blocking and parts.
- **`beta`.** Each block of `C` is scaled by `beta` just before the first depth slice first
  touches it, while it is in cache, not in a pass of its own (the BLIS first-`KC` `beta`,
  `frame/3/gemm/bli_gemm_blk_var3.c:92`); the `alpha` of `trmm`
  and `trsm` goes where each part of `B` is first read. The same multiplies as a pass
  first, so the same bits; a zero `beta` writes zeros without reading `C`. `alpha == 0` and
  `k == 0` keep the separate pass.
- **Chunks.** The product drivers call the kernel on the same `3 * unroll_n` column chunks they
  pack (`Blocking.chunk`), where the reference hands the kernel the whole `sb` of a slice. A stated
  unroll that does not match the kernels then costs speed, never correctness. The triangular
  drivers take whole slices, as the reference drivers do, and rely on the vtable unrolls being
  those of the installed kernels.
- **Blocking.** `Blocking.of` reads `P`, `Q`, `R` and the unrolls from the vtable, falling back
  to 224, 128 and 4096 where a rule left a value unset or negative (`Q` is that of the generic table,
  `params_data.generic`; `P` and `R` are ours, since that table leaves them to `parameter.c`).
  `Blocking.split` is the split in `level3.c` of the remaining rows or depth.
- **Packing space.** `Work(T)` sizes `sa`, `sb` and the scratch tile for the problem, each on a
  64-byte line; up to `driver.stack_bytes` (2048, ours, as `interface.stack_bytes`) it is on the stack, else from the
  allocator of the caller.
- **Kernels.** `blas3/gemm/kernel/__root__.zig` holds the packing copies, `beta` and the register-tile
  kernel for real `T` and its `Complex` (`incopy`, `itcopy`, `oncopy`, `otcopy`, `beta`,
  `kernel`, complex `kernel_n`, `_l`, `_r`, `_b`). `symm/kernel.zig`, `trmm/kernel.zig` and
  `trsm/kernel.zig` hold the copies and kernels of the other routines over the same tile (`sets`),
  each function named as its slot less the precision letter. The `trsm` kernels are the
  `kernel/generic` `trsm_kernel_*.c` on the panels of the gemm layout, dividing by the diagonal
  where upstream packs its reciprocal (`INV`, `kernel/generic/trsm_ltcopy_2.c:43`), which
  overflows for a denormal below about 2^-128 in `f32` or 2^-1024 in `f64` (past `1/max`); `trsv` divides
  alike, complex by Smith's algorithm (`util.cdiv`; R. L. Smith, "Algorithm 116: Complex
  division", Communications of the ACM 5(8), 435, 1962, <https://doi.org/10.1145/368637.368661>), so both give the same quotients
  (`comparisons.md`, 10), but for the cores of an x87 build with SSE2, whose objects divide there. The `trmm` kernels sum a
  diagonal block over its triangle only, where the reference tiles multiply the zeros it
  packs, so an infinity in `B` meets no zero.
- **Packed layout.** `n / u` panels of width `u`, then one of each power of two below `u`
  present in `n % u`; panel `p` at column `c0` with width `w` sits at `m * c0`. For a
  power-of-two `u` this is the `kernel/generic` layout. A complex element is its two parts, real
  first.
- **Tile.** `geometryFor(T, cpu)` sets the tile from the vector width of the target
  (`vectorBits`) and register count: `mv` vectors of `vl` lanes by `nr` columns, the most
  accumulators that fit beside the `mv` loads of A, B (one broadcast, or `nr / vl` vectors where
  LLVM multiplies by lane) and one spare register, with no more loads per step than three
  quarters of the multiply-adds. Complex lanes hold whole elements with two accumulators each,
  after `zgemm_kernel_4x2_haswell.S`; without vectors, or with `f32` lanes that flush, the parts
  are separate scalars. Row tails are unrolled tiles, one per pair of widths, as in OpenBLAS.
- **One source for every core.** The tile kernels are built into the main library as the
  portable kernels (`installGeneric`) and into every per-core object (`Registry`), where the
  features of the object set the tile. They never make a core need an object of its own
  (`Registry.has` is false). The objects export their unrolls as data
  (`blaskern_<p>gemm_unroll_<m|n>_<core>`); `cpu.Arch` sets the `param.h` blocking of the core
  before its kernels install, and `portable.finish` restores the portable unrolls where the
  portable kernels stayed, so the vtable unrolls are always those of the installed kernels. The `q`
  and `x` slots keep the portable kernels (`core_precisions`).
- **Parameters.** `blas3/gemm/params/__root__.zig` fills the blocking as `kernel/setparam-ref.c` does,
  from `params_data/` (generated from `param.h`): `p` of the older x86 cores follows the L2
  size, the x86 `r` derives from the packing buffer and its `p` rounds up to the unroll (elsewhere
  `Blocking.of` takes whole panels: the loongson3r4 `dgemm` `p` of 44 runs as 40), the x86 3M variants
  take the `p` and `q` of the real ones unless the header says otherwise (no other `DYNAMIC_ARCH` build
  sets 3M), and LA464 and the AMD AVX-512 parts pick their sets by cache size and thread count.
  `OPENBLAS_BLOCK_FACTOR` scales a computed `p` as `driver/others/parameter.c:519-527` does;
  OpenBLAS ignores it in dynamic builds, which do not link `parameter.c`
  (`driver/others/Makefile:44`).
  The Haswell and Zen `dgemm` `q` is 128 under `WINDOWS_ABI`, 256 otherwise (`param.h:1614-1620`,
  `:705-711`), and `params_data/` follows it (#719). The cut was for the stack:
  `dgemm_kernel_4x8_haswell.S:54-70` keeps a `q * 8 * 12`-byte buffer on the stack and touches
  its pages on Windows (`:82-106`), and 47b22763f ("reduced stack usage on Windows to 16K")
  halved `q` to hold it near 16 KiB; Zen took the Haswell values in 832a27278. The Zig kernels
  keep no such buffer, but on Zen 3 under Windows 128 lifted `trmm` at n = 256 from 0.62 to 1.03
  of OpenBLAS, left `gemm` level, and gives the OpenBLAS `dgemm` bits.
  The packing buffer the `r` of each core derives from is its `BUFFER_SIZE` (`common_<arch>.h`),
  preprocessed with `-DDYNAMIC_ARCH` like the kernels (Preprocessing, below), so every POWER
  core takes the 256 MiB of the dynamic build (`common_power.h:923-926`), not its static size.
  The generic table (the portable vtable on every target, and the generic family, the Zig
  architectures with no detector) takes the `BUFFER_SIZE` of the target itself, as the OpenBLAS generic
  target sees the header of its architecture: 16 MiB on x86 (`common_x86.h:207`), 32 MiB on arm and
  arm64 (`common_arm.h:141`, `common_arm64.h:183`), 256 MiB on POWER, and so on (T112). Its
  extracted 128 MiB (`common_x86_64.h:260`) was right on x86_64 only. Alpha and C-SKY have
  headers but no family (32 MiB, `common_alpha.h:128`, `common_csky.h:53`); architectures
  OpenBLAS has no port for keep the x86_64 stand-in.
  Only x86 sets the generic `p` and `r` at run time (the L2 rule at `parameter.c:451`, `r` from the
  buffer). A static `TARGET=GENERIC` build elsewhere keeps the header variables at
  the 128 of `parameter.c:46-48` (`p`, `q` and `r`), and MIPS and LoongArch have fixed sets
  (`param.h:4456-4483`). The generic table follows the branch of its target (`GenericBranch`,
  `params_data.generic_off_x86`), and so does a core with no table of its own (T116).
  `dtb_entries` per core is the `DTB_DEFAULT_ENTRIES` of `getarch.c`, which `params.zig` also
  extracts into `params_data/` (`dtbFor`). A 32-bit family takes the 32-bit
  fallback entries of `Makefile.system` (`Makefile.system:115-158`) (the x86 AVX cores those of Nehalem, the Bulldozer family and Zen those of Barcelona, POWER8
  to 10 those of POWER6), as do the `config.h` macros of the 32-bit x86 kernels; the POWER tables also follow
  the byte order (the `PPC970` unrolls).
- **3M.** `gemm3m`, `symm3m` and `hemm3m` (`blas3/gemm3m/`) port `gemm3m_level3.c`,
  `symm3m_k.c` and `hemm3m_k.c`: per depth slice three passes, each packing a real form of
  `op(A)` (both parts summed, the real part, the imaginary part) and of `alpha * op(B)`, then a
  real kernel adding the product to both parts of `C` with a sign each (`ALPHA5` to
  `ALPHA18`). The kernel is the real tile of the type of the parts, writing complex `C` (the lane doubling
  of the Haswell kernel); the copies are the `kernel/generic` 3M copies over the gemm layout.
  Both join the `sets` of the gemm tile, so the object of every core builds them, with their unrolls
  (`<p>gemm3m_unroll_m`, `_n`) exported as the gemm ones are. `P`, `Q`, `R` are the 3M
  parameters where the x86 rule sets them, else those of the real precision; depth slices split as
  `gemm3m_level3.c` does (halves, not rounded to the unroll). Threads take parts of `C` on whole
  panels, each a serial problem, so the bits are the serial ones. Opt-in, as upstream: one part
  of each element comes from a difference of products and is only normwise stable
  ([`comparisons.md`](../kernels/blas/comparisons.md), 7); never routed to Accelerate, which has no 3M. Upstream
  exports only `gemm3m`, and only on x86, x86_64, ia64 and MIPS (`interface/Makefile`); here all
  three serve every target.
- **Small matrices.** `gemm` takes the OpenBLAS `SMALL_MATRIX_OPT` path (`blas3/gemm/small.zig`)
  where the `gemm_small_matrix_permit` of the core allows: no packing, each element summed over the
  depth in order, then `beta*C + alpha*sum` (`gemm_small_kernel_b0_*` for a zero `beta`, which
  never reads `C`). The kernels are those of `kernel/generic`, the real ones on `@Vector`s of the gemm
  tile, in the object of every core; Skylake-X, Cooper Lake and Sapphire Rapids export the Skylake-X
  intrinsics kernels instead (`blas3/gemm/small_x86_64.zig`, through `small_kernel.forCore`), on
  512-bit `@Vector`s. Those keep the generic bits (each element fused over the depth in order,
  then `alpha*sum` and `beta*C` fused) except in their dot blocks (`tn`, and the last rows of `nn` when
  at most half a vector of them is left over a depth of two vectors or more): each lane sums
  every 16th (`d`: 8th) product and the lanes reduce as upstream `REDUCE_4` or
  `_mm512_reduce_add`. The SVE, POWER10 and LoongArch kernels are not converted. The permits are
  upstream per core (`permitFor`, installed with the blocking): Skylake-X and its successors,
  the `ARMV8SVE` family, POWER10, LA264 and LA464; every other core and all complex take the
  generic permit, which allows nothing. The POWER10
  `sgemm` permit follows the thread count upstream (64^3 with more than one, 100^3 with one);
  here it is 64^3 always, so the path never does. Taken after the quick returns of `driver.gemm`,
  where upstream takes it before them, so a zero `alpha` or `k` still reads neither operand.
  The thresholds are tuned for the upstream kernels, not these (T05).
- **The `sbgemm` small path.** Only Cooper Lake has one upstream (`KERNEL.SAPPHIRERAPIDS` empties
  it): its permit (8, 16 or 32 columns, up to `256^3`) and the shape of its kernels, `C` scaled by
  `beta` first and the depth in slices of 1024, each slice summed as the portable half gemm sums
  (unfused, in order), where upstream `vdpbf16ps` rounds pairs of products its own way
  ([bfloat16 and half precision](#bfloat16-and-half-precision)). `half.gemm` takes it after its
  quick returns, as `gemm` does.
- **Not ported.** `level3_thread.c`: level 3 threads by the BLIS ways instead
  ([`threading.md`](../kernels/blas/threading.md)).

[`blas3/gemm/notes.md`](../kernels/blas/blas3/gemm/notes.md) has the tile measurements and code generation notes
behind these choices; [`comparisons.md`](../kernels/blas/comparisons.md) (7, 9, 10) the open performance and
robustness questions (fusing `beta`, the inverted diagonal of `trsm`, prefetch).

### bfloat16 and half precision

The kernels are `ext/bf16/kernel.zig`: the conversions, `bscal`, `sbdot`, the
`bgemv`/`sbgemv`/`shgemv` family and the `bgemm`/`sbgemm`/`shgemm` one. They are portable Zig,
the same on every core in their bits. The cores whose reference has a half `gemv` of its own
install those of `vector.Half`, the bits of the portable kernels on vectors: `riscv64_zvl256b` (`sbgemv`,
`shgemv`), Cooper Lake and Sapphire Rapids (`sbgemv_n`), Neoverse N2, V1 and V2 (`sbgemv`,
`bgemv`). The upstream AVX-512 BF16, BFDOT and BFMLAL sum pairs of products in instructions with
their own rounding, which `@Vector` cannot express, and the contract does not want, so only
their shapes carry over; VSX and MMA are not ported. Every bfloat16 conversion
upstream is `kernel/x86_64/tobf16.c` and `bf16to.c` (`kernel/Makefile.L1:311`, `:315`); the AVX-512 BF16 microkernels give the same
bits.

`kernel/setparam-ref.c` fills the bfloat16-named slots that have no kernel of their own with the
`f32` kernels: 17 level-1 ones (`sbamax_k` to `sbswap_k`) and `dsbdot_k` (with `dsdot_k`;
positionally, `setparam-ref.c:107-111` against `common_param.h:86-108`), which
the level-1 interfaces reach, and `sbtrsm_*`, `sbtrmm_*`, `sbsymm_*`, `sbneg_tcopy` and
`sblaswp_ncopy`, which nothing calls yet. `portable.finish` sets them at the end of the build
of every vtable.

The half gemms (`blas3/half.zig`) are `interface/gemm.c` built `BFLOAT16`, `BGEMM` and
`HFLOAT16` over the `level3.c` loops, for one type of `A` and `B` and another of `C`; the
`driver.zig` loops take one type, so `half.zig` has its own copy of them, which uses the
`Blocking` and `Work` of `driver.zig`. The kernels port `kernel/generic/gemmkernel_2x2.c`, `gemm_beta.c` and the
`ncopy`/`tcopy` packing (`Makefile.L3:193-246`) over the `f32` gemm tile; the arithmetic of
each element is the same in every lane and tile, so threads split `C` by columns (rows for a tall
one) into problems of their own, each on its own packing space, and get the serial bits. Blocking
is the `sb`, `b` and `sh` sizes of the core (`params.zig`), with the fallbacks of `Blocking.of` where its
family sets none; the unrolls are those of the portable kernels (`settleGemm`), and `align_k` is unused,
since the portable packing needs no padding. `gemmtHalf` is `interface/sbgemmt.c`: a half `gemv`
per column of the triangle, serial, for all three types (upstream exports `sbgemmt` only).
Upstream compares the bfloat16 scalars by their bits; rstd by value ([#236](https://github.com/randyos-org/rstd/issues/236)).
The `sbgemm` small-matrix slots stay null but on Cooper Lake, whose kernels keep these bits in
their own 1024-deep slices (the level-3 small path above); the AVX-512 BF16, AMX, NEON, SVE and
MMA kernels are T29 and T31.

Their numerical behavior is in [`readme.md`](../kernels/blas/readme.md#bfloat16-and-half-precision).

### Extensions

The OpenBLAS extensions, column-major only, behind `ext/interface.zig` (`geadd`, `omatcopy`,
`imatcopy`, `laswp`) and `blas3/interface.zig` (`gemmt`). Every core runs the portable kernels:
upstream converts no assembly for these slots, only C and intrinsics (NEON, RVV, LASX, vector).

- **`geadd`** (`kernel/generic/geadd.c`, `zgeadd.c`): `axpby` per column of `op(C)`, or `scal`
  with flag 0 for a zero `alpha`, through the vtable, so it follows the `axpby` and
  `scal` of the core. The letters come last, as in the Fortran; `op` never conjugates, so complex `r` and
  `c` are `InvalidTrans` where upstream takes `C` as `T` (`interface/zgeadd.c:65-66`).
- **`omatcopy`, `imatcopy`** (`ext/matcopy.zig`, after `kernel/arm/*omatcopy_c*.c` and
  `kernel/generic/*imatcopy_c*.c`): one scaling for all, a zero `alpha` storing zeros and
  `alpha` 1 copying, complex too (the upstream complex kernels multiply by 1, [#235](https://github.com/randyos-org/rstd/issues/235)).
  `imatcopy` runs the in-place kernels where the shape and leading dimension stay, and else goes
  through a buffer from its allocator, as upstream does (`interface/imatcopy.c:128-164`, under
  `NEW_IMATCOPY`, which line 55 always defines); both give the same bits. No `q` or `x` slots, as upstream.
- **`laswp`** (`lapack/laswp/generic/laswp_k_1.c`): the interchanges as `dlaswp.f` defines
  them, for any element type, not a vtable slot upstream either. Rstd adds checks the reference
  has none of: rows and pivots inside `A`, all pivots checked before the first swap.
- **`neg_tcopy`, `laswp_ncopy`**: gemm packing copies (`neg_tcopy_*.c` is `gemm_tcopy_*.c`
  negated; `laswp_ncopy_*.c` swaps and packs as `gemm_oncopy`), so they join the gemm kernel
  `sets` and take the tile of each core. `laswp_ncopy` also swaps rows `k1` to `k2` in `A`, which
  upstream leaves stale, as `laswp_plus` and `gemm_oncopy` in `getrf_single.c` do in its place.
  Nothing calls either: the LAPACK `getrf` takes `laswp_plus` and `gemm_oncopy`, as
  the `#if 1` in `getrf_single.c` does; `getrf_parallel.c`, its only caller, has the call behind
  `if (0 && ...)` (`:160`, `:299`), and nothing upstream calls `neg_tcopy`.
- **`gemmt`**: up to v0.3.34-317 upstream took a `gemv` per column, and for `r` and `c` conjugated the
  `B` of the caller in place and back (`interface/gemmt.c:495`, `:697`, the `gemv` at `:569`, all at commit a69062524; [#235](https://github.com/randyos-org/rstd/issues/235)); it has since become a blocked level-3 driver (commit 7e876d53b). Here it is the operands of `gemm` over the triangle of `syrk` in
  the level-3 driver (`driver.gemmt`), and `B` is only read.
- **Batched `gemm`** (`blas3/batch.zig`; `interface/gemm_batch.c`, `gemm_batch_strided.c`):
  groups of problems sharing sizes and scalars (a `GemmGroup` holds slices of operand pointers;
  unequal lengths are `InvalidCount`), or one problem at fixed strides. Every group is checked
  before any runs, as upstream. Upstream hands whole problems to threads and takes its
  small-matrix kernels up to `100^3`; here they run in order through `gemm` or `gemmHalf`, each
  threading as usual, with the same bits. Upstream has batches for `sbgemm`; those for `bgemm` and
  `shgemm` come with the same code.
- **Accelerate**: none of these is routed; the Accelerate CBLAS has no column-major equivalent of
  them (its `appleblas_?geadd` takes three matrices, `const` `A` and `B` and a written `C`;
  <https://developer.apple.com/documentation/accelerate/appleblas_dgeadd(_:_:_:_:_:_:_:_:_:_:_:_:_:)>).

### LAPACK

`src/math/kernels/lapack/` (`rstd.math.kernels.lapack`) holds LAPACK routines over this BLAS, with its
conventions: `(allocator, io, T, ...)`, column-major, the letter enums, `xerbla`-named argument
errors in the reference order. The LAPACK of OpenBLAS itself (`lapack/`, `interface/lapack/`) is the
source where it has a routine; past it, that of faer, as the anthology decision (Settled
decisions) chooses. Reference-LAPACK (`lapack-netlib/SRC/`) gives the semantics: where a
source differs, the reference wins, and the file says so. The LAPACK per-core kernels
(`laswp_ncopy`, `neg_tcopy`) are vtable slots, so they stay in `blas/` with the other kernels;
the routines live here and call the BLAS drivers and table directly, which one Zig module
allows.

- **`potrf`** (`cholesky.zig`): `potrf_U_single.c` and `potrf_L_single.c`, the recursive
  blocked factor: blocks of `GEMM_Q` columns, or a quarter of `n` up to `4 * GEMM_Q`
  (`lapack/potrf/potrf_U_single.c:113-114`; `:108` for the `dtb_entries / 2` case), each
  factored recursively, then `trsm` on its panel and `herk` (`syrk`) on the rest through the
  level-3 drivers, which upstream fuses per column block. Up to `dtb_entries / 2` columns it is
  `potf2_[UL].c` and `zpotf2_[UL].c` as plain loops. Two departures, both the reference
  `xPOTRF2`: a NaN pivot fails (`DISNAN`, `lapack-netlib/SRC/dpotrf2.f:168`), where upstream `ajj <= 0`
  (`lapack/potf2/potf2_U.c:71`) passes it and reports success; and
  the base case divides by the pivot, as `trsm` does, where upstream multiplies by its
  reciprocal (`potf2_U.c:86`). The drivers are called directly, so Accelerate never runs them;
  on macOS the whole `potrf` goes to the Accelerate `?potrf_` while routing is on
  ([Apple Accelerate](#apple-accelerate)). `potf2` is the base case, public.
- **Threads.** The thread rule of each interface is upstream (`threads` in `interface.zig`):
  `getrf` from `m * n` 40000 (`DOUBLE` 10000; complex 10000), `gesv` from `n * n` alike,
  `potrf` from `n` 128 (`DOUBLE` and complex 64), `lauum`, `getrs` and `trtrs` from 64,
  `trtri` past 150 (complex from 64), `potri` from 180 (complex from 64, where `zpotri.c` waits for 200, `DOUBLE` 150: [#1468](https://github.com/randyos-org/rstd/issues/1468)). Upstream
  runs its `_parallel.c` algorithm when it has more than one thread; here the size alone
  picks it, so one worker past the threshold runs it too, and the workers of the drivers keep the
  bits ([`threading.md`](../kernels/blas/threading.md)). No result depends on the worker count.
- **`potrf` threaded** (`potrf_U_parallel.c`, `potrf_L_parallel.c`): blocks of half `n` rounded
  up to `unroll_n`, at most `GEMM_Q` (`:92`), each factored recursively until `4 * unroll_n`
  is left for the single form; the `trsm` of the panel and the `herk` of the update take the workers.
  Two departures, both measured (T193, [#546](https://github.com/randyos-org/rstd/issues/546); [`threading.md`](../kernels/blas/threading.md#lapack)): each of those calls takes one worker per `team_grain` (`threading.crew`), where upstream gives each its whole count, and a block whose first `trsm` and `herk` would each take one worker at `block_grain` goes to the single form, where upstream does so only on one thread. Sizes alone decide both, so the bits still never depend on the workers. The packing space is kept from one call to the next (`ScratchCache`), as upstream keeps one buffer per interface call.
- **`potri`** (`cholesky.zig`, `interface/lapack/potri.c`): `trtri` (non-unit), then `lauum`,
  both on one worker or both threaded by the rule of `potri`. A zero on the diagonal of the factor is
  `error.Singular` before `A` is touched, as `xPOTRI` has it through `xTRTRI`; upstream skips
  that check and divides ([#239](https://github.com/randyos-org/rstd/issues/239)). On arm64
  macOS the upper one goes to the Accelerate `?potri_` from `accel.potriFrom` while routing is
  on ([Apple Accelerate](#apple-accelerate)).
- **`trtri`, `trti2`** (`triangular.zig`): `trtri_U_single.c` and `trtri_L_single.c`, blocks of
  `GEMM_Q` (upper, `trti2` up to `GEMM_Q`; lower, below it), each multiplied by the inverse
  already made (`trmm`), solved by its diagonal block with -1 (`trsm`), then inverted by
  `trti2_[UL].c` and `ztrti2_[UL].c` as loops (`trmv`, then `scal` by `-1 / A(j, j)`; complex
  reciprocals by the ratio of `ztrti2_U.c`). Threaded, `trtri_[UL]_parallel.c`: `trti2` up to
  `dtb_entries` (`:87`), blocks of `GEMM_Q` or a quarter of `n` below `4 * GEMM_Q` (`:93`),
  right-looking: `trsm`, the block recursively, then `gemm` and `trmm` on the rest. A zero on
  the diagonal (non-unit) is `error.Singular` before `A` is touched, found by `==`, where
  upstream asks `amin` and `iamin`. On arm64 macOS it then goes to the Accelerate `?trtri_`
  from `accel.trtriFrom` while routing is on. `trti2` has no check, as in the reference.
- **`lauum`, `lauu2`** (`triangular.zig`): `lauum_U_single.c` and `lauum_L_single.c`, blocks of
  `GEMM_Q` or a quarter of `n` up to `4 * GEMM_Q`, `lauu2` up to `dtb_entries`; each block adds
  the `herk` (`syrk`) of its off-diagonal part into the part already made, multiplies that part by
  its diagonal block (`trmm`), then recurses, which upstream fuses per column block.
  `lauu2_[UL].c` and `zlauu2_[UL].c` run in upstream order (`scal`, then `dot` and `gemv`), not
  the reference order (`dot` and `gemv` with `beta`): inside `lauum` on the kernels of the core,
  f32 when it is one leaf of a larger `lauum`, and the public `lauu2`, as loops (measured,
  [#722](https://github.com/randyos-org/rstd/issues/722), [#1446](https://github.com/randyos-org/rstd/issues/1446)). Threaded, the same blocks, not the halves of `lauum_[UL]_parallel.c`, which took 0.72 to 1.45 times the time on one thread and 0.96 to 1.88 on 16 ([#1357](https://github.com/randyos-org/rstd/issues/1357)); one thread below 64, as `lauum.c`.
  Each `herk` and `trmm` takes at most the workers its public entry point would, where upstream gives each the whole count (measured, [#841](https://github.com/randyos-org/rstd/issues/841)); the bits never depend on the workers.
- **`trtrs`** (`triangular.zig`): `trtrs_single.c` and `ztrtrs_single.c`, `trsm` through the
  driver, `trsv` for one right-hand side; `trtrs_parallel.c` is that `trsm` on threads. It
  takes `trans` `r`, as upstream does, and checks its arguments in the reference order
  (upstream reports `diag` first, [#240](https://github.com/randyos-org/rstd/issues/240)). A zero on the diagonal is `error.Singular`
  before `B` is touched, even with no right-hand side, as the reference.
- **`potrs`** (`cholesky.zig`): `xPOTRS`, which OpenBLAS takes from the reference too
  (`exports/gensymbol.pl:501` lists it with the netlib objects): two
  `trsm`s on the factor, through the drivers.
- **`getrf`** (`lu.zig`): `getrf_single.c`, the recursive blocked factor: blocks of half the
  columns rounded up to `unroll_n`, at most `GEMM_Q`, each factored recursively, then the
  interchanges of the block (`laswp`), `trsm` on its rows and `gemm` on the rest through the level-3
  drivers, which upstream fuses per `GEMM_R` columns; later interchanges reach the columns of
  each block last. While that block is at most `2 * unroll_n` wide (`min(m, n)` up to about
  `4 * unroll_n`; `unroll_n` on POWER8: `lapack/getrf/getrf_single.c:76-88`) it is
  `getf2_k.c` and `zgetf2_k.c`, left-looking,
  on the `dot`, `gemv` and `iamax` of the core, f32 as loops but for `iamax` ([#1449](https://github.com/randyos-org/rstd/issues/1449)), so the pivot is the first NaN, else the first largest
  `|re| + |im|`. Two departures, both the reference `xGETRF2`: a nonzero pivot below the
  safe minimum (denormal, or NaN) is swapped in and divided by, where upstream `getf2`
  records the swap in `ipiv` but neither swaps nor scales ([#238](https://github.com/randyos-org/rstd/issues/238)); and the complex test
  is on `|p|`, where upstream tests each part. The column of a normal pivot is scaled by its
  reciprocal, as both do. `laswp_ncopy` and `neg_tcopy` stay unused ([Extensions](#extensions)).
- **`getrf` threaded** (`lu.zig`, `getrf_parallel.c`): the lookahead. The first block is
  factored recursively; then for each block every worker first updates the
  columns of the next block (rounded up to whole `unroll_n` panels, in chunks at panel edges;
  [#908](https://github.com/randyos-org/rstd/issues/908)), and the caller factors that
  block with its share of the workers by multiply-adds (`panelCrew`, a nested lookahead; [#888](https://github.com/randyos-org/rstd/issues/888)), while the other workers
  update the rest in chunks cut at panel edges (`inner_basic_thread`), each on packing space
  allocated before the tasks start (`threading.team`). With no columns past the next block, as
  at the last block of each level, every worker updates in chunks, one per `team_grain` of
  the update, and the next block recurses after them ([#839](https://github.com/randyos-org/rstd/issues/839)),
  where the caller alone did both. Upstream sizes its blocks by its thread count (`FORMULA1`,
  `FORMULA2`, `:527`), which would change the bits; here they are
  those of `getrf_single.c`, and every column gets the serial kernel calls, so the factors are the
  serial ones. The closing interchanges, threaded upstream, are serial.
- **`getrs`** (`lu.zig`): `getrs_single.c` and `zgetrs_single.c`, which are `xGETRS`: the
  interchanges, then `trsm` with `L` and with `U` through the drivers, or for `op(A)`
  transposed the solves first and the interchanges backward; one real right-hand side takes
  `trsv` on the vtable kernels, as `getrs_single.c:47` does. It takes `trans` `r`, as
  `interface/lapack/zgetrs.c:96` does, and checks that every pivot is a row of `B` (`error.PivotOutOfRange`), as
  the rstd `laswp` does; the reference checks none. Threaded, its `trsm`s split the columns, as
  `getrs_parallel.c` gives each thread a column block.
- **`gesv`** (`lu.zig`, `interface/lapack/gesv.c`): `getrf`, then `getrs` unless `U` is
  singular, as `xGESV`, both on the thread rule of `gesv`.
- **The faer routines**: faer v0.24.4 (MIT,
  <https://codeberg.org/sarah-quinones/faer>, tag `faer-v0.24.4`), behind the Reference-LAPACK
  interfaces. Each file
  ports one faer source and names it: `ops.zig` (a column-major `Mat` view and element
  arithmetic), `blas_calls.zig` (the BLAS calls that replace the faer `matmul` and triangular
  kernels: level 3 through the drivers on the worker rule of the interface, level 1 and 2 through
  the public routines), `householder.zig` (`householder.rs` and `jacobi.rs`: reflections, their block
  factors `T = diag(tau) + striu(Vᴴ V)` and block application, real Givens rotations),
  `qr.zig` (`qr/no_pivoting/factor.rs`, the faer staircase QR, with `geqrf`, `orgqr`,
  `ormqr`), `qr_solve.zig` (`qr/no_pivoting/solve.rs`, with `gels`), `bidiag.zig`
  (`svd/bidiag.rs`), `bidiag_svd.zig` with `bdsqr.zig`, `bidiag_secular.zig` and `bidiag_deflate.zig` (`svd/bidiag_svd.rs`: QR iteration, divide and
  conquer, and the secular root finder the eigensolver shares), `svd.zig` (`svd/mod.rs`, with
  `gesvd` and `gesdd`), `tridiag.zig` (`evd/tridiag.rs`; the values alone take `sytrd.zig`, the blocked Reference-LAPACK
  `dsytrd.f`, `zhetrd.f`), `tridiag_evd.zig`
  (`evd/tridiag_evd.rs`), `hessenberg.zig` (`evd/hessenberg.rs`), `real_schur.zig` and
  `complex_schur.zig` (`evd/schur/`), `balance.zig` (the Reference-LAPACK `dgebal.f`,
  `dgebak.f`, which faer lacks), `trevc.zig` (the Reference-LAPACK `dtrevc3.f`, `ztrevc3.f`
  and `dlaln2.f`, whose scaling faer lacks), and `evd.zig` (`evd/mod.rs`, with `syevd`,
  `syev` and `geev`). The `rayon` parallelism of faer becomes that of rstd: the fused bidiagonalization pass
  splits by column chunks (independent columns, so the same bits at any worker count), each
  column in `@Vector`s with the four partial sums of faer (`bidiag_fused.zig`, T247); the
  fused tridiagonalization and Hessenberg passes, whose threads each sum a partial
  product, run in chunks of columns that the thread rules of `symv` and `gemv` fix by size alone,
  the row sums of each chunk into a partial vector folded in chunk order (T251), so no sum depends
  on the worker count;
  the products thread inside the BLAS; and the two halves of divide and conquer run in turn, as
  the rstd threading splits flat ranges, not task trees.
- **`gesvd`, `gesdd`** (`svd.zig`): the arguments of `dgesvd.f` and `dgesdd.f`, jobs (`Job`:
  `a`, `s`, `o`, `n`; both `o` is `ConflictingJobs`), scaling of `A` into `[SMLNUM, BIGNUM]` (`dlascl.f`),
  over the faer SVD: QR first past an aspect ratio of `11 / 6`, then bidiagonalization, then the
  SVD of the bidiagonal by QR iteration (`gesvd`, as the reference `xBDSQR`) or divide and conquer
  from 128 up (`gesdd`, as its `xBDSDC`). No `WORK` arguments: the allocator gives workspace.
  Failure is an error: `NoConvergence` for the reference `INFO > 0` and for an infinite
  `A`, or a NaN for `gesvd`, since faer refuses a bidiagonal that is not finite; `gesdd`
  returns `NanInA` for a NaN, the reference `INFO = -4` (`dgesdd.f:595`). `gesvd` writes
  that `INFO`, the count of superdiagonals QR iteration left nonzero (as in `xBDSQR`), to an
  optional `unconverged: ?*usize`, its last argument, as the Zig diagnostics arguments do; faer does not keep
  it, so `svd.zig` counts them from the bidiagonal it gives up on (`min(m, n) - 1` for an
  infinity or NaN). `S`, `U` and `Vᴴ` are then undefined: the unconverged
  bidiagonal of the reference in `S` and `WORK` has nowhere to go. Four fixes to faer, each an issue ([#250](https://github.com/randyos-org/rstd/issues/250), [#252](https://github.com/randyos-org/rstd/issues/252), [#253](https://github.com/randyos-org/rstd/issues/253), [#255](https://github.com/randyos-org/rstd/issues/255)): its
  secular solver can stop far from a root next to a pole, here bisected; reciprocals of
  denormal norms overflow, here divided by; in a zero subproblem, two rows of `U` lack the
  last 1 of the identity; and its tall path leaves the top right block of `U` as found, here zeroed.
- **ReLAPACK** (`relapack.zig`; the recursive algorithms of Elmar Peise, MIT, from the OpenBLAS
  `relapack/src/` at the same pin): each routine halves its problem by `split` (`?REC_SPLIT`, a
  64-byte cache line of elements) down to `CROSSOVER` (24), joining the halves with the level-3
  drivers on the worker rules of the interface, so the bits are the same at any worker count.
  `getrf` (and the factorization in `gesv`) is that of ReLAPACK by default, ahead of that of OpenBLAS on one
  thread on Zen 3, Zen 5 and the M6 ([#1297](https://github.com/randyos-org/rstd/issues/1297)); `potrf`, `trtri` and `lauum` replace
  those of OpenBLAS only under `-Drelapack` (`lapack/algorithms.zig`, the
  `lapack_options` of `build/blaskern.zig`), as the OpenBLAS `BUILD_RELAPACK` with `RELAPACK_REPLACE`. ReLAPACK serves `sygst`, `hegst`, `pbtrf`,
  `trsyl` and `tgsyl` by default; their unblocked kernels are those of Reference-LAPACK (`xSYGS2`,
  `xHEGS2`, `xPBTF2`, `xTRSYL` with `xLALN2` and `xLASY2`, `xTGSY2` with `xGETC2`, `xGESC2`
  and `xLATDF`, whose `xGECON` is `lacn2.zig` over `latrs.zig`), since faer has none in
  the LAPACK storage. Where ReLAPACK is wrong
  ([#242](https://github.com/randyos-org/rstd/issues/242), [#243](https://github.com/randyos-org/rstd/issues/243), [#244](https://github.com/randyos-org/rstd/issues/244)), the reference wins: `sytrf`, `hetrf`
  and their `_rook` forms run the blocked reference `xSYTRF` loop over the ReLAPACK `rec2`
  panels (`indefinite_panel.zig`); `gbtrf` is `xGBTF2`; the transposed updates of `tgsyl` read `F` and
  `E` at their own leading dimensions, and its `dif` counts the block pairs of every base case.
  `tgsyl` takes `trans` `t` (real) or `c` (complex) only, as `dtgsyl.f` and `ztgsyl.f` do, and solves nothing for an empty `m` or `n`, which they refuse; `dif` is the estimate of `Dif[(A, D), (B, E)]` that `ijob` picks (1 and 3
  by look-ahead, 2 and 4 by the null vectors of `xGECON`), null for `ijob` 0 or `trans`. Both return their `scale` with `perturbed` for close or common eigenvalues (the reference `INFO > 0`, [Z17](https://github.com/randyos-org/rstd/issues/318)): the solve completes either way, so by the rule of Z12 it is a result, not an error; `isgn` (1 or -1) and `ijob` (0 to 4) keep the reference numbers.
- **`geqrf`, `orgqr`, `ormqr`** (`qr.zig`; `ungqr`, `unmqr` the same functions):
  the arguments and `xerbla` order of `dgeqrf.f`, `dorgqr.f` and `dormqr.f` over the faer
  staircase QR. `tau` is that of LAPACK (`H = I - tau v vᴴ`), the reciprocal of that in faer, so an
  identity reflection is `tau = 0` with its `v` zeroed. Two departures, both from faer: the
  diagonal of a complex `R` is not made real (`tau` is real instead), and a column within
  `16 (m - j) eps` of the span of those before it takes no reflection (`Q R = A` holds to that
  tolerance). `orgqr` and `ormqr` rebuild the block factors from `V` and `1 / tau`, so the
  complex `tau` of the reference works too; `ormqr` takes `trans` `t` and `c` alike for real
  (complex: `c` only, as `zunmqr`). A fix to faer ([#256](https://github.com/randyos-org/rstd/issues/256)): its staircase
  skips a column whose norm is NaN, here reflected, so NaN propagates as in the reference.
- **`gels`** (`qr_solve.zig`): the arguments of `dgels.f`, scaling of `A` and `B`, its four
  cases and where the answer and the residual land, over the faer `solve_lstsq_in_place`
  (`Qᴴ B`, then `trtrs`). The reference factors a wide `A` as `L Q` (`xGELQF`); faer has no
  LQ, so `Aᴴ = Q R`, written back conjugate transposed, which is the `xGELQF` layout. A zero on
  the diagonal of the factor is `error.Singular` with its index in `pivot`, the reference
  `INFO > 0`.
- **`syevd`, `heevd`, `syev`, `heev`** (`evd.zig`): the arguments and scaling of `dsyevd.f` and `dsyev.f`
  into `[sqrt(SMLNUM), sqrt(BIGNUM)]`, over the faer
  `self_adjoint_evd`: tridiagonalize, take the real tridiagonal (the phases of a complex subdiagonal
  moved into the vectors), decompose it by divide and conquer from the LAPACK `SMLSIZ` (25) up, not the 128 of faer
  ([#1118](https://github.com/randyos-org/rstd/issues/1118); `syevd`, as the reference `xSTEDC`) or by QR iteration (`syev`, as `xSTEQR`), apply the reflections.
  Values alone, in both drivers, come from `xSTERF` (`sterf.zig`, [#1354](https://github.com/randyos-org/rstd/issues/1354)), as in `dsyevd.f`,
  but in single precision from `evd.stebrFrom` (512) up, where the Reference-LAPACK `xSTEBR` (`stebr.zig`, T186,
  [#508](https://github.com/randyos-org/rstd/issues/508); [#1383](https://github.com/randyos-org/rstd/issues/1383)) is faster: a divide and conquer that carries only the first and last rows
  of the eigenvectors of each block, over the `xLAED4` secular solver (`laed4.zig`). `NoConvergence`
  also for a NaN or infinity in `A`, which the faer solvers cannot take; with `jobz` `n`, `A`
  is left as it was.
- **`geev`** (`evd.zig`): the `dgeev.f` arguments, NaN check
  (`NanInA`, the reference `INFO = -4`), scaling and normalization (unit 2-norm, largest
  entry real; a real pair turned by `DLARTG`), over the faer `evd_real` and `evd_cplx`:
  Hessenberg reduction, Schur form by `lahqr` (the `xLAHQR` double-shift and single-shift QR),
  then the right and left eigenvectors of the triangular factor times the Schur vectors. Two
  parts come from Reference-LAPACK, which faer lacks: balancing, that of `dgebal.f` and
  `dgebak.f` (job `B`, `balance.zig`; the faer solvers then run over the whole balanced
  matrix), and the eigenvectors, those of `xTREVC3` (`trevc.zig`, `HOWMNY = 'A'`, then one
  `gemm` by the Schur vectors as its blocked back-transform), since the faer back substitution
  (`evd_from_real_schur_imp`) does not scale against overflow: each solve step (`xLALN2`, or
  `xLATRS` for complex) scales the vector down where it would overflow. `NoConvergence` from
  the QR iteration is the reference `INFO = i > 0`, written to an optional
  `unconverged: ?*usize`, the last argument (`n` for an infinity in `A`): `w[i..n]` hold the
  eigenvalues that converged, scaled back, and no vectors are computed, as `dgeev.f`
  documents. Fixes to faer ([issues labeled `upstream: faer`](https://github.com/randyos-org/rstd/issues?q=is%3Aissue+label%3A%22upstream%3A+faer%22)): the complex `rotg` returns `r = 1` for
  a zero second entry, here `p`; the reciprocals of denormals in the tridiagonal QR and
  `self_adjoint_evd` overflow, here divided by. The faer multishift QR with
  aggressive early deflation (`multishift_qr`: `schur_multishift.zig` over `schur_sweep.zig`
  and `schur_deflate.zig`, one generic form for real and complex,
  [T284](https://github.com/randyos-org/rstd/issues/927) to
  [T287](https://github.com/randyos-org/rstd/issues/930)) runs `geev` and `gees` from
  n = 150 (100 complex), where it passed `lahqr` on the Intel Mac (75 in faer is the `lahqr` cutoff
  of the driver itself); `hseqr`, which takes no allocator for the `gemm`s of the sweeps, keeps `lahqr`.
- **Reference-LAPACK itself** (T115; 3.12.0 as OpenBLAS ships it in `lapack-netlib/SRC/`, the
  fallback where neither faer nor libflame has a method of its own): `lange` with Blue's `xLASSQ`
  and `gecon` with `xLACN2` (its reverse communication a callback) and `xLATRS` (`norm.zig`, `gecon.zig`, `lacn2.zig`, `latrs.zig`);
  `gebal` and `gebak`, every job (`balance.zig`, which `geev` calls with job `B`). Since [Z18](https://github.com/randyos-org/rstd/issues/319) `gecon` returns `rcond` (a negative, NaN or infinite `anorm` is `NormOutOfRange`), `lassq`, `rscl` and `larfg` take strided views (the `x` of `larfg` the `n - 1` tail of the reference; `rscl` and `larfg` scale and sum in memory order, as `asum`), `latrs` and `lacn2` slices, and `laset` refuses a reversed `uplo`; `trexc` and `trsen` (`schur.zig`: `xLAEXC`
  with `xLASY2`, `xLARFG`, `xLARFX`, `xLANV2`, `xLARTG`; the solves of `trsen` are the ReLAPACK `trsyl`);
  `gelsy` (`lsq.zig`: `xLAIC1`, and `xTZRZF`, `xORMRZ` by their unblocked `xLATRZ`, `xORMR3`) over
  the faer pivoted QR (`qr_pivot.zig`, `geqp3`, which recomputes every norm where the
  reference `xLAQPS` downdates them). Real and complex share one loop where the `d` and `z`
  sources differ only in a few steps, which the code marks. The faer `schur_swap` and `schur_move`
  are crate-internal translations of `dlaexc.f` and `dtrexc.f`, so `trexc` is the reference
  either way.
- **The routines of the matlab port** (T123): `getri` from the faer LU inverse (`lu.zig`: `trtri` on
  `U` and `L`, `U⁻¹ L⁻¹` by `trmm`, the columns swapped back); `gehrd` and `orghr`/`unghr`
  (`hessenberg.zig`) over the faer reduction with the LAPACK `tau` (the reciprocal of the faer one) and
  block, `Q` applied to the other rows and columns of the block, `orghr` by the shift of `dorghr.f`
  over `orgqr`; `hseqr` (`evd.zig`) over the `lahqr`s; `trevc3` (`trevc.zig`) over the `xTREVC3`
  solves, back-transformed or selected; `gees` (`evd.zig`) as `dgees.f` and `zgees.f`: the scale,
  `gebal` job `P`, `gehrd`, `orghr`, `hseqr`, `trsen` to sort, `gebak`; `laset` and
  `lapy2` (`auxiliary.zig`).
- **`gelqf`, `orglq`, `ormlq`** (`lq.zig`): the libflame `FLA_LQ_UT` method, the only LQ of its
  own: Householder blocks with the UT transform, which the faer `householder.zig` already
  implements, run on `Aᴴ` (LQ of `A` is QR of `Aᴴ`), with the reference storage (`conj(v)` in
  each row, `tau` its own). No libflame code is ported. As in the faer `geqrf`, the diagonal of a complex `L`
  stays complex (`tau` is real instead).
- **`gerqf`, `orgrq`, `ormrq`** (`rq.zig`): `gelqf`, `orglq` and `ormlq` on `J A J`, `J` the reversal: `J A J = (J R J)(J Q J)` is an LQ, and its reflections and `tau`s, reversed, are those of the reference (`dgerqf.f`).
- **`ggqrf`, `ggrqf`** (`gqr.zig`): `dggqrf.f` and `dggrqf.f` over them: `geqrf`, `ormqr`, `gerqf`, or `gerqf`, `ormrq`, `geqrf`.
- **`geequ`, `laqge`** (`equilibrate.zig`): `dgeequ.f` and `dlaqge.f`; a zero row or column is an error of `geequ` (the reference `INFO > 0`), `laqge` returns the `Equilibration` it applied (`EQUED`).
- **`gesvx`** (`gesvx.zig`): `dgesvx.f` over the rstd `geequ`, `laqge`, `getrf`, `gecon`, `getrs` and `gerfs`; its `LuSolveReport` carries `RCOND`, `RPVGRW` and the reference `INFO > 0` (the first zero pivot, or `rcond` below `eps`) as fields, not errors, as `getrf` returns its zero pivot.
- **`stebz`** (`stebz.zig`, `laebz.zig`): `dstebz.f` over the scalar loop of `dlaebz.f` (`ILAENV(1, 'DSTEBZ')` is 1, so the vectorized one never runs); 0-based `iblock` and `isplit` (one past each block), the reference `INFO` 1 to 3 as flags of `BisectedEigenvalues` and `INFO = 4` as `IntervalTooSmall`.
- **`stein`** (`stein.zig`, `lagtf.zig`, `laruv.zig`): `dstein.f` and `zstein.f` over `dlagtf.f`, `dlagts.f` with `JOB = -1` and the uniform draws of `dlarnv.f` from the `dlaruv.f` generator (its multiplier table copied), so each iteration starts where that of the reference does; the count of unconverged columns is the result, their 0-based indices in `ifail`.
- **`ormtr`, `unmtr`** (`ormtr.zig`): `dormtr.f` over `ormqr` (lower) and `ormql` (upper), the latter `ormqr` on the reflections of `J A J`, `tau` reversed and `C` reversed along the side (`ql.zig`), with the reversal shared with `rq.zig` (`reversal.zig`).
- **`syevx`, `heevx`** (`syevx.zig`): `dsyevx.f` over `sytrd`, `stebz`, `stein` and `ormtr`, with its scaling (`ISCALE`); every eigenvalue with `abstol <= 0` by the QR algorithm (`DSTERF`, `DSTEQR` in the reference), `Q` applied by `ormtr` rather than formed by `DORGTR`; the reference `INFO > 0` as fields of `SelectedEigenpairs`; `ifail` follows the sorted columns, where `dsyevx.f` swaps its entries as if they were per column.
- **`gglse`, `ggglm`** (`gls.zig`): `dgglse.f` and `dggglm.f` over `ggrqf` and `ggqrf`, with the 3.12.0 scaling of `A`, `B` and the right-hand sides by powers of two into `[smlnum, bignum)`; each rank deficiency (the reference `INFO` 1 and 2) is its own error.
- **Not positive definite:** `potrf`, `potf2` and `pbtrf` return `error.NotPositiveDefinite`
  without the order of the failing minor (user, 2026-11-16,
  [Z13](https://github.com/randyos-org/rstd/issues/314)): unlike `getrf`, they stop with half a
  factor, so by the rule of Z12 it is an error. `A` then holds the columns of the factor before the failed
  pivot and that pivot on the diagonal, as both upstreams leave it. `cholesky.potrfChecked`,
  outside the public names, returns the index of the pivot for the `chol` of the matlab port (the MATLAB
  `p`).
- **Singular:** `getrf` and `gbtrf` complete the factorization, as both upstreams do, and return
  the `i` of the first zero `U(i, i)` (0-based), or null: a singular `U` is a result, not an error
  (user, 2026-11-15, [Z12](https://github.com/randyos-org/rstd/issues/313)). A NaN pivot is not
  zero, as in the reference `INFO`: its column fills with NaN. `gesv`, `getri`, `trtri` and
  `trtrs`, which cannot divide by the zero, return `error.Singular` without its index; `getrf`
  run first gives it. `potri` returns `error.Singular` the same way, and `sytrf`, `hetrf` and
  their rook forms the first row of the first zero block of `D` (0-based), or null, as `getrf`
  (Z13). Their pivots are `Pivot`s: a 0-based row and whether it is in a 1 x 1 or a 2 x 2 block,
  packed in a `usize`, where LAPACK signs a 1-based index.
- **Indices and results of eigenvalue routines** ([Z15](https://github.com/randyos-org/rstd/issues/316)): the reference `ilo..ihi` is a 0-based `lo..hi`, `hi` past the end, which `gebal` returns as a `BalancedRange` and `gebak`, `gehrd`, `orghr` and `hseqr` take (an empty block, `lo == hi`, is allowed); the `scale` of `gebal` holds 0-based rows, and `gebak` returns `error.PivotOutOfRange` for one past the rows of `V`. The `ifst` and `ilst` of `trexc` are 0-based and stay in-out pointers, as the reference moves both. The single results come back: `gees` returns `sdim`, `trevc3` its columns used, `trsen` a `ReorderedSchur` (`selected`, with `eigenvalue_condition` and `subspace_separation` as `job` asks, else null). `unconverged` stays an optional pointer, written only on `error.NoConvergence`. A NaN in `A` is `error.NanInA`. `gebal`, `gebak` and `trexc` take no allocator, as they never allocate.
- **`laed3`:** the OpenBLAS one (`lapack/laed3/`) serves only the reference `xSTEDC`, which
  rstd does not port: the merge in `syevd` is that of faer (`tridiag_evd.zig`), whose `z` from the roots
  takes `sqrt(|prod|)` where `xLAED3` takes `sqrt(-W)` (NaN for a spuriously positive `W`,
  which OpenBLAS commit 71f22601 clamps to 0). `test/test_laed3_nan.c` is ported against `syevd`
  (`evd.zig`), at its `n = 8`, through divide and conquer at thresholds 4 and 8, and at
  `n = 200`. The reference routines `dsyevd` reaches that faer has no counterpart for:
  `xSTERF` (root-free QR for values alone; faer runs its QR iteration without vectors, and
  `stebr.zig` takes it for the blocks of `xSTERF`) and `xLAMC3` (an addition forced through memory
  against extended registers). `xLAMRG` is ported for `stebr.zig` (`auxiliary.zig`), where
  faer merges inline. The `xLAED9_BR` of `xSTEBR` itself keeps the `sqrt(-W)` of `xLAED3`.
- **Implementation notes.** The one body of `sytrf` (`indefinite.zig`) runs the upper triangle as the lower algorithm on the matrix read backwards, which mirrors the upper loops of the reference and its pivot ties; its `i?amax` takes the first NaN, else the first largest `|re| + |im|`; the `W` columns of the panel come from the BLAS `gemv`, on the stored matrix in its order either way, as the reference `xGEMV` calls ([#899](https://github.com/randyos-org/rstd/issues/899)), and its other level-2 loops keep the order of the reference BLAS. `geqp3` (`qr_pivot.zig`) scales `A` by its largest column norm and leaves a zero matrix as is, where faer scales it by an infinite reciprocal; its norms are the rstd `nrm2`, whose unscaled sum at an extended type reads a matrix near underflow as zero. The exceptional shift of the complex `lahqr` is that of faer, the eigenvalue of a 2 x 2 from the trailing subdiagonal, where `zlahqr.f` takes `0.75 |h(i, i-1)| + h(i, i)`. Complex division is Smith's (`ops.div`, `util.cdiv`) wherever the reference takes `ZLADIV` or `DLADIV`.
- **Sources.** [`sources.md`](../kernels/lapack/sources.md) lists, per routine, the candidates (OpenBLAS,
  ReLAPACK, faer, libflame, AOCL-libFLAME), which implement it, the choice and its evidence.

### Planned: the public `rstd.math.linalg` layer

Decided, being built (M8 to M16; settled in the M5 review with the user, 2026-10-30, of the M3
proposal): the MATLAB-like layer above the BLAS and LAPACK (Settled decisions: `rstd.math.linalg`
is the public API). M4 raised the inline limit to 12 ([#79](https://github.com/randyos-org/rstd/issues/79)); the S1 results for SPIR-V are in
`src/rgl/shaders/lib/readme.md`.

**Reopened (user, 2026-10-31) and settled in M7 (2026-11-01):** this toolchain has `@Matrix`,
so `StaticMat` computes through it where the compiler has it, with a fallback of the same API
and bits for compilers without it (Zig 0.17, stock 0.18): decisions 13 to 17. The names are
`Mat` and `StaticMat`, alongside `Vec` (decision 12).

#### Its types

Two matrix types, by when the shape is known; both column-major and packed (`ld = rows`), as the
BLAS, LAPACK and MATLAB (decision 1).

| Type | Definition | Memory |
| --- | --- | --- |
| `Vec(N, T)` | `@Vector(N, T)`, real `T` | a value; `+ - * /`, `@splat`, `@reduce` and indexing keep working |
| `StaticMat(R, C, T)` | `struct { data: [C][R]T }`, `R` rows, `C` columns, `data[j]` column `j`; operations load it into `@Matrix` or `[C]@Vector(R, T)` and store back (decision 14) | a value: on the stack, in a global, or on the heap through `allocator.create`, as the caller picks |
| `Mat(T)` | `struct { data: []T, rows, cols }` | owned heap storage, unmanaged as `std.ArrayList`: `init(allocator, rows, cols)`, `deinit(allocator)`, no stored allocator |
| `View(T)`, `ConstView(T)` | `data`, `rows`, `cols`, `ld` | borrowed: `init(slice, rows, cols, ld)` checks the slice covers it; `sub`, `col` |
| aliases | `V2f32` to `V4f64`; `M2f32` to `M4f64` (square `StaticMat`) | |

`T` is any float type or its `std.math.Complex` (interleaved), for `StaticMat` and `Mat`
alike (decision 8); `Vec` is real only, since `@Vector` cannot hold a struct, so a complex
fixed-size vector is `[N]Complex(T)`. The pair follows the std `StaticBitSet`/`DynamicBitSet`.

- **Shape errors.** `StaticMat`: compile errors. `Mat` and views: `error.DimensionMismatch`.
- **Views.** `StaticMat` and `Mat` both give `view()`/`constView()`, and the core of every
  operation takes views, so any mix works (section 4).
- **Shaderlib.** `Vec2` to `Vec4` stay aliases of `V2f32` to `V4f32`; `Mat2` to `Mat4` become
  `StaticMat(N, N, f32)`. Packed, the columns of a `mat3` are 12 bytes where std140 and std430 want
  16, so a `mat3` uniform is repacked on upload. `OpTypeMatrix` comes through `@Matrix` on this
  toolchain (decision 17).
- **Z6** revisits the layout (`@Vector` columns, cache lines) once the code is Zig-idiomatic.

#### Names

`src/math/linalg/vector/__root__.zig` holds the vector forms and `src/math/linalg/matrix/__root__.zig` the matrix ones
(`outer` too), free functions over `anytype` inferring `N`, `R`, `C` and `T`; MATLAB names where
natural, re-exported by shaderlib under GLSL names.

##### Vectors

| Name | Meaning | MATLAB / GLSL | SPIR-V |
| --- | --- | --- | --- |
| `splat(V, x)`, `zero(V)` | every element `x`, or 0 | `repmat` / `vec3(x)` | `OpCompositeConstruct` |
| `dot(a, b)` | `Σ conj(a[i]) b[i]` (`aᴴ b` for complex, as MATLAB) | `dot` / `dot` | `OpDot` |
| `dot2(v)` | `dot(v, v)` | | `OpDot` |
| `length(v)` | the 2-norm, overflow- and underflow-safe | `norm` / `length` | `Length` |
| `distance(a, b)` | `length(b - a)` | `norm(b - a)` / `distance` | `Distance` |
| `norm(v)` | `v / length(v)`; `error{ZeroVector}` for 0 (decision 4) | / `normalize` | `Normalize`, a zero test |
| `cross(a, b)` | 3D cross product | `cross` / `cross` | `Cross` |
| `cross2(a, b)` | 2D perp-dot, a scalar | | none |
| `outer(a, b)` | `a bᴴ`, a `StaticMat` | `a * b'` / `outerProduct` | `OpOuterProduct` (†) |
| `mix(a, b, t)` | `a (1 - t) + b t` | / `mix` | `FMix` |
| `mulAdd(T, a, b, c)` | `a b + c`, fused per policy | / `fma` | `Fma` |
| `sum(v)`, `prod(v)` | reductions | `sum`, `prod` | adds, multiplies |
| `max(v)`, `min(v)` | reductions; first NaN wins | `max`, `min` | `FMax`/`FMin` chain |

`norm` means normalize, not the MATLAB 2-norm (that is `length`); its doc comment says so. A
fallback is up to the caller: `lv.norm(v) catch fallback`. Shaderlib keeps the GLSL `normalize`, NaN for
0, for shaders.

##### Matrices

| Name | Meaning | MATLAB / GLSL | SPIR-V |
| --- | --- | --- | --- |
| `identity(M)`, `fromCols`, `fromRows`, `row(m, i)`, `col(m, j)` | construction, access | `eye` / `mat3(1)` | |
| `transpose(m)`, `ctranspose(m)` | `mᵀ`, `mᴴ` | `m.'`, `m'` / `transpose` | `OpTranspose` (†) |
| `mul(a, b)` | matrix by matrix, matrix by vector, vector (as a row) by matrix | `a * b` / `a * b` | `OpMatrixTimesMatrix`, `OpMatrixTimesVector`, `OpVectorTimesMatrix` (†) |
| `scale(m, s)`, `add(a, b)`, `sub(a, b)` | per element | `s * m`, `a + b` | `OpMatrixTimesScalar` (†), `OpFAdd` per column |
| `trace(m)` | `Σ m[i][i]` | `trace` | none |
| `det(m)` | determinant | `det` / `determinant` | `Determinant` (†) |
| `inv(m)` | `error{Singular}!StaticMat`, also under SPIR-V (decision 9) | `inv` / `inverse` | `MatrixInverse` (†), a determinant test |
| `solve(a, b)` | `a \ b`, `error{Singular}` | `mldivide` | none |

(†) Needs `OpTypeMatrix`: `@Matrix` on this toolchain, column code on stock Zig (decision 17).

- **`...Into` forms.** Each value-returning form has one writing caller storage
  (`lv.mulInto(&out, a, b)`); past the inline limit (section 3) only these exist, and they take
  `allocator` and `io` as the forms of the dynamic layer do.
- **Renames.** `cross3` becomes `cross` (the shaderlib alias already is); the current `norm(v, fallback)`
  becomes `norm(v)` with the error, so an old call fails to compile rather than changing meaning.
- **The shaderlib GLSL names:** `inverse = inv`, `determinant = det`, `outerProduct = outer`,
  `matrixCompMult` (element-wise per column), `normalize` (its own, NaN for 0), plus the ones it
  already has.

#### Dispatch

By size alone, never by type (decision 2): the same numbers take the same path, and give the same
bits, whether a `StaticMat` or a `Mat` holds them.

1. **SPIR-V:** the native instruction where one exists (table below), else inline code.
2. **CPU, every dimension at or below the inline limit `L` (12):** inline `@Vector` code, blocked
   internally (a 6x6 as 3x3 blocks, register-sized tiles); no allocator, no `Io`, no BLAS call. A
   `StaticMat` picks it at comptime; a `Mat` by a run-time test of its shape, into inline
   kernels with the same operation order, so a run-time 3x3 skips the BLAS overhead too.
3. **CPU, above `L`:** the BLAS and LAPACK routines, with their workspace and threading, so the
   call takes `allocator` and `io`: for a `StaticMat`, only the `...Into` forms (a
   value-returning call past `L` is a compile error naming its `...Into` form). The bits are those of the
   selected core.

Element-wise operations (`+`, `mix`, `mulAdd`, `splat`, `cross`, `outer`, `transpose`, `scale`,
`add`) are inline at every size: a BLAS call would only store and reload the data.

- **The limit.** `L = 12` per dimension (M4, [#79](https://github.com/randyos-org/rstd/issues/79); 8 until 2026-11-18): the `inline` section of `blas_bench` put the inline forms ahead of the BLAS and LAPACK at every size from 4 to 12 on Zen 3, each op at least 1.26 times as fast at 12, with `det` and `solve` near parity from about 12 on. It covers the 6-DOF work (6x6) with room and keeps operands inside L1 (a 12x12 `f64` is 1152 bytes); a 4x4 `f64` product fits the 16 AVX2 vector registers, and past that the blocking takes over. Practice agrees: Eigen keeps fixed sizes inline "typically up to 4x4,
  sometimes up to 16x16"; the LIBXSMM small kernels reach `(M N K)^(1/3) <= 64`, which the rstd BLAS
  serves with its own small-matrix kernels (T119) behind the `...Into` forms.
- **Override.** A root declaration, read at comptime as `std_float_options` is (decision 3):

  ```zig
  pub const rstd_linalg_options: rstd.math.linalg.Options = .{ .inline_limit = 16 };
  ```

  At least 4, a compile error below, so that the shaderlib `Mat2` to `Mat4` stay inline.
- **A `StaticMat` past `L`.** In `linalg.matrix`, `mul`, `det`, `inv` and `solve` (and their
  `...Into` forms) are compile errors past `L` in any dimension, naming the `rstd.math.linalg` form
  (`mulInto`, `det`, `invInto`, `solveInto`), which takes the `StaticMat` by pointer and calls
  the BLAS and LAPACK; under SPIR-V there is no limit. `linalg.matrix.any_size` holds the same
  four without the check, for the `rstd.math.linalg` inline path and timing.

- **M4** times inline against the BLAS at 4 to 16 per operation and type on the M6 and Zen 3, to
  confirm `L` (or move it).
- **Tests** call each path directly (`mulOn(.inline_, ...)`, `.blas`) at every size 1 to 16
  against the wide reference, and check a run-time and a comptime shape give the same bits. Test
  builds build the inline kernels to 16 for it; other builds only to `L`.

##### Dispatch under SPIR-V

No BLAS and no limit; each operation is its native instruction, used as is.

| Operation | Instruction | How |
| --- | --- | --- |
| `dot`, `dot2` | `OpDot` | inline assembly |
| `length`, `norm`, `distance`, `cross`, `mix` | `Length`, `Normalize`, `Distance`, `Cross`, `FMix` | inline assembly, `OpExtInst` on `GLSL.std.450` (S1, `src/rgl/shaders/lib/readme.md`) |
| `mulAdd` | `Fma` | `@mulAdd` (the backend lowering) |
| `@sqrt`, `@abs`, `@min`/`@max` and the rest | GLSL.std.450 | already, through the backend |
| matrix operations (†) | `OpMatrixTimesVector` and the rest | the lowering of `@Matrix` itself, 2 to 4 by 2 to 4 (`tools/probe/spirv_matrix_probe.zig`); column code on stock Zig (`Σ cols[j] * splat(v[j])`) |
| `det`, `inv`, `outer` (†) | `Determinant`, `MatrixInverse`, `OpOuterProduct` | inline assembly on `@Matrix` operands, which it takes as a `"t"` type, never declaring `OpTypeMatrix` |

- `N` outside 2 to 4 is not an `OpTypeVector`, so those sizes take the inline code.
- `mulAdd`: `fma.zig` says unfused on SPIR-V; the Settled decision lists `Fma`,
  so `linalg.vector.mulAdd` takes `@mulAdd` there, and the CPU keeps the `fma.zig` policy.
- `inv` tests the determinant for 0 and returns `error.Singular`, as on the CPU.
- The S2 build test keeps each form native (`zig build shader-probes`).

#### Operations over views

##### Conventions

- `(allocator, io, ...)` where a function allocates (a result or workspace), `(io, ...)`
  otherwise; allocator first. No type stores an allocator.
- A new matrix comes back owned (`Mat(T)`), freed with `deinit(allocator)` on the same
  allocator; each such function has an `...Into` form that writes caller storage (a view, so a
  `StaticMat` too).
- Inputs are const; nothing is overwritten unless the name says `InPlace`.
- Exact, named error sets per function, plain names; `OutOfMemory` only where it allocates,
  `Canceled` from `io`. Shared names: `DimensionMismatch`, `NotSquare`, `SliceTooShort`,
  `Singular`, `NotPositiveDefinite`, `NoConvergence` (the LAPACK `INFO > 0` in SVD and eigen),
  `ZeroVector`.
- The LAPACK argument errors (`InvalidLda`) cannot arise, since `linalg` forms the arguments; one
  would be a bug, so it is `unreachable`.

##### Functions

Re-exported flat at `rstd.math.linalg` from `src/math/linalg/dense/` (`matrix/__root__.zig` holds the types; one file per family: reductions, products, inverse, factor, singular, eigen). Each takes
views (any mix of `StaticMat`, `Mat` and borrowed storage); errors listed are beyond
`OutOfMemory` and `Canceled`.

| Function | Result | Backed by | Errors |
| --- | --- | --- | --- |
| `dot(io, x, y)` | `T` (`xᴴ y` for complex) | `dot`, `dotc` | `DimensionMismatch` |
| `norm(io, x)`, `sum`, `max`, `min` | `norm` the 2-norm of a dynamic vector; scalars (`max`, `min` real only, 0 when empty) | `nrm2`, `sum` (complex: its real and imaginary parts apart), `extreme`; inline up to `L` | `DimensionMismatch` |
| `axpy(io, a, x, y)`, `scale(a, x)` | in place | `axpy`; `scale` inline at every size (Dispatch: element-wise), as `linalg.matrix.scale` | `DimensionMismatch` (`axpy`) |
| `mul(allocator, io, a, b)`, `mulInto(allocator, io, out, a, b)` | `Mat`, or into `out` | `gemm`; `gemv` for a vector; inline up to `L` | `DimensionMismatch` |
| `transpose`, `ctranspose` (and `...Into(io, out, a)`) | `Mat` | `omatcopy` | `DimensionMismatch` (`...Into`) |
| `solve(allocator, io, a, b)`, `solveInto(allocator, io, out, a, b)` | `Mat`: `A \ B` | square up to `L`, the columns of `B` too: the LU of `linalg.matrix.solve`; past it, triangular: `trtrs`; Hermitian with a positive real diagonal: `potrf`, `potrs`, LU if not positive definite; square: `gesv`; rectangular: `gelsy` (QR with column pivoting, as MATLAB; rank cut at `max(m, n) eps`) | `DimensionMismatch`, `Singular` (square) |
| `lu` | `Lu` (`factors`, `ipiv` 0-based, `l()`, `u()`, `zero_pivot: ?usize`) | `getrf` (its zero pivot is `zero_pivot`) | none; a singular matrix factors completely (decision 5) |
| `chol` | `Mat` (upper `R`, `A = Rᴴ R`) | `potrf` | `NotSquare`, `NotPositiveDefinite` |
| `qr(..., .economy or .full)` | `Qr` (`q`, `r`; `QrMode`) | `geqrf`, `orgqr` | |
| `svd(..., .values, .economy or .full)` | `Svd` (`s` nonincreasing; `u`, `v` null for `.values`; `SvdMode`); empty with `.full`: identities | values: `gesvd` (QR iteration, the `xBDSQR` accuracy on graded matrices, E4 of M1); with vectors: `gesdd` (divide and conquer), so the two may differ in the last bits | `NoConvergence` (also a NaN) |
| `eig(..., want_vectors)` | `Eig`: a union, `.hermitian` real values (nondecreasing) and orthonormal vectors, `.general` complex values (the pairs of a real `A` together, positive imaginary part first) and unit right vectors (decision 6); Hermitian by its values exactly, as the `solve` test | `syevd`, `heevd`, `geev` | `NotSquare`, `NoConvergence` (also a NaN) |
| `inv`, `invInto` | `Mat` | `linalg.matrix.inv` up to `L`; `getrf`, `getri` | `NotSquare`, `Singular`; `DimensionMismatch` (`invInto`) |
| `pinv(..., tol: ?F)` | `Mat`, `V Σ⁺ Uᴴ` over the values above `tol` | `svd` with `.economy`, `gemm`; default `tol` `max(m, n) eps(σ₁)`, as MATLAB | `NoConvergence` |
| `rank(..., tol: ?F)` | `usize`: the values above `tol` (default as `pinv`); 0 when empty | the `svd` values | `NoConvergence` |
| `det` | `T`; 0 when singular, 1 when empty | `linalg.matrix.det` up to `L`; the `getrf` pivots, renormalized by powers of 2 as the matlab port form by powers of 10 (E1 of M1), exact, so it overflows only with the result | `NotSquare` |
| `cond` | `σ₁ / σₖ`; infinite when `σₖ` is 0, 0 when empty, as MATLAB | the `svd` values | `NoConvergence` |
| `matrixNorm(..., .one, .inf, .fro or .two)` | `F`; 0 when empty (`MatrixNorm`) | `lange`; `.two` by the `gesvd` values | `NoConvergence` (`.two`) |

The `solve` structure tests read only the values, so the same input always takes the same route.
`solve` and `inv` return `error.Singular` with no partial result: a singular matrix has neither.
The 1980s port, `linalg.matlab`, is gone (M33, #337): its routines moved into this layer or were
rewritten by modern methods; the matlab88 source stays in `src/math/linalg/ref/matlab88/` for reference. `rstd.math.kernels.blas` and `rstd.math.kernels.lapack` stay public for tools, tests and experts (no longer re-exported by `rstd.math.linalg`, #615), the docs
pointing everyone else here (decision 7).

#### `rstd.simd`, removed

Step 1 moved its vector math to `linalg.vector` (`mix`, `mulAdd`, `V2f32` to `V4f64`, and the
splat and zero helpers as `splat`, `zero` or plain `@splat`) with every caller: the msdf
`math.zig` (`splatV2f64` became its `splat`) and the files using it, `font/sfnt/types.zig`,
the shaderlib `types.zig` (`splatVec` became `splat`), `math.zig`, `coords.zig`, `sdf.zig`,
`rgl.zig` and `probe.zig`, and `scalar.zig` in the matlab port. What was left had no caller but
the BLAS `axpy` (`vectorLen`, now `std.simd.suggestVectorLength` there), so the module is gone
(user, 2026-11-01): its width types, `reduce` and `mapReduce` (M2 made the reductions of the matlab port
BLAS calls). Nothing in RandyOS, rgui or zfls used it. Step 6 brings the float-slice
reductions back as `linalg.sum`, `max` and `min` over the BLAS.

**NaN rule.** `@reduce(.Max)` follows `@max`, which returns "the biggest non-NaN value included"
(langref, `@max`). The BLAS extremes and the `linalg` `max`/`min` on both paths return NaN when
any element is NaN, the first one (`comparisons.md`, (3)). A caller that relied on NaN being
skipped must filter first.

Not moved: the glyf `transformPoint` (`tables/glyf.zig`), handwritten 2x2 rows with
`@reduce`: `mul` could fuse differently and move truncated glyph coordinates.

#### Bit guarantees

##### Bits on the CPU

| Path | Promise |
| --- | --- |
| inline (up to `L`) | a function of the inputs, operation, type, size and build target (the `fma.zig` policy): the same bits every call, thread and run-time core |
| BLAS (past `L`) | that of the BLAS: the same bits for any thread count and schedule, for a given build and core; one contract on every core; bits may differ between cores |
| both | one contract: first NaN wins in `max`/`min`; `length` overflow- and underflow-safe; element-wise operations IEEE per element; the floating-point environment of the caller untouched; no address dependence; for `N <= 4` the same operation order as today, so font and SDF bits do not change |

Crossing the inline limit may change rounding (summation order), never meaning. The dynamic layer
carries the BLAS and LAPACK promises.

##### Bits under SPIR-V

No bit promise. The Vulkan precision rules apply
(<https://registry.khronos.org/vulkan/specs/latest/html/vkspec.html#spirvenv-precision-operation>):
the driver sets the precision of `OpDot`, `Length` and the rest, may fuse `a*b + c` and may flush
denormals; `FMin`/`FMax` with a NaN operand are undefined, so the first-NaN rule does not hold.
The promise there is the same API and meaning, compiled to the native instruction.

#### Migration plan

Each step is its own commit, M8 to M14; tests per step as the tiers ask (native `x86_64-windows`, compile
checks of the tier-2 rigs, `zig build shader-probes -Dvulkan` for SPIR-V).

1. **`linalg.vector`, inline:** `Vec`, the vector names, `splat`/`zero`, `mix`, `mulAdd`, the new form
   of `norm`; every caller of the `rstd.simd` vector math moves in the same commit, with no shims
   left in `rstd.simd`. Tests: the existing ones, plus bit-for-bit for `N` 2 to 4 against the current formulas.
   Done 2026-11-01, with `[N]T` arrays beside `Vec` (complex `T` too); no limit yet, step 4
   adds it, and the shaderlib `normalize` keeps 0 for 0 until step 5.
2. **`StaticMat`, inline up to `L`:** real and complex, `mul`, `transpose`, `outer`, `det`,
   `inv`, `solve` and their `...Into` forms; the shaderlib `Mat2` to `Mat4`. Done 2026-11-02 in
   `matrix/__root__.zig`, with `identity`, `fromCols`, `fromRows`, `row`, `col`, `ctranspose`, `scale`,
   `add`, `sub` and `trace`. Real `det` and `inv` up to 3 by 3 take cofactors (`inv` the
   adjugate over `det`, `error.Singular` when it is 0); complex `T`, larger sizes and every
   `solve` take LU with partial pivoting (as `getf2`, dividing by the pivot; `error.Singular` at a
   zero pivot). The `...Into` forms take no `allocator` or `io` until step 4. The shaderlib
   products already lower to the SPIR-V matrix instructions through `@Matrix` (for them, the work of step 5).
3. **Views and `Mat`:** `View`, `ConstView`, `Mat`; the dynamic functions over views, with
   the run-time switch into the inline kernels up to `L`. In three parts (user,
   2026-11-02): M10 the types (in `matrix/__root__.zig`) and the BLAS-backed basics (`dense.zig`, flat at
   `rstd.math.linalg`; done 2026-11-02, `L` a constant 8 until M11), M17 the solves and
   factorizations (done 2026-11-07), M18 the SVD and eigen family (done 2026-11-07). An operand
   is a view, a `Mat`, a pointer to a `StaticMat` or a slice; up to `L`, `dot`, `norm`, `sum`,
   `max` and `min` call the `linalg.vector` forms, `mulInto` repeats the order of `linalg.matrix.mul`,
   and `det`, `inv` and square `solve` call those of `linalg.matrix`, to their bits. `lu`, `chol`, `qr`,
   `matrixNorm`, `svd`, `eig`, `pinv`, `rank` and `cond` have no fixed-size form, so they take
   LAPACK at every size.
4. **Past `L`:** the BLAS and LAPACK routines behind the `...Into` forms, the `Options` for the
   inline limit; both paths tested. M4 then times them and confirms `L`. Done 2026-11-07 (M11):
   `dense.zig` already took the BLAS and LAPACK past `L` (M10, M17, M18); M11 added `Options`,
   the `StaticMat` compile errors past `L` and the tests of both paths.
5. **SPIR-V forms;** the shaderlib aliases (S2). Done 2026-11-07 (M12): the `linalg.vector` forms
   `dot`, `dot2`, `length`, `distance`, `norm`, `cross`, `mix` and `mulAdd`, and
   the `linalg.matrix` forms `det`, `inv` and `outer`, are their instructions (table above), each
   checked by a probe (`src/rgl/shaders/lib/readme.md`); the shaderlib aliases stay with S2.
6. **Float-slice reductions** to `linalg` (the NaN change); `rstd.simd` is gone already. Done 2026-11-12 (M13): M10 had already made `sum`, `max` and `min` take slices and views, inline up to `L` and the BLAS past it, with the first-NaN rule on both paths; M13 tests that rule on plain slices on both paths.
7. **M2** moved the matlab port onto this layer; M19 to M33 (#322 to #337, plan in #60) then dissolved it into routines of the layer itself and deleted it.

#### Decisions

The M5 review with the user (2026-10-30), of the M3 proposal (9274e27c):

1. **Storage:** packed column-major (`[C][R]T`), consistent with the BLAS, LAPACK and MATLAB; the
   padded `[C]Vec(R, T)` would only work around the missing SPIR-V matrix type in Zig (no upstream pull
   request as of 2026-10-30; the proposals are GitHub #4960, a matrix type, and #35240, SPIR-V
   types as builtins). Z6 revisits it. Kept by M7 (decision 14).
2. **Fixed sizes and the BLAS:** two types by when the shape is known, one operation set over
   views, dispatch by size alone: inline up to `L` (8, 12 from M4), the BLAS and LAPACK above with the bits of that core.
3. **Override:** a root declaration (`rstd_linalg_options.inline_limit`).
4. **Normalize:** one function, `norm(v)`, `error.ZeroVector` for 0; shaderlib keeps the GLSL one.
5. **`lu`:** a singular matrix factors completely, `zero_pivot` set; `solve` and `inv` fail.
6. **`eig`:** adapts to its input (real for Hermitian, complex otherwise), no `eigh`.
7. **`linalg.blas`, `linalg.lapack`:** stay public.
8. **Complex fixed sizes:** in the first set, interleaved.
9. **`inv` under SPIR-V:** `error.Singular` too, by a determinant test.
10. **Order:** moot once M1 and S1 landed.
11. **The SPIR-V matrix type:** in [#198](https://github.com/randyos-org/rstd/issues/198); column code meanwhile. Superseded by decision 17.
12. **Names** (user, 2026-10-31): `Mat(T)` and `StaticMat(R, C, T)`, named like `Vec` (the
    alias of `@Vector`).

M7, with the user (2026-10-31 to 2026-11-01), around the `@Matrix` of the fork (the zig-build
randy-matrix: padded `@Vector` columns, float elements, `+ - *`, `@transpose`):

13. **Selection:** stock Zig rejects the name `@Matrix` in any file it parses, even one it never
    analyzes, so the rstd build gives the `rstd_matrix` module `src/math/linalg/_matrix/native.zig`
    where `std.lang.Type` has `matrix`, else `fallback.zig`. Only code spelling `@Matrix` or
    `@transpose` lives there; the rest branches on `rstd_matrix.has_matrix`.
14. **Storage stays packed** (decision 1): `StaticMat` holds `[C][R]T` and converts to
    `@Matrix` or `[C]@Vector(R, T)` only to compute, never padded at rest.
15. **One fusion setting:** `std_float_options: rstd.zigcfg.FloatOptions` in the root, whose
    `fuse_mul_add_bits` fuses floats up to that width (0 never, 128 always; default the
    hardware of the target). The compiler of the fork reads it for strict-mode `@Matrix` products; the
    fallback `StaticMat` and `linalg.vector.mulAdd` follow it alone (`fma.mulAdd`), the BLAS
    where an instruction also fuses (`fma.fuseFor`), and the per-core objects set it in place
    of `blas_fuse_fma`. `fma.zig` defines it (`zigcfg` re-exports it, as the module of the per-core objects
    is `src/math/kernels/blas/`), with the fact the compiler lacks (the Loongson fused
    `madd.fmt`) and the copy of `fusedMulAddBits` from the fork for stock Zig.
16. **Same bits:** the fallback repeats the Sema order, `M v` as `Σ_k col_k * splat(v[k])` in
    column order and `v M` as dots in element order, each product after the first fused into the
    running sum when decision 15 says so.
17. **SPIR-V:** the native `OpTypeMatrix` lowering of `@Matrix`, 2 to 4 by 2 to 4, replacing column
    code where the compiler has it; no bit promise there, as before.
18. **Complex:** interleaved (decision 8 kept). `@Matrix` holds floats only, so complex
    `StaticMat` always takes the fallback code.
19. **Conversions** to and from `[C][R]T` and `[C]@Vector(R, T)` are `StaticMat` functions;
    the compiler of the fork stays as it is.

M16 (2026-11-12): the pffft lane shuffles, for its FFT kernels ([#65](https://github.com/randyos-org/rstd/issues/65)), are the `linalg.vector` forms `interleave`, `uninterleave`, `swapHalves`, `reverse` and `reversePairs` on any even `@Vector` length, and its `VTRANSPOSE4` is `linalg.matrix.transposeVecs` over `transpose` (that of `@Matrix` where the compiler has it).

### Sparse matrices

`rstd.math.kernels.sparse` (`src/math/kernels/sparse/`, also `rstd.math.linalg.sparse`; [#610](https://github.com/randyos-org/rstd/issues/610)), T150 ([#84](https://github.com/randyos-org/rstd/issues/84)): the 2025 linear-algebra discussions, as corrected on review (Randy ChatGPT discussions). The iterative solvers: `cg` and `bicgstab`, from faer, and restarted `gmres` and `minres`, from SciPy ([#161](https://github.com/randyos-org/rstd/issues/161), [#162](https://github.com/randyos-org/rstd/issues/162)).

- **Scope.** The kernels a sparse SQP solver needs, not the Sparse BLAS interface: `A x` and `Aᵀ y` (`mulVec`, all eight `Trans` letters), `A B` with `B` dense (`mulDense`), sparse `axpy`, `dot` and `dotc` against a dense vector (`SparseVector`, a view of a column), `scal`, submatrix extraction (`sub`, `selectCols`), `transpose` and `ctranspose`, symbolic and numeric `spgemm`, and triangular solves with sparse `L` and `U` (`solveTriangular`). The NIST Sparse BLAS reference calls no dense BLAS, so the dense kernels are not reused; only the BLAS threading is.
- **Storage: CSC (`CompressedColumns`).** `u32` row indices, ascending and unique within each column, and `n + 1` `u32` column starts; explicit zeros may be stored. Constructors narrow with `error.TooLarge`. `Triplets.toCompressedColumns` sorts stably by row, then by column, and sums duplicates in insertion order; `fromDense` drops entries of magnitude at most `drop_below`. `CompressedRows` is the row-major twin: the CSC of `A` is the CSR of `Aᵀ`, the same arrays (`asRowsOfTranspose`, `asColumnsOfTranspose`), and `CompressedRows.mulVec` is the CSC one on that view with the transpose flipped.
- **`A x`** is one `axpy` per column, scattering into `y`; **`Aᵀ y`** is one dot per column, gathering (a column of 8 nonzeros or more in four sums of every fourth one, 1.4 to 3 times the speed of the single sum: [#547](https://github.com/randyos-org/rstd/issues/547)), the form the pricing of an active-set method (`g_N - Nᵀ π`) uses.
- **Threads.** `Aᵀ y` splits by output entries (columns) without conflict, so its chunks cannot change a bit. `A x` races on `y`: its columns split into chunks of about equal nonzeros, as many as the chunk count of the `gemv` rule for `nnz` work, capped so that each chunk has at least `m` nonzeros (its partial vector then costs no more than its work); each chunk sums into a partial vector over the rows it reaches, and `threading.Partials` adds those to `y` in chunk order. The split follows the size and pattern alone, so the bits are the same at any worker count. `mulDense` splits the columns of `B`, each output column scattered whole.
- **SIMD.** Only the contiguous value runs could vectorize. AVX2 gathers but cannot scatter, NEON does neither; the kernels are scalar for now, and a gather is to be used only where measured faster than scalar loads.
- **`spgemm`.** Gustavson's column form, `C(:, j) = Σ_k B(k, j) A(:, k)`, reads only columns, so neither operand is transposed. The symbolic pass (the Boolean product of the patterns, the rows of each column sorted) sizes `C` with zero values; the numeric pass sums into the slots of `C` itself, `k` ascending, and is reused while the patterns hold, as the Jacobian of a solver does; an entry outside the pattern of `C` is `error.PatternMismatch`. Serial.
- **Triangular solves.** `solveTriangular(uplo, trans, diag, x)` takes `x := op(A)⁻¹ x` with `uplo` `u` or `l` and `trans` `n`, `t`, `r` or `c`; entries off the triangle are never read, nor the diagonal when `diag` is `u`. A zero or missing diagonal entry is `error.Singular`, found before `x` is touched. Column forms (Davis, *Direct Methods for Sparse Linear Systems*, 3.1): scatter without a transpose, a dot per column with one. Serial.
- **Errors.** Exact sets per routine: `DimensionMismatch`, `IndexOutOfRange`, `TooLarge`, `OutOfMemory`, `Canceled` (threaded products only), `Singular`, `PatternMismatch`, and `InvalidUplo` and `InvalidTrans` for the letters a routine does not take, as in the BLAS.
- **Dense or sparse.** `f64` values with `u32` indices cost 12 bytes per nonzero, so memory breaks even at two-thirds fill; time breaks even far lower, at a fill to be measured before any automatic switch.
- **Bucketed linear COO, not chosen.** One linear index `row + col * nrows` per entry, sorted column-major, with `{col, start}` every 128 columns instead of column pointers. Both store one index per nonzero, so it saves only the `n + 1` pointers; a `u32` linear index caps `nrows * ncols` below 2³², past which `u64` doubles every index; a row costs a division per entry; finding column `k` scans a bucket. Its target, columns far outnumbering nonzeros, is hypersparse storage (DCSC; Buluç and Gilbert, IPDPS 2008), one of the SuiteSparse:GraphBLAS formats, as is the whole-matrix bitmap also considered.

### The matlab port against the modern BLAS and LAPACK

The M1 audit (2026-10-30) of `rstd.linalg.matlab` (`src/linalg/matlab/`, about 6,200 lines:
the LINPACK and EISPACK routines of matlab88.f90 over its own level-1 kernels, split complex storage,
`CxMat`; nothing outside the directory uses it). Verdicts came from reading the code, then
experiments E1 to E9 against an `f128` LAPACK reference (native, Zen 3; the scratch experiments
are not kept). The default is the modern routine (Settled decisions: the matlab port defers). The
old one wins on E1, which M2 keeps (the test in `src/linalg/matlab/lu.zig`), and on E2 and E4, which
the modern LAPACK fixes (T125 and T126) rather than M2 keeping the old routines (user,
2026-10-30).

| matlab88 | Called by | Modern counterpart | Verdict |
| --- | --- | --- | --- |
| `wnrm2` | `wqrdc`, norms | `blas.nrm2` (`Complex64`) | replace: the old fast path squares unscaled and loses digits at partial underflow (E8) |
| `wasum`, `wdotur/ui/cr/ci`, `waxpy`, `wscal`, `wrscal`, `wcopy`, `wswap`, `rswap`, `rrot` | everywhere | `asum`, `dot`, `dotc`, `axpy`, `scal`, `scalReal`, `copy`, `swap`, `rot` | replace: rounding noise only (E8) |
| `iwamax` | `wgefa` | `blas.index(.amax)` | replace: `iwamax` skips NaN, `izamax` returns the first (E8) |
| `rrotg` | `wsvdc` | `blas.rotg` | replace: the modern one scales safely |
| `wset`, `rset` | fills | LAPACK `laset` (T123) | replace; `@memset` until then |
| `pythag` | everywhere | `std.math.hypot`; `lapy2` (T123) | already modern |
| `wmul`, `wdiv`, `wsign`, `wlog`, `watan`, `cabs1` | scalars | none (`blas.cabs1` exists) | keep as scalar helpers |
| `matmul` (`*` in STACK2) | `CxMat.matmul`, `matrixfun` | `blas.gemm` | replace: the old one is an unblocked dot-per-entry loop |
| `wgefa`, `wgesl` | `det`, `inv`, `mldivide`, `mrdivide` | `getrf`, `getrs` (`.n`, `.c`) | replace: the same partial pivoting by `cabs1` |
| `wgeco` | `inv`, divisions | `lange(.one)`, `getrf`, `gecon(.one)` | replace: the `gecon` estimate is tighter (E6) |
| `wgedi` inverse | `inv` | `getri` (T123) | replace |
| `wgedi` determinant | `det` | none (a composition) | **keep** the mantissa-times-`10^exponent` scaling over the `getrf` diagonal (E1) |
| `wpofa` | `chol` | `potrf(.u)` | replace: `wpofa` passes a NaN diagonal and rejects a complex diagonal entry (E9) |
| `wqrdc` unpivoted, pivoted | `orth`, `qr` | `geqrf`, `geqp3` | replace: the faer `geqp3` recomputes column norms, so the LINPACK norm downdating cannot fail there |
| `wqrsl` | least squares, `orth` | `ormqr`/`unmqr` and `trtrs`, or `gels` | replace (E7) |
| `wsvdc` | `cond`, `rank`, `pinv`, `matNorm2` | `gesvd`, `gesdd` | replace: the T126 `xBDSQR` keeps the small values of graded bidiagonals (E4) |
| `htridi`, `imtql2`, `htribk` | Hermitian `eig` | `heevd`/`heev` (`syevd`/`syev` for real) | replace: T125 reduces `.u` from the bottom, so a matrix graded large there keeps its small eigenvalues (E2); the old ones also overflow (`sqrt(g*g + 1)`) and index `[n-1]` for `n == 0` |
| `corth` | `hess`, `schur`, `eig` | `gehrd` (T123) | replace |
| `comqr3` (Schur; eigenvectors) | `schur`, `roots`; `eig` | `hseqr`, `gees` (T123); `geev` | replace: balancing helps (E3); `roots` should balance, as in MATLAB |

| Exp. | Case | Old | Modern |
| --- | --- | --- | --- |
| E1 | `det(diag(1e200, 1e200, -3e-100))` | `-3 * 10^300` | the `getrf` diagonal product `-inf` |
| E2 | Hermitian graded large at the top left; at the bottom right | 1e2 to 1e8; 1e-15 to 1e-13 | 1e-15; 0.3 to 3, 3e8 at ratio 1e-4 |
| E3 | the Watkins balancing example, random; `D B D^-1` | 1e-16 to 1e-15; 2e1 | the same; 2e-15 |
| E4 | random, column- and row-graded; graded bidiagonal (`smin` 9e-21) | 1e-16 to 1e-15; 2e-16 | the same; 6e3 |
| E5, E6 | rcond (random, Hilbert, Kahan, lower minus ones); solve error | 1.4x to 2.7x the true value; the same order | 1.0x to 1.8x; the same order |
| E7 | least squares, random and column-graded | 1e-16 to 1e-15 | the same |
| E8 | `nrm2` at 1e-160; `iamax([1, NaN, 5])`; `rotg`, `dotc`, `asum` | 6e-6; 3; the same | 4e-18; 2 (the LAPACK rule); the same |
| E9 | Cholesky accuracy; a NaN diagonal; a diagonal `4+i` | the same order; success; rejected | the same order; `NotPositiveDefinite`; accepted |

Errors are relative to the `f128` reference. E2: the faer tridiagonal reduction ran one way
whichever triangle it was given, where `xSYTRD` in reference LAPACK reduces from the bottom for
`.u`; since T125, `.u` reduces `J A J` (the reversal), so from the bottom too. E4: `xBDSQR` in reference LAPACK keeps the small singular values of a bidiagonal to high relative
accuracy (the Demmel and Kahan zero-shift QR), as the LINPACK `wsvdc` does; the faer one did not, and since
T126 the QR iteration is that of `xBDSQR`.

- **The M2 layout.** Convert at the boundary: a real input (`i` all zero) goes zero-copy to the `d`
  routines, which also gives the exact conjugate pairs of `dgeev`; a complex input is copied once into
  interleaved scratch (`16 m n` bytes), run through the `z` routine and copied back. The only reason for the split
  layout (the `@Vector` stride-1 paths in `blas1.zig`) goes away with M2.
- **The M2 calls.** `getrs` takes `.n`, `.t` and `.c` but no conjugate-no-transpose, and `ormqr`
  rejects `.t` for complex types: `.c` serves the `ctrans(A)` solves of `wgesl` with `job != 0`.
- **Not examined:** `matrixfun.zig` (`expm` goes through `eig`); the `rank`/`pinv`
  tolerances of `svd.zig`; pivot-order ties between `wqrdc` and `geqp3`; `corth`/`comqr3` against
  `gehrd`/`hseqr` (needs T123).

### Apple Accelerate

On macOS the public routines over `s`, `d`, `c` and `z` go to Accelerate where it has the
routine and matches the reference; `apple_accel.zig` binds it and routes to it.

- **Binding.** `load()` opens the framework with `dlopen` (`dll.openDarwinFramework`), never
  `-framework`, so cross-compiles need no SDK, and fills `Table(I)` with `dll.bind`. The
  declarations are ours, from the Apple documentation; no SDK file is copied. The handle stays
  open for the process, since the table points into it (`src/dll.zig`).
- **Symbols.** macOS 13.3 and later have `cblas_dgemm$NEWLAPACK$ILP64`, with 64-bit integers
  (the rstd `isize`), which `load` takes; else the 32-bit `cblas_dgemm$NEWLAPACK`, then the
  classic `cblas_dgemm` (macOS 13.3 Release Notes, Accelerate: "a new ILP64 interface",
  `ACCELERATE_NEW_LAPACK`, `ACCELERATE_LAPACK_ILP64`,
  <https://developer.apple.com/documentation/macos-release-notes/macos-13_3-release-notes>).
  The spellings are ours, checked by `_test/apple_accel/binding.zig` on the M6 ("the 32-bit table binds
  the new names first"). macOS 27 binds 174 of the 178 `Table` fields: there is no
  `cblas_i?amin` (seen on the M6; no SDK since 11.3 lists it). `axpby` is
  `catlas_?axpby`. The LAPACK `?potrf_` (and `?getrf_`, `?getrs_`, `?lauum_`, `?trtri_`, `?potri_`) is bound as `dpotrf$NEWLAPACK$ILP64` or
  `dpotrf_$NEWLAPACK$ILP64` (and the 32-bit forms, then the classic `dpotrf_`); the 13.3 SDK
  lists the first. The fallbacks for macOS before 13.3 (zfls supports 11.0), which no Mac here
  runs, are tested with recorded inputs: `bindBlas` against the `libBLAS.tbd` and `libLAPACK.tbd`
  export lists of the MacOSX11.3, 12.3 and 13.3 SDKs (<https://github.com/alexey-lysiuk/macos-sdk>
  at 896cd40d) through a mock lookup. 11 and 12 bind the classic 32-bit names, 13.3 ILP64.
- **Threads.** Threaded, the Accelerate `gemv` with `A` un-transposed rounds differently from one
  thread; `ddot`, `dnrm2`, `dasum`, `A^T` `gemv` and `gemm` gave the same bits at every thread
  count tried (macOS 27, M6). So `load` makes Accelerate single-threaded:
  `VECLIB_MAXIMUM_THREADS=1` (`setMaxThreadsEnv`), read at the first BLAS call of the process
  (ACCELERATE(7), macOS 10.14: "may be cached by the library and reused"), and
  `BLASSetThreading` (macOS 15+), per thread, which `singleThreadHere` sets on the
  first routed call of each thread (Apple, `BLASSetThreading`: "This setting is per thread",
  <https://developer.apple.com/documentation/accelerate/blassetthreading(_:)>). One thread cost `gemm` 1.15x at 2000 (our timing for 72b2efc; no results file kept).
  The rstd workers thread it instead: above the threshold of a routine a routed call splits into parts
  of its output fixed by the problem size, one single-threaded Accelerate call each
  ([`threading.md`](../kernels/blas/threading.md#vendor-backends) has which routines and why). On the
  M6 one call ran level 3 as fast as its parts or faster on nearly every row at 1 and 12 workers, so arm64 makes one call there ([#729](https://github.com/randyos-org/rstd/issues/729)); level 2 makes one call there to 8 MB of `A` and splits past it, where the parts gain ([#838](https://github.com/randyos-org/rstd/issues/838)); the x86_64 split is untimed (T05).
- **Loading and the off switch.** `blas.init` loads it (`apple_accel.start`), since `setenv` is
  not thread-safe ("need not be thread-safe", POSIX.1-2024,
  <https://pubs.opengroup.org/onlinepubs/9799919799/functions/setenv.html>), unless `RSTD_BLAS_ACCELERATE` is 0 (`Config.accelerate`).
  `blas.useAccelerate` turns routing off and on later; nothing unloads it. `testUse` turns it off,
  so a test runs the kernels of its own table.
- **Routing.** Each public routine makes the rstd checks and quick returns, then calls its function
  in `apple_accel.zig`, which calls the table (column-major, complex scalars by pointer,
  `cblas_?dot?_sub`) or returns false for the rstd kernels. On the LP64 table it does so for any
  size, stride or operand span past `c_int`, rather than truncate.
- **Routed:** `copy`, `swap`, `scal`, `dot`, `dotc`, `dsdot`, `sdsdot`, `nrm2`, `asum`, `rot`,
  `rotm`, `axpy`, `axpby`; `gemv`, `gbmv`, `ger`, `gerc`, the real `symv`, `sbmv`, `spmv`,
  `syr`, `spr`, `syr2`, `spr2`, the Hermitian `hemv`, `hbmv`, `hpmv`, `her`, `hpr`, `her2`,
  `hpr2`, and the six triangular routines; all of level 3; less, in each level, what is kept for
  speed (below);
  the LAPACK `potrf` (its `INFO` becomes the rstd error, 0-based in `potrfChecked`; after a failure
  `A` holds the Accelerate partial factor); on arm64 `getrf`, `getrs` but for `z` (the rstd threaded solve wins there), and with them `gesv` ([#840](https://github.com/randyos-org/rstd/issues/840): the single-threaded Accelerate `getrf` ran 1.2 to 5.8 times OpenBLAS on the M6), `IPIV` 0-based on both sides, with the ILP64 table only, not for an `A` holding NaN or an infinity (the Accelerate `i?amax` does not take the first NaN, which the rstd pivot search does), nor for `getrs` a `B` that is not finite or a tiny pivot, as `trsm`; on arm64 the upper `lauum` (the bits of a lower one followed the address of `A`) from the order where the single-threaded Accelerate `?lauum_` beat the rstd one on one thread and on 6 (`lauumFrom`: 32 for `s`, 128 for `d`, 96 for `c`, 384 for `z`; [#1119](https://github.com/randyos-org/rstd/issues/1119): 1.1 to 8.3 times the rstd one on one thread at n = 1024 and below, whose real level 3 lacks the OpenBLAS SME2 kernels, [#586](https://github.com/randyos-org/rstd/issues/586)); and on arm64 `trtri` and the upper `potri` (the bits of a lower one followed the address of `A`, as for `lauum`) alike (`trtriFrom`: 64 for `s`, 96 for `d`, 32 for `c`, 1024 for `z`; `potriFrom`: 48 for `s` and `c`, 64 for `d`, 512 for `z`; [#1243](https://github.com/randyos-org/rstd/issues/1243): 1.05 to 6.8 times the rstd one on one thread at n = 1024 and below, 0.94 to 4.4 on 6).
  Routed, `sdot` is `cblas_dsdot` rounded, and `snrm2` and `scnrm2` the root of `dsdot(x, x)`,
  so `s` sums in `f64` as the rstd kernels do. `d` and `z` `nrm2`, and `asum`, take `incx > 0` only.
- **Kept for address independence.** In `apple_accel/address.zig`, over the speed tables
  ([#1055](https://github.com/randyos-org/rstd/issues/1055)): on arm64 the unit-stride
  `sdot`, `ddot`, `sasum`, `dasum`, `drot`, `csrot`, `drotm`, `saxpby` and `daxpby` gave other
  bits at other element offsets of their operands (macOS 27, M6, 2026-11-29), against "No
  address dependence" (below), so the rstd kernels run them; the `sep` of `trsna` followed that of `drot`.
  Their strided calls, the rest of level 1, levels 2 and 3 (`gemv`, `ger`, `hemv`, `syr2`,
  `trmv`, `trsv`, `tpmv`, `tpsv`, `tbsv`, `gemm`, `symm`, `hemm`, `syrk`, `herk`, `syr2k`,
  `her2k`, `trmm`, `trsm`) and `potrf`, `getrf`, `getrs`, `trtri`, the upper `lauum` and `potri` gave the same bits at every offset
  tried. `_test/apple_accel/address.zig` checks level 1 routed and `address_matrix.zig` levels
  2 and 3 and LAPACK, each operand placed on purpose in a page-aligned buffer, at element
  offsets 0 to 7 (every 32-byte alignment), 16, 61 and 509, against offset 0, on data of
  mixed magnitudes, so a pass never rests on where the allocator put it. On x86_64 (macOS
  15.8, Intel Mac) the unit-stride `ddot`, `dasum`, `dzasum` and `caxpby` follow the address
  ([#1063](https://github.com/randyos-org/rstd/issues/1063)), by `y` (`ddot`, `caxpby`) or
  `x` (`dasum`, `dzasum`) modulo 32 or 16 bytes; so does the partial factor a real upper
  `potrf` leaves when it fails (n = 64, `A` one element on;
  [#1070](https://github.com/randyos-org/rstd/issues/1070)), and on arm64 too for `s` and `d`,
  which "No address dependence" exempts, so `potrf` goes to Accelerate on both
  ([#1235](https://github.com/randyos-org/rstd/issues/1235)); their
  strided calls, levels 2 and 3, the lower and successful upper `potrf`, and `getrf` with
  `getrs` (not routed there) gave the same bits at every placement, in the test to n = 100 and
  in a scratch probe of Accelerate called directly to n = 513.
  Unrouted, the Accelerate unit-stride `sdot`, `sasum`, `cdotu`, `cdotc`, `scasum`, `caxpy` and
  `zdotu` follow it too.
- **Kept for speed.** Per architecture, in `apple_accel/speed.zig`. Level 1 goes by routine,
  letter and stride (`sends`): Accelerate gets every call, the unit-stride ones only (every
  stride 1), the strided ones only, or none. Levels 2 and 3 go by routine and letter (`kept`).
  Rerun timings revise the tables, not the code; untimed slots stay routed.
- **Kept for speed, arm64.** Level 1 here, levels 2 and 3 in the next item. A slot is kept where the rstd kernel ran faster than
  Accelerate past noise (ratio under 0.97) in the flyoff of 2026-10-29
  ([`results-flyoff-macos-aarch64.md`](../../../tools/blasbench/results/results-flyoff-macos-aarch64.md#accelerate-routing),
  routed against `--rstd-accelerate=0`, strided at 2); a slot within noise or faster stays
  routed. Routed over the rstd kernels:
  - `nrm2`, none: `dznrm2` 0.06 to 0.21, `dnrm2` 0.25 to 0.48, `snrm2` and `scnrm2` 0.53 to 0.92.
  - `sdot`, none: 0.41 to 0.50 through `cblas_dsdot`, 0.97 strided. `dsdot` and `sdsdot`, with
    a kernel of their own the flyoff did not time, are kept since [#844](https://github.com/randyos-org/rstd/issues/844) (below).
  - `scopy`, `dcopy`, unit only: 0.53 and 0.52 strided; `ccopy` and `zcopy` strided are 2.0 and
    1.8.
  - `swap`, unit only: 0.90, 0.90, 0.94, 0.96 strided.
  - Complex `dot` and `axpy`, unit only: 0.77 and 0.78, 0.82 and 0.81 strided; `dotc` follows
    `dotu`, the only one timed. Real strided `ddot` is 2.4, `axpy` 1.9 and 2.0.
  - `csrot`, unit only: 0.88 strided; `zdrot` strided is 0.97, noise.

  Left routed though slower: contiguous `zcopy` at 4M elements (0.83, where 64K is 4.2), a size
  limit no row places.
- **Kept for speed, arm64, levels 2 and 3.** The M6 sweep of 2026-11-25 ([#712](https://github.com/randyos-org/rstd/issues/712), [#726](https://github.com/randyos-org/rstd/issues/726)), by the x86_64 rule (below) at `--threads=12` (`rstd/ob alone`): `gbmv` (medians 0.23 to 0.36; it is not split, so one Accelerate call against the rstd workers), complex `ger` (0.78 and 0.88; `gerc` follows it) and the real `symv` (0.27, 0.30). `sger` and `dger` lost at 12 (0.77, 0.74) while their split slowed them; with level 2 one call to 8 MB ([#838](https://github.com/randyos-org/rstd/issues/838)) they are routed again (12 threads 0.97 and 1.07, one thread 1.32 and 1.77). `gemv`, `trsv` and level 3 stay routed (medians 0.97 to 4.6, the one-thread ones 1.02 and over), complex `trsv` from n = 512 only (`speed.complex_trsv_from`): below it the Accelerate one took 1.01 to 5.0 times the rstd time at one thread ([#1120](https://github.com/randyos-org/rstd/issues/1120)).
- **Kept for speed, arm64, the rest.** The slots the flyoff and the #712 sweep left, timed on the M6 on 2026-11-27 ([#844](https://github.com/randyos-org/rstd/issues/844)) by the `accroute` section as on x86_64 below, twice at 12 threads and twice at one, by the #772 rule. Kept, routed over the rstd kernels at 12 threads:
  - Level 1: `dsdot` and `sdsdot` (0.64 and 0.71 unit, 0.89 and 0.90 strided). Routed: `rotm` (1.05 to 6.7) and `axpby` (1.00 to 7.4; the real strided ones 1.00, one-thread 1.00).
  - Level 2: `hbmv` (0.43, 0.38), `hpmv` (0.26, 0.21), `sbmv` (0.53, 0.62), `spmv` (0.52, 0.38); `syr` (0.80, 0.94), `her` (0.34, 0.27), `spr` (0.46, 0.48), `hpr` (0.50, 0.49); `ssyr2` (0.84), `her2` (0.38, 0.36), `spr2` (0.68, 0.56), `hpr2` (0.56, 0.44); `ztrmv` (0.81), `tbmv` (0.36 to 0.57), complex `tpmv` (0.58, 0.52). Routed: `hemv` (1.16, 1.15), `dsyr2` (1.15), `tbsv` (0.99 to 1.22), `tpsv` (1.09 to 1.42), real `tpmv` (0.99, 1.15), the other `trmv` (1.82 to 6.5).
  - Level 3: all routed, `syr2k` (1.48 to 3.95), `hemm` (2.20, 1.35), `herk` (2.65, 1.35), `her2k` (2.47, 1.48).

  As on x86_64, the rows of a level-2 slot spread widely: Accelerate wins at the smallest order and loses past it, where the rstd threads take the call.
- **Kept for speed, x86_64.** The Intel Mac sweep of 2026-11-26
  ([#772](https://github.com/randyos-org/rstd/issues/772)): the median of each slot over its rows of
  `rstd/ob` routed (`--threads=6`) over the same with `--rstd-accelerate=0`, in one process each;
  kept under 0.97, and a slot within noise (0.97 to 1.03) kept if its one-thread median is
  under 0.97. Kept, routed over the rstd kernels:
  - Level 1: every `nrm2` (0.15 to 0.71); `sscal` (0.52, 0.97 unit), `zdot` and `zdotc` (0.90,
    0.97 strided), complex `axpy` (0.71 and 0.76; `zaxpy` unit 1.03, one-thread 0.94).
  - Level 1 strided only: `scopy` 0.59, `dcopy` 0.75, `ccopy` 0.96, `dscal` 0.55, `cswap` 0.64,
    `dswap` 0.95, `saxpy` 0.44, `zasum` 0.50, `drot` 0.96.
  - Level 1 unit only: `cscal` 0.55, `zscal` 0.92, `casum` 0.96, `srot` 0.90.
  - Level 2: `gemv` both ways (0.51 to 1.01, the one-thread runs under 0.92), `gbmv` (0.37 to
    0.61), `ger` (0.79 to 1.03; `gerc` follows it), the real `symv` (0.66, 0.70), complex `trsv`
    (0.60, 0.48).
  - Level 3: `gemm` (0.26 to 0.94), `symm` but `dsymm` (0.27 to 0.94; `dsymm` is 1.21), `syrk`
    (0.11 to 0.46), complex `trmm` and `trsm` (0.33 to 0.46; real ones
    1.05 to 3.71).
- **Kept for speed, x86_64, the rest.** The slots #772 left, timed on the Intel Mac on 2026-11-27 ([#797](https://github.com/randyos-org/rstd/issues/797)) by the `accroute` section of the bench: the rstd public routine with routing on and off in one process, the batches of the two calls in turn, twice at 6 threads and twice at one; the median of each slot, routed over own, by the #772 rule. Kept, routed over the rstd kernels:
  - Level 1 strided only: `saxpby` 0.47. Routed: `rotm` (1.14 to 6.4), `dsdot` and `sdsdot` (0.99 and 1.00 unit, one-thread 1.00; 1.21 and 1.19 strided), the other `axpby` (1.04 to 4.0).
  - Level 2: `hemv`, `hbmv`, `hpmv` (0.30 to 0.35); `sbmv` (0.66, 0.62), `spmv` (0.88, 0.65); `syr` (0.84, 0.82), `her` (0.77, 0.82), `sspr` (0.76), `hpr` (0.73, 0.71); `syr2` (0.70, 0.75), `her2` (0.60, 0.60), `sspr2` (0.96), `hpr2` (0.57, 0.64); `ztrmv` (0.81); `tbmv` (0.37 to 0.67), `tpmv` (0.32 to 0.77); complex `tbsv` (0.67, 0.59) and `tpsv` (0.66, 0.68). Routed: `dspr` (0.97, one-thread 1.12), `dspr2` (0.98, one-thread 1.71), `strmv`, `dtrmv`, `ctrmv` (1.65, 1.42, 1.12), real `tbsv` and `tpsv` (1.28 to 1.44).
  - Level 3: `syr2k` (0.11 to 0.84), `hemm` (0.28, 0.29), `herk` and `her2k` (0.11 to 0.12).

  The rows of each level 2 slot spread widely: routing wins at the smallest order (to 16 times the rstd rate for `dsyr` at n = 64) and loses past it, as the rstd threads take the larger ones while Accelerate runs single-threaded in the rstd process; the medians weigh the three orders alike, as those of #772 did.
- **Not routed:** what CBLAS lacks: `sum`, the extremes, `axpyc`, `rotg`, `zrotg`, `rotmg`, the
  complex symmetric level 2, the conjugated-`x` letters `o` to `d`, a complex `r`, the `HEMVREV`
  `v` and `m`; `i?amax`, which does not take the first NaN.
- **Quirks.** Where the Accelerate results differ from those of the reference (macOS 27, M6), the call
  runs the rstd kernels. The Accelerate special-value tests (`_test/apple_accel/special.zig`,
  `_test/blas2/edge/__root__.zig`, `_test/blas3/interface.zig`) found each, against the rstd kernels or the wide
  reference. Rechecked 2026-11-15 natively on both Macs (the Intel Mac on macOS 15.8.3, the M6
  on 27.2) by `tools/probe/accel_quirks.zig`, through all three symbol sets ([#355](https://github.com/randyos-org/rstd/issues/355)); each item
  says where it showed, and the call runs the rstd kernels there only; elsewhere it goes to Accelerate ([#388](https://github.com/randyos-org/rstd/issues/388), rechecked 2026-11-16 by the special-value tests on the Intel Mac, the M6 and Rosetta 2).
  - Complex `scal`, `axpy`, `axpby` with a scalar that has a zero part: Accelerate skips the
    products of that part, so `(1.5, 0) * (inf, 1)` keeps a finite imaginary part. Shows for `scal`
    and `axpy` on arm64, in the `$NEWLAPACK` sets only, and for `axpby` on arm64 (the tests; the probe missed it); not on x86_64.
  - Complex `scal` with a zero `alpha`: it zeroes `x`, where the reference keeps NaN. x86_64 (on arm64 the zero-part quirk covers it).
  - `axpby` with a zero `alpha`: it reads `x`. Both, real and complex.
  - A zero stride on a vector the routine writes (`swap`, `axpby`): Accelerate rejects it as an invalid parameter and exits. Both. Zero strides on read vectors go to Accelerate.
  - Complex `gemv` with a `beta` that has a zero part and NaN or an infinity in `y`: it skips the products of that part, as for `scal`. arm64, the `$NEWLAPACK` sets only.
  - Real `symv` with an infinity in `x`: some `y(i)` come out NaN where the reference gives an infinity, though every entry of `A` is nonzero. arm64, all three sets (in the probe 1024 of 3072 cases for `ssymv`, 2048 for `dsymv`); not on x86_64 or under Rosetta 2 ([#410](https://github.com/randyos-org/rstd/issues/410)).
  - The triangular level 2 with NaN or an infinity in `x`, and `trmm` with one in `B`: past
    small orders it multiplies them by the zeros of the triangle. Real `trmv`: arm64 only; complex `trmv` (orders 33 and 130 in the tests): both.
  - `ger`, `gerc` with one in `x`: it does not pass over a zero `y`. Both.
  - `syr`, `spr`, `her`, `hpr` with one in `x` and a zero `x(j)`, and `syr2`, `spr2`, `her2`,
    `hpr2` with one in `x` or `y` and a `j` where both are zero: it does not pass over that
    column, in either triangle. `syr` and `syr2`: both.
  - `herk`, `her2k` with one in the triangle of `C` and a nonzero `beta`: past small orders it scales
    `C` by the real `beta` as a complex product. `herk` at order 64: x86_64 only.
  - The Hermitian rank updates leave the imaginary parts of the diagonal as `beta` times theirs, or
    NaN where an infinity meets them; the reference sets them to zero. They are zeroed after the
    call; `herk` and `her2k` with `beta` 1 and nothing added, which leave `C` as it was, run
    the rstd kernels. `herk`: both (the tests; the probe saw only the arm64 one).
  - Under Rosetta 2 only, which `start` reads from `sysctl.proc_translated`: `cblas_dsdot` off by the `f32` epsilon (so `dsdot`, `sdot`, `snrm2` and `scnrm2` run the rstd kernels there), and `gemm` with NaN or an infinity in `A` giving NaN at an edge of `m`.
  - Complex `potrf` (`cpotrf_`, `zpotrf_`) reporting a well conditioned `L Lᴴ` as not positive definite: x86_64, natively too (the `potrf` test; the probe missed it).
  - `trsm` with a diagonal entry too small to invert (a subnormal): it multiplies by the reciprocal, which overflows, where the reference divides. Both. `trsm` with NaN or an infinity in `B` (complex, left, upper, order 19 seen in CI): it spreads to entries that do not depend on it, so `trsm` falls back as `trmm` does.

### Core detection and selection

Each architecture family has a light detector, `cpu/detect/<arch>.zig`, and a wrapper,
`cpu.Arch(family)` (one table in `cpu/__root__.zig`), that adds the kernel registry and `vtableFromCoreType`. Only the detector
for the target is analyzed, since detectors hold instructions (`cpuid`, `mrs midr_el1`, `cpucfg`)
other targets cannot assemble.

- **Core types.** `cpu/coretypes.zig` holds the `CoreType` enum of every family, import-free, in the
  order of `corename[]` in the reference. Static-only targets of the reference, which
  `dynamic*.c` never returns, are core types too: x86 `p5`, `p6`, `viac3`, `yonah`; arm64
  `cortexa76`, `cortexa510`, `cortexa710`, `cortexx1`, `cortexx2`, `ampere1`, `ft2000`; riscv
  `c910v`, `u74`, `x280`; mips `mips24k`, `mips1004k`, `p5600`, `i6400`, `i6500`, `p6600`
  (`select.staticOnly`). `OPENBLAS_CORETYPE` can name them; detection and fallbacks never pick
  them.
- **Detector contract.** A thin `probe()` fills a `Caps`; `decide(caps)`, `runnable(core,
  caps)` and the part tables are pure functions the tests feed synthetic values on any host.
  `decide` passes its answer through `select.guard`, so it never returns a core `runnable`
  rejects: the `parent` chain of the detector first (arm64: Neoverse V2 to N2 to V1 to `armv8sve` to
  N1), then the closest runnable core. `select.detect(D, mask)` and `select.canRun(D, core)` are defined once over them: `detect` decides on the probe (the s390x `probeMasked` under `LD_HWCAP_MASK`), and `canRun`, for tests,
  asks the running CPU (`runnable` on the probe; the mips `runsHere` asks only whether MSA is on: from the build, Linux or CP0).

| Family | Probe |
| --- | --- |
| x86, x86_64 | `cpuid` and `xgetbv`, unprivileged, so the same on every OS and freestanding |
| arm64 | Darwin: `sysctl` (`hw.optional.arm.FEAT_SME`, `FEAT_SME_F64F64`: the XNU `ARM_FEATURE_FLAG` list, <https://github.com/apple-oss-distributions/xnu/blob/ac9718fb1af618d5ce8678d0dc6e8a58f252216f/osfmk/arm/arm_features.inc#L118>, xnu-12377.121.6; OpenBLAS reads only `FEAT_SME`, `driver/others/dynamic_arm64.c:635`); Linux and FreeBSD: `MIDR_EL1` through emulation by the kernel (`HWCAP_CPUID`), else per-CPU sysfs `midr_el1` and `cpu_capacity` (Linux v6.12 `Documentation/ABI/testing/sysfs-devices-system-cpu`), plus the hwcaps (`HWCAP2_SME_F64F64` among them); Windows: `MIDR_EL1` from the registry, features from `IsProcessorFeaturePresent` (`PF_ARM_SME_F64F64_INSTRUCTIONS_AVAILABLE`, 85: <https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-isprocessorfeaturepresent>); freestanding and UEFI: the ID registers (`ID_AA64SMFR0_EL1.F64F64`) |
| arm | `AT_HWCAP` VFP and NEON bits and the part in `/proc/cpuinfo`; freestanding and UEFI: CP15 and VFP ID registers |
| power | `AT_PLATFORM`, then the PVR (`mfpvr`, emulated by Linux: v6.12 `arch/powerpc/kernel/traps.c`, `emulate_instruction`), then the ISA bits of `AT_HWCAP`/`AT_HWCAP2`; freestanding: the PVR |
| mips | Loongson `cpucfg` where `AT_HWCAP` advertises it, else `/proc/cpuinfo` (Linux only) |
| loongarch64 | `cpucfg` word 0 and `AT_HWCAP` LSX/LASX; freestanding and UEFI: `cpucfg` word 2 |
| riscv64 | `riscv_hwprobe`, else the V bit of `AT_HWCAP` and an RVV 1.0 check, then `vlenb`; freestanding: `misa`, `mstatus` and `vlenb` |
| s390x | `AT_HWCAP`, masked by `LD_HWCAP_MASK` (`probeMasked`) |
| sparc, wasm | nothing at run time: the target decides |

`cpu.choose` (`choose` in `cpu/select.zig`) is `gotoblas_dynamic_init` in two steps:

1. **Which core.** `OPENBLAS_CORETYPE`, matched case-insensitively, if it names a core
   (`unknown` names none) and the CPU can run it; else what the detector answers. A name no core has
   is reported at `OPENBLAS_VERBOSE` 1 and detection decides (the reference falls back to a
   default core: the generic one on arm64, mips64 and s390x, POWER8 on power, Katmai on x86,
   and by AVX level on x86_64, `dynamic.c:1176-1186`). A named core the CPU cannot run is reported and replaced by the closest one it
   can; on arm64, whose `runnable` cannot see the ISA level, only by one the detected core
   covers (`level_unseen`).
2. **Which object.** A core with no kernel object in the build (excluded by `-Dblas-cores`, or
   with no kernels at all) is served by the closest linked core that needs no feature it lacks
   (`select.served`), else by the core the build picks for the target, else by the portable kernels.
   The parameters of the served core are used too. The result is `Chosen{ core, served }`. On 32-bit
   x86 the AVX cores and Zen have no objects: as in the 32-bit fallbacks of `Makefile.system`, they
   take the Nehalem objects, and the Bulldozer family and Zen take the Barcelona ones (`corespec.objectCore`), whose
   kernels and blocking are theirs there.

"Closest" is decided by instruction set, not by a table: `select.Sets` derives the
feature set of each core from its `Spec` (dependencies included, tuning-only features removed), and `closest`
prefers a core whose set is a subset of that of the wanted core, with the most features, ties to the
earlier core. The `#define gotoblas_X gotoblas_Y` chains of the reference follow no such rule
(Barcelona to Nehalem, `dynamic.c:93`, puts SSSE3 code, `HAVE_SSSE3` at `getarch.c:313`, on a
CPU without it: `amdfam10` has none, Zig `lib/std/Target/x86.zig:1409`). Tests in `cpu/_test/select.zig` check that
every detectable core has an object that serves it and that no core is served by one that needs
more.

Where the port differs from `dynamic*.c`:

- **x86.** The OS AVX, AVX2 and AVX-512 state checks and the fallbacks and warnings of the reference
  are kept. AMD family 10h and 12h are Barcelona (the reference returns NULL, `dynamic.c:944-945`); FMA3 is required
  for the Haswell and Zen kernels; `cpuid` leaves are range-checked; the lazy ZMM state of macOS is
  not mistaken for no AVX-512.
- **arm.** The reference has no run-time dispatch; the build-time choice of `cpuid_arm.c` is made at
  run time from the hwcap bits, requiring 32 VFP registers for the ARMv7 kernels. Cortex-A9 and
  A15 are detected by part, as `cpuid_arm.c` does.
- **arm64.** The part table follows `dynamic_arm64.c`. Without the `MIDR_EL1` emulation the
  per-CPU sysfs pass reads `cpu_capacity` (decimal), as `cpuid_arm64.c:272` does;
  `dynamic_arm64.c:396` reads `cpu_capability`, which Linux does not have (Linux v6.12
  `Documentation/ABI/testing/sysfs-devices-system-cpu` lists `cpu_capacity` only). Every core built for
  ARMv8.3 and up needs FCMA, since its `trsm` kernels hold `FCMLA`; the Apple CPUs macOS and
  Linux run on (M1 and later) have it.
  The SME cores (`armv9sme`, `vortexm4`) are built with the optional SME F64F64, as those of the
  reference are (`kernel/Makefile:30`, `:41`), so they need it detected: the reference picks
  them on SME alone (`dynamic_arm64.c:625-639`, `support_sme1`). Each probe
  decodes it from its raw values in a pure function, and it counts only alongside SME. A
  Windows without the SME flags answers false, so it never gets an SME core.
  The Windows path (registry `CP 4000`, `IsProcessorFeaturePresent`) and the sysfs pass, which no
  machine here runs, are tested with recorded inputs (`windowsCaps`, `hwcapCaps` over a fake
  sysfs): Snapdragon X Elite, Microsoft SQ1 and SQ2, Azure Cobalt 100; Raspberry Pi 3, 4 and 5,
  Neoverse N1 and N2, and the M1 under Asahi, from published `/proc/cpuinfo` dumps, the QEMU TRM
  models and the Linux `cputype.h`. Each gets the core the reference picks; on Windows the reference has
  no run-time detection (ARMV8, `dynamic_arm64.c:362`), so the part table and SVE test apply as
  on Linux. Cobalt 100 is implementer 0x6d, unknown to the reference: `armv8sve` with the Windows
  SVE flags, else `armv8`.
- **power.** POWER10 needs ISA 3.1 and MMA. POWER3 to 5, 970, Cell, G4 and 440, static targets
  upstream, are told apart by `AT_PLATFORM`, the PVR or the ISA bits, so none runs code of a later
  generation. A CPU nothing names gets the portable kernels (the reference guesses
  POWER8, `dynamic_power.c:344-346`). AIX is not a Zig target (`std.Target.Os.Tag` has no `aix`).
- **mips.** The reference tests `HWCAP_LOONGSON_CPUCFG` the wrong way round
  (`dynamic_mips64.c:168`) and its `cpucfg` word (`0xc8080118`, `:122`) has both registers zero; both are corrected, unverified on hardware.

### Configuration

`Config.zig` reads every variable the reference reads at init, once, into a value
(`Config.fromEnv`); `blas.config` keeps it. Defaults match the behavior of the reference when a variable is unset. Each
value is read one variable at a time with no allocation, from a map (`blas.init`), a POSIX
`environ` block, or the Windows PEB (`Config.Env`). A value longer than `value_max` (64 bytes, ours: room for any core name)
reads as not parsable and falls back to the default (for a core name, to detection).
Initialization also caches the CPU count in `cpu_count` (1 without threads).

| Variable | Field | Effect here |
| --- | --- | --- |
| `OPENBLAS_CORETYPE` | `core_type_buf` | forces a core (selection, above) |
| `OPENBLAS_VERBOSE` | `verbose` | 1: fallbacks and unknown names; 2: the selected core and the serving object |
| `GET_OPENBLAS_CORETYPE` | `get_openblas_coretype` | POWER only (`dynamic_power.c:352`): set to anything, prints the core to stderr |
| `OPENBLAS_BLOCK_FACTOR` | `block_factor` | scales a computed gemm `p` (clamped to 10 to 200 percent, `parameter.c:521-522`) |
| `OPENBLAS_L2_SIZE` | `l2_size_override` | replaces the detected L2 size (KiB) in the blocking rules |
| `OPENBLAS_NUM_THREADS`, else `OPENBLAS_DEFAULT_NUM_THREADS` | `num_threads` | the LA464 blocking set; the thread ceiling of [`threading.md`](../kernels/blas/threading.md) |
| `GOTO_NUM_THREADS` | `goto_num_threads` | the fallback ceiling of [`threading.md`](../kernels/blas/threading.md) |
| `LD_HWCAP_MASK` | `ld_hwcap_mask` | s390x only: ANDed with `AT_HWCAP` before detection (`cpuid_zarch.h:35`) |
| `RSTD_BLAS_ACCELERATE` (rstd only) | `accelerate` | macOS: 0 keeps the routines off Accelerate ([above](#apple-accelerate)) |

Integers parse with the Zig base-0 rules after trimming whitespace; negative values clamp to 0
except `OPENBLAS_L2_SIZE` and `LD_HWCAP_MASK`. The OpenBLAS variables for OpenMP (`OMP_NUM_THREADS`,
`OMP_ADAPTIVE`), its thread pool (`OPENBLAS_THREAD_TIMEOUT`), debug prints (`GOTO_DEBUG`) and NUMA
buffers (`OPENBLAS_MAIN_FREE`) are not read: rstd has none of those
([#88](https://github.com/randyos-org/rstd/issues/88)). A bare leading zero is decimal, not
octal as with `strtoul` (`0o` is octal). Diagnostics print as `OpenBLAS: ...` through
`std.debug.print`, never on freestanding targets.

### Kernel provenance

Every per-core kernel was converted from OpenBLAS sources by `tools/blas_asm`, or ported by hand from the C where noted. The converter is retired ([#618](https://github.com/randyos-org/rstd/issues/618), user, 2026-11-20): rstd has diverged from OpenBLAS far enough that nothing is regenerated, so the converted files, `Vtable.zig` and the role tables are maintained by hand, and upstream fixes and additions are ported by hand. Its tools, as they were (the last commit with them is `48e710fa`):

| Tool | Reads | Writes |
| --- | --- | --- |
| `gen.zig` | the `.S` kernels of level 1 and level 2 | `blas<n>/<routine>/<arch>/asm/*.zig` (a folder for a long one) and their `__root__.zig` index |
| `uk.zig` | the inline-assembly microkernels of the C drivers (`<p><routine>_microk_<core>-2.c`) | `blas1/<routine>/<arch>/uk/*.zig` (a folder for a long one) and their index |
| `params.zig` | `param.h`, through a C program per core | `blas3/gemm/params_data/`, a file per architecture family |
| `sections.zig` | | (library) where a long text is cut into files |
| `survey.zig` | the `KERNEL` files and `Makefile.L1`, `L2`, `L3`; the rstd `asm/` and `uk/` indexes, hand `ports` and registries | the `coverage.md` tables (every `blas1/<routine>/` and `blas3/<routine>/`, and `blas2/`) |
| `openblas.zig` | `kernel/<arch>/KERNEL.<core>`, `KERNEL`, `Makefile.L1` | (library) which source each core uses |
| `roles.zig` | the `kernel/Makefile.L*` rules | (library) the make variable and flags of each role |
| `arch/<arch>.zig` | | (data) per-architecture defines, variants and patches |

#### Kernel selection

Which source a core uses follows `kernel/Makefile`: the `KERNEL.<core>` of the core (and what it
includes), then the `KERNEL` of the architecture, then `Makefile.L1` and its siblings. A plain
assignment in `KERNEL` overrides the choice of the core; only an `ifndef` leaves it.
`openblas.zig` evaluated this, deciding `ifdef`/`ifndef` on the variable itself and listing
both sides of any other conditional as alternatives. Consequences of the selection upstream makes,
reproduced as they are:

- x86_64 `csum`/`zsum` on the AVX-512 cores are `zsum_sse.S`/`zsum_sse2.S`
  (`kernel/x86_64/KERNEL:504-505`);
- loongarch64 `dsdot` is `dot.S` on LA264 and LA464 (`kernel/loongarch64/KERNEL:238`);
- arm64 `csum` is `csum.S` everywhere (`kernel/arm64/KERNEL:1`);
- The MIPS64 MSA complex `axpy`, `rot`, `swap` and `scal` are never selected: `KERNEL` resets
  them to the `arm/` C (`kernel/mips64/KERNEL:1-11`).

#### Conversion of the assembly

`gen.zig` turned each `.S` into one naked function per kernel, whose body is the assembly of the
source, unchanged in substance:

- **Preprocessing.** `zig cc -E` runs once per core and variant with the defines of the reference
  (`-DDYNAMIC_ARCH`, the `getarch.c` macros of the core, `DOUBLE`, `COMPLEX`, `CONJ`), since OpenBLAS
  selects code with `#ifdef <CORE>` and the ABI with `WINDOWS_ABI` and the like.
- **Variants.** One file per build variant (`Arch.variants`): x86_64 `sysv` and `win`, arm `hf`
  and `sf`, POWER `32`, `32le`, `64` (little-endian ELFv2) and `64be` (big-endian; Zig emits
  ELFv2 there too, but on PS3: Zig `src/target.zig:692` at 069480a1a), SPARC `32` and `64`. A variant leaves out the cores it never runs
  (`Variant.without`): the 32-bit-only POWER `ppc440`, `ppc440fp2` and `ppcg4` have no `64` or
  `64be` build.
- **Merged texts.** Cores whose expansions are identical share one file; texts that differ in
  under about a tenth of their lines (`similar`, the converter threshold, its `gen.zig:382`) share one too, with the differing lines under
  `parts`, chosen at comptime.
- **Rewrites.** Directives that declare the function or its section go (Zig places it); tabs
  become spaces; named labels become numeric local labels, so none reach the symbol table; x86
  `.align N`, bytes on ELF and COFF but `2^N` on Mach-O (LLVM 21.1.0: `AlignmentIsInBytes = true` in
  `MCAsmInfo.h`, `MCAsmInfoDarwin.cpp` sets it false), becomes `.balign` (`align_bytes`);
  `uk.zig` did the same for the microkernels. A variant may rewrite every statement
  (`Variant.rewrite`; the sparc `64` variant turns `sll` into `sllx`).
- **Output.** Each file holds `keys` (core, variant and the parts of a merged file) and the naked
  `Body`; `serves` and `kernel` in `registry.Entry` read the keys. File names are the role, the suffix of the source, the first core
  where one source splits, and the variant: `daxpy_atom_sysv.zig`,
  `daxpy_sse2_barcelona_win.zig`. The `asm/__root__.zig` of the routine lists every file by slot;
  `registry.Kernels` turns it into a module for `kernels/<arch>.zig`.
- **Long files.** No converted kernel is a file over 500 lines (`sections.max_lines`). One that would be is a folder of that name: `__root__.zig` with the `keys` and `Body`, and its text in `text<nn>.zig` sections that the root joins, cut only at a label or macro outside any macro, so each is a run of whole labeled blocks, as few and as even as the limit allows. A long file of microkernels is a folder with a file per form (the source preprocessed with `CONJ`, `XCONJ`, both or neither: `plain.zig`, `c.zig`, `x.zig`, `cx.zig`) and a `__root__.zig` that names every function. The indexes import either form.
- **x18 on arm64.** One build serves every OS, and x18 is the platform register on Windows (the
  TEB) and Apple (reserved; "Don't use this register"). Sources: Microsoft, "Overview of ARM64 ABI
  conventions", <https://learn.microsoft.com/en-us/cpp/build/arm64-windows-abi-conventions>;
  Apple, "Writing ARM64 code for Apple platforms" ("The platforms reserve register `x18`"),
  <https://developer.apple.com/documentation/xcode/writing-arm64-code-for-apple-platforms>.
  Upstream stopped using it as scratch in 0.3.18, for Apple M1 (`Changelog.txt:1298`); `gemv_n.S`, `gemv_t.S`, `zgemv_n.S` and `zgemv_t.S` still save and
  restore it with the callee-saved registers, writing back the value they found, which is
  harmless. The `check` in `arch/arm64.zig` stopped the converter on any other use; a hand edit keeps x18 so.

#### Fixes to upstream sources

The per-core tests found bugs in some of the assembly of OpenBLAS itself, still present on master at
v0.3.34-794. The converter fixed each before converting it: a `Patch` in its `arch/<arch>.zig` was an exact find and replace on the upstream text that had to match `count` times, with a comment saying what was wrong. The converted files carry the fixed code. The [issues labeled `upstream: openblas`](https://github.com/randyos-org/rstd/issues?q=is%3Aissue+label%3A%22upstream%3A+openblas%22) hold the issue text for each. No
core takes the kernels of the extremes and `nrm2` anymore ([`readme.md`](../kernels/blas/readme.md#one-contract-on-every-core)),
fixed or not, nor the peeling x86_64 `zdot_atom.S`, so they are no longer converted (below). Their
patches stay in the same files as `retired`, the record of those fixes: every run checks that
they still match upstream, none applies them, and a full run stops on a live patch that applied
to nothing.

- `x86_64/zdot_atom.S`, Windows: Windows passes the address of a 16-byte result first, shifting
  the arguments along; the kernel read that address as `n`. Fixed the way `zdot_sse2.S` already
  does it.
- `x86_64/zgemv_t_atom.S`, Windows: read the double `alpha_i`, which Windows passes on the
  stack, with a single-precision load; its sibling kernels use the double one.
- `x86_64/scal_sse.S`, `scal_sse2.S`, `scal_atom.S`, Windows: read the flag (whether a zero
  `alpha` keeps NaN) from the stack slot of `incy`, `64(%rsp)`, not that of the tenth argument,
  `80(%rsp)`, so a zero `alpha` stored zeros over NaN and infinity where the interface asks for
  NaN. `scal_sse.S` also took a NaN `alpha` for zero (`comiss` sets ZF for NaN; `scal_sse2.S`
  has the `jp`), so with flag 0, as for a level-2 `beta`, NaN became zeros.
- `x86_64/zscal_atom.S`: never read the flag, so a zero `alpha` always stored zeros; it now
  tests it as `scal_atom.S` does. A NaN imaginary part beside a zero real one also counted as
  zero.
- `x86_64/iamax_sse.S`, `iamax_sse2.S`, `izamax_sse.S`, `izamax_sse2.S` (every `i?amax`,
  `i?amin`, `i?max`, `i?min` on x86_64): the index search takes the last element as the match
  unread, but counted it even when it had been read, so for a NaN extreme, which no element
  equals, it returned `n + 1`. It now returns `n` there.
- `x86_64/copy_sse.S`, `copy_sse2.S`, `zcopy_sse.S`, `zcopy_sse2.S` (opteron, opteron_sse3):
  loaded by adding to a zeroed register, so -0 came out +0 and a signaling NaN quiet. They now
  load as on the other cores, so the copy is exact.
- `x86_64/symv_L_sse.S` (`ssymv_L` on atom, barcelona, bobcat, core2, dunnington, nano,
  opteron, penryn, piledriver, prescott): the last two rows of a block, and the last two
  columns, zeroed the upper half of the matrix operand but not of the `x` operand, which holds the next
  elements, so an infinity there met a 0 and gave NaN in `y`.
- `power/scal.S`, `zscal.S` (power6, ppc970, cell): on Linux, read the flag argument at the ELFv1
  stack offset. Under ELFv2, and 32-bit, that slot lies past the arguments of the caller, so a zero
  `alpha` could multiply where it should store zeros: `cgbmv` with `beta` zero gave NaN. The
  fix reads it through `FRAMESLOT`, which has the offset of each ABI; the FreeBSD offsets were already
  right.
- `x86/amax.S`, `iamax.S`, `zamax.S`, `izamax.S`, the minima: took the new element unless it
  compared above the pick, and an unordered compare does not, so a NaN replaced the pick and the
  next element replaced the NaN. They now compare the pick with the new element, as the maxima
  do.
- `arm/amax_vfp.S`, `iamax_vfp.S`, the minima: moved on `lt`, which an unordered compare sets
  too, with the same effect; `mi` is less than only.
- `mips64/iamax.S`, `imax.S`, `izamax.S` and their minima (loongson3r3, loongson3r4), and
  `sparc/iamax.S`, `imax.S`, `izamax.S`: keep a pick per lane, and of equal picks the reduction
  kept that of the first lane, which can be the later index. They now take the smaller index of equal
  picks.
- `arm64/axpy.S`, `zaxpy.S`, `daxpy_thunderx2t99.S` (every arm64 core but the SVE ones and
  `vortex`, `vortexm4`) and `loongarch64/axpy_lsx.S`, `axpy_lasx.S`, `caxpy_lsx.S`,
  `caxpy_lasx.S`: returned at once for a zero `alpha`, so NaN and infinities in `x` never
  reached `y`, unlike the kernels of the other architectures; the level-2 triangular drivers pass
  `-x(j)`, which may be zero. The comparisons go. The ports of `arm64/axpy_sve.c`,
  `mips/?axpy_msa.c`, `riscv64/axpy_rvv.c`, `zaxpy_rvv.c` and `wasm/axpy.c` drop the same
  return.

The `lsx` and `lasx` kernels under `loongarch64/`, mostly where a stride is not 1:

- `sum_lsx.S`, `sum_lasx.S`, `csum_lsx.S`, `csum_lasx.S`: the double result was returned with a
  single-precision move, leaving its upper half undefined (NaN under qemu). `sum_lasx.S` also
  added doubles as floats.
- `casum_lasx.S`, `csum_lasx.S`: the final sum in single precision added the last block of eight
  twice; `casum` also added lane 6 in place of lane 7.
- `axpby_lsx.S`, `caxpby_lsx.S`: with `beta` zero and a stride on `y`, the leftover elements
  were written over the first ones.
- `axpby_lasx.S`: double precision skipped every other block of eight, and with `beta` zero
  never stopped.
- `axpby_lsx.S`, `axpby_lasx.S`, `caxpby_lsx.S`, `caxpby_lasx.S`, with a zero scalar: the
  elements past the last block were `alpha*x + beta*y` whatever the scalars, from `x` (`y`)
  elements the zero-`alpha` (`beta`) blocks left their pointer at, so a NaN or infinity met the
  zero. The tail now reads neither operand of a zero scalar, as `kernel/arm/axpby.c` does. Double
  `axpby` also compared the scalars with a single-precision 0 (`ffint.s.l`, upper half
  undefined), so it never took the zero-scalar blocks; and complex, with one stride 1 and the
  other not, has no such blocks, so a zero scalar now goes to the strided ones, which do.
- `caxpby_lsx.S`, `caxpby_lasx.S`: with `alpha` and `beta` zero and a stride on `y`, zeroed
  only the real parts, and `lasx` single one of them twice.
- `caxpby_lsx.S`: double, with a stride on `x` and none on `y`, stored the upper half of the second
  pair of each block over both halves.
- `max_lsx.S`, `min_lsx.S`: with a stride on `x`, compared by magnitude, as `amax` does.
- `camin_lsx.S`, `camin_lasx.S`: with a stride on `x`, the minimum started from `|re(x0)|`
  rather than `|re(x0)| + |im(x0)|`.
- `imax_lasx.S`, `imin_lasx.S`: with a stride on `x`, single precision below 8 compared against
  a first element never loaded, and double counted the indices up twice as fast.
- `iamin_lsx.S`, `iamin_lasx.S`: with a stride on `x`, double kept a minimum by the previous
  comparison, and `lasx` skipped the reduction across lanes.
- `icamin_lsx.S`, `icamin_lasx.S`: `lsx` below 4 elements started the index at 4 rather than 1,
  and with a stride on `x` its single precision started from an absolute value never computed;
  `lasx` single, with a stride on `x`, overwrote its index step, and its reduction over lanes 4
  to 7 mistook its own partial minimum for the value of lane 4, returning the index of lane 4.
- `snrm2_lsx.S`, `snrm2_lasx.S`, `cnrm2_lsx.S`, `cnrm2_lasx.S`: with a negative stride,
  returned 0. They scale by `?amax_k` of the same vector, which returns 0 for a stride below 1;
  they now walk `x` forwards from its lowest element.

Zero strides, found by the ported `utest/test_swap.c` and the per-core checks, which give every
two-operand kernel one zero stride beside a nonzero one. The reference is sequential, so a zero
stride means `n` operations on one element in turn:

- `sparc/swap.S`, `zswap.S`, `rot.S`, `zrot.S`: the strided loop loads a whole block before
  storing it, so `n` operations on one element acted as one. A zero stride now takes the
  one-at-a-time loop.
- `power/rot.S`, `zrot.S`, `swap.S`, `zswap.S`, `rot_ppc440.S`, `zrot_ppc440.S` (`zdrot_inc_0`
  in `utest` on cell), loongarch64 `swap.S`, `rot_lsx.S`, `rot_lasx.S`, and mips64 `swap.S`:
  the same bug, and the same fix.
- x86 `swap.S`, `zswap.S` and arm `swap_vfp.S`, `rot_vfp.S`: the upstream zero-stride cases
  skip the work or stop after one element, right only for some `n`; zero strides there now take
  one element at a time too.
- With only `incy` zero: x86_64 `zaxpy_sse2.S` (whose own zero-stride case fired only with both
  zero), `axpy_atom.S`, `zaxpy_atom.S`; power `axpy.S`, `zaxpy.S`, `axpy_ppc440.S`; sparc
  `axpy.S`, `zaxpy.S` (which now also returns for `n = 0`); loongarch64 `caxpy_lsx.S`,
  `caxpy_lasx.S` (upstream fixed `axpy_lsx.S` and `axpy_lasx.S` itself by v0.3.34-794); and `cswap_lsx.S`, `cswap_lasx.S` with `incx`
  zero. A zero stride there takes a one-at-a-time loop.
- The C sources ported to Zig had it too, fixed in the port: `riscv64/axpy_rvv.c` started every
  lane at `y[0]` and summed them, adding `y[0]` once a lane, and the segments of `zaxpy_rvv.c` and
  the blocks of `mips/saxpy_msa.c` and `daxpy_msa.c` load `y` before storing it
  (`axpy/riscv64/rvv.zig`, `axpy/mips/msa.zig`).

The `@Vector` ports of C kernels fix two more ([#232](https://github.com/randyos-org/rstd/issues/232), [#233](https://github.com/randyos-org/rstd/issues/233)):

- `x86_64/sasum_microk_haswell-2.c`, `dasum_microk_haswell-2.c`: peeled to a 32-byte boundary,
  so the sums followed the address; the port loads unaligned from the first element, as
  upstream Skylake-X blocks do (`blas1/asum/x86_64/kernel.zig`).
- `arm64/symv_U_asimd_4x4.c`: with `m - offset` not a multiple of 4 dropped the rows between
  the last multiple of 4 and the first column; the port adds them (`blas2/symv/driver.zig`).

Patches that work around Zig or QEMU rather than OpenBLAS, each removable once the cause is fixed
([upstream issues](https://github.com/randyos-org/rstd/labels?q=upstream)):

- `power/zdot.S`, `zdot_cell.S`: they return the complex result in f1/f2 as the ELFv2 ABI says ("64-Bit ELF V2 ABI Specification", revision 1.5, 2.2.6, homogeneous floating-point aggregates; copy read: <https://kib.kiev.ua/x86docs/POWER/ABI/leabi-20201201.pdf>),
  but Zig reads a two-float struct from r3/r4. The sources already copy it into r3/r4 for the
  Fortran interface; the patch turns that on.
- arm `cdot_vfp.S`, `zdot_vfp.S`, `sf` variant: they return through a pointer in r0, as AAPCS
  says (AAPCS32 2024Q3, Result Return: a Composite Type larger than 4 bytes "is stored in
  memory at an address passed as an extra argument",
  <https://github.com/ARM-software/abi-aa/blob/2024Q3/aapcs32/aapcs32.rst>), but Zig reads the struct from r0 to r3, so the patch drops the pointer and returns there.
- sparc, `64` variant: the sources scale 64-bit strides with `sll`, which under qemu keeps only
  the low 32 bits, so negative strides broke; the variant writes `sllx`. Whether real hardware
  behaves as qemu does is open.

#### Platforms not converted

Alpha, IA-64, C-SKY, E2K, POWER BG/P and RISC-V C910V have no converted kernels; the reasons are
in [`readme.md`](../kernels/blas/readme.md#not-supported-by-zig). `Arch.unsupported` lists sources the toolchain
cannot assemble.

#### Kernels not converted, and `unused/`

The `skip` list in `roles.zig` names the kernels `gen.zig` and `uk.zig` leave out because no core would
install them: the routed slots (`vector.routed`), everywhere, and on x86_64 the peeling
reductions, whose cores the index keeps (`skipped`). Code that does not apply to the rstd
column-major Zig API is not kept as dead code either: the converted files of the skipped kernels, the
vtable slots only row-major data or CBLAS reaches, and the stubs and tests of those slots live in
the git-ignored `unused/`, mirroring their old paths (snippets cut from a file that stays get
one file each, with a header naming the source). Nothing builds from `unused/`. Where an
interface mirrors an upstream one with a CBLAS row-major branch (`gerv_k` of `ger`, the level-3
`*_direct*` kernels), that branch is a short comment, never code.

### Source tree

| Path | Role |
| --- | --- |
| `__root__.zig` | the module: the global vtable, `init`, `shutdown`, `vtable`, `table`, `kernel`, core queries, test hooks |
| `Vtable.zig` | `gotoblas_t`, derived from `common_param.h` |
| `Config.zig` | the environment variables |
| `types.zig` | element and index types, `XDouble`, `exprecision` |
| `portable.zig` | `Op`, slot names, type dispatch, `install`, `finish` |
| `vector/__root__.zig` | the slots of the `@Vector` level-1 and level-2 kernels, `routed`, `peels`; the kernels are in `vector/` (`real.zig`, `complex.zig`, `half.zig`, their `util.zig`) |
| `registry.zig` | `Kernels` (export and install of converted assembly), `install`, `served`, `isLinked` |
| `abi.zig` | the build variant for the calling convention of a target |
| `fma.zig` | the contraction policy |
| `threading.zig` | the worker count and the plan; in `threading/`, the thresholds (`rules.zig`), `chunks.zig`, the claim loop and ordered combine (`region.zig`, `tasks.zig`), `partials.zig`, `team.zig` for level 3, and the tests (`_test/`) |
| `util.zig` | negative offsets, unaligned vector loads, `kernelSymbol`, `fits`, `vectorIeee`, `blue`, `extendedSum` |
| `apple_accel.zig` | the Accelerate CBLAS, bound at run time, and the routing to it; in `apple_accel/`, the table and its loading (`binding.zig`), the parts of a call (`split.zig`), `quirks.zig`, the calls whose bits follow the address (`address.zig`), and the routines by level (`level1.zig` to `level3.zig`, `lapack.zig`) |
| `_kernel.zig` | root of each per-core object |
| `cpu/__root__.zig` | `choose`, `detect`, `fromName`, the `CoreType` of the target; `Arch(family)`: the `vtableFromCoreType`, registry and `canRun` of each family |
| `cpu/detect/<arch>.zig` | probes and pure decisions |
| `cpu/coretypes.zig`, `corespec.zig`, `machine.zig`, `select.zig`, `osinfo.zig` | core enums, compile specs, what the CPUs of each core have, selection, auxiliary vector and OS queries (sysfs, sysctl, Windows registry) |
| `kernels/__root__.zig`, `kernels/<arch>.zig` | per-architecture kernel registries |
| `blas1/` | level-1 routines, one directory each; `interface.zig` (with `interface_extreme.zig`, `interface_bf16.zig`); `extremum.zig` (portable extremes); `uk_block.zig` (C-driver ports); `c_kernels.md` |
| `blas2/` | `gemv` (its x86_64 drivers in `driver.zig`, `driver_real.zig`, `driver_complex.zig`), `ger`, `symv`, `hemv` directories; `interface.zig`, `triangular.zig` (drivers in `triangular_driver.zig`), `banded.zig`, `symmetric.zig`; `buffers.md`, `coverage.md` |
| `blas3/` | one directory per routine; `interface.zig`, `driver.zig`; `gemm/` holds the tile kernels, `params.zig`, `params_data/`, `notes.md`, `coverage.md` |
| `ext/` | `bf16/` (bfloat16 and half kernels); `interface.zig`; `geadd/`, `matcopy.zig` (the `omatcopy` and `imatcopy` kernels), `laswp/` and `neg/` (their kernels over the gemm tile, in `kernel.zig`) |
| `../lapack/` | LAPACK over these routines: `cholesky.zig` (`potrf`, `potf2`, `potrs`, `potri`), `lu.zig` (`getrf`, `getrs`, `gesv`, `getri`), `gbtrf.zig` (`gbtrf`), `triangular.zig` (`trtri`, `trti2`, `lauum`, `lauu2`, `trtrs`), `relapack.zig` with `relapack_sygst.zig` and `relapack_pbtrf.zig` (the ReLAPACK `sygst`, `hegst`, `pbtrf`, the factorization of `getrf`, and under `-Drelapack` `potrf`, `trtri`, `lauum`; `algorithms.zig` chooses), `sytrf.zig` (`sytrf`, `hetrf` and `_rook` forms) over the kernels of `indefinite.zig` and `indefinite_panel.zig`, `trsyl.zig` and `tgsyl.zig` over those of `sylvester.zig`, `laln2.zig`, `lasy2.zig` and `tgsy2.zig`; from Reference-LAPACK itself: `norm.zig` (`lange`), `gecon.zig` (`gecon`) over `lacn2.zig` and `latrs.zig`, `schur.zig` (`hseqr`, `gees`), `trexc.zig` and `trsen.zig` over `laexc.zig`, `lsq.zig` (`gelsy`), `stebr.zig` (values-only divide and conquer, `xSTEBR`) over `laed8_br.zig`, `laed9_br.zig` and `laed4.zig`; `lq.zig` (`gelqf`, `orglq`, `ormlq`, the libflame method), `rq.zig` (`gerqf`, `orgrq`, `ormrq` over it), `gqr.zig` (`ggqrf`, `ggrqf`), `gls.zig` (`gglse`, `ggglm`), `equilibrate.zig` (`geequ`, `laqge`), `trevc.zig` (`trevc3`); shared: `interface.zig` (argument checks, vtable, thread rules), `auxiliary.zig` (`lascl`, `lartg`, `larfg`, `lapy2`, `laset` and the rest); ports of faer: `ops.zig`, `blas_calls.zig`, `householder.zig`, `qr.zig` (`geqrf`, `orgqr`, `ormqr`), `qr_pivot.zig` (`geqp3`), `qr_solve.zig` (`gels`), `bidiag.zig`, `bidiag_svd.zig` (with `bdsqr.zig`, `bidiag_secular.zig`, `bidiag_deflate.zig`), `svd.zig` (`gesvd`, `gesdd`), `tridiag.zig`, `tridiag_evd.zig`, `hessenberg.zig` (`gehrd`, `orghr`), `real_schur.zig`, `complex_schur.zig`, `balance.zig` (`gebal`, `gebak`), `evd.zig` (`syevd`, `syev`, `geev`) |
| `blas3/gemmt/` | the tests of `gemmt`; it runs the driver |
| `_test/` | test-only code, wired by `_test/__root__.zig` (below) |
| `unused/` | git-ignored, kept locally: kernels, slots and stubs no column-major Zig caller reaches (above) |
| `readme.md`, `threading.md`, `comparisons.md` (with `../design.md`) | documentation |

A routine directory holds its `__root__.zig` (its portable kernels and the tests of the kernels of
every core; callers reach kernels by slot, `portable.fetch` or `blas.kernel`, never by a named wrapper), and per architecture `<arch>/asm/` (generated), `<arch>/uk/`
(generated) and `<arch>/kernel.zig` (composition and hand ports) as the routine needs.
Every `blas1/<routine>/` and `blas3/<routine>/`, and `blas2/`, has a generated `coverage.md`:
which OpenBLAS source each core uses, and what rstd serves in its place.

`_test/` holds the code only tests use:

| Path | Role |
| --- | --- |
| `_test/types.zig` | tests of `types.zig`, which the per-core objects compile without `zigstd` |
| `_test/check.zig` | `eachCore`, `rig`, random operands, tolerant comparison |
| `_test/reference.zig`, `_test/pattern.zig`, `_test/bitwise.zig` | the wide reference `Wide`, `sqrtW`, `rootUlps` and the ulp bounds; the special-value `Pattern`s; bit-for-bit comparison |
| `_test/guard.zig` | `use` and `restore` of the global vtable; the level-2 buffer guards, static operands and NaN-filling allocator |
| `_test/blas1/edge/__root__.zig` | level-1 special values and denormals on every core |
| `_test/blas2/edge/__root__.zig` | level-2 special values |
| `_test/blas3/check/__root__.zig` | the level-3 harness the tests of each routine call |
| `_test/from_openblas/` | the suites of OpenBLAS itself, ported |

Outside `src/math/kernels/blas/`:

| Path | Role |
| --- | --- |
| `build/blaskern.zig` | the per-core objects |
| `build/qemutest.zig` | the steps of the qemu rigs |
| `build/qemu/machines/__root__.zig` | the qemu rigs and their test filters |
| `build/sshtest.zig` | the SSH test steps on a Mac |
| `build/bench.zig` | the benchmark steps: on the Mac, here and in a Linux VM |
| `build/wasmtest.zig` | the WASI test step |
| `build/__root__.zig` | `-Dblas-cores`, `rstd-test`, `rstd-check-macho`, `rstd-check-uefi`, `rstd-check-zig017` |
| `src/dll.zig` | run-time library loading, for Accelerate |
| `src/_test_qemu.zig` | test root of the OS-free rigs and the WASI tests |
| `test/qemu/` | boot code, linker scripts and runner of the freestanding and UEFI rigs |
| `test/linux/init.zig` | PID 1 of the Linux rigs |
| `tools/blasbench/` | the benchmarks: kernels, rstd against the libraries and reference binaries, the flyoff ([`readme.md`](../../../tools/blasbench/readme.md)) |
| `tools/rig/test_host.zig`, `tools/nix/` | running QEMU for the rigs on another machine |
| `tools/ssh_test.zig`, `tools/rig/qemu_watch.zig` | the SSH test runner; the watchdog of the rigs |

**Cores handed to weaker CPUs** (T18). Where detection, as in the reference, can give a CPU a
core whose object it cannot run, each case is decided by the [settled
decision](#settled-decisions) that target platforms come first: fixed where a RandyOS target or a
zfls host could meet it, else the choice of the reference kept and documented.

- **`katmai` on 32-bit x86 without SSE3, down to the 486:** kept. The last resort of a 32-bit build
  is Katmai, whose kernels need SSE (`dynamic.c:1177`); 32-bit x86 is neither a RandyOS target
  nor a zfls host.
- **`vortex` on any Apple CPU:** kept for Darwin, which the reference also gives `vortex`
  (`dynamic_arm64.c:353-360`). The A7 to A11 lack FCMA, but run iOS only; every Apple CPU macOS,
  Linux and RandyOS run on is an M1 or later. Elsewhere, `vortex` and `vortexm4` now need the Apple
  implementer code, since their objects are built for the M1 and M4.
- **`vortexm4` on a non-Apple CPU with SME and no SVE:** fixed. The reference picks it
  (`dynamic_arm64.c:544-548`), but such a CPU could be a Linux or Windows arm64 zfls host; it
  now takes the SVE test, then generic ARMv8.
- **Fallback of a forced core to `neoversen1` on ARMv8.0:** fixed. The reference runs a named
  core unchecked (`force_coretype`); rstd replaces one the CPU cannot run, but `runnable` on arm64
  cannot tell ARMv8.0 from 8.2, so `OPENBLAS_CORETYPE=neoversev1` on a Raspberry Pi 3 or 4 fell
  back to Neoverse N1. A stand-in now must need nothing the detected core does not.

### Threading

[`threading.md`](../kernels/blas/threading.md) specifies threading, and its plan is implemented: every routine
takes an `io: Io`; levels 1 and 2 split work into chunks fixed by the problem size and combine
partial results in chunk order, so results do not depend on the worker count; level 3 follows
the BLIS `jc x ic` ways over a shared packed `B` on `Io.Group.concurrent` (`blas3/threaded.zig`);
all scratch is allocated before any task starts, and workers adopt the floating-point
control state of the caller. `Config` parses the thread variables it reads. `threading.zig` holds the
machinery: the cached CPU count and ceiling, the thresholds, the chunks, the claim loop, the
ordered combine and the partial vectors, and the team and barriers of level 3. `nrm2` and `gemmt` stay
serial, for the reasons `threading.md` gives.

## Settled decisions

Questions decided once, with the reason, so they are not reopened without new evidence.

- **No address dependence** (2026-10-23). Results never depend on where operands sit in
  memory. On the x86_64 cores whose converted reductions peel elements until an operand is
  aligned, every such slot takes the `@Vector` kernel, `dot` included: it loads unaligned, and
  its several partial sums bound the error more tightly than one running sum
  ([`readme.md`](../kernels/blas/readme.md), "No address dependence"). The Accelerate calls
  that follow the address run the rstd kernels ([Apple Accelerate](#apple-accelerate), "Kept
  for address independence"). One exemption: the partial factor a failing `potrf` leaves in
  `A`, whose contract is the error and the failing pivot (user, 2026-12-06,
  [#1235](https://github.com/randyos-org/rstd/issues/1235)).
- **Column-major only** (2026-10-29). Rstd has no row-major entry points, and nothing upstream
  reaches only from the CBLAS row-major path survives: the Hermitian `Uplo` letters `v`/`m` go
  from `hpmv`, `her`, `hpr`, `her2` and `hpr2`.
- **`arm-softfp` is softfp** (2026-10-29). The soft-float ABI over the A15 VFPv4 and NEON,
  with the features pinned in `build/qemu/machines/__root__.zig`, so Zig 0.17 (whose model had them) and 0.18
  (whose model has none) build the same rig.
- **Timing on a host macOS keeps busy** (2026-10-29). Quiet the host first: the M6 auto-logs
  in, so `audiomxd` and `configd` rest, and with SIP off its indexing and model daemons are
  disabled (`tools/macos/configure_mac_host_arm.sh`). It runs macOS 27.2 (26B123). A run starts when no
  QEMU runs, the one-minute load is under 2, and no process passes 5% of a core in a
  `top -l 2 -s 5` sample; Activity Monitor and `sysmond`, which the user keeps open, are left out
  of the 5% test and their share is added to the limit. The limit is 2, not 1, because idle this
  macOS reads 1.1 to 2.3 with its CPUs 99% idle and no thread runnable (1.0 to 1.1 with one QEMU
  core busy), so under 1 never came in 8 hours. A watch every 20 s repeats any run another
  process disturbs; each run is made twice, and a row kept only where the two agree within 3%; the
  load before and after is recorded, and a ratio within 3% of parity is reported as within noise;
  multithreaded rows are indicative only. Against the earlier busy-Mac runs (load 2.6 to 9.1) the
  one-thread library rates moved by a median of 0.0%.
- **Level-3 threading follows BLIS** (2026-10-29): `jc x ic` ways sharing packed `B` through
  barriers, written from the published BLIS design, not its code (F. G. Van Zee, R. A. van de
  Geijn, "BLIS: A Framework for Rapidly Instantiating BLAS Functionality", ACM TOMS 41(3), 1-33,
  2015, <https://doi.org/10.1145/2764454>; the threading in T. M. Smith, R. van de Geijn,
  M. Smelyanskiy, J. R. Hammond, F. G. Van Zee, "Anatomy of High-Performance Many-Threaded
  Matrix Multiplication", IPDPS 2014, 1049-1059, <https://doi.org/10.1109/IPDPS.2014.110>). Where
  OpenBLAS and BLIS both make a choice, rstd defers to it: workers spin, as both do (inside a
  call without bound: BLIS `frame/thread/bli_thrcomm.c:264`, OpenBLAS `driver/level3/level3_thread.c:408`;
  the rstd spin is bounded, then sleeps, [`threading.md`](../kernels/blas/threading.md)), and the two BLIS barriers guard one `B` buffer rather than the double buffer of the prototype.
- **Filling upstream gaps** (2026-10-29). Where OpenBLAS and BLIS agree for a concrete reason
  (numerics, hardware, a measured trade-off), rstd defers to them. Where they leave a combination
  out only for simplicity, because their kernels cannot serve it, and a Zig `@Vector` kernel can,
  rstd fills the gap. So 32-bit POWER builds on POWER8 to 10 keep the rstd `@Vector` kernels: both
  upstreams run older code there only because their POWER8 to 10 kernels are 64-bit (OpenBLAS
  sends 32-bit builds elsewhere, `kernel/power/KERNEL.POWER8:1`: "Big-endian 32bit (AIX) is supported
  through the POWER6 GEMM kernels"; the BLIS POWER9 kernel is inline assembly loading pointers
  with `ld`, `kernels/power9/3/bli_gemm_power9_asm_d12x6.c:66`, its POWER10 ones C on MMA
  builtins, and it has no 32-bit POWER configuration).
- **Hermitian diagonals are real** (2026-10-29). `herk`, `her2k`, `her`, `hpr`, `her2` and
  `hpr2` set the imaginary parts of the diagonal to zero, as the reference does: `A = Aᴴ` makes them
  zero, and the stored ones are not part of the matrix. Where Accelerate leaves `beta` times the
  old ones, rstd zeroes them after the call.
- **Optional CPU extensions only when detected** (2026-10-29). The object of a core may use an
  extension only if detection (`runnable`) confirms it, so no core is chosen that can fault;
  `armv9sme` takes `sme_f64f64` on that condition.
- **Targeted testing** (2026-10-29). A change is tested where it reaches: filtered tests, and
  only the rigs and compile checks of the touched arches (`qemu-check-<rig>`); the all-rig steps run
  periodically over batches, not per change.
- **Target platforms come first; the rest is best effort** (2026-10-29). The platforms that must
  work and be tested are the RandyOS target machines (its `readme.md`: x86_64 PC and Intel Mac,
  aarch64 Raspberry Pi 3 to 5 and Apple Silicon, 32-bit arm Raspberry Pi 3, the 32-bit PowerPC
  750FX iBook G3) and the hosts that consume rstd (zfls: Windows, Linux and macOS on x86_64 and
  aarch64). Every other architecture is ported for completeness: where a choice cannot be tested
  there but OpenBLAS and BLIS agree on it, rstd follows them and documents why, rather than
  blocking on a rig; failures or gaps on those architectures are recorded, not release blockers.
  The tiers, platform by platform and core by core, are in [`support.md`](../../../support.md).
- **`rstd.math.linalg` is the public API; the BLAS is an implementation detail** (2026-10-29). The
  aim is a MATLAB-like library: callers pass vectors and matrices of any size and `linalg` picks
  the implementation; callers never choose a backend. `linalg.vector` takes fixed-size vectors
  and small matrices by value, with math names (`dot`, `length`, `cross`). Per size, it runs
  inline `@Vector` code (up to 8 per dimension) or calls the BLAS and LAPACK; the choice depends
  only on size and target, not on the type holding the data, so a call gives the same bits every
  time ("Planned: the public `rstd.math.linalg` layer", above). The BLAS keeps its slice and stride routines for `linalg` to
  call. `rstd.simd` is gone: its element-wise helpers (`mix`, `mulAdd`) moved to
  `linalg.vector`, and slice reductions became BLAS routines ([#52](https://github.com/randyos-org/rstd/issues/52)). Under SPIR-V each operation is
  a native SPIR-V instruction where one exists (`OpDot`, GLSL.std.450 `Length`, `Fma`: GLSL.std.450
  1.00 revision 17, <https://registry.khronos.org/SPIR-V/specs/unified1/GLSL.std.450.html>), used as is,
  not rebuilt or tuned: the goal is one API, not GPU speed.
- **The matlab port defers to modern BLAS and LAPACK** (2026-10-29; ended 2026-11-17 by M33, which deleted `rstd.linalg.matlab`, its routines in the public layer, the matlab88 source in `src/linalg/ref/matlab88/`). `rstd.linalg.matlab`
  ported 1980s LINPACK and EISPACK algorithms. Where the rstd BLAS or LAPACK (chosen per routine,
  as the next decision says) has the operation, the modern routine replaces the old one; the old one
  stays only where a test shows it better (more accurate, or right on an edge case the modern
  one gets wrong), and that test is kept with it. The M1 audit ("The matlab port against the
  modern BLAS and LAPACK", above) kept one (E1, the scaled determinant); E2 and E4 are fixed in
  the modern LAPACK instead (T125, T126; user, 2026-10-30).
- **`rstd.math.linalg` is an anthology of the best open-source methods** (2026-10-30). Each routine
  or kernel takes the best open-source implementation of its method, chosen one at a time, as
  the OpenBLAS and BLIS kernels are mixed today; nothing is all or nothing. For LAPACK the
  candidates are the LAPACK of OpenBLAS itself, the ReLAPACK recursive factorizations (MIT), faer (MIT,
  <https://codeberg.org/sarah-quinones/faer>), libflame and AOCL-libFLAME (BSD-3). Where only
  reference LAPACK had the routine, the faer port comes first, for speed out of the box. Reference
  LAPACK (modified BSD: permissive, no copyleft) is always available as the fallback where no
  other candidate has a routine or a base case (Q11, user, 2026-10-30), and a benchmark baseline
  otherwise. A choice changes when a benchmark or an accuracy test favors another source.
  Licenses must be MIT or BSD-style, permissive and free for commercial reuse; anything with
  copyleft, or any other license, is asked about first.
  Eigen (MPL 2.0, which would keep any port under MPL) is not a source: it appears only in
  benchmarks, built from upstream as a reference binary, never ported (user, 2026-10-30).
  The candidates and the choice for each routine and kernel family are in
  [`../lapack/sources.md`](../kernels/lapack/sources.md) (T113).
- **Bit guarantees hold on the CPU** (2026-10-29). The BLAS promises (the same bits for any
  thread count, one contract on every core, the first-NaN rule) hold on the CPU. Under SPIR-V
  the driver sets the precision of its instructions and may fuse `a*b + c`, so the Vulkan precision
  rules apply there.
- **Shaders keep their own API** (2026-10-29). `src/rgl/shaders/lib/` (shaderlib) is the one API
  shader code uses: the standard library for SPIR-V, with GLSL-friendly names that alias or wrap
  `linalg` calls where `linalg` has the operation (`dot`, `length`, the matrix-vector products).
  `cross` moves to `rstd.math.linalg.vector`, which shaderlib re-exports; `normalize`, `reflect`,
  `refract`, `faceforward`, `smoothstep`, `fract` and `step` stay in shaderlib, as shader
  operations lowered to native SPIR-V instructions. Shaderlib is the developer-friendly face, not
  a second implementation: everything a shader calls ends in a SPIR-V instruction where one
  exists, through `linalg` or directly. What the backend emits today, per operation (S1):
  [`shaders/lib/readme.md`](../../rgl/shaders/lib/readme.md); only the builtins lower natively,
  and the matrix instructions wait on the Zig SPIR-V assembler ([#198](https://github.com/randyos-org/rstd/issues/198)).
- **Workers adopt the floating-point control state of the caller** (2026-10-29). Threads do not
  inherit it (x86 Windows starts them at 53-bit x87 precision where a MinGW main thread has 64-bit, sources in [`threading.md`](../kernels/blas/threading.md);
  MXCSR and FPCR differ too if the caller changed rounding or flush to zero), so each task
  starts by applying the state captured on the calling thread. Rstd still never changes the
  environment of the caller itself; its workers copy it, and threaded results match serial ones for any
  caller ([`threading.md`](../kernels/blas/threading.md)).
- **Rank updates keep the zero skip of the reference** (2026-10-29). `ger` passes over a column whose
  `y(j)` is zero, `syr`, `her` and their packed forms one whose `x(j)` is, the rank-2 forms one
  where both are, as Reference-LAPACK 3.12.1 and master do, so a NaN or infinity in the other
  vector never meets that zero. OpenBLAS and BLIS disagree with each other and give no reason, so
  the reference decides; revisit when it drops the skip, as its PR #1323 did for the triangular
  routines (<https://github.com/Reference-LAPACK/lapack/pull/1323>, merged 2026-07-13) ([`comparisons.md`](../kernels/blas/comparisons.md) (5)).
- **Level-2 products fold fixed partial vectors** (2026-10-29). `symv`, `hemv`, `sbmv`, `hbmv`,
  `spmv`, `hpmv`, `trmv`, `tbmv`, `tpmv` and untransposed `gbmv` sum each element of `y` over
  the kernel calls of several columns. Above their thresholds the columns split into chunks fixed by
  the size, never the worker count; each chunk adds into a zeroed partial vector of its own and
  the partials are added to `y` in chunk order, as the OpenBLAS `symv_thread.c` sums per-thread
  buffers with `AXPYU_K`. The bit rule then holds by construction on every core, at the cost of
  changing the results of these routines from the one-pass serial order for sizes past one chunk,
  which a one-worker call shares; below one chunk they run as before ([`threading.md`](../kernels/blas/threading.md)).
- **LAPACK failures are errors** (2026-10-29). A matrix that is not positive definite is
  `error.NotPositiveDefinite` (its failing minor is not reported since Z13, issue #314), so a
  caller cannot go on with half a factor by forgetting a check; a NaN pivot fails, as in the
  reference `xPOTRF2`, where the OpenBLAS `ajj <= 0` passes it ([Extensions](#extensions)).
  An exactly singular `U` is `error.Singular`, its first zero pivot written to `pivot`; a NaN
  pivot is not zero, as the reference `xGETRF2` has it.
- **Loongson 3A fuses, as the reference does** (2026-10-29). `loongson3r3` and `loongson3r4`
  are modeled fused: OpenBLAS builds them with `-march=loongson3a` (`Makefile.system:1005`), where
  GCC contracts to `madd.fmt`, which GS464 and GS464E round once (their manuals, [#196](https://github.com/randyos-org/rstd/issues/196)).
  QEMU rounds `madd.fmt`, so no rig can check the fused bits (the axpy fused-bit test skips on
  rigs); correctness rests on the manuals and on reading the assembly of the objects.
- **Q9: futures on `Dispatch` as a fallback until the std `Group` is fixed, then revert**
  (2026-10-30). On `Io.Evented` with worker threads the std `Group` crashes on `Uring` and
  `Dispatch` ([#208](https://github.com/randyos-org/rstd/issues/208)). On `Dispatch` (macOS) the rstd worker tasks are plain
  futures, chosen by the comptime `threading.dispatch_futures`; every other `Io` keeps `Group`.
  The `Uring` futures have their own bug, so it stays unsupported with worker threads. Once
  `ssh-repro-group-aarch64-macos` passes on a new toolchain, the switch goes back to `Group` and
  the futures path is deleted ([`threading.md`](../kernels/blas/threading.md)).

## Alternatives considered

| Alternative | Reason not chosen |
| --- | --- |
| A drop-in `libopenblas` (CBLAS and Fortran symbols, `xerbla`) | A Zig API with named errors is the goal; an ABI layer would add the row-major mapping and callbacks for no Zig caller |
| One function per precision (`dgemm`, `zgemm`) | Duplicates every interface; a comptime type serves every float type, including those without slots |
| A vtable with fields compiled in or out per build | Every field present and `null` where absent keeps one layout for the main library and every object |
| Selecting kernels lazily per routine | Eager installation keeps a kernel call to one indirect call and the table immutable while kernels run |
| A mutex around initialization | Brings threading support into freestanding builds; a three-state handshake suffices |
| The `gotoblas_X` fallback chains of the reference | They follow no rule and put SSSE3 code on CPUs without it; the ISA subset rule cannot |
| Fall back to the generic core for an unknown `OPENBLAS_CORETYPE` | Detection gives a faster correct core (reasoned, not measured: generic runs the portable kernels; OpenBLAS on x86_64 picks by ISA there, `driver/others/dynamic.c:1178`); the name is reported |
| The converted kernel of each core in every slot, with quirks listed | Results then mean different things per core (`sdot` precision, NaN in the extremes, `nrm2`); [`comparisons.md`](../kernels/blas/comparisons.md) (X1) |
| Reproducing the accumulation order of the reference in the portable kernels | Not required for correctness; kept only where a Zig kernel replaces converted code of the same core |
| Converting the gemm assembly | The Zig tile runs at the measured peak on AVX2 and within a few percent on Apple cores (`notes.md`, `results-m6.md`); one source serves every core |
| Setting FTZ or Java mode to make vector lanes IEEE | Changes the environment of the caller, per thread; scalar code is used where lanes flush |
| `std.math.Complex` returns from kernels | Automatic layout cannot be a C return type; `CComplex` is an `extern struct` |
| Fortran `INTEGER` sizes | No Fortran ABI; `isize` addresses any array that fits in memory |
| Hand-editing converted kernels | Edits would be lost on regeneration; patches on the upstream text fail loudly when they stop matching |
| Bindings to a vendor BLAS picked by CPU vendor at build time: MKL on Intel, Accelerate on Apple, BLIS otherwise (Randy ChatGPT discussions, 2025) | One native port serves every target, freestanding and UEFI included, under one numerical contract; Accelerate stays as a run-time route on macOS |
| One static executable per backend, behind a launcher (Randy ChatGPT discussions, 2025) | The eager vtable makes run-time selection one indirect call per kernel, so one binary serves every core |

## Verification

### Test layers

| Layer | Files | What it checks |
| --- | --- | --- |
| Per-core kernels | the `__root__.zig` of each routine | the kernels of every linked core (`check.eachCore`) against a plain loop or a wide reference, over sizes and strides past every unroll, and zero strides, one beside a nonzero one too |
| Edge cases | `_test/blas1/edge/__root__.zig`, `_test/blas2/edge/__root__.zig` | special values against an `f128` reference, NaN in gaps and past the end, negative and page-sized strides; the reductions give the same bits with their operands shifted by any number of floats (those of `gemv` in `blas2/gemv/__root__.zig`) |
| Denormals | `_test/blas1/edge/__root__.zig` | denormal operands and results through every level-1 kernel, unflushed; `f32` lanes flush where `util.vectorIeee` says they do |
| Level 3 | `_test/blas3/check/__root__.zig` (used by the tests of each routine) | every side, triangle, transpose and diagonal, shapes around block edges, special values |
| Bit-exact models | `blas1/dot/__root__.zig`, `blas1/asum/__root__.zig`, `blas1/nrm2/__root__.zig`, `blas2/gemv/__root__.zig` | the Zig kernels that replace converted or C code give its bits (the x87 sums, `skylakexModel`, the half-precision `gemv`) |
| Buffers | `_test/guard.zig` | each level-2 kernel gets exactly the buffer its contract promises, with canaries |
| Interfaces | `_test/blas1/interface.zig`, `_test/blas2/interface.zig`, `_test/blas3/interface.zig` | argument errors and their order, quick returns |
| LAPACK | `../lapack/_test/cholesky/__root__.zig`, `_test/lu.zig`, `_test/lu_solve.zig`, `_test/triangular.zig` and the others in each routine file | on every core, shrunk and own blocking: `potrf` of `A = L Lᴴ` from a known `L` (backward within `2 (n + 2)` ulps, forward loosely), the exact failing pivot for a negative, NaN or infinite element, nothing outside the triangle read or written; the `potrs` residual within `8 (n + 2)` ulps of `L`, `Lᴴ` and `X` multiplied in magnitude, a NaN in `B` filling its column alone; `getrf` on square, tall and wide shapes (`P A` within `2 (min(m, n) + 2)` ulps of `L` and `U` multiplied in magnitude, `L` at most 1 in magnitude, `sqrt 2` complex), the first zero pivot with the factorization completed, NaN never singular, pivoting ties, NaN and infinite pivots, denormal pivots divided by; `getrs` for every `op`, its residual within `8 (n + 2)` ulps of `L`, `U` and `X` multiplied in magnitude, a NaN in `B` filling its column alone; `gesv` bit for bit `getrf` then `getrs`, singular before `B` is touched; `A X = I` for `potri` within `32 (n + 2)` ulps of `A` and `X` multiplied in magnitude; `A X = I` for `trtri` within `8 (n + 2)` ulps, both triangles and diagonals, a unit diagonal never read; the `lauum` products within `2 (n + 2)` ulps, the complex diagonal exactly real; `trtrs` for every `op`, within `8 (n + 2)` ulps; the single and parallel algorithms of each blocked routine, and the threaded ones (`potrf`, `potri`, `trtri`, `lauum`, `trtrs`, the `getrf` lookahead, `getrs`, `gesv`) bit for bit those of one worker at 2, 3 and 8, inline and on `Io.Threaded`; `potrf` through Accelerate on macOS, the upper `lauum`, `trtri` and the upper `potri` on arm64 macOS; the ReLAPACK routines (`_test/relapack/__root__.zig`, `sytrf.zig`, `trsyl.zig`, `tgsyl.zig`, `gbtrf.zig`): `sytrf`, `hetrf` and the `_rook` forms, random and zero-diagonal, rebuilt as `L D Lᵀ` from the LAPACK format within `32 (n + 2)` ulps of `A` and the factors multiplied in magnitude, singular at a zero `D` block; `sygst`, `hegst` for every problem against `M X Mᴴ` within `32 (n + 2)` ulps; `pbtrf` within `2 (n + 2)` ulps of the factor and its transpose multiplied in magnitude, stopping at a negative or NaN pivot; `P L U` from `gbtrf` within `2 (min(m, n) + 2)` ulps; the `trsyl` residual within `32 (m + n + 2)` ulps for every `op` and sign on quasi-triangular input; the ReLAPACK `potrf`, `getrf`, `trtri`, `lauum` by the checks of `cholesky.zig` and the rest, the `getrf` checks on both algorithms, and with `-Drelapack` against those of OpenBLAS within `64 n` ulps; the bits inline and on `Io.Threaded` |
| LAPACK, faer | `../lapack/*.zig`, `../lapack/_test/*.zig` | on the selected core: `gesvd` and `gesdd` in the four precisions, every job, square, tall and wide (past `11 / 6`, and past 128 for divide and conquer), `A - U Σ Vᴴ`, `Uᴴ U - I` and `V Vᴴ - I` within the faer `test_svd` tolerance (`128 eps sqrt(8 max(m, n))`), `Σ` nonincreasing and the same for every job; the faer `test_special` (zero, ones, identity), rank deficient, scaled past `SMLNUM` and `BIGNUM`, a lone denormal; NaN and infinity; the argument errors; the bits of one worker at 3 and 8; and the parts: `Q R = A`, `Uᴴ A V = B`, block reflections against single ones, Givens, the faer bidiagonal tests (`test_qr_algorithm`, `test_divide_and_conquer` at thresholds 4 and 8, `test_zink`, the deflation cases). QR: `Q R = A` and `Qᴴ Q - I` within `4 (m + n) eps` of `‖A‖`, square, tall, wide, rank deficient and a zero column; `ormqr` for both sides and `op`s and `orgqr` against one reflection at a time, with the `tau` of geqrf and the complex form of the reference; `gels` against a known least-squares or minimum-norm answer for `A` and `Aᴴ`, tall and wide, the residual in the trailing rows of `B`, `Aᴴ r` for an inconsistent system (`dqrt17.f`, the Reference-LAPACK threshold 30), rank deficient, zero, scaled, NaN. Eigen: `syevd` and `syev` for both triangles at the faer sizes and past 128, `A V - V Λ` and `Vᴴ V - I` within the faer `128 eps sqrt(8 n)`, values alone the same; the faer `test_special`, clustered, graded and Wilkinson matrices; the OpenBLAS `test_laed3_nan.c`; the faer tridiagonal tests (`test_evd_2_0` to `test_gh_82_mini`) through QR iteration and divide and conquer, and random, clustered, graded and zero tridiagonals; `Qᴴ A Q` tridiagonal and Hessenberg; `Z T Zᴴ = H` from `lahqr` with standardized blocks; the right and left residuals of `geev`, unit vectors with a real largest entry, pairs positive first, on random, zero, identity, Jordan, rotation, companion and triangular matrices; balancing (`D⁻¹ Pᵀ A P D`, and the eigenvalues of `D M D⁻¹` to the scale of `M`); NaN, infinity, scaling and the argument errors; and the bits of one worker at 3 and 8 for `geqrf` with `ormqr`, `syevd` and `geev` |
| LAPACK, reference | `../lapack/_test/norm.zig`, `_test/rq.zig`, `_test/gqr.zig`, `_test/gls.zig`, `_test/equilibrate.zig`, `_test/balance.zig`, `_test/trexc.zig`, `lq.zig`, `lsq.zig`, `qr_pivot.zig` | on the selected core, the test ratios and thresholds of the reference itself (30 in `TESTING/dtest.in`, 20 in `dec.in`): `gecon` within the `dget06.f` ratio of `1 / (‖A‖ ‖A⁻¹‖)`, the `latrs` scaled residual near overflow, the `lange` norms at the ends of the range; `gebal` on the `dbal.in` cases (the swap order of case 5, which `dgebal.f` in 3.12.0 does not give, and case 13 past the `f64` range checked only by `gebak` back) and `gebak` back; `trexc` every move with the `dget36.f` residuals, `s` and `sep` of `trsen` against the Kronecker operator; `gelqf`, `orglq`, `ormlq` by `dlqt01.f`, `dlqt03.f`, and `gerqf`, `orgrq`, `ormrq` by `drqt01.f`, `drqt03.f`; `ggqrf`, `ggrqf` by `dgqrts.f`, `dgrqts.f`; `gglse`, `ggglm` by the residuals and scalings of `dlsets.f` and `dglmts.f` and the optimality conditions; `geequ` by the powers of ten of `dchkeq.f` and its zero row and column, the four `laqge` outcomes exactly; `geqp3` by `dqpt01.f`, `dqrt11.f`; the `gelsy` rank and the minimum-norm solution of the SVD; `gelqf` and `gelsy` give the same bits at 1, 3 and 8 workers |
| Ported suites | `_test/from_openblas/` | the OpenBLAS `blat1`, `blat2`, `blat3`, `utest`, `utest/test_extensions` |
| Selection | `cpu/`, `cpu/_test/`, `cpu/detect/_test/` | decisions on synthetic `Caps`, served objects, names |
| Initialization | `__root__.zig` | the handshake, `shutdown`, environment copies, racing threads |
| Small files | `_test/types.zig`, `fma.zig`, `portable.zig`, `ext/`, `Config.zig`, `abi.zig`, `_test/apple_accel/` | types, contraction, dispatch, bfloat16, parsing, variants, the Accelerate binding, routing and address independence |

Not propagation, on purpose, as the reference has it (`_test/blas1/edge/__root__.zig`, `_test/blas2/edge/__root__.zig`): `axpby` with a zero `beta` never reads `y`, with a zero `alpha` never reads `x`, both zero store zeros; `rotm` with flag -2 changes nothing; in the extremes the first NaN wins, ties keep the first; `nrm2` is Inf for an infinity and NaN for a NaN, the plain sum of squares past `f64`; a zero `alpha` in `scal` follows its flag. In level 2 a zero `beta` overwrites `y`, a zero `alpha` returns once `y` is scaled, a Hermitian update stores a real diagonal, entries outside a band or triangle and a unit diagonal are never multiplied, and the rank updates pass over a column whose factors are zero; complex infinities may meet in another order, giving NaN (`pattern.expectWideAnyOrder`). The special values of a solve go off the diagonal and in the right-hand side, the diagonal dominating. Where the converted kernels of a core did otherwise, they are not used (`vector.routed`, [#226](https://github.com/randyos-org/rstd/issues/226)).

The ported suites (`_test/from_openblas/`) leave out what does not translate: `xerbla` and the bad-letter exits (rstd takes enums; only the letters a routine rejects stand in), checks that scalars come back unchanged, the snapshot and summary options, the CBLAS row-major layout and shifted argument numbers, `utest/test_fork.c` and `test_post_fork*.c`, and the `ARMV8` dot cases that preload a register. The heavy sweeps run their `.dat` tables natively and the smaller tables on the rigs (`reduced`); one more test runs every suite on each linked core.

Test names follow the path (`math.kernels.blas._test.blas1.edge.test...`), which the filters of the rigs
use.

### Every core

`eachCore(check)` in `_test/check.zig` runs `check` on a vtable holding the kernels of each linked
core over the portable ones (`portable.install`, `cpu.kernel.install`, `portable.finish`), for
every core this machine can run (`canRun`). A failing core is named and the rest still run.
Natively, only the target core is linked in debug unless `-Dblas-cores=all`; the rigs link
every core the target CPU runs. `vector.installAll` puts every `@Vector` kernel in one table, so
they run natively too.

### References and tolerances

- **Wide reference.** Level 1 and 2 compare with an `f128` reference (`reference.Wide`); level 3
  builds the dense operator of each routine at twice the precision (`f64` for `f32`, else `f128`) and
  accepts `2 (k + 2)` ulps of the sum of magnitudes (this and the `2 (n + 2)` and
  `8 (n + 2)` of the LAPACK tests are our margins over the roundings per element, not published bounds), `trsm` its substitution step by step.
  `sqrtW` adds Newton steps where the sparc64 `_Qp_sqrt` works in `f64` (Zig
  `lib/compiler_rt/sqrt.zig:493-494` at 069480a1a); `rootUlps` allows for the `f128` roots of
  the library itself there.
- **Order-free comparisons.** A core may sum in any order, so plain-loop checks allow rounding
  error; complex infinities may meet in another order than in the reference
  (`expectWideAnyOrder`).
- **No flush tolerance.** Denormals must come out as the reference has them on every core.
- **Exactness.** Bits are compared only where a Zig kernel models converted code of the same
  core: the x87 sums, the x86_64 `dot` vector blocks (`skylakexModel`), the half-precision
  `gemv`. The ported C drivers were also compared bit-for-bit against the OpenBLAS C, compiled with
  a stub `common.h` ([`blas1/c_kernels.md`](../kernels/blas/blas1/c_kernels.md)).

### Poisoning and guards

- **What must not be read holds NaN:** the other triangle, a unit diagonal, the imaginary
  parts of a Hermitian diagonal, band corners, padding rows, the gaps of strided vectors, `y` for a
  zero `beta`, the operands for a zero `alpha`.
- **What must not be written holds a sentinel or NaN** that must stay: rows of `C` past `m`,
  what follows its last column, the triangle a rank-k update leaves, the gaps and the elements
  past a vector.
- **Scratch is poisoned.** The test allocator hands out NaN-filled memory (`_test/guard.zig`), and the
  stack buffers of the interfaces hold NaN in tests, so a kernel that reads scratch it did not write
  fails.
- **Blocking is shrunk.** Level 3 runs on a vtable whose `P`, `Q` and `R` are shrunk to `2 *
  unroll_m`, 5 and `6 * unroll_n + 1` (ours, `shrinkBlocking` in `_test/blas3/check/__root__.zig`), so every block and panel edge comes at small sizes, then
  once at the blocking of the core itself, past `R` (natively also past twice `P` and `Q`).
- **Foreign tiles.** `blas3/gemm/__root__.zig` installs tiles other targets choose
  (`installTile`: the NEON tile, 8 x 3 complex) to run every routine over them on any host.

### One contract, no quirks

Every core keeps the contract of the portable kernels, so the edge and denormal tests hold every core
to the same expectations. Where the converted kernels of a core did otherwise, they are not used
(`vector.routed`) or are patched (above); the [issues labeled `upstream: openblas`](https://github.com/randyos-org/rstd/issues?q=is%3Aissue+label%3A%22upstream%3A+openblas%22) record what the upstream kernels do.

### OpenBLAS's suites

`_test/from_openblas/` ports the reference BLAS programs `test/[sdcz]blat[123].f` with their
`.dat` sweeps, the parts of their CBLAS versions (`ctest/`) that differ, and the unit tests
(`utest/`, `utest/test_extensions/`), transcribed mechanically from v0.3.34-317.

- **Tables.** The `.dat` tables run natively; the rigs (`reduced()`) take the example table in
  the header of each program (`N` up to 9). One more test per level runs the suites, on that table,
  on every linked core the machine runs.
- **Translation.** Bad arguments map onto the named errors. What cannot be translated is listed
  in `_test/from_openblas/__root__.zig`: `xerbla` and bad letters (only the letters a type
  rejects remain), checks that scalars come back unchanged, row-major CBLAS, `test_fork.c`,
  `test_post_fork*.c`, and the `ARMV8` `sdot`/`ddot` cases that preload a vector register.
- **More ports.** `blat3` runs every level-3 routine through the flat API, and `test_potrs.c`
  and the `dgesvd` of `test_kernel_regress.c` run through `rstd.math.kernels.lapack`, the
  matrix of the latter from the glibc `rand` as on the OpenBLAS Linux CI. `compare.zig` ports `test/compare_sgemv_*.c` and
  `compare_sgemm_*.c`: the half routines against `sgemv` and `sgemm` and a plain loop, to order
  256 natively, 24 on the rigs and per core.

### Rigs

`src/_test_qemu.zig` is the root of the OS-free tests: the whole BLAS tree and LAPACK;
the WASI tests run it too. The rigs run it, or the full test suite, where no host
here can.

| Rig | How | Covers |
| --- | --- | --- |
| `qemu-test-<machine>` (freestanding) | a test kernel per architecture under `qemu-system-*`: boot code and runner in `test/qemu/`, `single_threaded` but on the `-smp` machines, a 32 MiB heap, 64 MiB on x86_64 and aarch64 for the gemm packing buffer (ours, `test/qemu/heap.zig`, T132), every core the target CPU runs linked, LLD for the linker script | every BLAS and LAPACK test but those of `abi.zig` and `apple_accel.zig`, which need an OS (`default_filters`) |
| `qemu-test-<arch>-uefi` | the tests and runner of the freestanding rigs as a UEFI application (`test/qemu/uefi.zig`) under the QEMU OVMF and AAVMF, on the rstd UEFI `std.Io`; x86_64 and aarch64 | the platforms of the RandyOS loader: PE/COFF, the Microsoft ABI on x86_64, the UEFI CPU state |
| `qemu-test-x86_64-whpx` | the x86_64 kernel on the host CPU under WHPX, `SapphireRapids,+fma4,+xop`; x86_64 Windows hosts only | the AVX-512 cores and the Bulldozer family, which TCG cannot run |
| `qemu-test-linux-<machine>` | the nixpkgs kernel (issue #656) with the hosted test executable as PID 1 (`test/linux/init.zig`), `-smp 4` | auxiliary-vector detection, threads, files; the machines below |
| `ssh-test-aarch64-macos` | the full suite on an Apple Silicon Mac over SSH (`-Dssh-mac`, default `macmini-m6`) | `vortex`, `vortexm4`, SME without SVE, which the QEMU `-cpu max` cannot show; Accelerate |
| `ssh-test-x86_64-macos` | the x86_64 macOS suite on an Intel Mac over SSH (`-Dssh-mac-intel`, default `macmini-intel`) | Mach-O x86_64 on real hardware: the cores its CPU runs; the Accelerate AVX2 path |
| `ssh-test-x86_64-macos-rosetta` | the x86_64 macOS suite on the Apple Silicon Mac under Rosetta 2 | a comparison with the Intel Mac; the SSE cores only, since Rosetta hides AVX |
| `ssh-test-x86_64-macos-rosetta-avx2` | as above, with `ROSETTA_ADVERTISE_AVX=1` | the rstd `sandybridge`, `haswell` and `zen` cores too; not the Accelerate AVX2 path (SSH Mac below) |
| `wasm-test` | WASI under Node, a module with SIMD128 and one without (`wasm-test-simd128`, `wasm-test-portable`) | the tests of the freestanding rigs, `abi.zig` and `threading/_test/`, on the SIMD core and the portable path |
| `rstd-check-macho` | build only, x86_64 and aarch64 macOS, every core | Mach-O assembly errors |
| `rstd-check-uefi` | build only, x86_64 and aarch64 UEFI, the runner of the UEFI rigs, no filter | every OS-free test compiles for UEFI, also those the rigs leave out |
| `rstd-check-zig017` | build and link only, with Zig 0.17.1, the six zfls targets, every core | the zfls toolchain builds rstd (Requirements) |
| `rstd-test-x87` | the native suite as `pentium3` code (`x86-windows-gnu` or `x86-linux-musl`), Debug and ReleaseSafe; x86 hosts | x87 widths with threads and an OS; run in each full sweep, with the `-safe` rigs |

The freestanding and UEFI machines (`build/qemu/machines/__root__.zig`):

| Machine | CPU | Notes |
| --- | --- | --- |
| `aarch64` | `cortex-a72` | |
| `aarch64-sve` | `max` | SVE2, SME2, BF16: every arm64 core but the Apple ones; tier 3 (#619) |
| `aarch64-smp`, `x86_64-smp` | as `aarch64`, `x86_64`; four cores | multithreaded kernels: the threaded tests on their cores (`test/qemu/smp/__root__.zig`, [`threading.md`](../kernels/blas/threading.md) Verification) |
| `arm`, `arm-softfp` | `cortex-a15` | `eabihf`, and `eabi` for the `sf` variant of the kernels on the VFP the CPU has |
| `riscv64` | `rv64,v=true,vlen=512` | the VLEN of the widest linked core (x280; `zvl512b` in `Makefile.riscv64:6`) |
| `riscv64-vlen128`, `riscv64-vlen256` | `rv64,v=true,vlen=128`, `256` | the objects of `zvl128b` and `zvl256b` on the VLEN they are named for, the VLEN-agnostic `axpy` at both |
| `loongarch64` | `la464` | |
| `mips64r2el` | `Loongson-3A4000` | MSA, which the boot turns on: the kernels of the `loongson3r4` core (QEMU v10.1.0 `target/mips/cpu-defs.c.inc` sets `CP0C3_MSAP` for it, `I6400` and `P5600`, not `Loongson-3A1000` or `24Kf`) |
| `mips64r2` | `Loongson-3A1000` | big-endian, no MSA |
| `mips64r6el`, `mips64r6` | `I6400` | the MSA kernels of the i6400, i6500 and p6600 cores |
| `mips32r2el`, `mips32r2` | `24Kf` | no 32-bit kernels apply: the portable ones run |
| `mips32r5el`, `mips32r5` | `P5600` | the MSA kernels of the `p5600` core |
| `i386` | `pentium3` | |
| `i386-max` | `max` under TCG | built for `nehalem`: the SSE2-and-up cores, each object for its own ISA |
| `i386-safe`, `i386-max-safe` | as `i386`, `i386-max` | ReleaseSafe: Debug stores every value to memory, which hides x87 width bugs (the T56 reductions failed only optimized) |
| `aarch64-quad` | as `aarch64` | `quad_precision`: `XDouble` is `f128`, so the `q` and `x` slots of the vtable get tested off x86 |
| `x86_64` | `max` under TCG | |
| `powerpc64le`, `powerpc64le-power10` | `power9`, `power10` | ReleaseSafe: the LLVM FastISel bug ([#186](https://github.com/randyos-org/rstd/issues/186)) |
| `powerpc64` | `power10` on `pseries` under VOF, big-endian | every 64-bit POWER core; Zig emits ELFv2 here too, so it boots as the little-endian rigs do; ReleaseSafe |
| `powerpc` | G4 on `mac99`, OpenBIOS | the `ppcg4` core; builds in debug |
| `powerpc-750` | `750` on `mac99`, OpenBIOS | the RandyOS iBook G3 target, `powerpc-freestanding-eabi` with CPU `750`: soft float, so no kernel objects (`-Dblas-cores=none`); the portable kernels. Not `750fx`, which OpenBIOS hangs on ([#225](https://github.com/randyos-org/rstd/issues/225)) |
| `powerpc-750-hf` | `750` on `mac99`, OpenBIOS | the 750 with hard float: every 32-bit core linked, none runnable (the PVR names none), so the portable kernels |
| `powerpc-440` | `440epb` on `bamboo`, no firmware | the `ppc440` core (its PVR, a 440GR Rev. B to Linux); not `ppc440fp2`, whose Double Hummer FPU QEMU lacks and no PVR shows ([#118](https://github.com/randyos-org/rstd/issues/118)). UART0 and the `DBCR0` system reset ([#737](https://github.com/randyos-org/rstd/issues/737)) |
| `powerpc-pseries` | the G4 build on a POWER10 in 32-bit mode | power3 to power6, ppc970 and cell as 32-bit code |
| `powerpc-power9` | a 32-bit POWER8 build, less `64bit` and `fpcvt`, on a POWER9 in 32-bit mode | power8 and power9 as 32-bit code (Settled decisions: filling upstream gaps); power10 cannot link, as LLVM fails on 32-bit ISA 3.0 builds ([#187](https://github.com/randyos-org/rstd/issues/187)) |
| `s390x` | `max` | |
| `x86_64-uefi` | `max` on `q35`, OVMF | baseline `x86_64-uefi` build; the app turns on the AVX and AVX-512 state |
| `aarch64-uefi` | `cortex-a72` on `virt`, AAVMF | baseline `aarch64-uefi` build; HVF on an arm64 Mac, SME there |

The Linux machines (`build/qemu/machines/__root__.zig`; `qemu-check-<machine>` builds the initramfs of one, outside
`qemu-check`):

| Machine | CPU | Notes |
| --- | --- | --- |
| `linux-aarch64` | `max` under TCG, the host CPU under HVF | baseline build: no SVE cores; `vortexm4` under HVF. The Debian 14 kernel (7.0): the 6.12 of Debian 13 is built without SME, which Linux allows from 6.16 |
| `linux-aarch64-sve` | `max` under TCG, also on a Mac | built for `neoverse_v1`: the SVE cores and `armv9sme`. No fiber `Io` tests: the std switch does not build for SVE ([#212](https://github.com/randyos-org/rstd/issues/212)) |
| `linux-x86_64` | `max` under TCG | 3 GB: the test is over 700 MB (the kernels of every core with debug info), and `/`, the unpacked initramfs, gets half the memory |
| `linux-arm` | `cortex-a15` | |
| `linux-riscv64` | `rv64,v=true,vlen=512` | |
| `linux-powerpc64le` | `power10` | baseline (pwr8) build in debug: up to the power9 kernels; detection sees a POWER10 |
| `linux-powerpc64le-power10` | `power10` | built for `pwr10`: the power10 kernels; ReleaseSafe, as the freestanding POWER rigs |

Stubs with no step: `sparc` (32-bit; LLD cannot link 32-bit SPARC: LLVM 21.1.0 `lld/ELF/Arch`
has `SPARCV9.cpp` only), `sparc64` and `sparc64-debug` (`sun4u`, ReleaseFast and Debug in images
OpenBIOS maps 4 MB of; tier 4, [#131](https://github.com/randyos-org/rstd/issues/131)), `powerpc-macho` and
`linux-i386` (the TCG x87 page-boundary bug). The big-endian rigs are `s390x`, `powerpc64`, and
`mips64r2`, `mips64r6`, `mips32r2` and `mips32r5`. Every family has a rig that builds in debug.
`-Dblas-cores` does not change what the rigs link.

Rig mechanics:

- **Results.** Where the machine has semihosting (aarch64, arm, riscv64, MIPS) the runner exits
  with the number of failed tests; elsewhere the step checks the printed summary for
  "0 failed". Consoles log live to `.zig-cache/qemu-test-<name>.log`. `-Dfail-fast` ends a rig
  at its first failing test (`tools/rig/qemu_watch.zig`, the SSH steps too).
- **Images.** OpenBIOS on `sun4u` maps the image writable only from 0x400000 to 0x800000, and nothing past it is readable until mapped (seen on the rig; the OpenBIOS source not checked). So the sparc64 boot (`test/qemu/sparc64.zig`) maps the rest through `call-method map` of the client interface before its first access past the window, and its linker script puts `.rodata` before `.text`, so the strings that mapping reads lie inside the window ([#131](https://github.com/randyos-org/rstd/issues/131)). The sparc64 rigs still split their tests into images by filter (`parts` in `build/qemu/machines/__root__.zig`), which keeps each run short. A rig whose firmware maps too little can make the build fail an image whose loaded span is past a window (`load_window`, `tools/rig/load_window.zig`; no rig sets it now). `-Dqemu-test-part=<part>` builds and runs only that image.
  The SVE rigs, 3.3 to 4.6 hours under TCG in one run, run in seven parts (`split`: `blas1`, `blas2-edge`, `blas2`, `blas3-tri`, `blas3`, `lapack-lu` and `rest`, every test the others leave out), one CI leg each ([#569](https://github.com/randyos-org/rstd/issues/569)); CI runs only those of `linux-aarch64-sve`, as the bare-metal and UEFI ones are tier 3 ([#619](https://github.com/randyos-org/rstd/issues/619)).
- **UEFI.** The app boots from a read-only FAT drive (the QEMU vvfat) with the edk2 firmware
  the Nix QEMU ships, as read-only pflash (`tools/nix/run.sh` finds it, so only on the test
  host). It takes its heap and a 1 MiB stack from boot services, turns off the watchdog,
  turns on the vector state, masks interrupts and then calls no firmware: the handlers save
  only 128-bit SIMD registers, which clobbers SVE and SME state, and a boot service unmasks
  interrupts again. So the console is the UART and exit is `ResetSystem`; the summary carries
  the result. It prints its load address for `addr2line`.
- **Progress.** On the rigs (`check.rig()`: freestanding, or `RSTD_TEST_PROGRESS`, which the
  Linux init and the SSH runs set) `eachCore` names each core as it starts, and the biggest
  cases are left to native runs.
- **Test host.** The QEMU of the rigs runs on another machine, `-Dtest-host=<ssh alias>`
  (`macmini-m6` by default when rstd is the root project; `-Dtest-host-off` runs it here); the
  images still build here (`tools/rig/test_host.zig`). Each run copies its files to `/tmp` on
  the host, runs QEMU from the Nix flake in `tools/nix` (nixpkgs pinned by `flake.lock`) and
  streams the console back to the watchdog and live log. At most `-Dtest-host-jobs` (8, our default) rigs run
  there at once, across builds. On an arm64 Mac, `aarch64`, `aarch64-uefi` and `linux-aarch64` run under HVF on
  the host CPU (Apple, SME2, no SVE: the `vortexm4` kernels run too); `-Dtest-host-tcg` keeps
  them on TCG. `x86_64-whpx` stays local.
- **KVM and CI.** `-Dqemu-kvm` runs the rigs that have KVM arguments (`Machine.kvm`; `x86_64`, `x86_64-smp` and `x86_64-uefi` so far, `-cpu host`) under KVM on a Linux host of their architecture; the rest stay on TCG. The CI rig job runs them so on the GitHub Linux runners, the latest Zig only, with the QEMU and firmware of tools/nix ([#343](https://github.com/randyos-org/rstd/issues/343), [#344](https://github.com/randyos-org/rstd/issues/344); the aarch64 rigs on arm64 runners, KVM where they offer it, [#345](https://github.com/randyos-org/rstd/issues/345) and [#346](https://github.com/randyos-org/rstd/issues/346); #347 to #349 add the rest). Run here, not on a test host, `tools/rig/qemu_watch.zig` fills in `@qemu-data@` from the QEMU on `PATH`, so the UEFI rigs run on any machine whose QEMU has the firmware.
- **WHPX.** The QEMU model plus FMA4 and XOP, of which WHPX keeps what the host has; `host` and
  `max` stop in SeaBIOS. TCG implements no AVX-512, FMA4 or XOP (QEMU v10.1.0
  `target/i386/cpu.c`: neither `TCG_7_0_EBX_FEATURES` nor `TCG_EXT3_FEATURES` has them), so the `skylakex`,
  `cooperlake` and `sapphirerapids` kernels, and those of the Bulldozer family, run only there, on a
  host that has them.
- **SSH Mac.** `build/sshtest.zig` cross-compiles and copies the tests to the SSH alias; the
  address and login of the Mac stay in the SSH config. `ssh-bench-aarch64-macos
  -Dopenblas=<checkout>` races the kernels there (`build/bench.zig`, `tools/blasbench/`); the results are in
  [`results-m6.md`](../../../tools/blasbench/results/results-m6.md). The Rosetta cpuid shows AVX2 and FMA only
  with `ROSETTA_ADVERTISE_AVX=1`; its commpage and `hw.optional.avx2_0` never do, and the Accelerate
  results are bit-identical either way, so the Accelerate AVX2 path needs Intel hardware.

### What runs where

| Check | Native (`rstd-test`) | Freestanding rigs | Linux rigs | SSH Mac | wasm |
| --- | --- | --- | --- | --- | --- |
| Cores linked | target core in debug, `-Dblas-cores` | all the CPU runs | all the CPU runs | all | the SIMD core; none without SIMD128 |
| `.dat` sweeps | full | header tables | header tables | full | header tables |
| Detection probes | host | ID registers or instructions | auxv, sysfs, `/proc` | `sysctl` | none |
| Threads | yes | no (`single_threaded`) | yes | yes | no |
| `abi.zig` | yes | no | yes | yes | yes |
| `apple_accel.zig` | yes | no | yes | yes | no |
| Level 3 | yes | yes | yes | yes | yes |
| LAPACK | yes | yes | yes | yes | yes |

## Implementation plan

1. **Threading.** Landed: levels 1, 2 and 3 thread ([`threading.md`](../kernels/blas/threading.md)).
2. **Zig-idiomatic interface** (Z7 to Z18, [#308](https://github.com/randyos-org/rstd/issues/308) to [#319](https://github.com/randyos-org/rstd/issues/319)). Slices, exact error sets with plain names, and documented
   panics ([above](#planned-a-zig-idiomatic-interface)), with the codebase-wide pass.
3. **Remaining level 3.** Landed: 3M, the small-matrix path, and bfloat16 and half-precision
   level 3 (`blas3/half.zig`); the Cooper Lake `sbgemm` small-matrix kernels, in the portable bits.
4. **Extensions.** Landed ([below](#extensions)), `bgemm` with the half gemms.
5. **Per-core tuning.** Act on the recommendations of [`results-m6.md`](../../../tools/blasbench/results/results-m6.md) and
   [`comparisons.md`](../kernels/blas/comparisons.md), and convert assembly where `@Vector`
   cannot reach: arm64 SVE, POWER10 MMA, AMX and AVX-512 BF16 for `sbgemm`, and Skylake-X only
   if measured below 85% of its kernel ([`blas3/gemm/notes.md`](../kernels/blas/blas3/gemm/notes.md)).

## Open issues

- Upstream, toolchain and emulator problems, with their workarounds, are in
  [the upstream issues](https://github.com/randyos-org/rstd/labels?q=upstream); open numerical and performance questions in
  [`comparisons.md`](../kernels/blas/comparisons.md).
- The mips `cpucfg` corrections and the sparc `sllx` rewrite are unverified on hardware; ARMv7
  NEON and AltiVec flushing was seen on the rigs, not on hardware.
- Cores the rigs cannot run (Bulldozer, Piledriver and Steamroller microkernels on a host
  without FMA4 and XOP; the AVX-512 cores on a host without AVX-512) are compiled and
  symbol-checked only.
