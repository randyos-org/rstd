# `amax` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | samax                 | damax                 | camax                  | zamax                  | qamax               | xamax                |
| -------------- | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| ATOM           | `amax_sse.S` → vec    | `amax_atom.S` → vec   | `zamax_sse.S` → vec    | `zamax_atom.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| BARCELONA      | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| BOBCAT         | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| BULLDOZER      | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| COOPERLAKE     | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| CORE2          | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| DUNNINGTON     | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| EXCAVATOR      | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| generic        | `../arm/amax.c` → n/a | `../arm/amax.c` → n/a | `../arm/zamax.c` → n/a | `../arm/zamax.c` → n/a | `amax.S` → n/a      | `zamax.S` → n/a      |
| HASWELL        | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| NANO           | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| NEHALEM        | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| OPTERON        | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| OPTERON_SSE3   | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| PENRYN         | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| PILEDRIVER     | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| PRESCOTT       | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| SANDYBRIDGE    | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| SAPPHIRERAPIDS | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| SKYLAKEX       | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| STEAMROLLER    | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| ZEN            | `amax_sse.S` → vec    | `amax_sse2.S` → vec   | `zamax_sse.S` → vec    | `zamax_sse2.S` → vec   | `amax.S` → portable | `zamax.S` → portable |

## x86

| core         | samax                 | damax                 | camax                  | zamax                  | qamax               | xamax                |
| ------------ | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| ATHLON       | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| ATOM         | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| BANIAS       | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| BARCELONA    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| BOBCAT       | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| BULLDOZER    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| COPPERMINE   | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORE2        | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| DUNNINGTON   | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| generic      | `../arm/amax.c` → n/a | `../arm/amax.c` → n/a | `../arm/zamax.c` → n/a | `../arm/zamax.c` → n/a | `amax.S` → n/a      | `zamax.S` → n/a      |
| HASWELL      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| KATMAI       | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| NANO         | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| NEHALEM      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| NORTHWOOD    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| OPTERON      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| OPTERON_SSE3 | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| P5           | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| P6           | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| PENRYN       | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| PILEDRIVER   | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| PRESCOTT     | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| SANDYBRIDGE  | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| VIAC3        | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| YONAH        | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| ZEN          | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |

## arm64

| core          | samax                 | damax                 | camax                  | zamax                  | qamax               | xamax                |
| ------------- | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| A64FX         | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| AMPERE1       | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| ARMV8         | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| ARMV8SVE      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| ARMV9SME      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXA510    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXA53     | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXA55     | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXA57     | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXA710    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXA72     | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXA73     | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXA76     | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXX1      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| CORTEXX2      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| EMAG8180      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| FALKOR        | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| FT2000        | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| generic       | `../arm/amax.c` → n/a | `../arm/amax.c` → n/a | `../arm/zamax.c` → n/a | `../arm/zamax.c` → n/a | `amax.S` → n/a      | `zamax.S` → n/a      |
| NEOVERSEN1    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| NEOVERSEN2    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| NEOVERSEV1    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| NEOVERSEV2    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| THUNDERX      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| THUNDERX2T99  | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| THUNDERX3T110 | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| TSV110        | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| VORTEX        | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| VORTEXM4      | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |

## arm

| core      | samax                 | damax                 | camax                     | zamax                  | qamax                         | xamax                          |
| --------- | --------------------- | --------------------- | ------------------------- | ---------------------- | ----------------------------- | ------------------------------ |
| ARMV5     | `../arm/amax.c` → vec | `../arm/amax.c` → vec | `../arm/zamax.c` → vec    | `../arm/zamax.c` → vec | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| ARMV6     | `amax_vfp.S` → vec    | `amax_vfp.S` → vec    | `../arm/zamax.c` → vec    | `../arm/zamax.c` → vec | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| ARMV7     | `amax_vfp.S` → vec    | `amax_vfp.S` → vec    | `../arm/zamax.c` → vec    | `../arm/zamax.c` → vec | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| CORTEXA15 | `amax_vfp.S` → routed | `amax_vfp.S` → vec    | `../arm/zamax.c` → routed | `../arm/zamax.c` → vec | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| CORTEXA9  | `amax_vfp.S` → routed | `amax_vfp.S` → vec    | `../arm/zamax.c` → routed | `../arm/zamax.c` → vec | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |

## power

| core      | samax                               | damax                               | camax                                | zamax                                | qamax               | xamax                |
| --------- | ----------------------------------- | ----------------------------------- | ------------------------------------ | ------------------------------------ | ------------------- | -------------------- |
| CELL      | `amax_cell.S` → vec                 | `amax_cell.S` → vec                 | `zamax_cell.S` → vec                 | `zamax_cell.S` → vec                 | `amax.S` → portable | `zamax.S` → portable |
| POWER10   | `amax.S` → vec                      | `amax.S` → vec                      | `zamax.S` → vec                      | `zamax.S` → vec                      | `amax.S` → portable | `zamax.S` → portable |
| POWER3    | `amax.S` → vec                      | `amax.S` → vec                      | `zamax.S` → vec                      | `zamax.S` → vec                      | `amax.S` → portable | `zamax.S` → portable |
| POWER4    | `amax.S` → vec                      | `amax.S` → vec                      | `zamax.S` → vec                      | `zamax.S` → vec                      | `amax.S` → portable | `zamax.S` → portable |
| POWER5    | `amax.S` → vec                      | `amax.S` → vec                      | `zamax.S` → vec                      | `zamax.S` → vec                      | `amax.S` → portable | `zamax.S` → portable |
| POWER6    | `amax.S` → vec                      | `amax.S` → vec                      | `zamax.S` → vec                      | `zamax.S` → vec                      | `amax.S` → portable | `zamax.S` → portable |
| POWER8    | `amax.S` → vec                      | `amax.S` → vec                      | `zamax.S` → vec                      | `zamax.S` → vec                      | `amax.S` → portable | `zamax.S` → portable |
| POWER9    | `amax.S` → vec                      | `amax.S` → vec                      | `zamax.S` → vec                      | `zamax.S` → vec                      | `amax.S` → portable | `zamax.S` → portable |
| PPC440    | `amax_ppc440.S` → vec               | `amax_ppc440.S` → vec               | `zamax_ppc440.S` → vec               | `zamax_ppc440.S` → vec               | `amax.S` → portable | `zamax.S` → portable |
| PPC440FP2 | `amax_hummer.S` (unsupported) → vec | `amax_hummer.S` (unsupported) → vec | `zamax_hummer.S` (unsupported) → vec | `zamax_hummer.S` (unsupported) → vec | `amax.S` → portable | `zamax.S` → portable |
| PPC970    | `amax.S` → vec                      | `amax.S` → vec                      | `zamax.S` → vec                      | `zamax.S` → vec                      | `amax.S` → portable | `zamax.S` → portable |
| PPCG4     | `amax_ppc440.S` → vec               | `amax_ppc440.S` → vec               | `zamax_ppc440.S` → vec               | `zamax_ppc440.S` → vec               | `amax.S` → portable | `zamax.S` → portable |

## mips64

| core           | samax                 | damax                 | camax                  | zamax                  | qamax               | xamax                |
| -------------- | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| generic        | `../arm/amax.c` → n/a | `../arm/amax.c` → n/a | `../arm/zamax.c` → n/a | `../arm/zamax.c` → n/a | `amax.S` → n/a      | `zamax.S` → n/a      |
| I6400          | `../arm/amax.c` → vec | `../arm/amax.c` → vec | `../arm/zamax.c` → vec | `../arm/zamax.c` → vec | `amax.S` → portable | `zamax.S` → portable |
| I6500          | `../arm/amax.c` → vec | `../arm/amax.c` → vec | `../arm/zamax.c` → vec | `../arm/zamax.c` → vec | `amax.S` → portable | `zamax.S` → portable |
| LOONGSON3R3    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| LOONGSON3R4    | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |
| MIPS64_GENERIC | `../arm/amax.c` → vec | `../arm/amax.c` → vec | `../arm/zamax.c` → vec | `../arm/zamax.c` → vec | `amax.S` → portable | `zamax.S` → portable |
| P6600          | `../arm/amax.c` → vec | `../arm/amax.c` → vec | `../arm/zamax.c` → vec | `../arm/zamax.c` → vec | `amax.S` → portable | `zamax.S` → portable |

## mips

| core      | samax                 | damax                 | camax                  | zamax                  | qamax                         | xamax                          |
| --------- | --------------------- | --------------------- | ---------------------- | ---------------------- | ----------------------------- | ------------------------------ |
| generic   | `../arm/amax.c` → n/a | `../arm/amax.c` → n/a | `../arm/zamax.c` → n/a | `../arm/zamax.c` → n/a | `amax.S` (missing) → n/a      | `zamax.S` (missing) → n/a      |
| MIPS1004K | `../arm/amax.c` → vec | `../arm/amax.c` → vec | `../arm/zamax.c` → vec | `../arm/zamax.c` → vec | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| MIPS24K   | `../arm/amax.c` → vec | `../arm/amax.c` → vec | `../arm/zamax.c` → vec | `../arm/zamax.c` → vec | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| P5600     | `../arm/amax.c` → vec | `../arm/amax.c` → vec | `../arm/zamax.c` → vec | `../arm/zamax.c` → vec | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |

## riscv64

| core            | samax                                | damax                                | camax                                 | zamax                                 | qamax                         | xamax                          |
| --------------- | ------------------------------------ | ------------------------------------ | ------------------------------------- | ------------------------------------- | ----------------------------- | ------------------------------ |
| C910V           | `amax_vector.c` +intrinsics → routed | `amax_vector.c` +intrinsics → routed | `zamax_vector.c` +intrinsics → routed | `zamax_vector.c` +intrinsics → routed | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| RISCV64_GENERIC | `../riscv64/amax.c` → routed         | `../riscv64/amax.c` → routed         | `../riscv64/zamax.c` → routed         | `../riscv64/zamax.c` → routed         | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| RISCV64_ZVL128B | `amax_rvv.c` +intrinsics → vec       | `amax_rvv.c` +intrinsics → vec       | `zamax_rvv.c` +intrinsics → vec       | `zamax_rvv.c` +intrinsics → vec       | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| RISCV64_ZVL256B | `amax_vector.c` +intrinsics → vec    | `amax_zvl256b.c` +intrinsics → vec   | `zamax_vector.c` +intrinsics → vec    | `zamax_vector.c` +intrinsics → vec    | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| U74             | `../riscv64/amax.c` → routed         | `../riscv64/amax.c` → routed         | `../riscv64/zamax.c` → routed         | `../riscv64/zamax.c` → routed         | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| x280            | `amax_rvv.c` +intrinsics → vec       | `amax_rvv.c` +intrinsics → vec       | `zamax_rvv.c` +intrinsics → vec       | `zamax_rvv.c` +intrinsics → vec       | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |

## loongarch64

| core         | samax                 | damax                 | camax                  | zamax                  | qamax               | xamax                |
| ------------ | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| generic      | `../arm/amax.c` → n/a | `../arm/amax.c` → n/a | `../arm/zamax.c` → n/a | `../arm/zamax.c` → n/a | `amax.S` → n/a      | `zamax.S` → n/a      |
| LA264        | `amax_lsx.S` → vec    | `amax_lsx.S` → vec    | `camax_lsx.S` → vec    | `camax_lsx.S` → vec    | `amax.S` → portable | `zamax.S` → portable |
| LA464        | `amax_lasx.S` → vec   | `amax_lasx.S` → vec   | `camax_lasx.S` → vec   | `camax_lasx.S` → vec   | `amax.S` → portable | `zamax.S` → portable |
| LA64_GENERIC | `amax.S` → vec        | `amax.S` → vec        | `zamax.S` → vec        | `zamax.S` → vec        | `amax.S` → portable | `zamax.S` → portable |

## zarch

| core          | samax                    | damax                       | camax                     | zamax                       | qamax                         | xamax                          |
| ------------- | ------------------------ | --------------------------- | ------------------------- | --------------------------- | ----------------------------- | ------------------------------ |
| Z13           | `../arm/amax.c` → routed | `damax_z13.c` +asm → routed | `../arm/zamax.c` → routed | `zamax_z13.c` +asm → routed | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| Z14           | `samax.c` +asm → routed  | `damax.c` +asm → routed     | `camax.c` +asm → routed   | `zamax.c` +asm → routed     | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |
| ZARCH_GENERIC | `../arm/amax.c` → routed | `../arm/amax.c` → routed    | `../arm/zamax.c` → routed | `../arm/zamax.c` → routed   | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |

## sparc

| core    | samax          | damax          | camax           | zamax           | qamax               | xamax                |
| ------- | -------------- | -------------- | --------------- | --------------- | ------------------- | -------------------- |
| sparc   | `amax.S` → vec | `amax.S` → vec | `zamax.S` → vec | `zamax.S` → vec | `amax.S` → portable | `zamax.S` → portable |
| sparcv7 | `amax.S` → vec | `amax.S` → vec | `zamax.S` → vec | `zamax.S` → vec | `amax.S` → portable | `zamax.S` → portable |

## alpha

rstd has no target here.

| core  | samax          | damax          | camax           | zamax           | qamax          | xamax           |
| ----- | -------------- | -------------- | --------------- | --------------- | -------------- | --------------- |
| (all) | `amax.S` → n/a | `amax.S` → n/a | `zamax.S` → n/a | `zamax.S` → n/a | `amax.S` → n/a | `zamax.S` → n/a |

## ia64

rstd has no target here.

| core  | samax          | damax          | camax            | zamax            | qamax          | xamax            |
| ----- | -------------- | -------------- | ---------------- | ---------------- | -------------- | ---------------- |
| (all) | `amax.S` → n/a | `amax.S` → n/a | `izamax.S` → n/a | `izamax.S` → n/a | `amax.S` → n/a | `izamax.S` → n/a |

## wasm

| core            | samax                        | damax                        | camax                         | zamax                         | qamax                         | xamax                          |
| --------------- | ---------------------------- | ---------------------------- | ----------------------------- | ----------------------------- | ----------------------------- | ------------------------------ |
| WASM128_GENERIC | `../riscv64/amax.c` → routed | `../riscv64/amax.c` → routed | `../riscv64/zamax.c` → routed | `../riscv64/zamax.c` → routed | `amax.S` (missing) → portable | `zamax.S` (missing) → portable |

## Gaps

None: no core runs the portable kernels where upstream is tuned.

## Totals

(core, role) pairs by what rstd serves: `vec` 428, `portable` 230, `n/a` 48, `routed` 32. 0 gaps.
