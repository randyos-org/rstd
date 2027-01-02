# `copy` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | scopy                 | dcopy                     | ccopy                  | zcopy                  | qcopy               | xcopy                |
| -------------- | --------------------- | ------------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| ATOM           | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| BARCELONA      | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| BOBCAT         | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| BULLDOZER      | `copy_sse.S` → asm    | `dcopy_bulldozer.S` → asm | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| COOPERLAKE     | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| CORE2          | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| DUNNINGTON     | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| EXCAVATOR      | `copy_sse.S` → asm    | `dcopy_bulldozer.S` → asm | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| generic        | `../arm/copy.c` → n/a | `../arm/copy.c` → n/a     | `../arm/zcopy.c` → n/a | `../arm/zcopy.c` → n/a | `copy.S` → n/a      | `zcopy.S` → n/a      |
| HASWELL        | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| NANO           | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| NEHALEM        | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| OPTERON        | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| OPTERON_SSE3   | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| PENRYN         | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| PILEDRIVER     | `copy_sse.S` → asm    | `dcopy_bulldozer.S` → asm | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| PRESCOTT       | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| SANDYBRIDGE    | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| SAPPHIRERAPIDS | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| SKYLAKEX       | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| STEAMROLLER    | `copy_sse.S` → asm    | `dcopy_bulldozer.S` → asm | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| ZEN            | `copy_sse.S` → asm    | `copy_sse2.S` → asm       | `zcopy_sse.S` → asm    | `zcopy_sse2.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |

## x86

| core         | scopy                 | dcopy                 | ccopy                  | zcopy                  | qcopy               | xcopy                |
| ------------ | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| ATHLON       | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| ATOM         | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| BANIAS       | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| BARCELONA    | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| BOBCAT       | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| BULLDOZER    | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| COPPERMINE   | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| CORE2        | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| DUNNINGTON   | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| generic      | `../arm/copy.c` → n/a | `../arm/copy.c` → n/a | `../arm/zcopy.c` → n/a | `../arm/zcopy.c` → n/a | `copy.S` → n/a      | `zcopy.S` → n/a      |
| HASWELL      | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| KATMAI       | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| NANO         | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| NEHALEM      | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| NORTHWOOD    | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| OPTERON      | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| OPTERON_SSE3 | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| P5           | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| P6           | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| PENRYN       | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| PILEDRIVER   | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| PRESCOTT     | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| SANDYBRIDGE  | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| VIAC3        | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| YONAH        | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |
| ZEN          | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |

## arm64

| core          | scopy                            | dcopy                            | ccopy                            | zcopy                            | qcopy               | xcopy                          |
| ------------- | -------------------------------- | -------------------------------- | -------------------------------- | -------------------------------- | ------------------- | ------------------------------ |
| A64FX         | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| AMPERE1       | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| ARMV8         | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| ARMV8SVE      | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| ARMV9SME      | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXA510    | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXA53     | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXA55     | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXA57     | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXA710    | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXA72     | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXA73     | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXA76     | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXX1      | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| CORTEXX2      | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| EMAG8180      | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| FALKOR        | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| FT2000        | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| generic       | `../arm/copy.c` → n/a            | `../arm/copy.c` → n/a            | `../arm/zcopy.c` → n/a           | `../arm/zcopy.c` → n/a           | `copy.S` → n/a      | `zcopy.S` (missing) → n/a      |
| NEOVERSEN1    | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| NEOVERSEN2    | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| NEOVERSEV1    | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| NEOVERSEV2    | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| THUNDERX      | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| THUNDERX2T99  | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| THUNDERX3T110 | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| TSV110        | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → asm                   | `copy.S` → portable | `zcopy.S` (missing) → portable |
| VORTEX        | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |
| VORTEXM4      | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy_thunderx2t99.c` +asm → vec | `copy.S` → portable | `zcopy.S` (missing) → portable |

## arm

| core      | scopy                      | dcopy                      | ccopy                       | zcopy                       | qcopy                         | xcopy                          |
| --------- | -------------------------- | -------------------------- | --------------------------- | --------------------------- | ----------------------------- | ------------------------------ |
| ARMV5     | `../arm/copy.c` → portable | `../arm/copy.c` → portable | `../arm/zcopy.c` → portable | `../arm/zcopy.c` → portable | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| ARMV6     | `../arm/copy.c` → portable | `../arm/copy.c` → portable | `../arm/zcopy.c` → portable | `../arm/zcopy.c` → portable | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| ARMV7     | `../arm/copy.c` → portable | `../arm/copy.c` → portable | `../arm/zcopy.c` → portable | `../arm/zcopy.c` → portable | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| CORTEXA15 | `../arm/copy.c` → portable | `../arm/copy.c` → portable | `../arm/zcopy.c` → portable | `../arm/zcopy.c` → portable | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| CORTEXA9  | `../arm/copy.c` → portable | `../arm/copy.c` → portable | `../arm/zcopy.c` → portable | `../arm/zcopy.c` → portable | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |

