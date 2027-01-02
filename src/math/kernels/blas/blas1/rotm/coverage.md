# `rotm` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | srotm                          | drotm                          | qrotm                          |
| -------------- | ------------------------------ | ------------------------------ | ------------------------------ |
| ATOM           | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| BARCELONA      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| BOBCAT         | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| BULLDOZER      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| COOPERLAKE     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORE2          | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| DUNNINGTON     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| EXCAVATOR      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| generic        | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      |
| HASWELL        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| NANO           | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| NEHALEM        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| OPTERON        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| OPTERON_SSE3   | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PENRYN         | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PILEDRIVER     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PRESCOTT       | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| SANDYBRIDGE    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| SAPPHIRERAPIDS | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| SKYLAKEX       | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| STEAMROLLER    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ZEN            | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## x86

| core         | srotm                          | drotm                          | qrotm                          |
| ------------ | ------------------------------ | ------------------------------ | ------------------------------ |
| ATHLON       | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ATOM         | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| BANIAS       | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| BARCELONA    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| BOBCAT       | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| BULLDOZER    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| COPPERMINE   | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORE2        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| DUNNINGTON   | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| generic      | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      |
| HASWELL      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| KATMAI       | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| NANO         | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| NEHALEM      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| NORTHWOOD    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| OPTERON      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| OPTERON_SSE3 | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| P5           | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| P6           | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PENRYN       | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PILEDRIVER   | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PRESCOTT     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| SANDYBRIDGE  | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| VIAC3        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| YONAH        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ZEN          | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## arm64

| core          | srotm                          | drotm                          | qrotm                          |
| ------------- | ------------------------------ | ------------------------------ | ------------------------------ |
| A64FX         | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| AMPERE1       | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ARMV8         | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ARMV8SVE      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ARMV9SME      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA510    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA53     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA55     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA57     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA710    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA72     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA73     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA76     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXX1      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXX2      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| EMAG8180      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| FALKOR        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| FT2000        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| generic       | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      |
| NEOVERSEN1    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| NEOVERSEN2    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| NEOVERSEV1    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| NEOVERSEV2    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| THUNDERX      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| THUNDERX2T99  | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| THUNDERX3T110 | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| TSV110        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| VORTEX        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| VORTEXM4      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## arm

| core      | srotm                          | drotm                          | qrotm                          |
| --------- | ------------------------------ | ------------------------------ | ------------------------------ |
| ARMV5     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ARMV6     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ARMV7     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA15 | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| CORTEXA9  | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## power

| core      | srotm                          | drotm                          | qrotm                          |
| --------- | ------------------------------ | ------------------------------ | ------------------------------ |
| CELL      | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| POWER10   | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| POWER3    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| POWER4    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| POWER5    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| POWER6    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| POWER8    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| POWER9    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PPC440    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PPC440FP2 | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PPC970    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| PPCG4     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## mips64

| core           | srotm                          | drotm                          | qrotm                          |
| -------------- | ------------------------------ | ------------------------------ | ------------------------------ |
| generic        | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      |
| I6400          | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| I6500          | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| LOONGSON3R3    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| LOONGSON3R4    | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| MIPS64_GENERIC | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| P6600          | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## mips

| core      | srotm                          | drotm                          | qrotm                          |
| --------- | ------------------------------ | ------------------------------ | ------------------------------ |
| generic   | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      |
| MIPS1004K | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| MIPS24K   | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| P5600     | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## riscv64

| core            | srotm                            | drotm                            | qrotm                          |
| --------------- | -------------------------------- | -------------------------------- | ------------------------------ |
| C910V           | `../generic/rotm.c` → portable   | `../generic/rotm.c` → portable   | `../generic/rotm.c` → portable |
| RISCV64_GENERIC | `../generic/rotm.c` → portable   | `../generic/rotm.c` → portable   | `../generic/rotm.c` → portable |
| RISCV64_ZVL128B | `rotm_rvv.c` +intrinsics → C+vec | `rotm_rvv.c` +intrinsics → C+vec | `../generic/rotm.c` → portable |
| RISCV64_ZVL256B | `rotm_rvv.c` +intrinsics → C+vec | `rotm_rvv.c` +intrinsics → C+vec | `../generic/rotm.c` → portable |
| U74             | `../generic/rotm.c` → portable   | `../generic/rotm.c` → portable   | `../generic/rotm.c` → portable |
| x280            | `rotm_rvv.c` +intrinsics → C+vec | `rotm_rvv.c` +intrinsics → C+vec | `../generic/rotm.c` → portable |

## loongarch64

| core         | srotm                          | drotm                          | qrotm                          |
| ------------ | ------------------------------ | ------------------------------ | ------------------------------ |
| generic      | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      | `../generic/rotm.c` → n/a      |
| LA264        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| LA464        | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| LA64_GENERIC | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## zarch

| core          | srotm                          | drotm                          | qrotm                          |
| ------------- | ------------------------------ | ------------------------------ | ------------------------------ |
| Z13           | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| Z14           | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| ZARCH_GENERIC | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## sparc

| core    | srotm                          | drotm                          | qrotm                          |
| ------- | ------------------------------ | ------------------------------ | ------------------------------ |
| sparc   | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |
| sparcv7 | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## alpha

rstd has no target here.

| core  | srotm                     | drotm                     | qrotm                     |
| ----- | ------------------------- | ------------------------- | ------------------------- |
| (all) | `../generic/rotm.c` → n/a | `../generic/rotm.c` → n/a | `../generic/rotm.c` → n/a |

## ia64

rstd has no target here.

| core  | srotm                     | drotm                     | qrotm                     |
| ----- | ------------------------- | ------------------------- | ------------------------- |
| (all) | `../generic/rotm.c` → n/a | `../generic/rotm.c` → n/a | `../generic/rotm.c` → n/a |

## wasm

| core            | srotm                          | drotm                          | qrotm                          |
| --------------- | ------------------------------ | ------------------------------ | ------------------------------ |
| WASM128_GENERIC | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable | `../generic/rotm.c` → portable |

## Gaps

None: no core runs the portable kernels where upstream is tuned.

## Totals

(core, role) pairs by what rstd serves: `portable` 339, `n/a` 24, `C+vec` 6. 0 gaps.
