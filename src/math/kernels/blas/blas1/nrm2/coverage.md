# `nrm2` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | snrm2                 | dnrm2                 | cnrm2                  | znrm2                  | qnrm2               | xnrm2                |
| -------------- | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| ATOM           | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| BARCELONA      | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| BOBCAT         | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| BULLDOZER      | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| COOPERLAKE     | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| CORE2          | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| DUNNINGTON     | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| EXCAVATOR      | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| generic        | `../arm/nrm2.c` → n/a | `../arm/nrm2.c` → n/a | `../arm/znrm2.c` → n/a | `../arm/znrm2.c` → n/a | `nrm2.S` → n/a      | `znrm2.S` → n/a      |
| HASWELL        | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| NANO           | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| NEHALEM        | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| OPTERON        | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| OPTERON_SSE3   | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| PENRYN         | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| PILEDRIVER     | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| PRESCOTT       | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| SANDYBRIDGE    | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| SAPPHIRERAPIDS | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| SKYLAKEX       | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| STEAMROLLER    | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |
| ZEN            | `nrm2_sse.S` → vec    | `nrm2.S` → vec        | `znrm2_sse.S` → vec    | `znrm2.S` → vec        | `nrm2.S` → portable | `znrm2.S` → portable |

## x86

| core         | snrm2                 | dnrm2                 | cnrm2                  | znrm2                  | qnrm2               | xnrm2                |
| ------------ | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| ATHLON       | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| ATOM         | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| BANIAS       | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| BARCELONA    | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| BOBCAT       | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| BULLDOZER    | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| COPPERMINE   | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| CORE2        | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| DUNNINGTON   | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| generic      | `../arm/nrm2.c` → n/a | `../arm/nrm2.c` → n/a | `../arm/znrm2.c` → n/a | `../arm/znrm2.c` → n/a | `nrm2.S` → n/a      | `znrm2.S` → n/a      |
| HASWELL      | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| KATMAI       | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| NANO         | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| NEHALEM      | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| NORTHWOOD    | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| OPTERON      | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| OPTERON_SSE3 | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| P5           | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| P6           | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| PENRYN       | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| PILEDRIVER   | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| PRESCOTT     | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| SANDYBRIDGE  | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| VIAC3        | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| YONAH        | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| ZEN          | `nrm2.S` → vec        | `nrm2.S` → vec        | `znrm2.S` → vec        | `../arm/znrm2.c` → vec | `nrm2.S` → portable | `znrm2.S` → portable |

## arm64

| core          | snrm2                              | dnrm2                              | cnrm2                              | znrm2                              | qnrm2               | xnrm2                |
| ------------- | ---------------------------------- | ---------------------------------- | ---------------------------------- | ---------------------------------- | ------------------- | -------------------- |
| A64FX         | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| AMPERE1       | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| ARMV8         | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| ARMV8SVE      | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| ARMV9SME      | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXA510    | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXA53     | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXA55     | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXA57     | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXA710    | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXA72     | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXA73     | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXA76     | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXX1      | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| CORTEXX2      | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| EMAG8180      | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| FALKOR        | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| FT2000        | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| generic       | `../arm/nrm2.c` → n/a              | `../arm/nrm2.c` → n/a              | `../arm/znrm2.c` → n/a             | `../arm/znrm2.c` → n/a             | `nrm2.S` → n/a      | `znrm2.S` → n/a      |
| NEOVERSEN1    | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| NEOVERSEN2    | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| NEOVERSEV1    | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| NEOVERSEV2    | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| THUNDERX      | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| THUNDERX2T99  | `scnrm2_thunderx2t99.c` +asm → vec | `dznrm2_thunderx2t99.c` +asm → vec | `scnrm2_thunderx2t99.c` +asm → vec | `dznrm2_thunderx2t99.c` +asm → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| THUNDERX3T110 | `scnrm2_thunderx2t99.c` +asm → vec | `dznrm2_thunderx2t99.c` +asm → vec | `scnrm2_thunderx2t99.c` +asm → vec | `dznrm2_thunderx2t99.c` +asm → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| TSV110        | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| VORTEX        | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |
| VORTEXM4      | `nrm2.S` → vec                     | `nrm2.S` → vec                     | `znrm2.S` → vec                    | `znrm2.S` → vec                    | `nrm2.S` → portable | `znrm2.S` → portable |

## arm

