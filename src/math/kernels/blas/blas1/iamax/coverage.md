# `iamax` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | isamax                 | idamax                 | icamax                  | izamax                  | iqamax               | ixamax                |
| -------------- | ---------------------- | ---------------------- | ----------------------- | ----------------------- | -------------------- | --------------------- |
| ATOM           | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| BARCELONA      | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| BOBCAT         | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| BULLDOZER      | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| COOPERLAKE     | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| CORE2          | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| DUNNINGTON     | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| EXCAVATOR      | `iamax_sse.S` → vec    | `iamax_sse2.S` → vec   | `izamax_sse.S` → vec    | `izamax_sse2.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| generic        | `../arm/iamax.c` → n/a | `../arm/iamax.c` → n/a | `../arm/izamax.c` → n/a | `../arm/izamax.c` → n/a | `iamax.S` → n/a      | `izamax.S` → n/a      |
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

| core         | isamax                 | idamax                 | icamax                  | izamax                  | iqamax               | ixamax                |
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
| generic      | `../arm/iamax.c` → n/a | `../arm/iamax.c` → n/a | `../arm/izamax.c` → n/a | `../arm/izamax.c` → n/a | `iamax.S` → n/a      | `izamax.S` → n/a      |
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

| core          | isamax                            | idamax                            | icamax                             | izamax                             | iqamax               | ixamax                |
| ------------- | --------------------------------- | --------------------------------- | ---------------------------------- | ---------------------------------- | -------------------- | --------------------- |
| A64FX         | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| AMPERE1       | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| ARMV8         | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| ARMV8SVE      | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| ARMV9SME      | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXA510    | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXA53     | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXA55     | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXA57     | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXA710    | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXA72     | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXA73     | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXA76     | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXX1      | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| CORTEXX2      | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| EMAG8180      | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| FALKOR        | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| FT2000        | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| generic       | `../arm/iamax.c` → n/a            | `../arm/iamax.c` → n/a            | `../arm/izamax.c` → n/a            | `../arm/izamax.c` → n/a            | `iamax.S` → n/a      | `izamax.S` → n/a      |
| NEOVERSEN1    | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| NEOVERSEN2    | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| NEOVERSEV1    | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| NEOVERSEV2    | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| THUNDERX      | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| THUNDERX2T99  | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| THUNDERX3T110 | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| TSV110        | `iamax.S` → vec                   | `iamax.S` → vec                   | `izamax.S` → vec                   | `izamax.S` → vec                   | `iamax.S` → portable | `izamax.S` → portable |
| VORTEX        | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |
| VORTEXM4      | `iamax_thunderx2t99.c` +asm → vec | `iamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `izamax_thunderx2t99.c` +asm → vec | `iamax.S` → portable | `izamax.S` → portable |

## arm

| core      | isamax                 | idamax                 | icamax                     | izamax                  | iqamax                         | ixamax                          |
| --------- | ---------------------- | ---------------------- | -------------------------- | ----------------------- | ------------------------------ | ------------------------------- |
| ARMV5     | `../arm/iamax.c` → vec | `../arm/iamax.c` → vec | `../arm/izamax.c` → vec    | `../arm/izamax.c` → vec | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| ARMV6     | `iamax_vfp.S` → vec    | `iamax_vfp.S` → vec    | `../arm/izamax.c` → vec    | `../arm/izamax.c` → vec | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| ARMV7     | `iamax_vfp.S` → vec    | `iamax_vfp.S` → vec    | `../arm/izamax.c` → vec    | `../arm/izamax.c` → vec | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| CORTEXA15 | `iamax_vfp.S` → routed | `iamax_vfp.S` → vec    | `../arm/izamax.c` → routed | `../arm/izamax.c` → vec | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| CORTEXA9  | `iamax_vfp.S` → routed | `iamax_vfp.S` → vec    | `../arm/izamax.c` → routed | `../arm/izamax.c` → vec | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |

## power

