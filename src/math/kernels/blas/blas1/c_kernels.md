# Porting OpenBLAS's C level-1 kernels

Some OpenBLAS kernels are C, not assembly: a driver (`kernel/<arch>/ddot.c`) around a block kernel, which is an inline-assembly microkernel (`ddot_microk_haswell-2.c`) or C intrinsics, or a driver with no block at all. `axpy` was the first routine ported this way, `dot` on x86_64 the second, then x86_64 `scal`, `rot` and `gemv` (level 2, in `blas2/gemv`). All go through the same machinery. Where these ports sit among the other kernel kinds is in [`design.md`](../../../linalg/design.md#kernel-kinds).

## The parts

| Part                  | Where                                   | Made how               |
| --------------------- | --------------------------------------- | ---------------------- |
| Inline-assembly block | `<routine>/<arch>/uk/<p><r>_<core>.zig` | converted, by hand now |
| Driver assembly       | `<routine>/<arch>/uk/<p><r>.zig`        | converted, by hand now |
| Index: core to block  | `<routine>/<arch>/uk/__root__.zig`      | converted, by hand now |
| Index for `gemv`      | `gemv/<arch>/uk/index_n.zig`, `_t`      | converted, by hand now |
| Driver                | `<routine>/kernel.zig`                  | hand-ported            |
| Intrinsics block      | `<routine>/<arch>/kernel.zig`           | hand-ported, `@Vector` |
| Composition per arch  | `<routine>/<arch>/kernel.zig`           | `uk.Kernels(...)`      |
| Registry              | `kernels/<arch>.zig` `modules`          | one line per routine   |
| Tests                 | `<routine>/__root__.zig`                | handwritten            |

`uk_block.zig` holds what is shared: `Entry` (a row of the index), `find`, the `Block` kinds, and `Kernels`, which exports the kernels of the core (`blaskern_<slot>_<core>`) and points the vtable at them. A core whose source is a whole `.S` kernel still goes through `asm/__root__.zig`; `Kernels` takes both and prefers the assembly.

## How the blocks were converted

`tools/blas_asm/uk.zig` converted them; it is retired ([#618](https://github.com/randyos-org/rstd/issues/618), user, 2026-11-20), and the converted files are maintained by hand. A new block is written by hand the same way. For each routine and each target that listed it, the converter:

1. converted every function with assembly in each `<p><routine>_microk_<core>-N.c` (or, for `zarch`, the function in the driver file): the `__asm__` statement as written, named operands, clobbers at the width of the registers used, `#if CONJ` resolved once per form. Where a file also tests `XCONJ` (complex `gemv`), each of the four forms is named by a suffix (`_c`, `_x`, `_cx`), and a form whose function is that of another form is an alias. A leading C branch that returns (the strided loop of `add_y`) belongs to the driver; the rest is converted as `<name>_asm`;
2. read the `#if defined(CORE)` chain at the top of each driver for which block each core includes and the block size of the driver (`n & -N`);
3. converted the functions with assembly the driver itself defines (`dscal_kernel_inc_8` in `dscal.c`), preprocessed with an empty `common.h` and no core defined, so its own fallbacks stay; one with statements it could not convert (a C loop before the assembly) was left to the ported driver;
4. wrote the index. A core that uses the driver but no chain link gets `.none`; a link whose file has no assembly gets `.vector`; `.own` names the assembly of the driver itself.

Which cores use the driver comes from `KERNEL.<core>`, then `KERNEL`, then `Makefile.L1`, through the make variables of the roles (`SDOTKERNEL`, `DSDOTKERNEL`). It did not edit what it converted, so a mistake upstream was fixed by a patch.

### Patches

The `patches` of a target were `arch.Patch` rows, as for the `.S` kernels: exact find-and-replace edits on the upstream text. The converted files carry them. A fix now is an edit of the converted file, listed in "Fixes to upstream sources" in [`design.md`](../../../linalg/design.md#fixes-to-upstream-sources). The x86_64 `dot` blocks the host can run needed none; the Bulldozer, Piledriver and Steamroller ones are untested at run time.

### Adding a routine

1. The blocks and index under `<routine>/<arch>/uk/`, converted by hand from the microkernels as the existing ones are: one function per `__asm__` statement, its operands, clobbers and forms as above.
2. Which cores take which block, from `KERNEL.<core>`, `KERNEL` and `Makefile.L1`, in the index.
3. The driver, `<routine>/kernel.zig` (below), with `slots`, `form(slot)`, `Kernel(slot)`, `Asm(slot, f)` and `entry(slot, mask, Block)`.
4. A `<routine>/<arch>/kernel.zig` that is a `uk.Kernels(...)` plus the `Vector` block of the architecture, and its line in `kernels/<arch>.zig` (replacing the plain `registry.Kernels(...)` line of the routine).
5. Tests, and the `coverage.md` of the routine updated by hand.

## What is ported by hand: the driver

The driver is the C function around the block, ported statement by statement. It lives once per routine, not per architecture, since the drivers of one name are the same C across cores.

- **Shape.** `n <= 0` returns first. The contiguous branch is `inc == 1` on both: `n1 = n & -mask`, the block for `n1`, then the scalar tail from `n1`. Anything else is the strided loop, with the unroll of the C and its pairing of products (`temp1 += m1 + m3`): reordering a sum changes the bits.
- **Block ABI.** The C hands the block a pointer to where the sum goes, zero beforehand. `Block.run(n1, x, y)` returns what the block left there: one element, or the array of partial sums for complex (`cdot` leaves eight, `zdot` four). `Asm` wraps a converted function that way.
- **Several blocks.** Where a driver calls more than one block function (the zeroing twin and strided block of `scal`), it declares `entryOf(slot, core, e, Vector)` instead of `Asm` and `entry`, and takes each function by name: the one in the microkernel, else the one in the driver (`e.own`), else its C, as the `HAVE_KERNEL_*` tests of the C pick. `Driver.slots` also lists the slots only converted assembly fills, so `uk.Kernels` exports those too. A core whose chain includes two blocks for one slot (`sgemv` on Skylake-X) is left out until a driver combines them.
- **No block.** The C falls back to a generic loop in the same file, which has its own order (`dot += y0*x0 + ... + y7*x7`), not that of the scalar tail. That is `Fallback`; `.none` in the index means it.
- **Contraction.** The build states whether the flags of the core contract multiply-adds (`fma.zig`, `fma.fuse`), and clang fuses within one expression (`tryEmitFMulAdd` in `clang/lib/CodeGen/CGExprScalar.cpp` tries the left product first): `a*b + c` fuses; a product kept in its own statement (`m1 = y*x`) does not; in `a*b + c*d` the first product fuses. A `float` product added to a `double` is rounded as `float` first, so the tail of `sdot` is unfused where that of `dsdot` is not. The driver calls `fmadd(fuse, T, a, b, c)` where, and only where, the C statement would contract.
- **Mixed types.** `sdot` sums in `double` and returns `float`; `dsdot` is the same file built with `DSDOT` and calls the block in chunks of 32 whatever the block size. Neither is ported: both slots are routed (`vector.routed`), since that block sums 32 `float` products in `float`.
- **Complex.** Results are `types.CComplex(F)` (an `extern struct`, so the C ABI returns it as the reference does). `*dotc` differs from `*dotu` only in the last two lines.
- **Threads.** The C `CNAME` splits long vectors over threads (`#if defined(SMP)`) and adds the partial sums. That is the job of the interface here; the driver is the single-threaded `dot_compute`, which is also what OpenBLAS runs below 10000 elements.
- **Strides.** `util.at` reaches negative offsets; the C indexes with `BLASLONG`, so the driver does.

## Kernels written in intrinsics

Where the block of an architecture is C intrinsics (`ddot_microk_skylakex-2.c`, AVX-512 cores) there is nothing to convert; the index says `.vector` and the `kernel.zig` of the architecture supplies `Vector(slot)`, a block on `@Vector`.

- Keep the operation order of the C, not just its value. Reductions are fixed: accumulators in a fixed number, folded in a fixed order, halves added, then `hadd`. Written the same way, the result is the same bits; written as `@reduce`, it is not.
- Mirror the intrinsics: `_mm256_extractf128_pd(a, 1)` is the upper half (`@shuffle`), `_mm_hadd_pd(h, h)[0]` is `h[0] + h[1]`, `_mm_hadd_ps` twice is `(h0 + h1) + (h2 + h3)`.
- Mirror the preprocessor choice. `#ifdef __AVX512CD__` is the `avx512cd` feature of the target, read in the per-core object, which is built with the features of the core. The 512-bit accumulators fold into the 256-bit ones before the 256-bit loop.
- Take `fuse` as a parameter of the block (`VectorBlockWith`) so a test can run both policies. `acc += a * b` on vector types contracts the same way as on scalars.
- Wider vectors than the host has still run, lowered to narrower ones, so the 512-bit path is testable anywhere against a lane-by-lane model of the C.

Other families the same way: NEON and SVE (`arm_neon.h`, `arm_sve.h`), RVV (`__riscv_v*`), MSA, z/Architecture vector builtins and POWER `__vector` types map to `@Vector` and `@shuffle`; where the C uses a fused instruction by name (`vfmaq`), use `@mulAdd` unconditionally, not `fmadd(fuse, ...)`.

## Tests

- `check.eachCore` runs the check of the routine against every linked core the machine can run, over `check.sizes` and `check.strides`, so each block size and unroll boundary is hit. A failing core is named and the rest still run. Build with `-Dblas-cores=all`, or only the host core is linked.
- Tolerances: a core may sum in any order, so the plain-loop check allows rounding error.
- Where the order is fixed, check the bits: the vector block against a scalar model of the C (`skylakexModel` in `dot/__root__.zig`), for each policy.
- A driver can be checked against the OpenBLAS C itself by compiling the original with a stub `common.h` (`BLASLONG`, `FLOAT`, `CNAME`, the complex struct) and `-ffp-contract=on` or `off`, then comparing results bit-for-bit with the ported driver over the same data. For `dot`, `tools/dotverify/run.sh <OpenBLAS checkout> [zig]` does this (`src/math/kernels/blas/_verify_dot.zig`) on the x86_64 cores the host runs.
- Cores the host cannot run (FMA4 and XOP for Bulldozer and Piledriver, AVX-512 for the Skylake-X family) are compiled and symbol-checked natively; running them needs `qemu-test-x86_64-whpx` on a host that has them, since the QEMU TCG emulates neither (in v11.1.2, `TCG_EXT3_FEATURES` and `TCG_7_0_EBX_FEATURES` lack FMA4, XOP and AVX-512F: <https://github.com/qemu/qemu/blob/4fc49f46dc95d4a27de2509e7fceb2931e91faeb/target/i386/cpu.c#L955>).

Zig exits 0 on an inline-assembly error and writes an empty object, so check that a new object really exports the symbols (`llvm-nm`).