| core      | snrm2                   | dnrm2                 | cnrm2                   | znrm2                  | qnrm2                         | xnrm2                          |
| --------- | ----------------------- | --------------------- | ----------------------- | ---------------------- | ----------------------------- | ------------------------------ |
| ARMV5     | `../arm/nrm2.c` → vec   | `../arm/nrm2.c` → vec | `../arm/znrm2.c` → vec  | `../arm/znrm2.c` → vec | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| ARMV6     | `nrm2_vfp.S` → vec      | `nrm2_vfp.S` → vec    | `nrm2_vfp.S` → vec      | `nrm2_vfp.S` → vec     | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| ARMV7     | `nrm2_vfpv3.S` → vec    | `nrm2_vfpv3.S` → vec  | `nrm2_vfpv3.S` → vec    | `nrm2_vfpv3.S` → vec   | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| CORTEXA15 | `nrm2_vfpv3.S` → routed | `nrm2_vfpv3.S` → vec  | `nrm2_vfpv3.S` → routed | `nrm2_vfpv3.S` → vec   | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| CORTEXA9  | `nrm2_vfpv3.S` → routed | `nrm2_vfpv3.S` → vec  | `nrm2_vfpv3.S` → routed | `nrm2_vfpv3.S` → vec   | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |

## power

| core      | snrm2                                | dnrm2                                | cnrm2                                | znrm2                                | qnrm2               | xnrm2                |
| --------- | ------------------------------------ | ------------------------------------ | ------------------------------------ | ------------------------------------ | ------------------- | -------------------- |
| CELL      | `nrm2.S` → vec                       | `nrm2.S` → vec                       | `znrm2.S` → vec                      | `znrm2.S` → vec                      | `nrm2.S` → portable | `znrm2.S` → portable |
| POWER10   | `../arm/nrm2.c` → vec                | `../arm/nrm2.c` → vec                | `../arm/znrm2.c` → vec               | `../arm/znrm2.c` → vec               | `nrm2.S` → portable | `znrm2.S` → portable |
| POWER3    | `nrm2.S` → vec                       | `nrm2.S` → vec                       | `znrm2.S` → vec                      | `znrm2.S` → vec                      | `nrm2.S` → portable | `znrm2.S` → portable |
| POWER4    | `nrm2.S` → vec                       | `nrm2.S` → vec                       | `znrm2.S` → vec                      | `znrm2.S` → vec                      | `nrm2.S` → portable | `znrm2.S` → portable |
| POWER5    | `nrm2.S` → vec                       | `nrm2.S` → vec                       | `znrm2.S` → vec                      | `znrm2.S` → vec                      | `nrm2.S` → portable | `znrm2.S` → portable |
| POWER6    | `nrm2.S` → vec                       | `nrm2.S` → vec                       | `znrm2.S` → vec                      | `znrm2.S` → vec                      | `nrm2.S` → portable | `znrm2.S` → portable |
| POWER8    | `../arm/nrm2.c` → vec                | `../arm/nrm2.c` → vec                | `../arm/znrm2.c` → vec               | `../arm/znrm2.c` → vec               | `nrm2.S` → portable | `znrm2.S` → portable |
| POWER9    | `../arm/nrm2.c` → vec                | `../arm/nrm2.c` → vec                | `../arm/znrm2.c` → vec               | `../arm/znrm2.c` → vec               | `nrm2.S` → portable | `znrm2.S` → portable |
| PPC440    | `snrm2_ppc440.S` → vec               | `dnrm2_ppc440.S` → vec               | `cnrm2_ppc440.S` → vec               | `znrm2_ppc440.S` → vec               | `nrm2.S` → portable | `znrm2.S` → portable |
| PPC440FP2 | `snrm2_hummer.S` (unsupported) → vec | `dnrm2_hummer.S` (unsupported) → vec | `cnrm2_hummer.S` (unsupported) → vec | `znrm2_hummer.S` (unsupported) → vec | `nrm2.S` → portable | `znrm2.S` → portable |
| PPC970    | `nrm2.S` → vec                       | `nrm2.S` → vec                       | `znrm2.S` → vec                      | `znrm2.S` → vec                      | `nrm2.S` → portable | `znrm2.S` → portable |
| PPCG4     | `snrm2_ppc440.S` → vec               | `dnrm2_ppc440.S` → vec               | `cnrm2_ppc440.S` → vec               | `znrm2_ppc440.S` → vec               | `nrm2.S` → portable | `znrm2.S` → portable |

## mips64