| core      | isamax                                                                 | idamax                                    | icamax                                                          | izamax                                     | iqamax               | ixamax                |
| --------- | ---------------------------------------------------------------------- | ----------------------------------------- | --------------------------------------------------------------- | ------------------------------------------ | -------------------- | --------------------- |
| CELL      | `iamax.S` → vec                                                        | `iamax.S` → vec                           | `izamax.S` → vec                                                | `izamax.S` → vec                           | `iamax.S` → portable | `izamax.S` → portable |
| POWER10   | `isamax_power9.S` \| `isamax.c` +intrinsics → vec                      | `idamax.c` +asm → vec                     | `icamax_power9.S` \| `icamax.c` +asm → vec                      | `izamax.c` +asm → vec                      | `iamax.S` → portable | `izamax.S` → portable |
| POWER3    | `iamax.S` → vec                                                        | `iamax.S` → vec                           | `izamax.S` → vec                                                | `izamax.S` → vec                           | `iamax.S` → portable | `izamax.S` → portable |
| POWER4    | `iamax.S` → vec                                                        | `iamax.S` → vec                           | `izamax.S` → vec                                                | `izamax.S` → vec                           | `iamax.S` → portable | `izamax.S` → portable |
| POWER5    | `iamax.S` → vec                                                        | `iamax.S` → vec                           | `izamax.S` → vec                                                | `izamax.S` → vec                           | `iamax.S` → portable | `izamax.S` → portable |
| POWER6    | `iamax.S` → vec                                                        | `iamax.S` → vec                           | `izamax.S` → vec                                                | `izamax.S` → vec                           | `iamax.S` → portable | `izamax.S` → portable |
| POWER8    | `isamax_power8.S` \| `isamax.c` +intrinsics → vec                      | `idamax.c` +asm \| `../arm/iamax.c` → vec | `icamax_power8.S` \| `icamax.c` +asm → vec                      | `izamax.c` +asm \| `../arm/izamax.c` → vec | `iamax.S` → portable | `izamax.S` → portable |
| POWER9    | `isamax_power8.S` \| `isamax.c` +intrinsics \| `isamax_power9.S` → vec | `idamax.c` +asm \| `../arm/iamax.c` → vec | `icamax_power8.S` \| `icamax.c` +asm \| `icamax_power9.S` → vec | `izamax.c` +asm \| `../arm/izamax.c` → vec | `iamax.S` → portable | `izamax.S` → portable |
| PPC440    | `iamax_ppc440.S` → vec                                                 | `iamax_ppc440.S` → vec                    | `izamax_ppc440.S` → vec                                         | `izamax_ppc440.S` → vec                    | `iamax.S` → portable | `izamax.S` → portable |
| PPC440FP2 | `iamax_hummer.S` (unsupported) → vec                                   | `iamax_hummer.S` (unsupported) → vec      | `izamax_hummer.S` (unsupported) → vec                           | `izamax_hummer.S` (unsupported) → vec      | `iamax.S` → portable | `izamax.S` → portable |
| PPC970    | `iamax.S` → vec                                                        | `iamax.S` → vec                           | `izamax.S` → vec                                                | `izamax.S` → vec                           | `iamax.S` → portable | `izamax.S` → portable |
| PPCG4     | `iamax_ppc440.S` → vec                                                 | `iamax_ppc440.S` → vec                    | `izamax_ppc440.S` → vec                                         | `izamax_ppc440.S` → vec                    | `iamax.S` → portable | `izamax.S` → portable |

## mips64

