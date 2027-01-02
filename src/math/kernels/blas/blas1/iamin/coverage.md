# `iamin` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | isamin                 | idamin                 | icamin                  | izamin                  | iqamin               | ixamin                |
| -------------- | ---------------------- | ---------------------- | ----------------------- | ----------------------- | -------------------- | --------------------- |
| ATOM           | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| BARCELONA      | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| BOBCAT         | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| BULLDOZER      | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| COOPERLAKE     | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| CORE2          | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| DUNNINGTON     | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| EXCAVATOR      | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| generic        | `../arm/iamin.c` → n/a | `../arm/iamin.c` → n/a | `../arm/izamin.c` → n/a | `../arm/izamin.c` → n/a | `iamax.S` → n/a      | `izamax.S` → n/a      |
| HASWELL        | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| NANO           | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| NEHALEM        | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| OPTERON        | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| OPTERON_SSE3   | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| PENRYN         | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| PILEDRIVER     | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| PRESCOTT       | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| SANDYBRIDGE    | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| SAPPHIRERAPIDS | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| SKYLAKEX       | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| STEAMROLLER    | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| ZEN            | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |

## x86

| core         | isamin                 | idamin                 | icamin                  | izamin                  | iqamin               | ixamin                |
| ------------ | ---------------------- | ---------------------- | ----------------------- | ----------------------- | -------------------- | --------------------- |
| ATHLON       | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| ATOM         | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| BANIAS       | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| BARCELONA    | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| BOBCAT       | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| BULLDOZER    | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| COPPERMINE   | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| CORE2        | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| DUNNINGTON   | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| generic      | `../arm/iamin.c` → n/a | `../arm/iamin.c` → n/a | `../arm/izamin.c` → n/a | `../arm/izamin.c` → n/a | `iamax.S` → n/a      | `izamax.S` → n/a      |
| HASWELL      | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| KATMAI       | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| NANO         | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| NEHALEM      | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| NORTHWOOD    | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| OPTERON      | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| OPTERON_SSE3 | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| P5           | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| P6           | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| PENRYN       | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| PILEDRIVER   | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| PRESCOTT     | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| SANDYBRIDGE  | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| VIAC3        | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| YONAH        | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| ZEN          | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |

## arm64

| core          | isamin                 | idamin                 | icamin                  | izamin                  | iqamin                         | ixamin                          |
| ------------- | ---------------------- | ---------------------- | ----------------------- | ----------------------- | ------------------------------ | ------------------------------- |
| A64FX         | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| AMPERE1       | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| ARMV8         | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| ARMV8SVE      | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| ARMV9SME      | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA510    | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA53     | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA55     | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA57     | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA710    | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA72     | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA73     | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA76     | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXX1      | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXX2      | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| EMAG8180      | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| FALKOR        | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| FT2000        | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| generic       | `../arm/iamin.c` → n/a | `../arm/iamin.c` → n/a | `../arm/izamin.c` → n/a | `../arm/izamin.c` → n/a | `iamin.S` (missing) → n/a      | `izamin.S` (missing) → n/a      |
| NEOVERSEN1    | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| NEOVERSEN2    | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| NEOVERSEV1    | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| NEOVERSEV2    | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| THUNDERX      | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| THUNDERX2T99  | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| THUNDERX3T110 | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| TSV110        | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| VORTEX        | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| VORTEXM4      | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |

## arm

| core      | isamin                 | idamin                 | icamin                     | izamin                  | iqamin                         | ixamin                          |
| --------- | ---------------------- | ---------------------- | -------------------------- | ----------------------- | ------------------------------ | ------------------------------- |
| ARMV5     | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec    | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| ARMV6     | `iamax_vfp.S` → vec    | `iamax_vfp.S` → vec    | `../arm/izamin.c` → vec    | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| ARMV7     | `iamax_vfp.S` → vec    | `iamax_vfp.S` → vec    | `../arm/izamin.c` → vec    | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA15 | `iamax_vfp.S` → routed | `iamax_vfp.S` → vec    | `../arm/izamin.c` → routed | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| CORTEXA9  | `iamax_vfp.S` → routed | `iamax_vfp.S` → vec    | `../arm/izamin.c` → routed | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |

## power