| core           | snrm2                 | dnrm2                 | cnrm2                  | znrm2                  | qnrm2                         | xnrm2                |
| -------------- | --------------------- | --------------------- | ---------------------- | ---------------------- | ----------------------------- | -------------------- |
| generic        | `../arm/nrm2.c` → n/a | `../arm/nrm2.c` → n/a | `../arm/znrm2.c` → n/a | `../arm/znrm2.c` → n/a | `nrm2.S` (missing) → n/a      | `znrm2.S` → n/a      |
| I6400          | `../arm/nrm2.c` → vec | `../arm/nrm2.c` → vec | `../arm/znrm2.c` → vec | `../arm/znrm2.c` → vec | `nrm2.S` (missing) → portable | `znrm2.S` → portable |
| I6500          | `../arm/nrm2.c` → vec | `../arm/nrm2.c` → vec | `../arm/znrm2.c` → vec | `../arm/znrm2.c` → vec | `nrm2.S` (missing) → portable | `znrm2.S` → portable |
| LOONGSON3R3    | `snrm2.S` → vec       | `dnrm2.S` → vec       | `cnrm2.S` → vec        | `znrm2.S` → vec        | `nrm2.S` (missing) → portable | `znrm2.S` → portable |
| LOONGSON3R4    | `snrm2.S` → vec       | `dnrm2.S` → vec       | `cnrm2.S` → vec        | `znrm2.S` → vec        | `nrm2.S` (missing) → portable | `znrm2.S` → portable |
| MIPS64_GENERIC | `../arm/nrm2.c` → vec | `../arm/nrm2.c` → vec | `../arm/znrm2.c` → vec | `../arm/znrm2.c` → vec | `nrm2.S` (missing) → portable | `znrm2.S` → portable |
| P6600          | `../arm/nrm2.c` → vec | `../arm/nrm2.c` → vec | `../arm/znrm2.c` → vec | `../arm/znrm2.c` → vec | `nrm2.S` (missing) → portable | `znrm2.S` → portable |

## mips

| core      | snrm2                 | dnrm2                 | cnrm2                  | znrm2                  | qnrm2                         | xnrm2                          |
| --------- | --------------------- | --------------------- | ---------------------- | ---------------------- | ----------------------------- | ------------------------------ |
| generic   | `../arm/nrm2.c` → n/a | `../arm/nrm2.c` → n/a | `../arm/znrm2.c` → n/a | `../arm/znrm2.c` → n/a | `nrm2.S` (missing) → n/a      | `znrm2.S` (missing) → n/a      |
| MIPS1004K | `../arm/nrm2.c` → vec | `../arm/nrm2.c` → vec | `../arm/znrm2.c` → vec | `../arm/znrm2.c` → vec | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| MIPS24K   | `../arm/nrm2.c` → vec | `../arm/nrm2.c` → vec | `../arm/znrm2.c` → vec | `../arm/znrm2.c` → vec | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| P5600     | `../arm/nrm2.c` → vec | `../arm/nrm2.c` → vec | `../arm/znrm2.c` → vec | `../arm/znrm2.c` → vec | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |

## riscv64

| core            | snrm2                                | dnrm2                                | cnrm2                                 | znrm2                                 | qnrm2                         | xnrm2                          |
| --------------- | ------------------------------------ | ------------------------------------ | ------------------------------------- | ------------------------------------- | ----------------------------- | ------------------------------ |
| C910V           | `nrm2_vector.c` +intrinsics → routed | `nrm2_vector.c` +intrinsics → routed | `znrm2_vector.c` +intrinsics → routed | `znrm2_vector.c` +intrinsics → routed | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| RISCV64_GENERIC | `../riscv64/nrm2.c` → routed         | `../riscv64/nrm2.c` → routed         | `../riscv64/znrm2.c` → routed         | `../riscv64/znrm2.c` → routed         | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| RISCV64_ZVL128B | `nrm2_rvv.c` +intrinsics → vec       | `nrm2_rvv.c` +intrinsics → vec       | `znrm2_rvv.c` +intrinsics → vec       | `znrm2_rvv.c` +intrinsics → vec       | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| RISCV64_ZVL256B | `nrm2_rvv.c` +intrinsics → vec       | `nrm2_rvv.c` +intrinsics → vec       | `znrm2_vector.c` +intrinsics → vec    | `znrm2_vector.c` +intrinsics → vec    | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| U74             | `../riscv64/nrm2.c` → routed         | `../riscv64/nrm2.c` → routed         | `../riscv64/znrm2.c` → routed         | `../riscv64/znrm2.c` → routed         | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| x280            | `nrm2_rvv.c` +intrinsics → vec       | `nrm2_rvv.c` +intrinsics → vec       | `znrm2_rvv.c` +intrinsics → vec       | `znrm2_rvv.c` +intrinsics → vec       | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |

## loongarch64

| core         | snrm2                 | dnrm2                 | cnrm2                  | znrm2                  | qnrm2                         | xnrm2                |
| ------------ | --------------------- | --------------------- | ---------------------- | ---------------------- | ----------------------------- | -------------------- |
| generic      | `../arm/nrm2.c` → n/a | `../arm/nrm2.c` → n/a | `../arm/znrm2.c` → n/a | `../arm/znrm2.c` → n/a | `nrm2.S` (missing) → n/a      | `znrm2.S` → n/a      |
| LA264        | `snrm2_lsx.S` → vec   | `dnrm2_lsx.S` → vec   | `cnrm2_lsx.S` → vec    | `znrm2_lsx.S` → vec    | `nrm2.S` (missing) → portable | `znrm2.S` → portable |
| LA464        | `snrm2_lasx.S` → vec  | `dnrm2_lasx.S` → vec  | `cnrm2_lasx.S` → vec   | `znrm2_lasx.S` → vec   | `nrm2.S` (missing) → portable | `znrm2.S` → portable |
| LA64_GENERIC | `snrm2.S` → vec       | `dnrm2.S` → vec       | `cnrm2.S` → vec        | `znrm2.S` → vec        | `nrm2.S` (missing) → portable | `znrm2.S` → portable |

## zarch

| core          | snrm2                    | dnrm2                    | cnrm2                     | znrm2                     | qnrm2                         | xnrm2                          |
| ------------- | ------------------------ | ------------------------ | ------------------------- | ------------------------- | ----------------------------- | ------------------------------ |
| Z13           | `../arm/nrm2.c` → routed | `../arm/nrm2.c` → routed | `../arm/znrm2.c` → routed | `../arm/znrm2.c` → routed | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| Z14           | `../arm/nrm2.c` → routed | `../arm/nrm2.c` → routed | `../arm/znrm2.c` → routed | `../arm/znrm2.c` → routed | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |
| ZARCH_GENERIC | `../arm/nrm2.c` → routed | `../arm/nrm2.c` → routed | `../arm/znrm2.c` → routed | `../arm/znrm2.c` → routed | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |

## sparc

| core    | snrm2           | dnrm2                 | cnrm2           | znrm2           | qnrm2                         | xnrm2                |
| ------- | --------------- | --------------------- | --------------- | --------------- | ----------------------------- | -------------------- |
| sparc   | `snrm2.S` → vec | `../arm/nrm2.c` → vec | `cnrm2.S` → vec | `znrm2.S` → vec | `nrm2.S` (missing) → portable | `znrm2.S` → portable |
| sparcv7 | `snrm2.S` → vec | `../arm/nrm2.c` → vec | `cnrm2.S` → vec | `znrm2.S` → vec | `nrm2.S` (missing) → portable | `znrm2.S` → portable |

## alpha

rstd has no target here.

| core  | snrm2           | dnrm2           | cnrm2           | znrm2           | qnrm2                    | xnrm2           |
| ----- | --------------- | --------------- | --------------- | --------------- | ------------------------ | --------------- |
| (all) | `snrm2.S` → n/a | `dnrm2.S` → n/a | `cnrm2.S` → n/a | `znrm2.S` → n/a | `nrm2.S` (missing) → n/a | `znrm2.S` → n/a |

## ia64

rstd has no target here.

| core  | snrm2          | dnrm2          | cnrm2          | znrm2          | qnrm2          | xnrm2          |
| ----- | -------------- | -------------- | -------------- | -------------- | -------------- | -------------- |
| (all) | `nrm2.S` → n/a | `nrm2.S` → n/a | `nrm2.S` → n/a | `nrm2.S` → n/a | `nrm2.S` → n/a | `nrm2.S` → n/a |

## wasm

| core            | snrm2                        | dnrm2                        | cnrm2                         | znrm2                         | qnrm2                         | xnrm2                          |
| --------------- | ---------------------------- | ---------------------------- | ----------------------------- | ----------------------------- | ----------------------------- | ------------------------------ |
| WASM128_GENERIC | `../riscv64/nrm2.c` → routed | `../riscv64/nrm2.c` → routed | `../riscv64/znrm2.c` → routed | `../riscv64/znrm2.c` → routed | `nrm2.S` (missing) → portable | `znrm2.S` (missing) → portable |

## Gaps

None: no core runs the portable kernels where upstream is tuned.

## Totals

(core, role) pairs by what rstd serves: `vec` 428, `portable` 230, `n/a` 48, `routed` 32. 0 gaps.