| core           | isamax                 | idamax                 | icamax                  | izamax                  | iqamax               | ixamax                |
| -------------- | ---------------------- | ---------------------- | ----------------------- | ----------------------- | -------------------- | --------------------- |
| generic        | `../arm/iamax.c` → n/a | `../arm/iamax.c` → n/a | `../arm/izamax.c` → n/a | `../arm/izamax.c` → n/a | `iamax.S` → n/a      | `izamax.S` → n/a      |
| I6400          | `../arm/iamax.c` → vec | `../arm/iamax.c` → vec | `../arm/izamax.c` → vec | `../arm/izamax.c` → vec | `iamax.S` → portable | `izamax.S` → portable |
| I6500          | `../arm/iamax.c` → vec | `../arm/iamax.c` → vec | `../arm/izamax.c` → vec | `../arm/izamax.c` → vec | `iamax.S` → portable | `izamax.S` → portable |
| LOONGSON3R3    | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| LOONGSON3R4    | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |
| MIPS64_GENERIC | `../arm/iamax.c` → vec | `../arm/iamax.c` → vec | `../arm/izamax.c` → vec | `../arm/izamax.c` → vec | `iamax.S` → portable | `izamax.S` → portable |
| P6600          | `../arm/iamax.c` → vec | `../arm/iamax.c` → vec | `../arm/izamax.c` → vec | `../arm/izamax.c` → vec | `iamax.S` → portable | `izamax.S` → portable |

## mips

| core      | isamax                 | idamax                 | icamax                  | izamax                  | iqamax                         | ixamax                          |
| --------- | ---------------------- | ---------------------- | ----------------------- | ----------------------- | ------------------------------ | ------------------------------- |
| generic   | `../arm/iamax.c` → n/a | `../arm/iamax.c` → n/a | `../arm/izamax.c` → n/a | `../arm/izamax.c` → n/a | `iamax.S` (missing) → n/a      | `izamax.S` (missing) → n/a      |
| MIPS1004K | `../arm/iamax.c` → vec | `../arm/iamax.c` → vec | `../arm/izamax.c` → vec | `../arm/izamax.c` → vec | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| MIPS24K   | `../arm/iamax.c` → vec | `../arm/iamax.c` → vec | `../arm/izamax.c` → vec | `../arm/izamax.c` → vec | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| P5600     | `../arm/iamax.c` → vec | `../arm/iamax.c` → vec | `../arm/izamax.c` → vec | `../arm/izamax.c` → vec | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |

## riscv64

| core            | isamax                                | idamax                                | icamax                                 | izamax                                 | iqamax                         | ixamax                          |
| --------------- | ------------------------------------- | ------------------------------------- | -------------------------------------- | -------------------------------------- | ------------------------------ | ------------------------------- |
| C910V           | `iamax_vector.c` +intrinsics → routed | `iamax_vector.c` +intrinsics → routed | `izamax_vector.c` +intrinsics → routed | `izamax_vector.c` +intrinsics → routed | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| RISCV64_GENERIC | `../riscv64/iamax.c` → routed         | `../riscv64/iamax.c` → routed         | `../riscv64/izamax.c` → routed         | `../riscv64/izamax.c` → routed         | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| RISCV64_ZVL128B | `iamax_rvv.c` +intrinsics → vec       | `iamax_rvv.c` +intrinsics → vec       | `izamax_rvv.c` +intrinsics → vec       | `izamax_rvv.c` +intrinsics → vec       | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| RISCV64_ZVL256B | `iamax_vector.c` +intrinsics → vec    | `iamax_vector.c` +intrinsics → vec    | `izamax_vector.c` +intrinsics → vec    | `izamax_vector.c` +intrinsics → vec    | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| U74             | `../riscv64/iamax.c` → routed         | `../riscv64/iamax.c` → routed         | `../riscv64/izamax.c` → routed         | `../riscv64/izamax.c` → routed         | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| x280            | `iamax_rvv.c` +intrinsics → vec       | `iamax_rvv.c` +intrinsics → vec       | `izamax_rvv.c` +intrinsics → vec       | `izamax_rvv.c` +intrinsics → vec       | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |

## loongarch64

