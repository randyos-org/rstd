# `max` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | smax                 | dmax                 | qmax                |
| -------------- | -------------------- | -------------------- | ------------------- |
| ATOM           | `amax_sse.S` → vec   | `amax_atom.S` → vec  | `amax.S` → portable |
| BARCELONA      | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| BOBCAT         | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| BULLDOZER      | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| COOPERLAKE     | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| CORE2          | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| DUNNINGTON     | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| EXCAVATOR      | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| generic        | `../arm/max.c` → n/a | `../arm/max.c` → n/a | `amax.S` → n/a      |
| HASWELL        | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| NANO           | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| NEHALEM        | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| OPTERON        | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| OPTERON_SSE3   | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| PENRYN         | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| PILEDRIVER     | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| PRESCOTT       | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| SANDYBRIDGE    | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| SAPPHIRERAPIDS | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| SKYLAKEX       | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| STEAMROLLER    | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |
| ZEN            | `amax_sse.S` → vec   | `amax_sse2.S` → vec  | `amax.S` → portable |

## x86

| core         | smax                 | dmax                 | qmax                |
| ------------ | -------------------- | -------------------- | ------------------- |
| ATHLON       | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| ATOM         | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| BANIAS       | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| BARCELONA    | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| BOBCAT       | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| BULLDOZER    | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| COPPERMINE   | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| CORE2        | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| DUNNINGTON   | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| generic      | `../arm/max.c` → n/a | `../arm/max.c` → n/a | `amax.S` → n/a      |
| HASWELL      | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| KATMAI       | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| NANO         | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| NEHALEM      | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| NORTHWOOD    | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| OPTERON      | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| OPTERON_SSE3 | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| P5           | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| P6           | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| PENRYN       | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| PILEDRIVER   | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| PRESCOTT     | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| SANDYBRIDGE  | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| VIAC3        | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| YONAH        | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |
| ZEN          | `amax.S` → vec       | `amax.S` → vec       | `amax.S` → portable |

## arm64

| core          | smax                 | dmax                 | qmax                         |
| ------------- | -------------------- | -------------------- | ---------------------------- |
| A64FX         | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| AMPERE1       | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| ARMV8         | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| ARMV8SVE      | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| ARMV9SME      | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXA510    | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXA53     | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXA55     | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXA57     | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXA710    | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXA72     | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXA73     | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXA76     | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXX1      | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| CORTEXX2      | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| EMAG8180      | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| FALKOR        | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| FT2000        | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| generic       | `../arm/max.c` → n/a | `../arm/max.c` → n/a | `max.S` (missing) → n/a      |
| NEOVERSEN1    | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| NEOVERSEN2    | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| NEOVERSEV1    | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| NEOVERSEV2    | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| THUNDERX      | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| THUNDERX2T99  | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| THUNDERX3T110 | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| TSV110        | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| VORTEX        | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| VORTEXM4      | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |

## arm

| core      | smax                  | dmax                 | qmax                         |
| --------- | --------------------- | -------------------- | ---------------------------- |
| ARMV5     | `../arm/max.c` → vec  | `../arm/max.c` → vec | `max.S` (missing) → portable |
| ARMV6     | `amax_vfp.S` → vec    | `amax_vfp.S` → vec   | `max.S` (missing) → portable |
| ARMV7     | `amax_vfp.S` → vec    | `amax_vfp.S` → vec   | `max.S` (missing) → portable |
| CORTEXA15 | `amax_vfp.S` → routed | `amax_vfp.S` → vec   | `max.S` (missing) → portable |
| CORTEXA9  | `amax_vfp.S` → routed | `amax_vfp.S` → vec   | `max.S` (missing) → portable |

## power

| core      | smax                               | dmax                               | qmax               |
| --------- | ---------------------------------- | ---------------------------------- | ------------------ |
| CELL      | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| POWER10   | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| POWER3    | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| POWER4    | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| POWER5    | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| POWER6    | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| POWER8    | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| POWER9    | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| PPC440    | `max_ppc440.S` → vec               | `max_ppc440.S` → vec               | `max.S` → portable |
| PPC440FP2 | `max_hummer.S` (unsupported) → vec | `max_hummer.S` (unsupported) → vec | `max.S` → portable |
| PPC970    | `max.S` → vec                      | `max.S` → vec                      | `max.S` → portable |
| PPCG4     | `max_ppc440.S` → vec               | `max_ppc440.S` → vec               | `max.S` → portable |

