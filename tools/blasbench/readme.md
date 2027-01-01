# blasbench

Races rstd's BLAS and LAPACK against other libraries, and its kernels against OpenBLAS's own (arm64's assembly, x86_64's level 1). `blas_bench.zig` is the bench (`kernels/__root__.zig`, `libs/__root__.zig`, `ext/__root__.zig` and `l3thread.zig` hold the sections), `bench.zig` the timing loop, `merge.zig` the merge of repeated runs, `flyoff.sh` the timed reruns, `nix/` the Eigen shim. Results: [`results-flyoff.md`](results/results-flyoff.md) (every OS and CPU at hand), [`results-m6.md`](results/results-m6.md) and [`results-m6-libraries.md`](results/results-m6-libraries.md) (the M6), [`results-sum.md`](results/results-sum.md) (`sum`'s kernels on Zen 3 and the M6, T192).

## Sections

- `probe`, `l1`, `l2`, `l3`: arm64 kernels in their vtable slots' ABI (`l3` needs `-Dopenblas`).
- `l1` on x86_64 (unnamed only with `-Dopenblas`): the selected core's level-1 kernels (`core`) against OpenBLAS's own for HASWELL or ZEN (`asm`), its `.c` microkernels and `.S` as `kernel/x86_64/KERNEL.<core>` picks them, compiled from the `-Dopenblas` checkout (`obx86.zig`; T173); without it, or on another core, `asm` is `none`.
- `kern3` (only when named, any host): the selected core's gemm kernel alone, on a `P` by 64 block of depth `Q` its own copies packed, against rstd's whole `gemm` at n = 128 to 1024 on one worker, every type: how much of the kernel's rate the driver keeps (T21).
- `l3thread` (only when named, any host): rstd's public `gemm` at n = 256 to 2000, `f64` and `f32`, serial and at 2, 4, 8 and 16 workers (`l3thread.zig`), medians in GFLOPS: how level 3 scales with workers ([`threading.md`](../../src/math/kernels/blas/threading.md)).
- `sparse` (only when named, any host): CSC `A x` and `Aᵀ y` against dense `gemv` on the same `f64` matrix, one worker, over fill (1% to 60%), size (100 to 3000; 10 000 with `--max-n=10000`, whose dense matrix is 800 MB) and pattern (random, banded): the crossover for a dense-or-sparse switch; and `Aᵀ y` in four sums, with scalar loads and, on x86_64 with AVX2, `vgatherdpd`, checked equal: whether a gather pays (`sparse_bench.zig`, `sparse_gather.zig`, T151).
- `matcopy` (only when named, any host): the real out-of-place copy of an n by n matrix, `f32` and `f64`, n = 64 to 4096, `alpha` 1 and 1.5: transposed, the plain loops against the tiled kernel in one call (`ext/transpose.zig`) and the public `omatcopy` on rstd's `Io` (`--threads`), which bands it from `65536 * 4` elements; not transposed, the kernel in one call against the public `omatcopy` (`matcopy_bench.zig`, T185).
- `potrf` (only when named, any host): rstd's own upper `potrf` with Accelerate's routing off, every type at n = 32 to 1024 (`potrf_bench.zig`): `potf2`, `potrf` on one worker and on `--threads`' workers, and the workers' gain; what `team_grain` (`src/math/kernels/lapack/interface.zig`) was measured with ([`threading.md`](../../src/math/kernels/blas/threading.md), LAPACK).
- `inline` (only when named, any host): `rstd.math.linalg`'s inline `@Vector` forms (`vector.dot` and `length`, `matrix.any_size`'s `mul` by a vector and by a matrix, `det` and `solve`) against the BLAS and LAPACK calls past the inline limit (`dot`, `nrm2`, `gemv`, `gemm`, `getrf`, `gesv`), at sizes 4 to 16, `f32` and `f64`, one worker: where the inline limit belongs: it moved from 8 to 12 on these results (`inline_bench.zig`, M4).
- `compensated` (only when named, any host): `sum`, `asum` and `dot` in each `blas.Summation` (plain, compensated, fast) and, when loaded, OpenBLAS's `cblas_*` routine, `f32`, `f64` and `c32`, n = 100 to 10^7, on rstd's `Io` (`--threads`): the price of each mode, for choosing the defaults (`compensated_bench.zig`, T138, T198).
- `calls` (only when named, any host): the fixed cost of a level-1 reduction's call, ns a call at n = 16 to 1000: the slot's kernel through `blas.kernel`, the public routine and, when loaded, OpenBLAS's `cblas_*` (`calls_bench.zig`, T210, [#594](https://github.com/randyos-org/rstd/issues/594)).
- `calls2` (only when named, any host): the cost of a small level-2 call, ns a call at n = 16 to 128: `ger` (`geru` complex) through its slot's kernel alone and the public routine, `gbmv` (kl = ku = 32) through the public routine, and, when loaded, OpenBLAS's and BLIS's Fortran-ABI routines (`calls2_bench.zig`, T370, [#1336](https://github.com/randyos-org/rstd/issues/1336)).
- `rotreals` (only when named, any host): complex `rot` by a real rotation through its own slot (`csrot_k`, `zdrot_k`) against the real slot (`srot_k`, `drot_k`) on the same `2n` reals, unit strides, `c32` and `c64`, n = 1000 to 10^6, one call each: whether the route to the real kernel from n = 4096 on x86_64 (OpenBLAS's `interface/zrot.c`, `blas1/rot_reals.zig`) pays on this core (`rot_reals_bench.zig`, T183).
- `accroute` (only when named, macOS): rstd's public routines with Accelerate's routing on and off (`blas.useAccelerate`) in one process, their batches in turn, ns a call and `routed/own`, the routed rate over rstd's own: level 1 `rotm`, `dsdot`, `sdsdot`, `axpby` (unit strides and 2), level 2's symmetric, Hermitian and triangular routines but `symv`, `trsv`, `gemv`, `gbmv`, `ger`, level 3's `syr2k`, `hemm`, `herk`, `her2k` to n = 1024; `--only` picks routines. What `apple_accel/speed.zig`'s slots past [#772](https://github.com/randyos-org/rstd/issues/772) were timed with (`accroute_bench.zig`, `accroute/`, T257).
- `l2thread` (only when named, any host): the level-2 routines `accroute` races, rstd's own kernels on one worker against `--threads`' workers in one process, batches in turn, at n = 32 to 2048: where a second worker starts to pay, against the thread rules' `serial_max` (`threading/rules.zig`); what haswell's level-2 thresholds were set by (`l2thread_bench.zig`, T265). Leaves Accelerate's routing off.
- `fft` (only when named, any host; vDSP on macOS): `fft.Plan` and `RealPlan` made with vDSP on against made with it off, one transform a call, batches in turn, at every length vDSP takes up to 2^20 (`f 2^k`, `f` in 1, 3, 5, 15), `f32` and `f64`, `vdsp/own` the vDSP plan's rate over rstd's own, `taken` whether a default plan takes vDSP. What `kernels.fft`'s routing to vDSP (`vdsp.faster`) was set by, per architecture (`fft_bench.zig`, N20, N155).
- `lib1`, `lib2`, `lib3`: rstd's public routines against the libraries through CBLAS (level 1, `gemv`, `gemm`), then the table-driven races through each library's Fortran-ABI routines: `ger`, `symv`, `trsv`, `gbmv`, `sbmv`, `spmv`, `tbmv`, `trmv` in `lib2` (complex `sbmv` and `spmv` race `hbmv` and `hpmv`); `gemm`, `symm`, `syrk`, `trmm`, `trsm` in `lib3`, and when `--only` names them, `trmm` and `trsm` on the panels of a blocked Householder back-transform (`trmm32n` to `trsm48c`, `ext/tripanel.zig`), `gemv` on the blocked bidiagonalization's skinny panels (`gemv1n` to `gemv32c`, `ext/skinny.zig`) and `gemm` on a blocked back-transform's panels (`gemm32ct` to `gemm64nn`, `ext/skinny_gemm.zig`).
- `lapack`: `potrf`, `getrf`, `getrs`, `gesv`, `trtri`, `potri`, `lauum` (`potri`'s second half, T263), `gesvd`, `gesdd`, `unmqr` and `unmlq` (`ormqr`, `ormlq` real; `gesdd`'s two back-transforms alone, `Q C` and `C Qᴴ` with n reflectors; T279), `gehrd` (T250), `geev` (right vectors), `geevN` (the values alone), `gees` and `hseqr` (T290; their eigenvalues' order may differ from a library's, so the agreement shows `!` though the residuals hold), `syevdN` (`syevd` with `jobz` `N`, the values alone; T186), `sytrd` (`hetrd` complex, on the lower triangle: `syevdN`'s reduction alone; T226), `sytrf`, `hetrf` (complex only), `sygst` (`hegst` complex), `gbtrf` (a random band, so rows are exchanged and rstd's `xGBTF2` parts from the libraries' blocked `xGBTRF` by rounding as n grows: the agreement may show `!` though the residuals hold; #1386), `tgsyl` (T255) and `trsyl` (#120); `syevd` with vectors (`heevd` complex; T251); `geqrf` (faer's QR, #120).
- `half` (only when named): bfloat16 `sbgemm` (NN, square, `C += A*B` in `f32`) and `sbdot` against each library's Fortran-ABI routines (`libs/half.zig`, #1436); OpenBLAS has them only when built with `BUILD_BFLOAT16`, as `tools/nix/blas.sh`'s `openblas512` does.

Adding a routine to `lib2`, `lib3` or `lapack` is adding an entry to `ext_l2`, `ext_l3` or `lapack_ops`: a struct naming its operands, FLOP count, Fortran-ABI call, rstd's call and a residual (the comment above `Level` in `ext/__root__.zig`). An entry written before rstd has the routine gates rstd's call on `@hasDecl`, so it joins the race when the routine lands.

Every contestant is checked once on fresh data before timing (its residual, in eps of the type relative to the size of its terms); rstd's output is hashed (`rstd bits`) and compared with each library's (`rstd-<lib>`). Rates are the best of several batches, the contestants' batches taken in turn; a contestant whose batches have run 5 s in all takes no more (`bench.max_batch_ns`), so a call that collapsed costs seconds, not hours ([#1123](https://github.com/randyos-org/rstd/issues/1123)).

## Options

The bench takes `--name=value` options, then section names; with none named every section but `kern3` and `l3thread` that the host and options allow runs.

- `--openblas=<library>` (`-Dopenblas-lib`), `--blis=<library>`, `--accelerate=<path>` (macOS' framework by default), `--mkl=<mkl_rt>` (`-Dmkl-lib`), `--armpl=<libarmpl_lp64>` (`-Darmpl-lib`), `--reference=<liblapack>`, `--eigen=<shim>`, `--aocl-libflame=<library>`: the libraries, by absolute path; each but OpenBLAS is skipped with a warning when it cannot load. The library sections run unnamed only with `--openblas`.
- `--threads=<n>` or `--threads=default`: each library's thread count and rstd's ceiling; 1 by default. rstd's `Io.Threaded` keeps a program's default limits, so the ceiling alone caps it ([#684](https://github.com/randyos-org/rstd/issues/684)).
- `--rstd-io=failing`: rstd on `Io.failing`, serial, rather than its own `Io.Threaded`.
- `--max-n=<n>`: library rows of `n` up to that only.
- `--only=<routine>[,<routine>...]`: the table sections (`lib2`'s and `lib3`'s routines beyond `gemv` and `gemm`, `lapack`) race those routines only, by their names in the tables (`--only=potrf,potri`).
- `--ob-core=<core>`: `OPENBLAS_CORETYPE`, which rstd reads too.
- `--openblas-prefix=<prefix>`: the prefix on each OpenBLAS symbol, as SciPy's `scipy-openblas32` wheels have (`scipy_`).
- `--rstd-scratch=plain`: rstd's calls take their scratch from `malloc` per call, not from one `ScratchCache` over it (`cache`, the default), which keeps it between calls as level 3's `*With` forms do and as OpenBLAS's buffer pool does ([#1481](https://github.com/randyos-org/rstd/issues/1481)); every section's rstd calls, LAPACK's too. The header's `rstd scratch:` line says which.
- `--rstd-accelerate=0`: rstd's own kernels on macOS, not Accelerate, in every section from the start (the header's `rstd accelerate:` line says which); `potrf` and `l2thread` turn the routing off and `accroute` races both, whatever it says.
- `-Drelapack` (a build option): rstd's `potrf`, `trtri` and `lauum` are ReLAPACK's recursive ones too, as its `getrf` is by default ([#1297](https://github.com/randyos-org/rstd/issues/1297)), so `lapack` races them (`potri` keeps OpenBLAS's algorithms); the header's `rstd relapack:` line says which.
- `--routines=<name>[,<name>...]`: only those level-1 routines in `l1` and `lib1` (`sum,asum`), for a short run.
- `--accelerate-alone=1`: only the libraries, rstd never initialized (see the alone run below).
- `--aa=1`: an A/A calibration ([#1399](https://github.com/randyos-org/rstd/issues/1399)): OpenBLAS's handle again in BLIS's slot, shown as `ob2`, so every true `ob2/ob` is 1.00; `--blis` cannot be given with it. `ob2/ob` intervals that exclude 1.00 show a bias from the batch order, and their widths are the host's noise floor by section.
- `blas_bench --merge <out.md> <log>...` merges runs of one configuration (`merge.zig`, `flyoff.sh`).

## Contestants

| column | library | where from |
| ------ | ------- | ---------- |
| `openblas` | OpenBLAS, with its LAPACK | nixpkgs' `openblasCompat` (32-bit integers), built with its AVX-512 kernels on a native host that has them; on Windows the official zip |
| `rstd` | rstd's public routines | this tree |
| `blis` | BLIS (no LAPACK); on a native AMD host AOCL-BLAS, AMD's BLIS | nixpkgs' `blis` or `amd-blis`, x86_64 Linux only |
| `accelerate` | Apple's Accelerate | macOS' framework |
| `mkl` | Intel's MKL through `mkl_rt`, LP64, with its LAPACK | nixpkgs' `mkl` (unfree), x86_64 Linux |
| `armpl` | Arm Performance Libraries, LP64, with its LAPACK | Arm's download, aarch64 Linux |
| `reference` | Reference-LAPACK 3.12.1 over its own reference BLAS | nixpkgs' `lapack-reference` |
| `eigen` | Eigen 3.4.1 through `nix/eigen_shim.cpp` | nixpkgs' `eigen`, built by `nix/eigen.nix` |
| `aocl-libflame` | AOCL-libFLAME 5.3.2 (AMD's libFLAME) | nixpkgs' `amd-libflame`, x86_64 Linux only |

The reference binaries (design.md, the anthology decision) are baselines only:

- **Reference LAPACK** runs one thread; level 3 and LAPACK rows stop at n = 1024 for it.
- **Eigen** (MPL 2.0) is never ported and no Eigen source enters rstd's tree. The shim is rstd's own: Eigen's routines behind the Fortran names the bench calls (`gemm`, `trmm`, `trsm`, real `symm` and `syrk`, `potrf`, `getrf`, `getrs`, `gesv`, `trtri`, `potri`, `gesdd`, `geqrf`, `syevd`/`heevd`), for the arguments the bench passes only. Nix builds it with nixpkgs' Zig for each target, so the Mac builds the Linux ones too, with the flyoff hosts' CPUs (`-mcpu=znver3` for x86_64 Linux, `apple_m1` for arm64); it runs one thread (no OpenMP).
- **AOCL-libFLAME** is substituted from the binary cache with AOCL-BLAS, which it needs and does not name: `nix/libflame.nix` adds AOCL-BLAS to its `NEEDED`, so it finds its BLAS in its own scope ([#1398](https://github.com/randyos-org/rstd/issues/1398)); when the cache lacks either, `blas.sh` says so and the column is skipped. It threads by `OMP_NUM_THREADS`, which `--threads` sets.
- **libflame** (FLAME's own) is not in nixpkgs at the pinned revision, so it is not a baseline.

**MKL** ([#1418](https://github.com/randyos-org/rstd/issues/1418)) is loaded at run time only, never linked or shipped (Intel's ISSL). It threads by `MKL_NUM_THREADS` and `MKL_Set_Num_Threads`, and the header names its CNR mode (`MKL_CBWR`); `MKL_VERBOSE=1` names the ISA it runs. On Linux the bench loads libm globally first, as `libmkl_core` calls `log` without naming libm. And `mkl_rt` opens its layers globally, so the bench opens the other libraries with `RTLD_DEEPBIND`: without it, OpenBLAS's own calls (`ctrsyl_` to `cdotu_`) bound to MKL's. Its OpenMP workers spin 200 ms after each call, so the race sets `KMP_BLOCKTIME=0` unless the caller set one, as it idles OpenBLAS's.

**ArmPL** ([#1423](https://github.com/randyos-org/rstd/issues/1423)) is likewise loaded at run time only, never shipped (Arm's EULA): its `deb_gcc` release unpacked on the Mac, `FLYOFF_ARMPL=<its armpl_<version>_gcc dir>` for `flyoff.sh m6`. Its libraries go into the VM as a second initramfs archive (`flyoff.sh armpl`): the serial `libarmpl_lp64` races at one thread, the OpenMP `libarmpl_lp64_mp` otherwise, given nixpkgs' libgomp, which it calls without naming. The header prints `armplversion` and its OpenMP thread count.

`tools/nix/blas.sh <system> <rev> <bench nix dir>` fetches and builds them on the Mac's Nix, for macOS under `/tmp/rstd-blas` and for the Linux VMs into their initramfs (`/flyoff`). On a native Linux host (`flyoff.sh native`) it links them under an out dir instead, with two fixes for that host ([#1398](https://github.com/randyos-org/rstd/issues/1398)): OpenBLAS built with `enableAVX512` where the CPU has AVX-512, as nixpkgs' has none (on Zen 5 it ran Haswell's kernels), and AOCL-BLAS in BLIS's place on AMD, as upstream BLIS 2.1 runs its generic kernels on Zen 5. Windows has no Nix: its runs race OpenBLAS alone. A library that cannot load is skipped with a warning; OpenBLAS must load.

**The alone run.** A run with `--threads` other than 1 first starts the bench again with `--accelerate-alone=1`, in the environment it started with: OpenBLAS, BLIS, Accelerate, MKL and ArmPL only, rstd never initialized, each library on its own threads with its own defaults; its tables come first, without rstd's columns. Two reasons ([#690](https://github.com/randyos-org/rstd/issues/690)): rstd's init makes Accelerate single-threaded for its process (`VECLIB_MAXIMUM_THREADS=1`, threading.md), and OpenBLAS's workers spin for seconds after each call (`THREAD_TIMEOUT`, about 11 s on arm64), holding cores through rstd's timed calls. So the race sets `OPENBLAS_THREAD_TIMEOUT=4` (its shortest) unless the caller set one, and its tables add `ob alone`, OpenBLAS's rate in the alone run, and `rstd/ob alone`: rstd with OpenBLAS idle against OpenBLAS alone with its spin, each at its best. `rstd/ob` in the race compares rstd with an OpenBLAS that idles between calls, slower than its default (on the M6 at 12 threads, c `syevdN` n = 1024: 44 GFLOP/s against 106 alone). OpenBLAS's Windows build does not spin (its workers wait on events), so the variable changes nothing there.

## Steps

| step | what |
| ---- | ---- |
| `bench-native -Dopenblas-lib=<library>` | here; `-Dblis-lib`, `-Dreference-lib`, `-Deigen-lib`, `-Daocl-libflame-lib`, `-Dmkl-lib`, `-Darmpl-lib` add the others; `-Dopenblas=<checkout>` the x86_64 `l1` references |
| `ssh-bench-aarch64-macos` | on the Mac, nixpkgs' libraries and the reference binaries through its Nix |
| `qemu-bench-linux-<arch>` | in a Linux VM on the host's CPU (`-Dvm-bench-arg` for the bench) |
| `bench-check` | compiles the bench for Windows x86_64, Linux and macOS on x86_64 and arm64, and tests `merge.zig` |
| `flyoff-stage-<host>` | `flyoff.sh`'s files in `zig-out/flyoff-<host>` |

Arguments after `--` go to the bench. A section runs alone when named, as in `zig build ssh-bench-aarch64-macos -- --threads=1 lapack`.

On GitHub, [`bench-arm64.yml`](../../.github/workflows/bench-arm64.yml) runs the bench on the arm64 Linux runner (Cobalt 100, Neoverse N2 with SVE2) against the scipy-openblas32 wheel's OpenBLAS and ArmPL, once per `--ob-core` named; a push to a `bench/arm64*` branch starts it with its defaults, the small `gemm` races ([#1315](https://github.com/randyos-org/rstd/issues/1315)).

## Rerunning the flyoff

One command per host, from the rstd root under MSYS2's bash (MSYS2's `ssh` and `scp` first on `PATH`, `ZIG` the Zig to use, `MAC` the Mac's SSH alias, default `macmini-m6`):

```sh
# Zen 3: Windows here, then the Linux VM under WHPX (its libraries from the Mac's Nix)
tools/blasbench/flyoff.sh zen3 <dir>/bin/libopenblas.dll
# M6: macOS, then the Linux VM under HVF, all on the Mac
tools/blasbench/flyoff.sh m6
# a Linux host with Nix (#1397): natively, no VM, at this checkout's HEAD (pushed) in the host's rstd clone
FLYOFF_BUILD_ARGS='--cache-dir $HOME/<cache> -j16' tools/blasbench/flyoff.sh linux <ssh alias>
```

The Linux host runs `flyoff.sh native` in its clone (`$FLYOFF_DIR`, default `rstd-work/rstd`, with `$FLYOFF_ZIG`): `zig build flyoff-stage-native`, the libraries from `tools/nix/blas.sh` linked under `zig-out/flyoff-native/libs` (with the Eigen shim built for the host's CPU), and the bench under nixpkgs' glibc loader, as NixOS has none at `/lib64`. `flyoff.sh linux <alias>` waits for it and copies the results to `zig-out/flyoff-<alias>`; `--collect` collects a run already finished.

With `FLYOFF_AA=1` each command runs only the A/A calibration (`--aa=1`, one thread, `lib1 lib2 lib3 lapack`) on that host's operating system, as `<host>-aa` (`win-aa`, `mac-aa`, `lx-aa`), in place of the flyoff ([#1399](https://github.com/randyos-org/rstd/issues/1399)).

Each stages its files (`zig build flyoff-stage-<host>`), then runs every configuration under the timing rule: one thread with `lib1 lib2 lib3 lapack`, and default threads with `lib3 lapack` (indicative); on macOS also rstd on its own kernels (`--rstd-accelerate=0`). The M6's run lives on the Mac (`~/rstd-flyoff`, detached under `caffeinate`), so the Windows host may sleep or reboot; `flyoff.sh m6` waits for it and copies the results back, and `flyoff.sh m6 --collect` collects a run already finished. Results land in `zig-out/flyoff-<host>/runs`: per configuration `<cfg>.merged.md` and `<cfg>.report`, and each run's `.log`, `.before`, `.after` and `.watch`. A run that exits nonzero stops its configuration without a `final:` line in `progress.log` (`DONE` names it), and a restart in the same directory keeps the finished runs and reruns the rest (#1401).

**The timing rule** (R4; design.md, "Timing on a host macOS keeps busy"; its details in [`results-flyoff.md`](results/results-flyoff.md#timing-rule)):

- Quiet the host first: on the Mac `tools/macos/configure_mac_host_arm.sh` (auto-login, indexing daemons off with SIP off). A first window starts when the host is idle twice two minutes apart.
- A run starts when no QEMU runs, the one-minute load is under 2, and no other process passes 15% of a core in a 5 s sample. Activity Monitor and `sysmond` are left out of the 15% test, their share added to the load limit. A Windows workstation in use is never that quiet ([#1395](https://github.com/randyos-org/rstd/issues/1395)): there a run waits only while another QEMU runs or the other processes together pass 4 cores, sampled with `typeperf`.
- A watch every 20 s notes any other process over 15% of a core or another QEMU; on macOS a run with three or more such samples (a minute) is set aside and repeated, 3 times at most. On Windows the watch only records, and the rows' agreement across runs (below) decides what is noise. A native Linux host takes macOS's rule from `/proc/loadavg` and `top`, with `atopweb`, a monitoring service that stays on one host, in Activity Monitor's place. Brief spikes are let through: on the M6, passes with single spikes up to 77% matched clean ones as closely as clean ones match each other ([#542](https://github.com/randyos-org/rstd/issues/542)). `uptime` and the top processes are recorded before and after each run.
- A session started again continues: `progress.log` is appended to, a configuration whose `final` line is there is skipped, and so is a run whose `.after` says `rc=0`.
- Each configuration runs twice. A row's ratios (`x/ob`) are paired within each run, as the bench takes the contestants' batches in turn; `blas_bench --merge` shows their geometric mean over the runs with its 95% interval, `r (lo to hi)` ([#1396](https://github.com/randyos-org/rstd/issues/1396)), and each contestant's best rate. A row counts when every interval is within ±3% of its mean (a row with no ratio: two runs' rates within 3%); sections with rows wider run again, up to 3 more times, and a row still wider is marked noisy. Two runs give a wide interval (Student's t at one degree of freedom is 12.7), so most sections take the five.
- A ratio whose interval holds 1.00 is a tie; multithreaded rows are indicative only.
