//! The work a team needs per worker (`threading.md`).

const sysinfo = @import("builtin");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;

/// Real multiply-adds (a complex one counts four) a level-3 call needs per
/// worker, public (#591) or inside a threaded routine (#546). Measured, not
/// upstream's (`threading.md`): on the pool the M6 gains from 250000 on
/// macOS (12 workers) and Linux (6), where 1000000 left order 64 complex
/// `gemm` on one worker at 0.4 of OpenBLAS (#1465); on Zen 3 (Windows) at 16
/// workers 1000000 and 250000 ran `getrf`, `potrf` and `geqrf` at 256 to 512
/// down to 0.3 to 0.7 of this rate (#721); on Zen 5 (Linux, 32 workers)
/// 250000 ran threaded level 3 and LAPACK at 128 to 512 up to 4 times slower
/// than 2000000, which gained 11% over the rows (#1659); upstream's workers
/// spin between calls. Elsewhere the M6's, unmeasured. No result depends on it.
pub const team_grain: u64 = if (sysinfo.target.os.tag == .windows) 4_000_000 else if (sysinfo.target.cpu.arch == .x86_64) 2_000_000 else 250_000;

/// Where `team_grain` is the large one: Windows and x86_64.
const large_grain = sysinfo.target.os.tag == .windows or sysinfo.target.cpu.arch == .x86_64;

/// A public level-3 call's first `small_crew` workers need only this many
/// real multiply-adds each: on the M6 order 64 real `symm`, `trmm` and `trsm`
/// ran up to twice as fast on 4 workers as on `team_grain`'s one, while
/// order 128 lost with 12 at this grain (#1476); on Zen 3 (Windows) order 64
/// to 128 ran 1.3 to 2.3 times as fast at 4, 8 and 16 workers (#721), and on
/// Zen 5 (Linux) order 64 to 128 real `trsm` and `trmm` up to twice (#1659).
pub const small_grain: u64 = if (large_grain) 62_500 else team_grain / 4;

/// `trtri`'s calls' grain, with no `small_crew` cap (`lapack/triangular.zig`,
/// #1486). On Zen 3 (Windows) at 16 workers `small_grain` ran `potri` s 512
/// at 0.4 of `team_grain`'s rate (#721); on Zen 5 (Linux) a quarter of
/// `team_grain` ran `trtri` at 256 to 512 1.3 to 2.8 times as fast as
/// `small_grain`, but for z 512 (0.9) (#1659).
pub const trtri_grain: u64 = if (sysinfo.target.os.tag == .windows) team_grain else if (large_grain) team_grain / 4 else small_grain;

/// The workers `small_grain` may give a call.
pub const small_crew: u32 = 4;

/// Bytes of matrix a level-2 call (`ger`, `symv`, `hemv`) needs per worker.
/// Measured on the M6, not upstream's: memory bound, they lose past one
/// worker a grain (#707); on the pool (#710) 160 KiB beat 640 there.
pub const matrix_grain: u64 = 160 * 1024;

/// The workers a level-3 call of `madds` real multiply-adds (a complex one
/// counting four) takes: `want`, at most one per `grain`. The drivers give
/// the same bits for any count, so this changes none.
pub fn crew(comptime T: type, want: u32, grain: u64, madds: u64) u32 {
    const each: u64 = if (comptime types.isComplex(T)) 4 else 1;
    return share(want, grain, madds *| each);
}

/// `crew` at `team_grain`, or up to `small_crew` workers at `small_grain`
/// where that gives more: a public level-3 call's workers.
pub fn teamCrew(comptime T: type, want: u32, madds: u64) u32 {
    return @max(crew(T, want, team_grain, madds), crew(T, @min(want, small_crew), small_grain, madds));
}

/// `want` workers, at most one per `grain` of `work`, at least one.
pub fn share(want: u32, grain: u64, work: u64) u32 {
    return @intCast(@min(want, @max(1, work / @max(grain, 1))));
}