## mips64

| core           | smax                 | dmax                 | qmax               |
| -------------- | -------------------- | -------------------- | ------------------ |
| generic        | `../arm/max.c` → n/a | `../arm/max.c` → n/a | `max.S` → n/a      |
| I6400          | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` → portable |
| I6500          | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` → portable |
| LOONGSON3R3    | `max.S` → vec        | `max.S` → vec        | `max.S` → portable |
| LOONGSON3R4    | `max.S` → vec        | `max.S` → vec        | `max.S` → portable |
| MIPS64_GENERIC | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` → portable |
| P6600          | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` → portable |

## mips

| core      | smax                 | dmax                 | qmax                         |
| --------- | -------------------- | -------------------- | ---------------------------- |
| generic   | `../arm/max.c` → n/a | `../arm/max.c` → n/a | `max.S` (missing) → n/a      |
| MIPS1004K | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| MIPS24K   | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |
| P5600     | `../arm/max.c` → vec | `../arm/max.c` → vec | `max.S` (missing) → portable |

## riscv64

| core            | smax                                | dmax                                | qmax                         |
| --------------- | ----------------------------------- | ----------------------------------- | ---------------------------- |
| C910V           | `max_vector.c` +intrinsics → routed | `max_vector.c` +intrinsics → routed | `max.S` (missing) → portable |
| RISCV64_GENERIC | `../riscv64/max.c` → routed         | `../riscv64/max.c` → routed         | `max.S` (missing) → portable |
| RISCV64_ZVL128B | `max_rvv.c` +intrinsics → vec       | `max_rvv.c` +intrinsics → vec       | `max.S` (missing) → portable |
| RISCV64_ZVL256B | `max_vector.c` +intrinsics → vec    | `max_vector.c` +intrinsics → vec    | `max.S` (missing) → portable |
| U74             | `../riscv64/max.c` → routed         | `../riscv64/max.c` → routed         | `max.S` (missing) → portable |
| x280            | `max_rvv.c` +intrinsics → vec       | `max_rvv.c` +intrinsics → vec       | `max.S` (missing) → portable |

## loongarch64

| core         | smax                 | dmax                 | qmax               |
| ------------ | -------------------- | -------------------- | ------------------ |
| generic      | `../arm/max.c` → n/a | `../arm/max.c` → n/a | `max.S` → n/a      |
| LA264        | `max_lsx.S` → vec    | `max_lsx.S` → vec    | `max.S` → portable |
| LA464        | `max_lsx.S` → vec    | `max_lsx.S` → vec    | `max.S` → portable |
| LA64_GENERIC | `max.S` → vec        | `max.S` → vec        | `max.S` → portable |

## zarch

| core          | smax                    | dmax                       | qmax                         |
| ------------- | ----------------------- | -------------------------- | ---------------------------- |
| Z13           | `../arm/max.c` → routed | `dmax_z13.c` +asm → routed | `max.S` (missing) → portable |
| Z14           | `smax.c` +asm → routed  | `dmax.c` +asm → routed     | `max.S` (missing) → portable |
| ZARCH_GENERIC | `../arm/max.c` → routed | `../arm/max.c` → routed    | `max.S` (missing) → portable |

## sparc

| core    | smax          | dmax          | qmax               |
| ------- | ------------- | ------------- | ------------------ |
| sparc   | `max.S` → vec | `max.S` → vec | `max.S` → portable |
| sparcv7 | `max.S` → vec | `max.S` → vec | `max.S` → portable |

## alpha

rstd has no target here.

| core  | smax          | dmax          | qmax          |
| ----- | ------------- | ------------- | ------------- |
| (all) | `max.S` → n/a | `max.S` → n/a | `max.S` → n/a |

## ia64

rstd has no target here.

| core  | smax           | dmax           | qmax           |
| ----- | -------------- | -------------- | -------------- |
| (all) | `amax.S` → n/a | `amax.S` → n/a | `amax.S` → n/a |

## wasm

| core            | smax                        | dmax                        | qmax                         |
| --------------- | --------------------------- | --------------------------- | ---------------------------- |
| WASM128_GENERIC | `../riscv64/max.c` → routed | `../riscv64/max.c` → routed | `max.S` (missing) → portable |

## Gaps

None: no core runs the portable kernels where upstream is tuned.

## Totals

(core, role) pairs by what rstd serves: `vec` 214, `portable` 115, `n/a` 24, `routed` 16. 0 gaps.
