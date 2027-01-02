# `axpy` kernel coverage

Surveyed from OpenBLAS `kernel/` (`v0.3.34-794-gdbf2c24c9`) and the rstd kernel indexes by `tools/blas_asm` (retired: [#618](https://github.com/randyos-org/rstd/issues/618)); maintained by hand. How to read it: [`coverage.md`](../../coverage.md).

## x86_64

| core           | saxpy                         | daxpy                         | caxpy/caxpyc           | zaxpy/zaxpyc           | qaxpy               | xaxpy/xaxpyc         |
| -------------- | ----------------------------- | ----------------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| ATOM           | `axpy_sse.S` → asm            | `axpy_atom.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_atom.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| BARCELONA      | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| BOBCAT         | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| BULLDOZER      | `axpy_sse.S` → asm            | `daxpy.c` +asm → C+asm        | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| COOPERLAKE     | `saxpy.c` +intrinsics → C+vec | `daxpy.c` +intrinsics → C+vec | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| CORE2          | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| DUNNINGTON     | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| EXCAVATOR      | `saxpy.c` +asm → C+asm        | `daxpy.c` +asm → C+asm        | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| generic        | `../arm/axpy.c` → n/a         | `../arm/axpy.c` → n/a         | `../arm/zaxpy.c` → n/a | `../arm/zaxpy.c` → n/a | `axpy.S` → n/a      | `zaxpy.S` → n/a      |
| HASWELL        | `saxpy.c` +asm → C+asm        | `daxpy.c` +asm → C+asm        | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| NANO           | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| NEHALEM        | `saxpy.c` +asm → C+asm        | `daxpy.c` +asm → C+asm        | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| OPTERON        | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| OPTERON_SSE3   | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| PENRYN         | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| PILEDRIVER     | `saxpy.c` +asm → C+asm        | `daxpy.c` +asm → C+asm        | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| PRESCOTT       | `axpy_sse.S` → asm            | `axpy_sse2.S` → asm           | `zaxpy_sse.S` → asm    | `zaxpy_sse2.S` → asm   | `axpy.S` → portable | `zaxpy.S` → portable |
| SANDYBRIDGE    | `saxpy.c` +asm → C+asm        | `daxpy.c` +asm → C+asm        | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| SAPPHIRERAPIDS | `saxpy.c` +intrinsics → C+vec | `daxpy.c` +intrinsics → C+vec | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| SKYLAKEX       | `saxpy.c` +intrinsics → C+vec | `daxpy.c` +intrinsics → C+vec | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| STEAMROLLER    | `saxpy.c` +asm → C+asm        | `daxpy.c` +asm → C+asm        | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |
| ZEN            | `saxpy.c` +asm → C+asm        | `daxpy.c` +asm → C+asm        | `caxpy.c` +asm → C+asm | `zaxpy.c` +asm → C+asm | `axpy.S` → portable | `zaxpy.S` → portable |

## x86

| core         | saxpy                 | daxpy                 | caxpy/caxpyc           | zaxpy/zaxpyc           | qaxpy                | xaxpy/xaxpyc         |
| ------------ | --------------------- | --------------------- | ---------------------- | ---------------------- | -------------------- | -------------------- |
| ATHLON       | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| ATOM         | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| BANIAS       | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| BARCELONA    | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| BOBCAT       | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| BULLDOZER    | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| COPPERMINE   | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| CORE2        | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| DUNNINGTON   | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| generic      | `../arm/axpy.c` → n/a | `../arm/axpy.c` → n/a | `../arm/zaxpy.c` → n/a | `../arm/zaxpy.c` → n/a | `qaxpy.S` → n/a      | `xaxpy.S` → n/a      |
| HASWELL      | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| KATMAI       | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| NANO         | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| NEHALEM      | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| NORTHWOOD    | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| OPTERON      | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| OPTERON_SSE3 | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| P5           | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| P6           | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| PENRYN       | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| PILEDRIVER   | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| PRESCOTT     | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| SANDYBRIDGE  | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| VIAC3        | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| YONAH        | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |
| ZEN          | `axpy.S` → asm        | `axpy.S` → asm        | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `qaxpy.S` → portable | `xaxpy.S` → portable |

## arm64

| core          | saxpy                            | daxpy                            | caxpy/caxpyc           | zaxpy/zaxpyc           | qaxpy               | xaxpy/xaxpyc         |
| ------------- | -------------------------------- | -------------------------------- | ---------------------- | ---------------------- | ------------------- | -------------------- |
| A64FX         | `axpy_sve.c` +intrinsics → C+asm | `axpy_sve.c` +intrinsics → C+asm | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| AMPERE1       | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| ARMV8         | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| ARMV8SVE      | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| ARMV9SME      | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXA510    | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXA53     | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXA55     | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXA57     | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXA710    | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXA72     | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXA73     | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXA76     | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXX1      | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| CORTEXX2      | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| EMAG8180      | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| FALKOR        | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| FT2000        | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| generic       | `../arm/axpy.c` → n/a            | `../arm/axpy.c` → n/a            | `../arm/zaxpy.c` → n/a | `../arm/zaxpy.c` → n/a | `axpy.S` → n/a      | `zaxpy.S` → n/a      |
| NEOVERSEN1    | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| NEOVERSEN2    | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| NEOVERSEV1    | `axpy_sve.c` +intrinsics → C+asm | `axpy_sve.c` +intrinsics → C+asm | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| NEOVERSEV2    | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| THUNDERX      | `axpy.S` → asm                   | `daxpy_thunderx.c` +asm → C      | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| THUNDERX2T99  | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| THUNDERX3T110 | `axpy.S` → asm                   | `daxpy_thunderx2t99.S` → asm     | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| TSV110        | `axpy.S` → asm                   | `axpy.S` → asm                   | `zaxpy.S` → asm        | `zaxpy.S` → asm        | `axpy.S` → portable | `zaxpy.S` → portable |
| VORTEX        | `axpy.S` → vec                   | `daxpy_thunderx2t99.S` → vec     | `zaxpy.S` → vec        | `zaxpy.S` → vec        | `axpy.S` → portable | `zaxpy.S` → portable |
| VORTEXM4      | `axpy.S` → vec                   | `daxpy_thunderx2t99.S` → vec     | `zaxpy.S` → vec        | `zaxpy.S` → vec        | `axpy.S` → portable | `zaxpy.S` → portable |

## arm

| core      | saxpy                      | daxpy                      | caxpy/caxpyc                | zaxpy/zaxpyc                | qaxpy                         | xaxpy/xaxpyc                   |
| --------- | -------------------------- | -------------------------- | --------------------------- | --------------------------- | ----------------------------- | ------------------------------ |
| ARMV5     | `../arm/axpy.c` → portable | `../arm/axpy.c` → portable | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| ARMV6     | `axpy_vfp.S` → asm         | `axpy_vfp.S` → asm         | `axpy_vfp.S` → asm          | `axpy_vfp.S` → asm          | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| ARMV7     | `axpy_vfp.S` → asm         | `axpy_vfp.S` → asm         | `axpy_vfp.S` → asm          | `axpy_vfp.S` → asm          | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| CORTEXA15 | `axpy_vfp.S` → asm         | `axpy_vfp.S` → asm         | `axpy_vfp.S` → asm          | `axpy_vfp.S` → asm          | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| CORTEXA9  | `axpy_vfp.S` → asm         | `axpy_vfp.S` → asm         | `axpy_vfp.S` → asm          | `axpy_vfp.S` → asm          | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |

## power

| core      | saxpy                                    | daxpy                                    | caxpy/caxpyc                                                                       | zaxpy/zaxpyc                                        | qaxpy               | xaxpy/xaxpyc         |
| --------- | ---------------------------------------- | ---------------------------------------- | ---------------------------------------------------------------------------------- | --------------------------------------------------- | ------------------- | -------------------- |
| CELL      | `axpy.S` → asm                           | `axpy.S` → asm                           | `zaxpy.S` → asm                                                                    | `zaxpy.S` → asm                                     | `axpy.S` → portable | `zaxpy.S` → portable |
| POWER10   | `saxpy_power10.c` → C+asm                | `daxpy_power10.c` → C+asm                | `caxpy_power10.c` → C+asm                                                          | `zaxpy_power10.c` → C+asm                           | `axpy.S` → portable | `zaxpy.S` → portable |
| POWER3    | `axpy.S` → asm                           | `axpy.S` → asm                           | `zaxpy.S` → asm                                                                    | `zaxpy.S` → asm                                     | `axpy.S` → portable | `zaxpy.S` → portable |
| POWER4    | `axpy.S` → asm                           | `axpy.S` → asm                           | `zaxpy.S` → asm                                                                    | `zaxpy.S` → asm                                     | `axpy.S` → portable | `zaxpy.S` → portable |
| POWER5    | `axpy.S` → asm                           | `axpy.S` → asm                           | `zaxpy.S` → asm                                                                    | `zaxpy.S` → asm                                     | `axpy.S` → portable | `zaxpy.S` → portable |
| POWER6    | `axpy.S` → asm                           | `axpy.S` → asm                           | `zaxpy.S` → asm                                                                    | `zaxpy.S` → asm                                     | `axpy.S` → portable | `zaxpy.S` → portable |
| POWER8    | `saxpy.c` +intrinsics → C+vec            | `daxpy.c` → C+asm                        | `zaxpy.S` \| `caxpy_power8.S` \| `caxpy.c` +intrinsics → C+vec                     | `zaxpy.c` → C+asm                                   | `axpy.S` → portable | `zaxpy.S` → portable |
| POWER9    | `saxpy.c` +intrinsics → C+vec            | `daxpy.c` → C+asm                        | `zaxpy.S` \| `caxpy_power8.S` \| `caxpy.c` +intrinsics \| `caxpy_power9.S` → C+vec | `zaxpy.c` → C+asm                                   | `axpy.S` → portable | `zaxpy.S` → portable |
| PPC440    | `axpy_ppc440.S` → asm                    | `axpy_ppc440.S` → asm                    | `zaxpy_ppc440.S` \| `../arm/zaxpy.c` → **portable**                                | `zaxpy_ppc440.S` \| `../arm/zaxpy.c` → **portable** | `axpy.S` → portable | `zaxpy.S` → portable |
| PPC440FP2 | `axpy_hummer.S` (unsupported) → portable | `axpy_hummer.S` (unsupported) → portable | `zaxpy_hummer.S` (unsupported) → portable                                          | `zaxpy_hummer.S` (unsupported) → portable           | `axpy.S` → portable | `zaxpy.S` → portable |
| PPC970    | `axpy.S` → asm                           | `axpy.S` → asm                           | `zaxpy.S` → asm                                                                    | `zaxpy.S` → asm                                     | `axpy.S` → portable | `zaxpy.S` → portable |
| PPCG4     | `axpy_ppc440.S` → asm                    | `axpy_ppc440.S` → asm                    | `zaxpy_ppc440.S` \| `../arm/zaxpy.c` → **portable**                                | `zaxpy_ppc440.S` \| `../arm/zaxpy.c` → **portable** | `axpy.S` → portable | `zaxpy.S` → portable |

## mips64

| core           | saxpy                                                            | daxpy                                                                  | caxpy/caxpyc                | zaxpy/zaxpyc                | qaxpy               | xaxpy/xaxpyc         |
| -------------- | ---------------------------------------------------------------- | ---------------------------------------------------------------------- | --------------------------- | --------------------------- | ------------------- | -------------------- |
| generic        | `../arm/axpy.c` → n/a                                            | `../arm/axpy.c` → n/a                                                  | `../arm/zaxpy.c` → n/a      | `../arm/zaxpy.c` → n/a      | `axpy.S` → n/a      | `zaxpy.S` → n/a      |
| I6400          | `../mips/saxpy_msa.c` +intrinsics \| `../arm/axpy.c` → C+vec     | `../mips/daxpy_msa.c` +intrinsics \| `../arm/axpy.c` → C+vec           | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` → portable | `zaxpy.S` → portable |
| I6500          | `../mips/saxpy_msa.c` +intrinsics \| `../arm/axpy.c` → C+vec     | `../mips/daxpy_msa.c` +intrinsics \| `../arm/axpy.c` → C+vec           | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` → portable | `zaxpy.S` → portable |
| LOONGSON3R3    | `axpy_loongson3a.S` → asm                                        | `daxpy_loongson3a_simd.S` → asm                                        | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` → portable | `zaxpy.S` → portable |
| LOONGSON3R4    | `../mips/saxpy_msa.c` +intrinsics \| `axpy_loongson3a.S` → C+vec | `../mips/daxpy_msa.c` +intrinsics \| `daxpy_loongson3a_simd.S` → C+vec | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` → portable | `zaxpy.S` → portable |
| MIPS64_GENERIC | `../arm/axpy.c` → portable                                       | `../arm/axpy.c` → portable                                             | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` → portable | `zaxpy.S` → portable |
| P6600          | `../mips/saxpy_msa.c` +intrinsics \| `../arm/axpy.c` → C+vec     | `../mips/daxpy_msa.c` +intrinsics \| `../arm/axpy.c` → C+vec           | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` → portable | `zaxpy.S` → portable |

## mips

| core      | saxpy                                                                    | daxpy                                                                    | caxpy/caxpyc                                                              | zaxpy/zaxpyc                                                              | qaxpy                         | xaxpy/xaxpyc                   |
| --------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------ | ------------------------------------------------------------------------- | ------------------------------------------------------------------------- | ----------------------------- | ------------------------------ |
| generic   | `../arm/axpy.c` → n/a                                                    | `../arm/axpy.c` → n/a                                                    | `../arm/zaxpy.c` → n/a                                                    | `../arm/zaxpy.c` → n/a                                                    | `axpy.S` (missing) → n/a      | `zaxpy.S` (missing) → n/a      |
| MIPS1004K | `../mips/saxpy_msa.c` +intrinsics (no msa) \| `../arm/axpy.c` → portable | `../mips/daxpy_msa.c` +intrinsics (no msa) \| `../arm/axpy.c` → portable | `../mips/caxpy_msa.c` +intrinsics (no msa) \| `../arm/zaxpy.c` → portable | `../mips/zaxpy_msa.c` +intrinsics (no msa) \| `../arm/zaxpy.c` → portable | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| MIPS24K   | `../mips/saxpy_msa.c` +intrinsics (no msa) \| `../arm/axpy.c` → portable | `../mips/daxpy_msa.c` +intrinsics (no msa) \| `../arm/axpy.c` → portable | `../mips/caxpy_msa.c` +intrinsics (no msa) \| `../arm/zaxpy.c` → portable | `../mips/zaxpy_msa.c` +intrinsics (no msa) \| `../arm/zaxpy.c` → portable | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| P5600     | `../mips/saxpy_msa.c` +intrinsics \| `../arm/axpy.c` → C+vec             | `../mips/daxpy_msa.c` +intrinsics \| `../arm/axpy.c` → C+vec             | `../mips/caxpy_msa.c` +intrinsics \| `../arm/zaxpy.c` → C+vec             | `../mips/zaxpy_msa.c` +intrinsics \| `../arm/zaxpy.c` → C+vec             | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |

## riscv64

| core            | saxpy                                      | daxpy                                      | caxpy/caxpyc                                | zaxpy/zaxpyc                                | qaxpy                         | xaxpy/xaxpyc                   |
| --------------- | ------------------------------------------ | ------------------------------------------ | ------------------------------------------- | ------------------------------------------- | ----------------------------- | ------------------------------ |
| C910V           | `axpy_vector.c` +intrinsics → **portable** | `axpy_vector.c` +intrinsics → **portable** | `zaxpy_vector.c` +intrinsics → **portable** | `zaxpy_vector.c` +intrinsics → **portable** | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| RISCV64_GENERIC | `../riscv64/axpy.c` → portable             | `../riscv64/axpy.c` → portable             | `../riscv64/zaxpy.c` → portable             | `../riscv64/zaxpy.c` → portable             | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| RISCV64_ZVL128B | `axpy_rvv.c` +intrinsics → C+asm           | `axpy_rvv.c` +intrinsics → C+asm           | `zaxpy_rvv.c` +intrinsics → C+asm           | `zaxpy_rvv.c` +intrinsics → C+asm           | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| RISCV64_ZVL256B | `axpy_vector.c` +intrinsics → vec          | `axpy_vector.c` +intrinsics → vec          | `zaxpy_vector.c` +intrinsics → vec          | `zaxpy_vector.c` +intrinsics → vec          | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| U74             | `../riscv64/axpy.c` → portable             | `../riscv64/axpy.c` → portable             | `../riscv64/zaxpy.c` → portable             | `../riscv64/zaxpy.c` → portable             | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| x280            | `axpy_rvv.c` +intrinsics → C+asm           | `axpy_rvv.c` +intrinsics → C+asm           | `zaxpy_rvv.c` +intrinsics → C+asm           | `zaxpy_rvv.c` +intrinsics → C+asm           | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |

## loongarch64

| core         | saxpy                      | daxpy                      | caxpy/caxpyc                | zaxpy/zaxpyc                | qaxpy                         | xaxpy/xaxpyc                   |
| ------------ | -------------------------- | -------------------------- | --------------------------- | --------------------------- | ----------------------------- | ------------------------------ |
| generic      | `../arm/axpy.c` → n/a      | `../arm/axpy.c` → n/a      | `../arm/zaxpy.c` → n/a      | `../arm/zaxpy.c` → n/a      | `axpy.S` (missing) → n/a      | `zaxpy.S` (missing) → n/a      |
| LA264        | `axpy_lsx.S` → asm         | `axpy_lsx.S` → asm         | `caxpy_lsx.S` → asm         | `caxpy_lsx.S` → asm         | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| LA464        | `axpy_lasx.S` → asm        | `axpy_lasx.S` → asm        | `caxpy_lasx.S` → asm        | `caxpy_lasx.S` → asm        | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| LA64_GENERIC | `../arm/axpy.c` → portable | `../arm/axpy.c` → portable | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |

## zarch

| core          | saxpy                      | daxpy                      | caxpy/caxpyc                | zaxpy/zaxpyc                | qaxpy                         | xaxpy/xaxpyc                   |
| ------------- | -------------------------- | -------------------------- | --------------------------- | --------------------------- | ----------------------------- | ------------------------------ |
| Z13           | `../arm/axpy.c` → portable | `daxpy.c` +asm → C+asm     | `../arm/zaxpy.c` → portable | `zaxpy.c` +asm → C+asm      | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| Z14           | `saxpy.c` +asm → C+asm     | `daxpy.c` +asm → C+asm     | `caxpy.c` +asm → C+asm      | `zaxpy.c` +asm → C+asm      | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |
| ZARCH_GENERIC | `../arm/axpy.c` → portable | `../arm/axpy.c` → portable | `../arm/zaxpy.c` → portable | `../arm/zaxpy.c` → portable | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |

## sparc

| core    | saxpy          | daxpy          | caxpy/caxpyc    | zaxpy/zaxpyc    | qaxpy               | xaxpy/xaxpyc         |
| ------- | -------------- | -------------- | --------------- | --------------- | ------------------- | -------------------- |
| sparc   | `axpy.S` → asm | `axpy.S` → asm | `zaxpy.S` → asm | `zaxpy.S` → asm | `axpy.S` → portable | `zaxpy.S` → portable |
| sparcv7 | `axpy.S` → asm | `axpy.S` → asm | `zaxpy.S` → asm | `zaxpy.S` → asm | `axpy.S` → portable | `zaxpy.S` → portable |

## alpha

rstd has no target here.

| core  | saxpy          | daxpy          | caxpy/caxpyc    | zaxpy/zaxpyc    | qaxpy          | xaxpy/xaxpyc    |
| ----- | -------------- | -------------- | --------------- | --------------- | -------------- | --------------- |
| (all) | `axpy.S` → n/a | `axpy.S` → n/a | `zaxpy.S` → n/a | `zaxpy.S` → n/a | `axpy.S` → n/a | `zaxpy.S` → n/a |

## ia64

rstd has no target here.

| core  | saxpy           | daxpy           | caxpy/caxpyc    | zaxpy/zaxpyc    | qaxpy           | xaxpy/xaxpyc    |
| ----- | --------------- | --------------- | --------------- | --------------- | --------------- | --------------- |
| (all) | `saxpy.S` → n/a | `daxpy.S` → n/a | `caxpy.S` → n/a | `zaxpy.S` → n/a | `qaxpy.S` → n/a | `zaxpy.S` → n/a |

## wasm

| core            | saxpy                        | daxpy                        | caxpy/caxpyc                    | zaxpy/zaxpyc                    | qaxpy                         | xaxpy/xaxpyc                   |
| --------------- | ---------------------------- | ---------------------------- | ------------------------------- | ------------------------------- | ----------------------------- | ------------------------------ |
| WASM128_GENERIC | `axpy.c` +intrinsics → C+vec | `axpy.c` +intrinsics → C+vec | `../riscv64/zaxpy.c` → portable | `../riscv64/zaxpy.c` → portable | `axpy.S` (missing) → portable | `zaxpy.S` (missing) → portable |

## Gaps

The roles a core runs portable where upstream is tuned. By architecture: power 8, riscv64 6.

| architecture | core   | roles                                      |
| ------------ | ------ | ------------------------------------------ |
| power        | PPC440 | caxpy, caxpyc, zaxpy, zaxpyc               |
| power        | PPCG4  | caxpy, caxpyc, zaxpy, zaxpyc               |
| riscv64      | C910V  | saxpy, daxpy, caxpy, caxpyc, zaxpy, zaxpyc |

## Totals

(core, role) pairs by what rstd serves: `asm` 456, `portable` 440, `C+asm` 92, `C+vec` 28, `n/a` 72, `C` 1, `vec` 18. 14 gaps.
