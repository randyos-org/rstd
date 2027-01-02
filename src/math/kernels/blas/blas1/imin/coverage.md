# `imin` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | ismin                 | idmin                 | iqmin                |
| -------------- | --------------------- | --------------------- | -------------------- |
| ATOM           | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| BARCELONA      | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| BOBCAT         | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| BULLDOZER      | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| COOPERLAKE     | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| CORE2          | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| DUNNINGTON     | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| EXCAVATOR      | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| generic        | `../arm/imin.c` → n/a | `../arm/imin.c` → n/a | `iamax.S` → n/a      |
| HASWELL        | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| NANO           | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| NEHALEM        | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| OPTERON        | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| OPTERON_SSE3   | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| PENRYN         | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| PILEDRIVER     | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| PRESCOTT       | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| SANDYBRIDGE    | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| SAPPHIRERAPIDS | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| SKYLAKEX       | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| STEAMROLLER    | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |
| ZEN            | `iamax_sse.S` → vec   | `iamax_sse2.S` → vec  | `iamax.S` → portable |

## x86

| core         | ismin                 | idmin                 | iqmin                |
| ------------ | --------------------- | --------------------- | -------------------- |
| ATHLON       | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| ATOM         | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| BANIAS       | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| BARCELONA    | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| BOBCAT       | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| BULLDOZER    | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| COPPERMINE   | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| CORE2        | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| DUNNINGTON   | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| generic      | `../arm/imin.c` → n/a | `../arm/imin.c` → n/a | `iamax.S` → n/a      |
| HASWELL      | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| KATMAI       | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| NANO         | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| NEHALEM      | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| NORTHWOOD    | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| OPTERON      | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| OPTERON_SSE3 | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| P5           | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| P6           | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| PENRYN       | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| PILEDRIVER   | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| PRESCOTT     | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| SANDYBRIDGE  | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| VIAC3        | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| YONAH        | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |
| ZEN          | `iamax.S` → vec       | `iamax.S` → vec       | `iamax.S` → portable |

## arm64

| core          | ismin                 | idmin                 | iqmin                          |
| ------------- | --------------------- | --------------------- | ------------------------------ |
| A64FX         | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| AMPERE1       | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| ARMV8         | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| ARMV8SVE      | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| ARMV9SME      | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXA510    | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXA53     | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXA55     | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXA57     | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXA710    | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXA72     | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXA73     | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXA76     | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXX1      | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| CORTEXX2      | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| EMAG8180      | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| FALKOR        | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| FT2000        | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| generic       | `../arm/imin.c` → n/a | `../arm/imin.c` → n/a | `iamin.S` (missing) → n/a      |
| NEOVERSEN1    | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| NEOVERSEN2    | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| NEOVERSEV1    | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| NEOVERSEV2    | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| THUNDERX      | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| THUNDERX2T99  | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| THUNDERX3T110 | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| TSV110        | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| VORTEX        | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| VORTEXM4      | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |

## arm

| core      | ismin                  | idmin                 | iqmin                          |
| --------- | ---------------------- | --------------------- | ------------------------------ |
| ARMV5     | `../arm/imin.c` → vec  | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| ARMV6     | `iamax_vfp.S` → vec    | `iamax_vfp.S` → vec   | `iamin.S` (missing) → portable |
| ARMV7     | `iamax_vfp.S` → vec    | `iamax_vfp.S` → vec   | `iamin.S` (missing) → portable |
| CORTEXA15 | `iamax_vfp.S` → routed | `iamax_vfp.S` → vec   | `iamin.S` (missing) → portable |
| CORTEXA9  | `iamax_vfp.S` → routed | `iamax_vfp.S` → vec   | `iamin.S` (missing) → portable |

## power

| core      | ismin                               | idmin                               | iqmin               |
| --------- | ----------------------------------- | ----------------------------------- | ------------------- |
| CELL      | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| POWER10   | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| POWER3    | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| POWER4    | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| POWER5    | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| POWER6    | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| POWER8    | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| POWER9    | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| PPC440    | `imin_ppc440.S` → vec               | `imin_ppc440.S` → vec               | `imin.S` → portable |
| PPC440FP2 | `imin_hummer.S` (unsupported) → vec | `imin_hummer.S` (unsupported) → vec | `imin.S` → portable |
| PPC970    | `imin.S` → vec                      | `imin.S` → vec                      | `imin.S` → portable |
| PPCG4     | `imin_ppc440.S` → vec               | `imin_ppc440.S` → vec               | `imin.S` → portable |

## mips64

