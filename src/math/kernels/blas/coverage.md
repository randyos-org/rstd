# Reading the kernel coverage pages

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. Each page (`blas1/<routine>/coverage.md`, `blas2/coverage.md`, `blas3/<routine>/coverage.md`) lists, per architecture and core, the source each kernel is built from and what rstd serves in its place, so the gaps show.

## Levels 1 and 2

Each cell is the source that the `KERNEL.<core>` of that core selects for the make variable of the column, falling back to the `KERNEL` of the architecture, then to the `Makefile.L1` or `Makefile.L2` default (`|` separates alternatives chosen by a conditional), and after the arrow what rstd serves for that core.

A level-2 cell covers every role built from its source: the complex `gemv` forms `r`/`o`/`s` build the `n` source and `c`/`u`/`d` the `t` source (`CONJ`/`XCONJ`). The `v`/`d` forms of `ger`, built from the `u`/`c` source with `XCONJ`, have no vtable slot (`Vtable.zig`) and are left out. The half-precision kernels are built only with `BUILD_BFLOAT16`/`BUILD_HFLOAT16`; the rstd ones are those of `ext/bf16/kernel.zig`, the same on every core (`portable` there).

Upstream: a `.S` file is assembly, `(unsupported)` where LLVM cannot assemble it (the `arch/<arch>.zig` of the generator leaves it out); `+asm` and `+intrinsics` mark C whose block for that core (or the file, or a `.c` it includes) has inline assembly or intrinsics, a text search; unmarked C is plain C. `(no <feature>)` marks intrinsics the core cannot run (`machine` in `cpu/corespec.zig`), which upstream picks by the compiler. Neither counts as tuned.

Rstd:

- `asm`: the converted `.S` (`asm/`);
- `C+asm`, `C+vec`, `C`: the Zig port of the C upstream: around its converted inline-assembly block (`uk/`) or in `asm` written for its intrinsics, on `@Vector`s for its intrinsics, or in plain Zig (a hand port is in the `ports` of its `kernel.zig`);
- `vec`: the `@Vector` kernels (`vector/__root__.zig`);
- `routed`: the portable kernels, by design (`vector.routed`);
- `portable`: the portable kernels, **bold** where upstream is tuned (a gap);
- `n/a`: rstd has no such core.

The `Q` and `X` columns stay portable by design. On Apple systems arm64 takes `vec` only for routed slots and those of `sum`, which Accelerate lacks (`registry.unaccelerated`). A core whose kernel object is not linked runs those of the core that serves it (`registry.served`).

## Level 3

Each cell is the source that the `KERNEL.<core>` of that core selects for the make variable of the column, falling back to the `KERNEL` of the architecture, then to the `Makefile.L3` default; `generic` where that default is the `kernel/generic` file for the unroll of the core, `-` where upstream does not build it. `|` separates alternatives chosen by a conditional. `+asm` and `+intrinsics` mark C with inline assembly or intrinsics in the file or a `.c` it includes (a text search); `(unsupported)` marks assembly LLVM cannot assemble, `(no <feature>)` intrinsics the core cannot run, neither counted as tuned.

The `rstd` row says what rstd serves for every core of the architecture: `tile` is the Zig port of `kernel/generic` over the `@Vector` gemm tile (`gemm/kernel/__root__.zig`, `gemm/loops.zig`), built into the kernel object of each core (a core with none runs the portable build of the same source); `none` is nothing yet; `n/a`, no rstd target. A cell is **bold** where upstream is tuned and rstd has nothing (a gap); cores rstd does not know are left out of the gaps.