| core         | isamax                 | idamax                 | icamax                  | izamax                  | iqamax               | ixamax                |
| ------------ | ---------------------- | ---------------------- | ----------------------- | ----------------------- | -------------------- | --------------------- |
| generic      | `../arm/iamax.c` → n/a | `../arm/iamax.c` → n/a | `../arm/izamax.c` → n/a | `../arm/izamax.c` → n/a | `iamax.S` → n/a      | `izamax.S` → n/a      |
| LA264        | `iamax_lsx.S` → vec    | `iamax_lsx.S` → vec    | `icamax_lsx.S` → vec    | `icamax_lsx.S` → vec    | `iamax.S` → portable | `izamax.S` → portable |
| LA464        | `iamax_lasx.S` → vec   | `iamax_lasx.S` → vec   | `icamax_lasx.S` → vec   | `icamax_lasx.S` → vec   | `iamax.S` → portable | `izamax.S` → portable |
| LA64_GENERIC | `iamax.S` → vec        | `iamax.S` → vec        | `izamax.S` → vec        | `izamax.S` → vec        | `iamax.S` → portable | `izamax.S` → portable |

## zarch

| core          | isamax                    | idamax                    | icamax                     | izamax                     | iqamax                         | ixamax                          |
| ------------- | ------------------------- | ------------------------- | -------------------------- | -------------------------- | ------------------------------ | ------------------------------- |
| Z13           | `../arm/iamax.c` → routed | `idamax.c` +asm → routed  | `../arm/izamax.c` → routed | `izamax.c` +asm → routed   | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| Z14           | `isamax.c` +asm → routed  | `idamax.c` +asm → routed  | `icamax.c` +asm → routed   | `izamax.c` +asm → routed   | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |
| ZARCH_GENERIC | `../arm/iamax.c` → routed | `../arm/iamax.c` → routed | `../arm/izamax.c` → routed | `../arm/izamax.c` → routed | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |

## sparc

| core    | isamax          | idamax          | icamax           | izamax           | iqamax               | ixamax                |
| ------- | --------------- | --------------- | ---------------- | ---------------- | -------------------- | --------------------- |
| sparc   | `iamax.S` → vec | `iamax.S` → vec | `izamax.S` → vec | `izamax.S` → vec | `iamax.S` → portable | `izamax.S` → portable |
| sparcv7 | `iamax.S` → vec | `iamax.S` → vec | `izamax.S` → vec | `izamax.S` → vec | `iamax.S` → portable | `izamax.S` → portable |

## alpha

rstd has no target here.

| core  | isamax          | idamax          | icamax           | izamax           | iqamax          | ixamax           |
| ----- | --------------- | --------------- | ---------------- | ---------------- | --------------- | ---------------- |
| (all) | `iamax.S` → n/a | `iamax.S` → n/a | `izamax.S` → n/a | `izamax.S` → n/a | `iamax.S` → n/a | `izamax.S` → n/a |

## ia64

rstd has no target here.

| core  | isamax          | idamax          | icamax           | izamax           | iqamax          | ixamax           |
| ----- | --------------- | --------------- | ---------------- | ---------------- | --------------- | ---------------- |
| (all) | `iamax.S` → n/a | `iamax.S` → n/a | `izamax.S` → n/a | `izamax.S` → n/a | `iamax.S` → n/a | `izamax.S` → n/a |

## wasm

| core            | isamax                        | idamax                        | icamax                         | izamax                         | iqamax                         | ixamax                          |
| --------------- | ----------------------------- | ----------------------------- | ------------------------------ | ------------------------------ | ------------------------------ | ------------------------------- |
| WASM128_GENERIC | `../riscv64/iamax.c` → routed | `../riscv64/iamax.c` → routed | `../riscv64/izamax.c` → routed | `../riscv64/izamax.c` → routed | `iamax.S` (missing) → portable | `izamax.S` (missing) → portable |

## Gaps

None: no core runs the portable kernels where upstream is tuned.

## Totals

(core, role) pairs by what rstd serves: `vec` 428, `portable` 230, `n/a` 48, `routed` 32. 0 gaps.