| core      | isamin                                                                 | idamin                                    | icamin                                                                 | izamin                                     | iqamin               | ixamin                |
| --------- | ---------------------------------------------------------------------- | ----------------------------------------- | ---------------------------------------------------------------------- | ------------------------------------------ | -------------------- | --------------------- |
| CELL      | `iamin.S` → vec                                                        | `iamin.S` → vec                           | `izamin.S` → vec                                                       | `izamin.S` → vec                           | `iamin.S` → portable | `izamin.S` → portable |
| POWER10   | `isamin_power9.S` \| `isamin.c` +intrinsics → vec                      | `idamin.c` +asm → vec                     | `icamin_power9.S` \| `icamin.c` +intrinsics → vec                      | `izamin.c` +asm → vec                      | `iamin.S` → portable | `izamin.S` → portable |
| POWER3    | `iamin.S` → vec                                                        | `iamin.S` → vec                           | `izamin.S` → vec                                                       | `izamin.S` → vec                           | `iamin.S` → portable | `izamin.S` → portable |
| POWER4    | `iamin.S` → vec                                                        | `iamin.S` → vec                           | `izamin.S` → vec                                                       | `izamin.S` → vec                           | `iamin.S` → portable | `izamin.S` → portable |
| POWER5    | `iamin.S` → vec                                                        | `iamin.S` → vec                           | `izamin.S` → vec                                                       | `izamin.S` → vec                           | `iamin.S` → portable | `izamin.S` → portable |
| POWER6    | `iamin.S` → vec                                                        | `iamin.S` → vec                           | `izamin.S` → vec                                                       | `izamin.S` → vec                           | `iamin.S` → portable | `izamin.S` → portable |
| POWER8    | `isamin_power8.S` \| `isamin.c` +intrinsics → vec                      | `idamin.c` +asm \| `../arm/iamin.c` → vec | `icamin_power8.S` \| `icamin.c` +intrinsics → vec                      | `izamin.c` +asm \| `../arm/izamin.c` → vec | `iamin.S` → portable | `izamin.S` → portable |
| POWER9    | `isamin_power8.S` \| `isamin.c` +intrinsics \| `isamin_power9.S` → vec | `idamin.c` +asm \| `../arm/iamin.c` → vec | `icamin_power8.S` \| `icamin.c` +intrinsics \| `icamin_power9.S` → vec | `izamin.c` +asm \| `../arm/izamin.c` → vec | `iamin.S` → portable | `izamin.S` → portable |
| PPC440    | `iamin_ppc440.S` → vec                                                 | `iamin_ppc440.S` → vec                    | `izamin_ppc440.S` → vec                                                | `izamin_ppc440.S` → vec                    | `iamin.S` → portable | `izamin.S` → portable |
| PPC440FP2 | `iamin_hummer.S` (unsupported) → vec                                   | `iamin_hummer.S` (unsupported) → vec      | `izamin_hummer.S` (unsupported) → vec                                  | `izamin_hummer.S` (unsupported) → vec      | `iamin.S` → portable | `izamin.S` → portable |
| PPC970    | `iamin.S` → vec                                                        | `iamin.S` → vec                           | `izamin.S` → vec                                                       | `izamin.S` → vec                           | `iamin.S` → portable | `izamin.S` → portable |
| PPCG4     | `iamin_ppc440.S` → vec                                                 | `iamin_ppc440.S` → vec                    | `izamin_ppc440.S` → vec                                                | `izamin_ppc440.S` → vec                    | `iamin.S` → portable | `izamin.S` → portable |

## mips64

| core           | isamin                 | idamin                 | icamin                  | izamin                  | iqamin               | ixamin                |
| -------------- | ---------------------- | ---------------------- | ----------------------- | ----------------------- | -------------------- | --------------------- |
| generic        | `../arm/iamin.c` → n/a | `../arm/iamin.c` → n/a | `../arm/izamin.c` → n/a | `../arm/izamin.c` → n/a | `iamin.S` → n/a      | `izamin.S` → n/a      |
| I6400          | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` → portable | `izamin.S` → portable |
| I6500          | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` → portable | `izamin.S` → portable |
| LOONGSON3R3    | `iamin.S` → vec        | `iamin.S` → vec        | `izamin.S` → vec        | `izamin.S` → vec        | `iamin.S` → portable | `izamin.S` → portable |
| LOONGSON3R4    | `iamin.S` → vec        | `iamin.S` → vec        | `izamin.S` → vec        | `izamin.S` → vec        | `iamin.S` → portable | `izamin.S` → portable |
| MIPS64_GENERIC | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` → portable | `izamin.S` → portable |
| P6600          | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` → portable | `izamin.S` → portable |

## mips

| core      | isamin                 | idamin                 | icamin                  | izamin                  | iqamin                         | ixamin                          |
| --------- | ---------------------- | ---------------------- | ----------------------- | ----------------------- | ------------------------------ | ------------------------------- |
| generic   | `../arm/iamin.c` → n/a | `../arm/iamin.c` → n/a | `../arm/izamin.c` → n/a | `../arm/izamin.c` → n/a | `iamin.S` (missing) → n/a      | `izamin.S` (missing) → n/a      |
| MIPS1004K | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| MIPS24K   | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| P5600     | `../arm/iamin.c` → vec | `../arm/iamin.c` → vec | `../arm/izamin.c` → vec | `../arm/izamin.c` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |

## riscv64