| core           | ismin                 | idmin                 | iqmin               |
| -------------- | --------------------- | --------------------- | ------------------- |
| generic        | `../arm/imin.c` → n/a | `../arm/imin.c` → n/a | `imin.S` → n/a      |
| I6400          | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `imin.S` → portable |
| I6500          | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `imin.S` → portable |
| LOONGSON3R3    | `imin.S` → vec        | `imin.S` → vec        | `imin.S` → portable |
| LOONGSON3R4    | `imin.S` → vec        | `imin.S` → vec        | `imin.S` → portable |
| MIPS64_GENERIC | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `imin.S` → portable |
| P6600          | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `imin.S` → portable |

## mips

| core      | ismin                 | idmin                 | iqmin                          |
| --------- | --------------------- | --------------------- | ------------------------------ |
| generic   | `../arm/imin.c` → n/a | `../arm/imin.c` → n/a | `iamin.S` (missing) → n/a      |
| MIPS1004K | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| MIPS24K   | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |
| P5600     | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` (missing) → portable |

## riscv64

| core            | ismin                                | idmin                                | iqmin                          |
| --------------- | ------------------------------------ | ------------------------------------ | ------------------------------ |
| C910V           | `imin_vector.c` +intrinsics → routed | `imin_vector.c` +intrinsics → routed | `iamin.S` (missing) → portable |
| RISCV64_GENERIC | `../riscv64/imin.c` → routed         | `../riscv64/imin.c` → routed         | `iamin.S` (missing) → portable |
| RISCV64_ZVL128B | `imin_rvv.c` +intrinsics → vec       | `imin_rvv.c` +intrinsics → vec       | `iamin.S` (missing) → portable |
| RISCV64_ZVL256B | `imin_vector.c` +intrinsics → vec    | `imin_vector.c` +intrinsics → vec    | `iamin.S` (missing) → portable |
| U74             | `../riscv64/imin.c` → routed         | `../riscv64/imin.c` → routed         | `iamin.S` (missing) → portable |
| x280            | `imin_rvv.c` +intrinsics → vec       | `imin_rvv.c` +intrinsics → vec       | `iamin.S` (missing) → portable |

## loongarch64

| core         | ismin                 | idmin                 | iqmin                |
| ------------ | --------------------- | --------------------- | -------------------- |
| generic      | `../arm/imin.c` → n/a | `../arm/imin.c` → n/a | `iamin.S` → n/a      |
| LA264        | `imin_lsx.S` → vec    | `imin_lsx.S` → vec    | `iamin.S` → portable |
| LA464        | `imin_lasx.S` → vec   | `imin_lasx.S` → vec   | `iamin.S` → portable |
| LA64_GENERIC | `../arm/imin.c` → vec | `../arm/imin.c` → vec | `iamin.S` → portable |

## zarch

| core          | ismin                    | idmin                    | iqmin                          |
| ------------- | ------------------------ | ------------------------ | ------------------------------ |
| Z13           | `../arm/imin.c` → routed | `idmin.c` +asm → routed  | `iamin.S` (missing) → portable |
| Z14           | `ismin.c` +asm → routed  | `idmin.c` +asm → routed  | `iamin.S` (missing) → portable |
| ZARCH_GENERIC | `../arm/imin.c` → routed | `../arm/imin.c` → routed | `iamin.S` (missing) → portable |

## sparc

| core    | ismin          | idmin          | iqmin                          |
| ------- | -------------- | -------------- | ------------------------------ |
| sparc   | `imax.S` → vec | `imax.S` → vec | `iamin.S` (missing) → portable |
| sparcv7 | `imax.S` → vec | `imax.S` → vec | `iamin.S` (missing) → portable |

## alpha

rstd has no target here.

| core  | ismin           | idmin           | iqmin                     |
| ----- | --------------- | --------------- | ------------------------- |
| (all) | `iamax.S` → n/a | `iamax.S` → n/a | `iamin.S` (missing) → n/a |

## ia64

rstd has no target here.

| core  | ismin           | idmin           | iqmin           |
| ----- | --------------- | --------------- | --------------- |
| (all) | `iamax.S` → n/a | `iamax.S` → n/a | `iamax.S` → n/a |

## wasm

| core            | ismin                        | idmin                        | iqmin                          |
| --------------- | ---------------------------- | ---------------------------- | ------------------------------ |
| WASM128_GENERIC | `../riscv64/imin.c` → routed | `../riscv64/imin.c` → routed | `iamin.S` (missing) → portable |

## Gaps

None: no core runs the portable kernels where upstream is tuned.

## Totals

(core, role) pairs by what rstd serves: `vec` 214, `portable` 115, `n/a` 24, `routed` 16. 0 gaps.
