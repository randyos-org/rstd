# BLAS threading design

This document specifies how rstd's BLAS routines use multiple threads: the public API, how
work is divided, how results stay reproducible, and how the design degrades on targets
without threads. The plan is implemented (`threading/__root__.zig`, `blas3/threaded.zig`, the level 1
and 2 interfaces): every level 3 routine threads, and levels 1 and 2 thread where
the split keeps the bits ([Levels 1 and 2](#levels-1-and-2-fixed-chunks-dynamic-claiming-ordered-combine)).
Upstream references are to the OpenBLAS checkout the kernels were converted from
(v0.3.34-794), BLIS references to its tag 2.1, std references to Zig's `lib/std` at
0.18.0-dev.751. The library's overall structure is in [`design.md`](../../linalg/design.md); how this rule
compares with MKL, BLIS and OpenBLAS is in [`comparisons.md`](comparisons.md) (8).

## Requirements

- **Reproducible results.** For a given build and core selection, every routine returns the
  same bits for any worker count, any `Io`, any scheduling, and in threaded and single-threaded
  builds alike. Run time and the order in which work executes may vary; results may not.
  Reproducibility takes precedence over speed.
- **Adaptive parallelism.** The degree of parallelism follows the machine. No caller has to
  state a thread count for good performance.
- **std conventions.** Concurrency flows through a caller-supplied `std.Io`, passed like an
  `Allocator`.
- **Every target.** The same API serves Windows, Linux, macOS, wasm, UEFI and freestanding.
  Targets without threads run serially with no special cases in callers.
- **No hidden failure modes.** Allocation happens before any task starts; failures surface
  as errors, never panics, and are never silently converted into slower paths.
- **Memory safety.** No task outlives the call that spawned it, and nothing a task touches is
  freed or unloaded while it runs ([Guardrails](#guardrails)).

Across core types, results may differ in the last bits: different cores run different
kernels, with different fusion, accumulation order and blocking. OpenBLAS behaves the same way.
Beyond rounding they agree ([`readme.md`](readme.md#one-contract-on-every-core)), and on one
core no result depends on where its operands lie in memory. Pinning the core type
(`OPENBLAS_CORETYPE`) makes machines that can run that core agree.

## Background

### OpenBLAS

- **Server.** `driver/others/blas_server.c` keeps a global pthread pool. Workers spin
  (`YIELDING`) for `thread_timeout` ticks, then sleep on a condvar. `exec_blas` queues
  `queue[1..]` and runs `queue[0]` on the caller. Each worker has private `sa`/`sb` buffers
  from `blas_memory_alloc`. `blas_server_win32.c` keeps a pool too, whose workers wait on
  events without spinning; `blas_server_omp.c` uses OpenMP.
- **Level 1.** `blas_l1_thread.c` splits `n` into near-equal ranges, one per thread.
  Reductions are threaded inside per-arch kernels (`kernel/x86_64/ddot.c`, `dasum.c`,
  `drot.c`, `kernel/arm64/dot.c`) as per-thread partials summed in thread order.
- **Level 2.** `driver/level2/*_thread.c`: `gemv` splits rows (N) or columns (T), or, when
  `m` is short, splits `x` into per-thread `y` buffers that are then summed. `ger` splits
  columns. `symv`/`trmv` use sqrt-balanced triangle ranges and per-thread `y` buffers combined
  with `AXPYU_K`.
- **Level 3.** `level3_thread.c` builds a `t_m x t_n` grid (`CNAME`: halve `t_m` until
  `m >= t_m * switch_ratio`, set `t_n = ceil(n / (switch_ratio * t_m))`, then rebalance
  toward square tiles). Each thread packs its slice of `B` into `DIVIDE_RATE` (2) buffers and
  publishes them through `job[].working[][]` flags; peers in its N group consume them with
  their own packed `A`. Producers spin until consumers clear the flags, so the protocol
  requires every thread to run concurrently. `trsm` uses the synchronization-free
  `gemm_thread_n`/`gemm_thread_m`.
- **Nesting.** Under OpenMP, `num_cpu_avail` (`common_thread.h:186`) returns 1 inside a parallel
  region unless `openblas_set_num_threads_local` raised `blas_omp_threads_local` (default 1).

Because levels 1 and 2 split by thread count, OpenBLAS's reductions and per-thread-buffer
routines change their low bits when the thread count changes.

### BLIS

- **Loops.** Five loops around the microkernel: `jc` (`NC` columns), `pc` (`KC` depth), `ic`
  (`MC` rows), `jr` and `ir` (register tiles). Each `pc` step packs a `KC x NC` panel of `B`,
  each `ic` step an `MC x KC` block of `A`.
- **Threads.** Ways of parallelism per loop; `pc` is not split for `gemm`. Given a thread
  count, `bli_rntm_factorize` splits it `ic x jc` by `bli_thread_partition_2x2` (`m / ic`
  near `n / jc`), then moves up to 4 of `jc` to `jr`. Threads that share a packed buffer pack
  it together and meet at a barrier before and after (`bli_packm_int.c`).
- **Waiting.** `bli_thrcomm_barrier_atomic` is a sense-reversing barrier; waiters spin on an
  empty loop without bound.

### std.Io

- `Io.async`, `Io.concurrent`, `Io.Future(T)`, and `Io.Group` with `async`, `concurrent`,
  `await` and `cancel` (`Io.zig`). A `Group` task returns something coercible to
  `Cancelable!void`; other errors are discarded, so tasks cannot report `OutOfMemory`.
- `Io.Threaded.groupAsync` (`Io/Threaded.zig`) runs a task inline (`groupAsyncEager`) when
  the build is `single_threaded`, when task allocation fails, when `busy_count >=
  async_limit`, or when a thread spawn fails. `async` degrades the same way. Nested or
  oversubscribed use therefore neither deadlocks nor errors.
- `groupConcurrent` never runs inline: it returns `error.ConcurrencyUnavailable` in those
  cases. Its `concurrent_limit` defaults to `.unlimited`.
- `Threaded.init` sets `async_limit` to `getCpuCount() - 1`; `setAsyncLimit` changes it.
  `start.zig` passes such an instance to `main` as `std.process.Init.io`. `groupAwait` blocks
  on a futex and does not run queued work.
- `Io.failing` (`noAsync`/`noGroupAsync`) and rstd's UEFI `Io` (`src/_os/uefi/io/async.zig`)
  run tasks inline and fail `groupConcurrent`.
- The `Io` interface does not expose its parallelism; the limits are fields of the concrete
  `Io.Threaded`.
- `futexWait` is cancelable. `std.Thread.Pool` no longer exists, and `WaitGroup` is private
  to `Io/Threaded.zig`.
- wasm32/wasm64 default to single-threaded (`defaultSingleThreaded` in the compiler's
  `src/target.zig`).

## Design

### API

Every public BLAS routine takes `io: Io` immediately after its allocator, or first when it
has none: `gemm(allocator, io, T, ...)`, `dot(io, T, ...)`. This holds for routines that
never thread as well, so signatures change once and threading can be added to any routine
later without breaking callers. Callers pass the `Io` they already have. A single-threaded
`Io` (`Io.failing`, `Io.Threaded.global_single_threaded`) gives serial execution.

There is no per-call thread count. Thread policy belongs to the owner of the `Io`: a caller
wanting less parallelism configures it (`Io.Threaded.setAsyncLimit`) or passes a smaller
dedicated instance.

### Worker count

`blas.init` caches `std.Thread.getCpuCount() catch 1` in `blas.config`. A call uses

```text
w = min(cpu_count, ceiling, size_max)
```

workers, where `ceiling` is `OPENBLAS_NUM_THREADS`, else `GOTO_NUM_THREADS`, else unbounded,
and `size_max` is the most workers the routine's threshold justifies for the problem size.
`OMP_NUM_THREADS` and `OMP_ADAPTIVE` are not read; `OPENBLAS_THREAD_TIMEOUT` sets how long
the pool's workers spin ([below](#workers-between-calls)). The calling thread is worker 0.

The worker count affects only speed. Targets that report one CPU (freestanding builds, the
single-core qemu rigs through their `Thread` override) run serially without special cases. When the `Io`
admits fewer than `w` workers, the caller and the workers it started share the work.

### Workers between calls

On `Io.Threaded`, for x86_64 and arm64 on Windows, Linux and macOS, a call's workers come from rstd's own pool (`threading/pool.zig`, [#710](https://github.com/randyos-org/rstd/issues/710)), as OpenBLAS's `blas_server.c`: threads started as calls first need them, at most 64, each waiting on its own slot. After a task a worker spins `2^OPENBLAS_THREAD_TIMEOUT` ticks of `rpcc` (20 unset, clamped to 4 to 30: `rdtsc`, or arm64's virtual count shifted to about 3 GHz, so 2^20 is about 0.3 ms) on eight `nop`s at a time, then sleeps on a futex until a call hands it the next. The caller hands tasks out without a syscall to spinning workers, runs its own share and spins the same while it waits for the rest. Upstream's Windows server waits on events instead; rstd spins there too, as its starts cost most there. A call takes at most the `Io.Threaded`'s `concurrent_limit` workers, and none on an `Io` without concurrency; every other `Io` keeps starting tasks through itself (`Tasks`: futures on `Dispatch`, else `Group.concurrent`). On the M6 at 12 threads mid-size `ger`, `symv` and `gemv_t` ran 1.2 to 1.8 times their `Io.Threaded` rates and on Zen 3 at 16 2 to 5 times ([#710](https://github.com/randyos-org/rstd/issues/710)). Upstream's 2^28, about 0.09 s, cost the M6 a third of real `syevd`'s rate at n = 512 and 1024, where `sytrd` runs serial columns between its block updates, and gained nothing on Zen 3; 2^16 lost mid-size `ger` and `gemv_t` on both. Chunks follow the size alone, so the bits are unchanged.

### Levels 1 and 2: fixed chunks, dynamic claiming, ordered combine

Above a routine's threshold the problem is cut into chunks whose boundaries depend only on
the problem size and the routine's chunk size, never on `w`:

- **Chunks.** A chunk is about the most work OpenBLAS's threshold runs serially: a call of
  `work` units above `serial_max` makes `ceil(work / serial_max)` chunks (`hemv`: 50-column chunks, [#706](https://github.com/randyos-org/rstd/issues/706)), at most 64. Bounds
  split the range evenly, or by square roots where row costs grow or shrink (`Shape`), and
  round to a quantum the routine picks.
- **Claiming.** The caller and up to `w - 1` helpers from the pool (above), else started through
  `Group.concurrent` (futures on `Dispatch`, below), stopping at the first refused; each claims the next
  chunk from an atomic counter until none remain. Under `forEachPart` worker `i` (the caller 0) first begins chunk `i` unless another has, and the counter skips chunks begun, so with a chunk per worker each finds its part of the scratch in its own cache, written there the call before: order 64 `trmm` d ran about 1.13 times as fast on the M6, on 4 or 12 workers and on the Linux VM ([#1484](https://github.com/randyos-org/rstd/issues/1484)). `forEach` keeps the counter alone: that order cost order 128 `gesdd` d a third of its rate on the VM. The work spreads over whatever actually runs:
  all workers when the `Io` runs them all, fewer when it admits fewer (late starters find
  nothing left), and the remaining workers absorb the load when a core is busy. Not
  `Group.async`: a helper it ran inline would claim every chunk before the next started, and
  `Io.Threaded` counts a slot busy until its task has woken the awaiter, so back-to-back calls
  often find the pool full ([#685](https://github.com/randyos-org/rstd/issues/685)).
- **Combining.** Each chunk's partial result is determined by its boundaries, not by the
  worker that computed it. Reductions keep partials in a stack `[64]T` and fold them in chunk
  order on the caller; the extremes fold exactly (first index wins). The level-2 products that
  add an element of `y` up over several chunks keep a partial vector per chunk (below).

Element-wise routines compute each output in exactly one chunk, so the split cannot change
their results; with one worker they make one kernel call, as below the threshold. A reduction
above its threshold folds its chunks whatever the worker count, in a single-threaded build too.
Work at or below every core's `serial_max` (`threading.serial`) skips the plan: no core lookup
or rule, so a small call costs what its kernel does.

What threads, as landed:

- **Element-wise level 1:** `copy`, `swap`, `scal`, `rot`, `axpy` and `axpyc`. Chunks start on
  multiples of 1024 elements, so every chunk but the last is whole kernel blocks, the last ends
  where the vector does, and each keeps the vector's alignment: an element takes the body or
  tail path one call gives it. A zero stride runs serially, as OpenBLAS's do.
- **Complex `rot` on x86_64:** from `n = 4096` at unit strides it runs the real kernel on `2n` reals (`blas1/rot_reals.zig`, OpenBLAS's `interface/zrot.c`), whose bits differ from the complex kernel's where one fuses; the kernel is chosen once, on the whole `n`, before the split, so every chunk runs the same one.
- **Reductions:** the dots (`dsdot` too), `asum` and `sum` at `f32` and `f64`, real and complex.
  Partials of `f32` fold in `f64` and round once; `sdot`'s partials are `dsdot`'s, `sdot`'s own
  kernel's sum unrounded on every core (both routed, `vector.routed`), so it keeps its contract
  (products and sum in `f64`, rounded once) and its kernel's speed (T101: arm64's converted
  `dsdot`, one two-lane sum, ran at half of it). On the x87 each step of the fold is
  rounded to its float, so no partial keeps a register's width. Wider types do not thread their sums:
  they give the bits of OpenBLAS's x87 kernels (`readme.md`), which no fold keeps.
- **Extremes:** values and indices, every type, folded exactly: the first NaN, else the first
  extreme, as one kernel call finds them. Where a complex key overflows, each chunk's kernel has
  picked by `|re|/4 + |im|/4`, and the fold does too between two such chunks, so the index is
  the serial one. With one worker they make one kernel call, as the element-wise routines do ([#1101](https://github.com/randyos-org/rstd/issues/1101)).
- **`gemv`:** rows without a transpose, columns with one, each chunk a serial kernel call with a
  buffer of its own. Rows split only on 4096-row blocks on x86_64: its `gemv_n` kernels take rows in
  `NBMAX` blocks and run a block's first `nb & 12` rows apart (Haswell's `sgemv_kernel_4x8`), so a
  finer split moves rows between paths (measured: `sgemv_n` on Sandy Bridge, Haswell and Zen; again
  on Haswell and Zen with 64-row chunks, [#592](https://github.com/randyos-org/rstd/issues/592)). arm64's kernels sum each row alike wherever it
  falls, so rows split on multiples of 256 there (64 split them as well, but streamed each column
  slower: `c` 2896 at 59 GFLOP/s against 82); other architectures keep x86_64's blocks, unmeasured.
  Columns start on multiples of 64.
- **`ger`:** columns. Its runs of nonzero `y` are cut on multiples of 64 past each run's start,
  so a run's parts make its kernel call's column blocks.
- **Rank updates** (`syr`, `spr`, `syr2`, `spr2`, `her`, `hpr`, `her2`, `hpr2`): columns, each one
  `axpy` call as in the serial driver, balanced by length (`Shape.rising`, `falling`).
- **`gbmv` with a transpose:** columns, each element of `y` one column's dot.
- **Products that fold partial vectors** (`symv`, `hemv`, `sbmv`, `hbmv`, `spmv`, `hpmv`, `trmv`,
  `tbmv`, `tpmv` and `gbmv` without a transpose): each element of `y` adds up over several
  columns' kernel calls, so a split of `y` would move the calls' cuts. The columns split instead,
  each chunk into a zeroed partial vector of its own over the rows its columns reach
  (`threading.Partials`), and the partials are added to `y` in chunk order, each sum rounded to
  its type; that fold splits `y`'s rows over the workers, which cannot change a bit. A call past
  one chunk folds whatever the worker count, so its bits differ from the one-pass order a call
  under one chunk keeps, and match across worker counts by construction. On one worker each
  chunk's partial is added to `y` as soon as the chunk is done, the same order from one vector
  that stays in cache (`Partials.serial`, [#1470](https://github.com/randyos-org/rstd/issues/1470)
  for `gbmv`, [#1551](https://github.com/randyos-org/rstd/issues/1551) for the others; the
  triangular products read a copy of `x`, which they overwrite).
  OpenBLAS's `symv_thread.c` (`:197`, `:259-291`) does the same with one buffer per thread, summed by
  `AXPYU_K`, so its bits follow the thread count. `symv` and `hemv` call the core's kernel on
  their columns (its `offset` argument, as `symv_thread.c`); the banded and packed ones and
  `gbmv` run the serial drivers' columns; `trmv`, `tbmv` and `tpmv` port the out-of-place
  kernels of `trmv_thread.c`, `tbmv_thread.c` and `tpmv_thread.c`, whose transposed forms write
  only their own rows. Chunks start on multiples of 8 columns (`symv`: 4), the `mask` of the
  `*_thread.c` drivers, balanced by area for the triangles (`Shape.rising`, `falling`).

What stays serial, and why:

- **`nrm2`:** chunks' norms would fold with a rounding each, where `s` and `c` round the root
  once and `d` and `z` keep Blue's three sums inside the kernel.
- **Not threaded upstream:** `axpby`, `rotm`, the triangular solves, `sbdot` and the bfloat16
  conversions (OpenBLAS threads those two on x86_64 only, `sbdot.c`, `tobf16.c`; left for T05).

### Level 3: BLIS's shared packed B

`gemm` follows BLIS's model (Van Zee and van de Geijn, "BLIS: A Framework for Rapidly
Instantiating BLAS Functionality", ACM TOMS 41(3), 2015, <https://doi.org/10.1145/2764454>; Smith
et al., "Anatomy of High-Performance Many-Threaded Matrix Multiplication", IPDPS 2014,
<https://doi.org/10.1109/IPDPS.2014.110>; `docs/Multithreading.md`), written from that design rather than ported
(`blas3/threaded.zig`). Its loops, packing, kernels and depth slices are the serial driver's.

- **Ways.** `w` workers split `C` `ic x jc` ways: the most workers that leave each part a row
  panel and a column panel, then the least packing, `n * ic + m * jc` (as BLIS's
  `bli_thread_partition_2x2` balances `m / ic` against `n / jc`), more `ic` on a tie. Row
  ranges start on `unroll_m`, column ranges on `unroll_n`. BLIS's `jr` and `ir` ways pay where
  threads share an L2, which `Io.Threaded` cannot arrange without affinity; not used.
- **Packing.** Each `jc` group owns one buffer for a depth slice of its columns of `op(B)`, at
  most `R` wide; its `ic` workers pack equal shares of the slice's column chunks into it. Each
  worker packs its own `P`-row blocks of `op(A)` into a buffer of its own.
- **Two barriers per slice**, as BLIS's `bli_packm_int.c`: one before packing (every peer is
  done with the last slice) and one after (the slice is whole). The first slice skips the first.
- **Fused packing.** A worker multiplies each of its own chunks with its first row block of
  `op(A)` as it packs it, before the second barrier, while the chunk is in cache; OpenBLAS's
  `level3_thread.c` does the same with its own share of `B`.
- **Start.** `threading.team` takes `w - 1` workers from the pool, else through `Group.concurrent`
  (futures on `Dispatch`, below); each waits until the caller has counted those that started, and the
  ways are sized for that count. None started, the caller runs alone. No worker waits for a peer that does not exist, so the
  call cannot deadlock when the `Io` admits fewer; `Group.async`'s inline fallback would.
- **Waiting.** BLIS and OpenBLAS both spin without bound inside a call: BLIS's
  `bli_thrcomm_barrier_atomic` on an empty loop, OpenBLAS's `level3_thread.c` with `YIELDING`
  (eight `nop`s on x86_64, arm, POWER and riscv64; `YieldProcessor` under MSVC;
  `sched_yield` or `SwitchToThread` elsewhere). Rstd spins too, checking the word around each
  `std.atomic.spinLoopHint` (`pause`, `isb`), but at most `spin_limit` (4096) times (how
  long that takes is unmeasured), before it sleeps on `io.futexWait`; a waker calls `futexWake` only when
  someone sleeps (`threading.Signal`). Unbounded, a wait on a fiber `Io` (`Io.Evented` with
  peers on the waiter's thread) would never yield to the peer it waits for, and a canceled
  waiter would never reach a cancelable call. The bound outlasts the usual imbalance at a
  barrier, so a running team rarely sleeps, and stays well under a slice's work, so a fiber
  `Io` loses little per barrier.
- **Reproducibility.** The ways depend on the worker count, but every element of `C` is
  computed by one worker with the serial kernel calls in the serial order, and the depth
  slices (`Blocking.split`) do not depend on the split, so results match the serial path bit
  for bit.

`symm` and `hemm` run the same loops, their symmetric operand packed whole as in the serial
driver. The rank-k updates (`syrk`, `herk`, `syr2k`, `her2k`) keep one triangle of `C`, so
their `jc` groups are balanced by cost (`Shape.rising`, `falling`), as OpenBLAS's
`syrk_thread` balances its ranges. Tiles across the diagonal go through a scratch tile and
are added, which rounds differently from the kernel's own update, so a triangle's column cuts
fall where the serial driver's chunks start, and its rows follow the serial column block
(`drive`'s `r_lo`, `r_hi`); a full region's columns may split anywhere. `syr2k` runs its
second pass over the same split. `gemmt` runs the same loops over its triangle, as upstream's
`interface/gemmt.c` takes `syrk_thread`, at that file's threshold
([#529](https://github.com/randyos-org/rstd/issues/529)).

`trmm` and `trsm` split `B` into independent parts, as OpenBLAS's `gemm_thread_n` (left side,
column panels) and `gemm_thread_m` (right side, row panels) do, and as BLIS splits only its
`jc` and `ic` loops there: one part per worker, starting on `unroll_n` columns or `unroll_m`
rows, each a serial solve or product on packing space of its own. Nothing waits, so the parts
run through `forEach` (`Group.concurrent`, on fewer workers when the `Io` admits fewer).

The half gemms (`sbgemm`, `bgemm`, `shgemm`, `blas3/half.zig`) split `C` the same way: column
ranges (row ranges for a tall `C`) starting on a panel, each a serial problem on its own packing
space, through `forEach`, at `gemm`'s default rule (upstream keeps the half types off its
per-core tables). Their kernels do the same arithmetic for an element wherever its tile falls,
and the depth slices are the serial ones, so the bits match the serial path. `gemmtHalf` stays
serial, as the half `gemv`s are.

`gemm3m`, `symm3m` and `hemm3m` split `C` the same way (`blas3/driver3m.zig`), on the side
with more panels, where OpenBLAS's `level3_gemm3m_thread.c` is `level3_thread.c`'s flag
protocol over three passes: each part a serial 3M product on `gemm3m_level3.c`'s ranges, its
row parts starting on `unroll_m`, so every element meets the serial kernel calls. Their
thresholds are `gemm`'s and `symm`'s, as upstream builds them from the same interfaces.

### LAPACK

The LAPACK routines (`../lapack/`) thread through the level-3 drivers, at upstream's interface
thresholds (`cholesky.zig`'s `threads`; [`design.md`](../../linalg/design.md#lapack)). Upstream switches to
its `_parallel.c` algorithms, with other blocks, whenever it has more than one thread; here
the problem size alone picks the algorithm, so its bits never depend on the worker count.
`getrf`'s lookahead runs on `team`: every worker first updates the next block's columns ([#908](https://github.com/randyos-org/rstd/issues/908)), then the caller factors that block, with its share of the workers by multiply-adds in a nested lookahead ([#888](https://github.com/randyos-org/rstd/issues/888)), while the other workers
update the columns past it, every part on packing space allocated before the tasks start, and
with `getrf_single.c`'s blocks, where upstream's depend on its thread count; with no columns
past the next block, all update and the next block recurses after them.

The bidiagonal and tridiagonal divide and conquer (`../lapack/bidiag_svd.zig`, `../lapack/tridiag_evd.zig`) run their two halves at once on `team` (`../lapack/pair.zig`), as faer's `join_raw` does ([#780](https://github.com/randyos-org/rstd/issues/780), [#1237](https://github.com/randyos-org/rstd/issues/1237)): the first on the caller, the second on a worker, sharing the call's workers (the first takes the odd one) for their own halves and level-3 calls. The tridiagonal halves' workspace is cut before they start, and they allocate only for level 3, through `../lapack/Locked.zig`. Each half allocates as it recurses, unlike a BLAS task: from a block of its own, cut from the caller's scratch before the team starts, and past it from the caller's allocator through `../lapack/Locked.zig`, a spin lock held only for the allocator's call. A half's failure waits in a slot of its own until both end, the first half's first. Each half computes what it computes serially, so the bits do not depend on the worker count.

Inside `potrf` a level-3 call takes one worker per `team_grain` (`threading/grain.zig`'s `crew`: 250000 real multiply-adds, 1000000 until [#1465](https://github.com/randyos-org/rstd/issues/1465), 2000000 on x86_64 ([#1659](https://github.com/randyos-org/rstd/issues/1659)), 4000000 on Windows, a complex one counting four), not the routine's whole count, and a block whose first `trsm` and `herk` would each take one worker at `block_grain` (500000 everywhere, 1000000 until [#1486](https://github.com/randyos-org/rstd/issues/1486), where order 128 complex ran 1.3 to 1.4 times as fast on the M6 on the blocked form) is factored by the single form, as upstream does on one thread (T193, [#546](https://github.com/randyos-org/rstd/issues/546)). Both follow the sizes alone, the drivers give the same bits for any count, and only `block_grain` picks an algorithm, so no result changes with the workers or the system. Upstream's `potrf_U_parallel.c` hands every `trsm` and `herk` all its threads, down to blocks of `4 * unroll_n`, which costs it nothing as its workers spin between calls. Here each call started a team (`Group.concurrent`, a wake per worker) and waited for it, before the pool ([#710](https://github.com/randyos-org/rstd/issues/710)); its grains stand until [#712](https://github.com/randyos-org/rstd/issues/712) times them again. Measured on the M6 (`vortexm4`, 12 CPUs, `tools/blasbench`'s `potrf` section, and a scratch build calling the drivers at fixed worker counts, 2026-11-19): an order 16 `herk` takes 0.3 us on one worker, 2.5 on 2, 6 on 4 and 20 on 12, an order 16 `trsm` 0.7 and 4; an order 64 complex `potrf` ran 16 such teams around 16 us of arithmetic, 1.2 GFLOP/s against 21 on one worker. A team pays from about 2000000 multiply-adds (order 128: `herk` 47 us on one worker, 36 on 2, 67 on 4; `trsm` 91, 61 and 59), and `potrf`'s rate is flat for grains from 400000 to 2500000.

On Zen 3 (Windows, 16 CPUs) a team costs more (an order 16 `herk`: 0.8 us on one worker, 7 on 2, 16 on 4, 117 on 12), and so does fresh packing space: each driver asks its allocator, and with `malloc`'s new pages every call no team paid below order 512 (`herk` of order 256, `f64`: 466 us on one worker, 497 on 4 from `malloc`, 200 from a buffer touched before). With the grain alone `potrf` at n = 512 ran 12.5 GFLOP/s against 18.7 on one worker, and 25.2 from a warm buffer; at 1024, 23.0, 22.4 and 43.9. So `potrf` keeps what its calls free for the next ones (`ScratchCache.zig`), as upstream takes its buffer once per interface call (`blas_memory_alloc`). The M6 shows no difference between the two. Each `potrf` call still pays for its first buffer, which upstream's pool keeps between calls: at 1000000 the workers lost to one worker at n = 256 on Zen 3 (0.63 to 0.82 of its rate) and gained from 1024 (1.3 to 2.2), hence Windows' grain of 4000000, where n = 256 real runs on one worker.

What is left to upstream's rate past n = 128 is the drivers' own scaling at these sizes, not `potrf`'s (the M6, `f64`, us on 1, 4 and 12 workers): `herk` of order 256 364, 216 and 157, of order 512 3009, 1180 and 538; `trsm` of order 256 640, 271 and 229, of order 512 4765, 1629 and 859. Twelve workers give 2.3 to 5.6 times one where upstream's `potrf` gets 5.6 at n = 1024. Dividing the triangle by columns alone (`ic` 1, as `level3_syrk_threaded.c`) halves `herk`'s time at orders 32 to 128 on 3 to 8 workers and changes nothing from 256 or in `potrf`; packing space from a warm buffer changes nothing either. `lauum` (so `potri`'s second half) caps each call by its public entry point's rule (`blas3/threaded.zig`'s `syrkWorkers`, `triWorkers`): with each call's whole count it ran slower on 12 workers than on one up to n = 256 to 512 on the M6, `c` at 128 a third of one's rate, and now never drops below one ([#841](https://github.com/randyos-org/rstd/issues/841)). `trtri` gives each call one worker per `trtri_grain` (`small_grain`; `team_grain` on Windows, where `small_grain` ran `potri` s 512 at 16 workers at 0.4 of its rate on Zen 3, [#721](https://github.com/randyos-org/rstd/issues/721)): with its whole count, order 128 complex ran on 12 workers of the M6 at 0.72 the rate of 6, and `teamCrew`'s cap of four lost on its Linux VM ([#1486](https://github.com/randyos-org/rstd/issues/1486)). `getrs` and `trtrs` still hand each call their whole count.

### Thresholds

| Routine | OpenBLAS threshold | Division |
| --- | --- | --- |
| real `gemm` | `MNK > 65536 * 4`; `t = min(ncpu, MNK / 262144)` | `ic x jc` ways, shared packed `B` |
| complex `gemm` | `MNK > 8192 * 4` | same |
| `syrk`, `symm` | `(n+1)nk` over `109944 * 4`; `2m^2 n` over `65536 * 4` | triangle-balanced ways; `gemm`'s |
| `syr2k` | `n * k >= 1000` | triangle-balanced ways |
| `gemmt` | `(m+1)mk` over `65536 * 4` (`8192 * 4` complex) | triangle-balanced ways |
| `trsm`, `trmm` | `m * n >= SMP_FACTOR (256 real, 128 cplx) * 4` | left: N panels; right: M panels |
| `gemv` | `m * n >= 115200 * 4` | N: 4096-row chunks (arm64: 256-row); T: column chunks |
| `gbmv` | `m * n >= 250000` (125000 complex), `kl + ku >= 15` | T: column chunks; N: partials |
| `ger` | `m*n > 2048*4`: up to 3; `> 20480*4`: all | column chunks |
| `symv`, `spmv` | `n >= 200` (rstd from [#710](https://github.com/randyos-org/rstd/issues/710); real `n >= 512` before, [#561](https://github.com/randyos-org/rstd/issues/561)); complex (`zsymv.c`, `zhpmv.c` for `hpmv`): `n < 50`: 1, `< 500`: 2 | column chunks, partials |
| `hemv` | `zhemv.c`: `n >= 362` (rstd: 50-column chunks, [#706](https://github.com/randyos-org/rstd/issues/706)) | same |
| `sbmv`, `hbmv` | none upstream; `gbmv`'s for `kl = ku = k`, in a family of their own (`vortexm4`: rstd's own at `k = 32`, real serial below n = 3072, `c` below 1024, `z` below 512, [#881](https://github.com/randyos-org/rstd/issues/881)) | same |
| `trmv` | `n < 50`: 1, `< 500`: 2; complex `n*n > 36*s*s*4`, `< 64*s*s*4`: 2 | same |
| `tbmv`, `tpmv` | `n < 50`: 1, `< 500`: 2 | same |
| `syr`, `spr`, `syr2`, `spr2` (real and complex symmetric) | `n < 50`: 1, `< 500`: 2 | sqrt-balanced column chunks |
| `her`, `hpr`, `her2`, `hpr2` | `n < 100`: 1 | same |
| `axpy` / `scal` / `swap` | `n > 10000` (`vortexm4`: rstd's own, 5000-element chunks, at most 2, 4 and 6 workers to 20000, 40000 and 70000, [#728](https://github.com/randyos-org/rstd/issues/728)) / `n > 1048576` / `n >= 8 MiB / sizeof(T)` | range chunks |
| `copy` | `copy_thunderx2t99.c`: `n > 10000` | range chunks |
| `dot`, `asum`, `sum`, `rot` | x86_64 kernels: `n > 10000` (dot; `vortexm4` as `axpy`), `> 100000` | range chunks, ordered combine |
| extremes, indices | `iamax_thunderx2t99.c`, `izamax_thunderx2t99.c`: `n > 10000` | range chunks, exact fold |
| `omatcopy` (`f32`, `f64`) | `omatcopy.c`: `rows * cols >= 65536 * 4`; transposed, at most `cols / 32` bands | bands of `A`'s columns, 32 wide at least where transposed |

The level-3 rows decide whether to thread and the most workers; each call then takes at most one worker per `team_grain` of its real multiply-adds (`threading/grain.zig`'s `crew`, as inside `potrf` ([LAPACK](#lapack))), the public routines and LAPACK's own calls of them (`blas_calls.zig`, `relapack.zig`) alike, through `blas3/threaded.zig`'s `gemmWorkers` and its siblings: `gemm` `m * n * k`, `symm` `m * n * ka`, `syr2k` and `syrk` `(n+1)nk`, `trsm` and `trmm` all of `m * n * ka`, twice the products of `syrk`, `trsm` and `trmm`, as their drivers run well under `gemm`'s rate per product (half started teams too late at 128; `syrk` counted half until [#1466](https://github.com/randyos-org/rstd/issues/1466), when twice ran order 128 `d` 1.2 to 1.3 times faster on the M6). OpenBLAS's workers spin between calls and lose nothing below it; a team here started per call before the pool ([#710](https://github.com/randyos-org/rstd/issues/710)), and on the M6 (`vortexm4`, 12 CPUs) the default workers ran order 64 `symm` at a fifth of one worker's rate and `gemm` at 128 at 0.6 ([#591](https://github.com/randyos-org/rstd/issues/591)). On the pool the M6 retimed the grain ([#1465](https://github.com/randyos-org/rstd/issues/1465), 2026-12-21, macOS at 12 workers and its Linux VM at 6): from 1000000 to 250000, order 64 complex `gemm`, `symm`, `trmm` and `trsm` ran 2.0 to 2.5 times faster, order 128 real `symm`, `syrk`, `trmm` and `trsm` 1.1 to 2.0 times, and `lauum`, `potri` and complex `unmqr` and `unmlq` at 256 1.1 to 1.6 times, with nothing slower past run-to-run noise. 62500 gained more at order 64 but lost at 128 on macOS (`symm` s 0.88 of 250000's rate, `syrk` s 0.75), where its 12 workers include the efficiency cores. So the first four workers of a call need only a quarter of `team_grain` (`small_grain`, `teamCrew`; [#1476](https://github.com/randyos-org/rstd/issues/1476)): an order 64 real call takes 4 workers, order 128 keeps 8 (4 on Windows, whose `team_grain` adds none: there `small_grain` is 62500 on its own, and on Zen 3 order 64 to 128 ran 1.3 to 2.3 times as fast at 4, 8 and 16 workers, [#721](https://github.com/randyos-org/rstd/issues/721)). On the M6 (two rounds, macOS at 12 workers, the Linux VM at 6) order 64 real `symm` and `trsm` ran 1.7 to 2.2 times faster, `trmm` 1.25 to 1.5, complex `syrk` 1.3 to 1.5, and at 128 complex `lauum` 1.2 to 1.4 and `unmqr` and `unmlq` 1.2 to 1.4; on the VM only, `geqrf` d 128 and `getrf` c 128 ran 0.91 and 0.92 of the old rate.

Level 2 caps the same way by bytes, as its calls are memory bound: `ger`, `symv` and `hemv` take at most one worker per `matrix_grain` (160 KiB) of their matrix, the whole square for `symv` and `hemv` (`threading/grain.zig`'s `share`). Where that is one worker at any count, `symv` and `hemv` run as one chunk, as chunks on one worker only add partial vectors to fold: complex `symv`, chunked from n = 50 by `zsymv.c`'s rule, ran at 0.77 to 0.89 of its kernel's rate at n = 64 to 192 on Haswell, 0.88 to 0.96 as one chunk ([#1303](https://github.com/randyos-org/rstd/issues/1303)). On the M6 at 4 MiB they peaked at 4 to 8 workers and lost past them, where OpenBLAS gained to 12, and complex `symv` at n = 64 ran half one worker's rate on two ([#707](https://github.com/randyos-org/rstd/issues/707)). That grain was 640 KiB while each worker cost its start; on the pool 160 KiB ran `ger` s 1024 at 114 GFLOP/s against 86, complex `symv` at 724 155 against 117 ([#710](https://github.com/randyos-org/rstd/issues/710)).

The `copy` and extremes rows are OpenBLAS's ThunderX2 kernels' own, taken as defaults for every
core; the others are its generic interfaces' or x86_64 kernels'. Upstream threads `dot` only in
those kernels: x86_64's `ddot.c` and `zdot.c` and arm64's `dot.c` (`s` and `d`, where a core
builds it) above 10000; x86_64's `sdot.c` and `cdot.c`, arm64's `dot.S` and every `dsdot` stay
serial. Rstd's `dot` row holds for every precision and core. The generic thresholds apply
with `GEMM_MULTITHREAD_THRESHOLD = 4` as a comptime constant,
together with OpenBLAS's per-core overrides (`neoversev1`/`v2` in `interface/gemm.c` and
`gemv.c`, `a64fx` and `neoversev1` in `arm64/dot.c`). Complex routines have their own
constants; `threading/__root__.zig`'s `rule` holds them all. These are defaults; per-core tables derived from rstd's own benchmarks will
replace them, and the chunk sizes, later. `switch_ratio` already lives in each core's blocking table
(`blas3/gemm/params/__root__.zig`), unread so far ([#696](https://github.com/randyos-org/rstd/issues/696)). M ranges round to `unroll_m` and a cache line to avoid false
sharing in `C`. The rank-update cut-offs only pick the thread count; their serial small-`n`
paths are already ported ([`design.md`](../../linalg/design.md), Level 2).

### Memory

All scratch is allocated by the caller before any task starts, in one `alignedAlloc` sized
for `w` workers: level 3 packing buffers (`P x Q` elements per worker, and per `jc` group a
slice of `B` as wide as the widest group, at most `R`, each on a cache line; for `trmm` and
`trsm`, the serial driver's space per part) and `gemv`'s buffer per chunk. The level-2 products
that fold take one allocation for every chunk's partial vector and another for every chunk's
kernel buffer (`symv`, `hemv`, `trmv`); a chunk zeroes its own vector when it starts. Tasks are
therefore infallible, and the allocator need not be thread safe. Level 1, `ger`, transposed
`gbmv` and the rank updates need none beyond their serial copies of strided vectors, made before
any task starts. Task
arguments are a pointer to the shared job plus a worker index; `Group.concurrent` copies them with
the `Io`'s own allocator, and fails if that allocation does, leaving the work to those started.
The pool keeps them in the call's `Crew`, 64 bytes a task, and allocates nothing.

### Errors and cancellation

- **Out of memory.** `error.OutOfMemory` propagates to the caller with nothing started. The
  routine never retries with fewer workers or serially: the caller decides, per Zig's
  allocator convention, and memory pressure never shows up as an unexplained slowdown.
- **Cancellation.** Every routine that takes `io` has `error.Canceled` in its error set (all
  but the scalar `rotg`, `zrotg` and `rotmg`). Workers check for cancellation at chunk
  boundaries and while waiting; on cancellation the routine stops its workers, waits for them
  to finish, and returns `error.Canceled`. The output is then
  undefined (for `gemm`, `C` may be partly scaled and partly computed), and the routine docs
  say so. Level 3 workers waiting at a barrier are canceled with the group; the bounded spin
brings each to its cancelable futex wait.
- **Inline tasks.** A task the `Io` runs inline shares the caller's cancellation, and `Group`
  drops a task's `error.Canceled`, so a worker that takes one calls `io.recancel()`. An `Io`
  whose `checkCancel` is `Io.unreachableCheckCancel` (`Io.failing`, UEFI's) has no
  cancellation; workers skip the check there.
- **Pool workers.** The `Io` never cancels a pool worker, which is not its thread. When the caller is canceled it sets its `Crew`'s abort and waits: `threading.checkCancel` fails on a worker whose call aborted, a worker waiting on a `Signal` or `Barrier` sleeps 1 ms at a time and looks, and `threading.recancel` does nothing on a pool worker, as `Io.Threaded`'s `recancel` would fault there.

### Futures on `Dispatch`

With worker threads std's `Group` crashes on `Io.Evented`, `Uring` and `Dispatch` alike
([#208](https://github.com/randyos-org/rstd/issues/208)). On `Dispatch` (macOS), `forEach` and `team` start their tasks as
plain futures instead (`threading/tasks.zig`'s `Tasks`, `Futures`); every other `Io` keeps `Group`.
`usesFutures` matches the `Io`'s vtable, under the comptime switch `dispatch_futures`. The
futures act as `Group` does: past 64 tasks `async` runs inline and `concurrent` fails;
`await` waits cancelably on a count of unfinished tasks, and a cancel there reaches each task
through the caller's deferred `cancel`. Tasks re-arm cancellation as before, and the chunks
and their fold are unchanged, so the bits are too. `Uring`'s futures are reused too early
([#209](https://github.com/randyos-org/rstd/issues/209)), so a multithreaded `Uring` stays unsupported.

`Dispatch` also asserts, now and then, when a cancel meets a wake of a fiber asleep on a futex ([#674](https://github.com/randyos-org/rstd/issues/674)). So there a `Signal` wait, the caller's and every worker's, never sleeps cancelably: it checks for cancellation (`threading.checkCancel`), then sleeps 1 ms at a time with cancellation blocked (`swapCancelProtection`), and looks again. A cancel takes effect within about a millisecond, as `error.Canceled` from the same places as before. **Revert:** once std fixes the race, go back to the plain `futexWait`.

A fiber that sleeps or wakes others may resume on another thread, and the control state
stays with the thread ([#210](https://github.com/randyos-org/rstd/issues/210)); `Dispatch` moves even the caller. On the M6,
level 3 under rounding toward zero lost its bits that way. So a level 3 worker holds the
caller's `FpState` only while it runs (`threading.Lent`): around each futex wait and wake it
gives its thread's own state back, and takes the caller's again after. The caller re-adopts
its own state after each of those and after its tasks end, so it keeps it wherever it
resumes. Level 1 and 2 workers neither wait nor wake inside a task.

**Revert:** once `zig build ssh-repro-group-aarch64-macos` (std only,
`tools/probe/evented_group_repro.zig`) passes on a new toolchain, set `dispatch_futures` false and
delete `Tasks`' futures path.

### Single-threaded builds and freestanding targets

Threading compiles out only under `builtin.single_threaded`: such builds take a comptime
serial path that never references `Io.Group`, over the same chunks. Freestanding and UEFI are not forced serial, so
a multithreaded freestanding build (for example a RandyOS kernel with its own `Io`) can
thread. The freestanding rigs build `single_threaded` and report one CPU but for the multicore
ones (Verification); UEFI's `Io` runs tasks inline.

### Vendor backends

A backend that delegates to a vendor library (Apple's Accelerate on macOS) must meet the
same reproducibility requirement. If the library's own threading changes its results, rstd
runs it single-threaded. Accelerate's does (its threaded `gemv` rounds otherwise), and Apple
documents no mode that keeps its bits across thread counts (MKL has one, CNR), so
`apple_accel.load` makes it single-threaded for the process and the loading thread; every other
thread sets its own model (`singleThreadHere`) on its first call into it
([`design.md`](../../linalg/design.md#apple-accelerate)).

Rstd's workers parallelize around it (`apple_accel/split.zig`), under the rules above:

- **Parts by size.** Above the routine's threshold (`threading.rule`, as for rstd's kernels) a
  routed call splits into chunks of its output (`threading.plan`), each one Accelerate call on
  the worker that claims it. Accelerate's single-threaded calls gave the same bits on every
  thread (`_test/apple_accel/routing.zig`), so no result depends on the worker count.
- **Split at one worker too.** Unlike rstd's element-wise kernels, whose paths rstd knows, a
  split call is split whatever the worker count: Accelerate's paths at a part's edges are its
  own. So a call past one chunk differs in its low bits from one Accelerate call, and matches
  across worker counts by construction.
- **What splits.** `copy`, `swap`, `scal`, `rot`, `axpy` (1024-element parts, rstd's level-1
  quantum); `dot`, `dotc`, `dsdot` and `asum`, their partials folded in chunk order (`f32` in
  `f64`, rounded once, as rstd's own); `gemv` (rows of `y`, or columns with a transpose), `ger`
  (columns); `gemm` (columns of `C` if it has as many as rows, else rows), `symm` and `hemm`
  (columns of `C` with `S` on the left, else rows), `trmm` and `trsm` (`B`'s columns on the
  left, rows on the right), on 64-row or column parts, rstd's level-2 quantum.
- **Level 3 on arm64, one call.** On the M6 one Accelerate call ran level 3 as fast as its parts or faster on 1 and 12 workers but for a few complex rows (the parts led by up to 14%), up to 2.6 times (`trmm`), where on the Intel Mac the parts gain 1.5 to 4.3 times at 6 workers. Our reading: Accelerate runs level 3 on the matrix units its cores share, so more workers add little and smaller calls lose ([#729](https://github.com/randyos-org/rstd/issues/729)). So on arm64 `gemm`, `symm`, `hemm`, `trmm` and `trsm` make one call at any size (`split3`); the bits are one for any worker count all the same.
- **Level 2 on arm64, one call to 8 MB.** A routed `gemv` or `ger` whose `A` is at most 8 MB makes one call there (`split2`), as `interface/gemv.c` runs `vortexm4` on one thread to 8 MB: on the M6 the parts lost to one call under it (to 0.47) and gained past it (to 1.45; [#838](https://github.com/randyos-org/rstd/issues/838)).
- **What does not.** Each part must be a call of the same routine. The partial-vector products
  (`symv`, `trmv` and the rest), the rank updates and the rank-k updates keep one triangle, so
  their parts would be other routines or a fold rstd does not have for them; `gbmv`, `nrm2`
  (as rstd's own), `rotm` and `axpby` (not threaded upstream) make one call too. A zero stride
  makes one call, as rstd's own.

### Guardrails

Reproducibility:

- **Bit-identical on a core.** On a given build and core, a routine's bits depend on its
  arguments only. A change that breaks this is a bug, whatever it gains in speed.
- **One contract across cores.** Each routine has one numerical contract on every core; cores
  differ in rounding only. A threaded path keeps its serial path's contract.
- **Split inputs.** Chunk sizes, thresholds and the level-3 `Q` read the problem size and the
  core only, never the CPU count, `OPENBLAS_NUM_THREADS` or the `Io`'s limits. Thread-count
  blocking sets (LA464's) may change `P` and `R`, never `Q`.
- **Same chunks everywhere.** Above a threshold, a `single_threaded` build and an `Io` that runs
  tasks inline combine the same chunks in the same order as a threaded run.
- **Partition edges.** Level-3 partitions round `M` ranges to `unroll_m` and `N` ranges to
  `unroll_n`, so no element moves between a full tile and a tail path.
- **No address dependence.** No kernel's bits follow an operand's alignment (`vector.peels`), so
  a chunk may start anywhere.
- **The caller's control state.** Threads do not inherit floating-point control state (x86
  Windows starts them at 53-bit x87 precision, 0x27f, where a MinGW main thread has 64-bit,
  0x37f; on x86 and x64 a test in `FpState.zig` checks a new thread's; x64's convention fixes 0x27f at start,
  Microsoft, "x64 calling convention", FPCSR, <https://learn.microsoft.com/en-us/cpp/build/x64-calling-convention>;
  MinGW's `crtexe.c:216` runs `_fpreset`, an `fninit`, in Zig's `lib/libc/mingw/crt`, but not on
  an exe's new threads, `tlssup.c:84`). Every task enters through `team`'s worker or `Region.work`; `team` and `forEachIn`
  capture `FpState` on the caller, and each task's first step adopts it, restoring its
  thread's own when it ends. Only control bits move: exception flags stay per thread, and the
  caller's state is never changed ([`design.md`](../../linalg/design.md), Settled decisions).
- **The caller's QoS class (macOS).** macOS places a thread by its quality-of-service class, so a default-class worker of a user-interactive caller lands on an Efficiency core. `team` and `forEachIn` capture the caller's class, and each task raises its thread to it when that is higher and keeps it (`threading/Qos.zig`), since one task is too short for macOS to move a thread. Never above the caller's class; a pool thread keeps the highest class any rstd caller on it had. On the M6, +5 to +24% at 6 and 12 threads ([#691](https://github.com/randyos-org/rstd/issues/691)).

Memory safety for concurrent work:

- **Await before free.** A routine waits for every task it spawned, on every exit path
  (success, error, cancellation), before it frees or returns anything a task touches. `await`
  may return `error.Canceled` early; `cancel` returns only once every task has run.
- **`defer` order.** Scratch is allocated and its free deferred before the group exists, and
  `group.cancel` is deferred after, so it runs first:

  ```zig
  const work = try allocator.alloc(T, len); // before any task starts
  defer allocator.free(work); // runs last
  var group: Io.Group = .init;
  defer group.cancel(io); // runs first; every task has run
  ```

- **Caller-owned buffers.** The routine that opens the parallel region owns every buffer its
  tasks use: operands, scratch and per-chunk partials. Tasks borrow slices of them, allocate
  nothing and free nothing; a task's arguments point only at memory that lives until the region
  closes.
- **Disjoint writes.** Each output element and each partial has one writer; a shared packed
  buffer is written between two barriers and read only after the second.
- **Never unload a library.** A dynamically loaded library is never closed: Accelerate's table
  points into it, and any thread may be calling through it (`src/dll.zig`).

## Alternatives considered

| Alternative | Reason not chosen |
| --- | --- |
| A `blas.Threads { io, max }` parameter | No std precedent; the cap it carried belongs to the `Io` or `OPENBLAS_NUM_THREADS` |
| A process-global `Io` (`blas.setThreads`) | The owner may deinit it; parallel tests contend for it; hides a dependency |
| Adding `io` only as routines gain threading | Breaks signatures repeatedly; one change instead |
| Splitting levels 1 and 2 by thread count, as OpenBLAS | Results then depend on the thread count and machine |
| Sizing work from the `Io`'s limits | The `Io` interface does not expose them; reading `Io.Threaded` fields breaks other `Io`s |
| Independent level 3 tiles via `Group.async` | Redundant packing; BLIS's shared packed `B` is followed instead |
| OpenBLAS's `level3_thread.c` flags for level 3 | Prototyped: within a few percent of BLIS's barriers, at twice the code and `2 * tm` waits per slice |
| Two `B` buffers and one barrier per slice | BLIS meets twice around one buffer: half the `B` memory |
| Unbounded spinning, as BLIS and OpenBLAS | Stalls a fiber `Io` and cancellation |
| Retrying serially on `OutOfMemory` | Hides memory pressure and makes speed unpredictable; the serial path can fail too |
| Blocking cancellation for the call | Long calls could not be abandoned |
| Forcing serial on freestanding and UEFI | Rules out multithreaded freestanding builds |

## Verification

What the tests check today, and where they run:

- **Everywhere, rigs included** (`threading/_test/`): chunking, rules and their per-core
  overrides, the worker count, chunks that ignore the CPU count and the ceiling, and the
  ordered combine in several claim orders. The single-threaded builds check that they resolve
  to one worker over the same chunks.
- **Hosted and multicore kernels** (native Windows; `qemu-test-linux-*` at `-smp 4`;
  `ssh-test-aarch64-macos`; `qemu-test-x86_64-smp`, `-aarch64-smp`), on `_test/io.zig`'s `TestIo`:
  `Io.Threaded`, or the kernel's cores (Freestanding, below):
  - Level 3 (`blas3/threaded.zig`): every threaded routine against the serial driver, bit
    for bit, at 1 to 9 workers. The shapes cross every block, panel and triangle edge, with
    every transpose and option, on `check.zig`'s shrunk blocking and a NaN-poisoning
    allocator. `C` carries guard bands that must keep their sentinel. Each case runs on
    `Io.failing` and on `Io.Threaded` with limits 0, 3 and 8 (oversubscribed), and on macOS
    also on `Io.Dispatch` with its own pool (`_test/io.zig`'s `evented_workers`). The public
    routines thread above their thresholds and keep those bits; on macOS with Accelerate
    routing off, so rstd's threading runs.
  - Levels 1 and 2 (`blas1/interface/__root__.zig`, `_test/blas2/threaded.zig`): every threaded
    routine at 3 and 8 CPUs, on a threaded `Io` and on an inline one, against one worker,
    on every linked core. `test_serial_max` makes small problems take many chunks. The
    products that fold partial vectors also stay within rounding of one chunk's order.
  - Control state: workers adopt the caller's rounding and flush to zero, on `Dispatch`
    too, where fibers change threads.
  - Cancellation: a canceled region and a canceled `gemm` return `error.Canceled` only
    once no worker runs; the `gemm` hosted only, since a thread of its own releases the
    kernel it holds. `std.testing.allocator` checks every free.
  - A concurrent task runs on a thread of its own, with a fresh copy of the thread-locals.
- **Split inputs:** each core's `Q`, at every precision, is the same at 0, 1, 2, 3 and 64
  threads (`_test/blas3/params.zig`, `checkCore`); only LA464's `P` and `R` move. The level 3 tests
  record the depth of every `gemm`, `trsm` and `trmm` kernel call, so each packed slice's
  `Q`. A threaded run must see the depths the serial driver sees, at every worker count.
  Level 1 and 2 chunks ignore the CPU count and the ceiling (above).
- **Races** (`race stress` in the test names): `_test/io.zig`'s `stress_rounds` (1000) rounds per
  level at 2 to 8 workers, on `TestIo`, each checked bit for bit against one worker.
  Strided vectors' gaps and `A`'s and `C`'s leading-dimension padding are guard bands, and
  scratch comes NaN-poisoned. Level 1 runs `axpy`, `dot` and `iamax`. Level 2 runs `gemv`
  by columns, `ger`, `syr2` and `symv`, whose partial vectors fold. Level 3 runs `gemm`
  with shared packed `B`, `syr2k` and `trsm`. They are meant for the weak-memory rigs
  (`qemu-test-linux-aarch64`, `-powerpc64le`, `-riscv64`, all `-smp 4`; `aarch64-smp`) and
  the M6. A
  filter of `race stress` runs them alone.
- **TSan:** `-Drstd-tsan` builds the `linux-gnu` tests with TSan; the x86_64 and aarch64
  Linux rigs then run them on glibc from Nix ([#178](https://github.com/randyos-org/rstd/issues/178) has why not musl or
  macOS). On `qemu-test-linux-aarch64` (HVF) the `threading` and level-3 threaded tests
  report no race (2026-10-30); the fiber-`Io` test is killed by signal 9 under TSan, so it
  is left out. Under it `qemu-test-linux-aarch64` runs in four parts (`-Dqemu-test-part=` `blas1-2`, `blas3`, `lapack` or `rest`, every test the others leave out), one per CI leg ([#412](https://github.com/randyos-org/rstd/issues/412)).
- **Freestanding:** the kernel rigs build `single_threaded` but for `x86_64-smp` and
  `aarch64-smp` (`cpus` in `build/qemu/machines/__root__.zig`), which run the threaded tests above
  (`smp_filters`) on four cores; `rstd-check-uefi` keeps UEFI compiling. In those kernels
  (`test/qemu/smp/__root__.zig`):
  - the boot core starts the others by INIT-SIPI-SIPI (x86_64, the count from QEMU's
    fw_cfg) or PSCI `CPU_ON` (aarch64), each on a stack of its own;
  - each core gets a copy of the TLS image the linker script bounds, since std's
    `debug.zig` keeps `panic_stage` thread-local once a build is not `single_threaded`;
  - `Pool`, an `Io`, hands a future or group task to an idle core, or to none: past its
    limits or with every core busy, `async` runs inline and `concurrent` fails, as on
    `Io.Threaded`;
  - futex waits poll the word and the task's cancel, sleeping in `wfe` or `mwait` until a
    wake or a cancel rings the core.
- **`Dispatch` with its pool** (`ssh-test-aarch64-macos`): the `threading` and level 3
  tests above, race stress and cancellation included, on the futures path
  (2026-10-30).
- **Not yet:** a multithreaded `Uring`, unsupported (Open issues).

## Level 3 measurements

Two prototypes (`wip/l3proto`) threaded real `gemm` before step 2, both over the serial
driver's packing, kernels and `Blocking.split` and both started through `threading.team`:

- **(A) OpenBLAS**, a port of `level3_thread.c`: the `CNAME` grid; each worker packs two halves
  of its share of its N group's `B`, publishes each with a step number, and its readers
  release it through a count. Per slice a worker waits up to `2 * (tm - 1)` times for halves
  and twice for releases. 172 lines.
- **(B) BLIS**, from `docs/Multithreading.md`: `jc x ic` ways; the `ic` workers of a `jc` group
  pack each slice of `B` together into one of two buffers and meet at one barrier per slice.
  93 lines.

Both matched `driver.gemm` bit for bit. Row ranges must start on `unroll_m`: unrounded ones
change the last bits (row tails narrower than a vector go through `thin`); columns may split
anywhere. (B), reworked to BLIS's one buffer and two barriers, fused and with bounded spinning,
is `blas3/threaded.zig`; (A) was dropped.

GFLOPS of the prototypes on this Zen 3 (8 cores, 16 threads, core `zen`, portable Zig tiles),
`C = A * B` square, `NN`, by workers; mean of two quiet runs of medians of 9 to 25 interleaved
calls:

| Type | n | serial | A 2 | B 2 | A 4 | B 4 | A 8 | B 8 | A 16 | B 16 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `f64` | 256 | 36 | 63 | 62 | 90 | 88 | 94 | 91 | 79 | 76 |
| `f64` | 512 | 36 | 70 | 71 | 124 | 113 | 143 | 141 | 147 | 156 |
| `f64` | 1000 | 39 | 81 | 76 | 136 | 120 | 134 | 134 | 186 | 155 |
| `f64` | 2000 | 50 | 82 | 82 | 129 | 126 | 154 | 147 | 162 | 155 |
| `f32` | 256 | 74 | 127 | 126 | 181 | 172 | 157 | 149 | 112 | 104 |
| `f32` | 512 | 82 | 147 | 154 | 253 | 264 | 295 | 294 | 359 | 343 |
| `f32` | 1000 | 78 | 175 | 172 | 312 | 274 | 324 | 310 | 422 | 403 |
| `f32` | 2000 | 101 | 191 | 186 | 319 | 294 | 384 | 349 | 414 | 373 |

(A) led by 0 to 5% at most points and by 10 to 17% at a few (4 or 16 workers, `n` of 1000 and
2000). Both scaled alike past 4 workers, so the limit there is shared (blocking, kernels,
memory), not the protocol.

`blas3/threaded.zig` as shipped, the same machine and bench (then the test `l3thread bench`, built with
`zig test -O fast`, since `rstd-test` builds the tests `debug` whatever `-Doptimize` says; now
[`tools/blasbench`](../../../../tools/blasbench/readme.md)'s `l3thread` section, where a count is a ceiling),
2026-10-29; medians of four quiet runs, each a median of 9 to 25 interleaved calls:

| Type | n | serial | 2 | 4 | 8 | 16 |
| --- | --- | --- | --- | --- | --- | --- |
| `f64` | 256 | 36 | 65 | 91 | 96 | 74 |
| `f64` | 512 | 36 | 69 | 107 | 136 | 165 |
| `f64` | 1000 | 39 | 75 | 106 | 133 | 160 |
| `f64` | 2000 | 44 | 53 | 86 | 126 | 145 |
| `f32` | 256 | 68 | 91 | 113 | 113 | 89 |
| `f32` | 512 | 79 | 92 | 150 | 210 | 268 |
| `f32` | 1000 | 77 | 109 | 179 | 252 | 413 |
| `f32` | 2000 | 94 | 109 | 174 | 259 | 357 |

At 8 and 16 workers this is within 5% of (B) at most points (`f64` 1000 at 16: 160 against
155; `f32` 2000 at 16: 357 against 373), above it at 512, and below at `f64` 2000 at 8 (126
against 147). At 2 and 4 workers it is well below (B) here, but not in every run: two earlier
quiet runs that day had 2 and 4 workers 40 to 80% faster (`f64` 2000: 77 and 121) and 8 and 16
alike. The four runs agree with each other, so the difference is the machine's state, most
likely where Windows puts two to four threads (one core's SMT pair or two cores), which
`Io.Threaded` does not control. Fused packing against packing first, over those six runs, is a
wash to 4% ahead (geometric mean of the 32 cells per run).

## Implementation plan

1. **Signatures and plumbing** (done): `io: Io` on every public routine but the scalar
   `rotg`, `zrotg` and `rotmg`, with `error.Canceled` in their error sets; in `threading/__root__.zig`,
   the cached CPU count (`blas.config.cpu_count`) and ceiling (`Config.threadCeiling`),
   thresholds (`rule`), chunking (`Chunks`, `plan`), the claim loop (`forEach`) and ordered
   combine (`reduce`), with their unit tests.
2. **`gemm`** (done), every precision: BLIS's ways and shared packed `B` through
   `Group.concurrent`, with the start barrier, bounded spinning, the serial fallback and the
   public interface's threshold.
3. **Level 1** (done): `copy`, `swap`, `scal`, `rot`, `axpy`, the dots, `asum`, `sum` and the
   extremes; `nrm2` stays serial.
4. **Level 2** (done): `gemv`, `ger`, the rank updates and transposed `gbmv`; the symmetric,
   triangular, banded and packed products and untransposed `gbmv` by partial vectors.
5. **Remaining level 3** (done): `symm`, `hemm` and the rank-k updates over the same
   driver, and `gemmt`; `trmm` and `trsm` by panels of `B`.
6. **LAPACK** (done): `potrf`, `potri`, `trtri`, `lauum` by size-picked parallel algorithms,
   `getrf`'s lookahead, and `getrs`, `gesv`, `trtrs` through the drivers.

## Open issues

- Level 3 on `Io.Evented`: `gemm` keeps its bits on `Uring` with every fiber on the caller's
  thread (`thread_limit = 0`, `qemu-test-linux-x86_64`), the case an unbounded spin would
  hang. With worker threads std's `Group` crashes on `Uring` and `Dispatch` (macOS), and
  `Uring` reuses fibers too early ([#209](https://github.com/randyos-org/rstd/issues/209)): `Dispatch` runs on futures
  until `Group` is fixed (Futures on `Dispatch`), and threaded BLAS on a multithreaded `Uring`
  is unsupported. `Signal` wakes `maxInt(i32)`, since `Uring` wakes one for `maxInt(u32)`.
  Windows has no `Evented`.
- Thresholds and chunk sizes are OpenBLAS's defaults until rstd's own per-core benchmarks
  exist.
- The partial vectors cost up to one `y` per chunk (64) and a fold of them; `spmv`, `zspmv`,
  `sbmv`, `zsbmv` and `zhbmv` take their thresholds from their siblings' (OpenBLAS threads them
  at any size). Both await rstd's own benchmarks.