| core            | isamin                                | idamin                                | icamin                                 | izamin                                 | iqamin                         | ixamin                          |
| --------------- | ------------------------------------- | ------------------------------------- | -------------------------------------- | -------------------------------------- | ------------------------------ | ------------------------------- |
| C910V           | `iamin_vector.c` +intrinsics → routed | `iamin_vector.c` +intrinsics → routed | `izamin_vector.c` +intrinsics → routed | `izamin_vector.c` +intrinsics → routed | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| RISCV64_GENERIC | `../riscv64/iamin.c` → routed         | `../riscv64/iamin.c` → routed         | `../riscv64/izamin.c` → routed         | `../riscv64/izamin.c` → routed         | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| RISCV64_ZVL128B | `iamin_rvv.c` +intrinsics → vec       | `iamin_rvv.c` +intrinsics → vec       | `izamin_rvv.c` +intrinsics → vec       | `izamin_rvv.c` +intrinsics → vec       | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| RISCV64_ZVL256B | `iamin_vector.c` +intrinsics → vec    | `iamin_vector.c` +intrinsics → vec    | `izamin_vector.c` +intrinsics → vec    | `izamin_vector.c` +intrinsics → vec    | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| U74             | `../riscv64/iamin.c` → routed         | `../riscv64/iamin.c` → routed         | `../riscv64/izamin.c` → routed         | `../riscv64/izamin.c` → routed         | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| x280            | `iamin_rvv.c` +intrinsics → vec       | `iamin_rvv.c` +intrinsics → vec       | `izamin_rvv.c` +intrinsics → vec       | `izamin_rvv.c` +intrinsics → vec       | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |

## loongarch64

| core         | isamin                 | idamin                 | icamin                  | izamin                  | iqamin               | ixamin                |
| ------------ | ---------------------- | ---------------------- | ----------------------- | ----------------------- | -------------------- | --------------------- |
| generic      | `../arm/iamin.c` → n/a | `../arm/iamin.c` → n/a | `../arm/izamin.c` → n/a | `../arm/izamin.c` → n/a | `iamin.S` → n/a      | `izamin.S` → n/a      |
| LA264        | `iamin_lsx.S` → vec    | `iamin_lsx.S` → vec    | `icamin_lsx.S` → vec    | `icamin_lsx.S` → vec    | `iamin.S` → portable | `izamin.S` → portable |
| LA464        | `iamin_lasx.S` → vec   | `iamin_lasx.S` → vec   | `icamin_lasx.S` → vec   | `icamin_lasx.S` → vec   | `iamin.S` → portable | `izamin.S` → portable |
| LA64_GENERIC | `iamin.S` → vec        | `iamin.S` → vec        | `izamin.S` → vec        | `izamin.S` → vec        | `iamin.S` → portable | `izamin.S` → portable |

## zarch

| core          | isamin                    | idamin                    | icamin                     | izamin                     | iqamin                         | ixamin                          |
| ------------- | ------------------------- | ------------------------- | -------------------------- | -------------------------- | ------------------------------ | ------------------------------- |
| Z13           | `../arm/iamin.c` → routed | `idamin.c` +asm → routed  | `../arm/izamin.c` → routed | `izamin.c` +asm → routed   | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| Z14           | `isamin.c` +asm → routed  | `idamin.c` +asm → routed  | `icamin.c` +asm → routed   | `izamin.c` +asm → routed   | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| ZARCH_GENERIC | `../arm/iamin.c` → routed | `../arm/iamin.c` → routed | `../arm/izamin.c` → routed | `../arm/izamin.c` → routed | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |

## sparc

| core    | isamin          | idamin          | icamin           | izamin           | iqamin                         | ixamin                          |
| ------- | --------------- | --------------- | ---------------- | ---------------- | ------------------------------ | ------------------------------- |
| sparc   | `iamax.S` → vec | `iamax.S` → vec | `izamax.S` → vec | `izamax.S` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |
| sparcv7 | `iamax.S` → vec | `iamax.S` → vec | `izamax.S` → vec | `izamax.S` → vec | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |

## alpha

rstd has no target here.

| core  | isamin          | idamin          | icamin           | izamin           | iqamin                    | ixamin                     |
| ----- | --------------- | --------------- | ---------------- | ---------------- | ------------------------- | -------------------------- |
| (all) | `iamax.S` → n/a | `iamax.S` → n/a | `izamax.S` → n/a | `izamax.S` → n/a | `iamin.S` (missing) → n/a | `izamin.S` (missing) → n/a |

## ia64

rstd has no target here.

| core  | isamin          | idamin          | icamin           | izamin           | iqamin          | ixamin           |
| ----- | --------------- | --------------- | ---------------- | ---------------- | --------------- | ---------------- |
| (all) | `iamax.S` → n/a | `iamax.S` → n/a | `izamax.S` → n/a | `izamax.S` → n/a | `iamax.S` → n/a | `izamax.S` → n/a |

## wasm

| core            | isamin                        | idamin                        | icamin                         | izamin                         | iqamin                         | ixamin                          |
| --------------- | ----------------------------- | ----------------------------- | ------------------------------ | ------------------------------ | ------------------------------ | ------------------------------- |
| WASM128_GENERIC | `../riscv64/iamin.c` → routed | `../riscv64/iamin.c` → routed | `../riscv64/izamin.c` → routed | `../riscv64/izamin.c` → routed | `iamin.S` (missing) → portable | `izamin.S` (missing) → portable |

## Gaps

None: no core runs the portable kernels where upstream is tuned.

## Totals

(core, role) pairs by what rstd serves: `vec` 428, `portable` 230, `n/a` 48, `routed` 32. 0 gaps.