## power

| core      | scopy                                    | dcopy                                    | ccopy                                     | zcopy                                     | qcopy               | xcopy                |
| --------- | ---------------------------------------- | ---------------------------------------- | ----------------------------------------- | ----------------------------------------- | ------------------- | -------------------- |
| CELL      | `copy.S` → asm                           | `copy.S` → asm                           | `zcopy.S` → asm                           | `zcopy.S` → asm                           | `copy.S` → portable | `zcopy.S` → portable |
| POWER10   | `scopy_power10.c` → portable             | `dcopy_power10.c` → portable             | `ccopy_power10.c` → portable              | `zcopy_power10.c` → portable              | `copy.S` → portable | `zcopy.S` → portable |
| POWER3    | `copy.S` → asm                           | `copy.S` → asm                           | `zcopy.S` → asm                           | `zcopy.S` → asm                           | `copy.S` → portable | `zcopy.S` → portable |
| POWER4    | `copy.S` → asm                           | `copy.S` → asm                           | `zcopy.S` → asm                           | `zcopy.S` → asm                           | `copy.S` → portable | `zcopy.S` → portable |
| POWER5    | `copy.S` → asm                           | `copy.S` → asm                           | `zcopy.S` → asm                           | `zcopy.S` → asm                           | `copy.S` → portable | `zcopy.S` → portable |
| POWER6    | `copy.S` → asm                           | `copy.S` → asm                           | `zcopy.S` → asm                           | `zcopy.S` → asm                           | `copy.S` → portable | `zcopy.S` → portable |
| POWER8    | `scopy.c` → portable                     | `dcopy.c` → portable                     | `ccopy.c` → portable                      | `zcopy.c` → portable                      | `copy.S` → portable | `zcopy.S` → portable |
| POWER9    | `scopy.c` → portable                     | `dcopy.c` → portable                     | `ccopy.c` → portable                      | `zcopy.c` → portable                      | `copy.S` → portable | `zcopy.S` → portable |
| PPC440    | `copy.S` → asm                           | `copy.S` → asm                           | `zcopy.S` → asm                           | `zcopy.S` → asm                           | `copy.S` → portable | `zcopy.S` → portable |
| PPC440FP2 | `copy_hummer.S` (unsupported) → portable | `copy_hummer.S` (unsupported) → portable | `zcopy_hummer.S` (unsupported) → portable | `zcopy_hummer.S` (unsupported) → portable | `copy.S` → portable | `zcopy.S` → portable |
| PPC970    | `copy.S` → asm                           | `copy.S` → asm                           | `zcopy.S` → asm                           | `zcopy.S` → asm                           | `copy.S` → portable | `zcopy.S` → portable |
| PPCG4     | `copy.S` → asm                           | `copy.S` → asm                           | `zcopy.S` → asm                           | `zcopy.S` → asm                           | `copy.S` → portable | `zcopy.S` → portable |

## mips64

| core           | scopy                                                               | dcopy                                                               | ccopy                                                                | zcopy                                                                | qcopy               | xcopy                |
| -------------- | ------------------------------------------------------------------- | ------------------------------------------------------------------- | -------------------------------------------------------------------- | -------------------------------------------------------------------- | ------------------- | -------------------- |
| generic        | `../arm/copy.c` → n/a                                               | `../arm/copy.c` → n/a                                               | `../arm/zcopy.c` → n/a                                               | `../arm/zcopy.c` → n/a                                               | `copy.S` → n/a      | `zcopy.S` → n/a      |
| I6400          | `../mips/scopy_msa.c` +intrinsics \| `../arm/copy.c` → **portable** | `../mips/dcopy_msa.c` +intrinsics \| `../arm/copy.c` → **portable** | `../mips/ccopy_msa.c` +intrinsics \| `../arm/zcopy.c` → **portable** | `../mips/zcopy_msa.c` +intrinsics \| `../arm/zcopy.c` → **portable** | `copy.S` → portable | `zcopy.S` → portable |
| I6500          | `../mips/scopy_msa.c` +intrinsics \| `../arm/copy.c` → **portable** | `../mips/dcopy_msa.c` +intrinsics \| `../arm/copy.c` → **portable** | `../mips/ccopy_msa.c` +intrinsics \| `../arm/zcopy.c` → **portable** | `../mips/zcopy_msa.c` +intrinsics \| `../arm/zcopy.c` → **portable** | `copy.S` → portable | `zcopy.S` → portable |
| LOONGSON3R3    | `copy.S` → asm                                                      | `copy.S` → asm                                                      | `zcopy.S` → asm                                                      | `zcopy.S` → asm                                                      | `copy.S` → portable | `zcopy.S` → portable |
| LOONGSON3R4    | `../mips/scopy_msa.c` +intrinsics → **portable**                    | `../mips/dcopy_msa.c` +intrinsics → **portable**                    | `../mips/ccopy_msa.c` +intrinsics → **portable**                     | `../mips/zcopy_msa.c` +intrinsics → **portable**                     | `copy.S` → portable | `zcopy.S` → portable |
| MIPS64_GENERIC | `../arm/copy.c` → portable                                          | `../arm/copy.c` → portable                                          | `../arm/zcopy.c` → portable                                          | `../arm/zcopy.c` → portable                                          | `copy.S` → portable | `zcopy.S` → portable |
| P6600          | `../mips/scopy_msa.c` +intrinsics \| `../arm/copy.c` → **portable** | `../mips/dcopy_msa.c` +intrinsics \| `../arm/copy.c` → **portable** | `../mips/ccopy_msa.c` +intrinsics \| `../arm/zcopy.c` → **portable** | `../mips/zcopy_msa.c` +intrinsics \| `../arm/zcopy.c` → **portable** | `copy.S` → portable | `zcopy.S` → portable |

## mips

| core      | scopy                                                                    | dcopy                                                                    | ccopy                                                                     | zcopy                                                                     | qcopy                         | xcopy                          |
| --------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------ | ------------------------------------------------------------------------- | ------------------------------------------------------------------------- | ----------------------------- | ------------------------------ |
| generic   | `../arm/copy.c` → n/a                                                    | `../arm/copy.c` → n/a                                                    | `../arm/zcopy.c` → n/a                                                    | `../arm/zcopy.c` → n/a                                                    | `copy.S` (missing) → n/a      | `zcopy.S` (missing) → n/a      |
| MIPS1004K | `../mips/scopy_msa.c` +intrinsics (no msa) \| `../arm/copy.c` → portable | `../mips/dcopy_msa.c` +intrinsics (no msa) \| `../arm/copy.c` → portable | `../mips/ccopy_msa.c` +intrinsics (no msa) \| `../arm/zcopy.c` → portable | `../mips/zcopy_msa.c` +intrinsics (no msa) \| `../arm/zcopy.c` → portable | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| MIPS24K   | `../mips/scopy_msa.c` +intrinsics (no msa) \| `../arm/copy.c` → portable | `../mips/dcopy_msa.c` +intrinsics (no msa) \| `../arm/copy.c` → portable | `../mips/ccopy_msa.c` +intrinsics (no msa) \| `../arm/zcopy.c` → portable | `../mips/zcopy_msa.c` +intrinsics (no msa) \| `../arm/zcopy.c` → portable | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| P5600     | `../mips/scopy_msa.c` +intrinsics \| `../arm/copy.c` → **portable**      | `../mips/dcopy_msa.c` +intrinsics \| `../arm/copy.c` → **portable**      | `../mips/ccopy_msa.c` +intrinsics \| `../arm/zcopy.c` → **portable**      | `../mips/zcopy_msa.c` +intrinsics \| `../arm/zcopy.c` → **portable**      | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |

## riscv64

| core            | scopy                                      | dcopy                                      | ccopy                                       | zcopy                                       | qcopy                         | xcopy                          |
| --------------- | ------------------------------------------ | ------------------------------------------ | ------------------------------------------- | ------------------------------------------- | ----------------------------- | ------------------------------ |
| C910V           | `copy_vector.c` +intrinsics → **portable** | `copy_vector.c` +intrinsics → **portable** | `zcopy_vector.c` +intrinsics → **portable** | `zcopy_vector.c` +intrinsics → **portable** | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| RISCV64_GENERIC | `../riscv64/copy.c` → portable             | `../riscv64/copy.c` → portable             | `../riscv64/zcopy.c` → portable             | `../riscv64/zcopy.c` → portable             | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| RISCV64_ZVL128B | `copy_rvv.c` +intrinsics → vec             | `copy_rvv.c` +intrinsics → vec             | `zcopy_rvv.c` +intrinsics → vec             | `zcopy_rvv.c` +intrinsics → vec             | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| RISCV64_ZVL256B | `copy_vector.c` +intrinsics → vec          | `copy_vector.c` +intrinsics → vec          | `zcopy_vector.c` +intrinsics → vec          | `zcopy_vector.c` +intrinsics → vec          | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| U74             | `../riscv64/copy.c` → portable             | `../riscv64/copy.c` → portable             | `../riscv64/zcopy.c` → portable             | `../riscv64/zcopy.c` → portable             | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| x280            | `copy_rvv.c` +intrinsics → vec             | `copy_rvv.c` +intrinsics → vec             | `zcopy_rvv.c` +intrinsics → vec             | `zcopy_rvv.c` +intrinsics → vec             | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |

## loongarch64

| core         | scopy                 | dcopy                 | ccopy                  | zcopy                  | qcopy               | xcopy                |
| ------------ | --------------------- | --------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| generic      | `../arm/copy.c` → n/a | `../arm/copy.c` → n/a | `../arm/zcopy.c` → n/a | `../arm/zcopy.c` → n/a | `copy.S` → n/a      | `zcopy.S` → n/a      |
| LA264        | `copy_lsx.S` → asm    | `copy_lsx.S` → asm    | `ccopy_lsx.S` → asm    | `ccopy_lsx.S` → asm    | `copy.S` → portable | `zcopy.S` → portable |
| LA464        | `copy_lasx.S` → asm   | `copy_lasx.S` → asm   | `ccopy_lasx.S` → asm   | `ccopy_lasx.S` → asm   | `copy.S` → portable | `zcopy.S` → portable |
| LA64_GENERIC | `copy.S` → asm        | `copy.S` → asm        | `zcopy.S` → asm        | `zcopy.S` → asm        | `copy.S` → portable | `zcopy.S` → portable |

## zarch

| core          | scopy                         | dcopy                         | ccopy                         | zcopy                         | qcopy                         | xcopy                          |
| ------------- | ----------------------------- | ----------------------------- | ----------------------------- | ----------------------------- | ----------------------------- | ------------------------------ |
| Z13           | `../arm/copy.c` → portable    | `dcopy.c` +asm → **portable** | `../arm/zcopy.c` → portable   | `zcopy.c` +asm → **portable** | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| Z14           | `scopy.c` +asm → **portable** | `dcopy.c` +asm → **portable** | `ccopy.c` +asm → **portable** | `zcopy.c` +asm → **portable** | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |
| ZARCH_GENERIC | `../arm/copy.c` → portable    | `../arm/copy.c` → portable    | `../arm/zcopy.c` → portable   | `../arm/zcopy.c` → portable   | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |

## sparc

| core    | scopy          | dcopy          | ccopy           | zcopy           | qcopy               | xcopy                |
| ------- | -------------- | -------------- | --------------- | --------------- | ------------------- | -------------------- |
| sparc   | `copy.S` → asm | `copy.S` → asm | `zcopy.S` → asm | `zcopy.S` → asm | `copy.S` → portable | `zcopy.S` → portable |
| sparcv7 | `copy.S` → asm | `copy.S` → asm | `zcopy.S` → asm | `zcopy.S` → asm | `copy.S` → portable | `zcopy.S` → portable |

## alpha

rstd has no target here.

| core  | scopy          | dcopy          | ccopy          | zcopy          | qcopy          | xcopy                     |
| ----- | -------------- | -------------- | -------------- | -------------- | -------------- | ------------------------- |
| (all) | `copy.S` → n/a | `copy.S` → n/a | `copy.S` → n/a | `copy.S` → n/a | `copy.S` → n/a | `zcopy.S` (missing) → n/a |

## ia64

rstd has no target here.

| core  | scopy          | dcopy          | ccopy           | zcopy           | qcopy           | xcopy           |
| ----- | -------------- | -------------- | --------------- | --------------- | --------------- | --------------- |
| (all) | `copy.S` → n/a | `copy.S` → n/a | `zcopy.S` → n/a | `zcopy.S` → n/a | `qcopy.S` → n/a | `xcopy.S` → n/a |

## wasm

| core            | scopy                          | dcopy                          | ccopy                           | zcopy                           | qcopy                         | xcopy                          |
| --------------- | ------------------------------ | ------------------------------ | ------------------------------- | ------------------------------- | ----------------------------- | ------------------------------ |
| WASM128_GENERIC | `../riscv64/copy.c` → portable | `../riscv64/copy.c` → portable | `../riscv64/zcopy.c` → portable | `../riscv64/zcopy.c` → portable | `copy.S` (missing) → portable | `zcopy.S` (missing) → portable |

## Gaps

The roles a core runs portable where upstream is tuned. By architecture: mips64 16, mips 4, riscv64 4, zarch 6.

| architecture | core        | roles                      |
| ------------ | ----------- | -------------------------- |
| mips64       | I6400       | scopy, dcopy, ccopy, zcopy |
| mips64       | I6500       | scopy, dcopy, ccopy, zcopy |
| mips64       | LOONGSON3R4 | scopy, dcopy, ccopy, zcopy |
| mips64       | P6600       | scopy, dcopy, ccopy, zcopy |
| mips         | P5600       | scopy, dcopy, ccopy, zcopy |
| riscv64      | C910V       | scopy, dcopy, ccopy, zcopy |
| zarch        | Z13         | dcopy, zcopy               |
| zarch        | Z14         | scopy, dcopy, ccopy, zcopy |

## Totals

(core, role) pairs by what rstd serves: `asm` 292, `portable` 326, `n/a` 48, `vec` 72. 30 gaps.
