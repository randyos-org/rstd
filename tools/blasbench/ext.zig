//! The table-driven races of `lib2`, `lib3` and `lapack`.

const std = @import("std");
const rstd = @import("rstd");
const bb = @import("blas_bench.zig");
const kernels = @import("kernels.zig");
const libs = @import("libs.zig");
const rc = @import("ext/race.zig");
const e2 = @import("ext/level2.zig");
const ep = @import("ext/level2_products.zig");
const e3 = @import("ext/level3.zig");
const tp = @import("ext/tripanel.zig");
const sk = @import("ext/skinny.zig");
const sg = @import("ext/skinny_gemm.zig");
const sm = @import("ext/small_gemm.zig");
const el = @import("ext/lapack.zig");
const en = @import("ext/nonsym.zig");
const eu = @import("ext/unm.zig");
const eh = @import("ext/hermitian.zig");
const es = @import("ext/sylvester.zig");

const Io = std.Io;
const lapack = rstd.math.kernels.lapack;
const clock = bb.clock;
const l1_timing = bb.l1_timing;
const l3_timing = bb.l3_timing;
const precs = bb.precs;
const gemm_sizes = kernels.gemm_sizes;
const Col = libs.Col;
const lib_cols = libs.lib_cols;
const printHeader = libs.printHeader;
const sectionMark = libs.sectionMark;
const raceExt = rc.raceExt;
const Gbmv = e2.Gbmv;
const Ger = e2.Ger;
const Symv = e2.Symv;
const Trsv = e2.Trsv;
const Sbmv = ep.Sbmv;
const Spmv = ep.Spmv;
const Tbmv = ep.Tbmv;
const Trmv = ep.Trmv;
const Gemm3 = e3.Gemm3;
const Symm = e3.Symm;
const Syrk = e3.Syrk;
const Trmm = e3.Trmm;
const Trsm = e3.Trsm;
const TriPanel = tp.TriPanel;
const SkinnyGemv = sk.SkinnyGemv;
const SkinnyGemm = sg.SkinnyGemm;
const SmallGemm = sm.SmallGemm;
const Gbtrf = el.Gbtrf;
const Gees = en.Gees;
const Geev = en.Geev;
const GeevN = en.GeevN;
const Gehrd = el.Gehrd;
const Geqrf = el.Geqrf;
const Gesdd = el.Gesdd;
const Gesv = el.Gesv;
const Gesvd = el.Gesvd;
const Getrf = el.Getrf;
const Getrs = el.Getrs;
const Hetrf = eh.Hetrf;
const Hseqr = en.Hseqr;
const Lauum = el.Lauum;
const Potrf = el.Potrf;
const Potri = el.Potri;
const Syevd = el.Syevd;
const SyevdN = el.SyevdN;
const Sytrd = el.Sytrd;
const Sygst = eh.Sygst;
const Sytrf = el.Sytrf;
const Tgsyl = el.Tgsyl;
const Trsyl = es.Trsyl;
const Trtri = el.Trtri;
const Unmlq = eu.Unm(true);
const Unmqr = eu.Unm(false);

// ---- table-driven races ------------------------------------------------------
//
// The routines beyond `gemv` and `gemm` (`ext_l2`, `ext_l3`) and LAPACK
// (`lapack_ops`), one entry each, a struct of declarations:
//
// - `name`; `shape` (`Shape`); `fill` (`A`'s `Fill`, default `general`);
//   `prep` (`Prep`, default `none`); `restore` (what a call overwrites and
//   must find fresh again; default none, it accumulates); `out` (the `Buf`
//   checked, compared and hashed); `cols` (`out`'s columns where it is `b`
//   or `c` of an `mm` shape, default n); `level` (default its table's);
//   `band_rows` (a `band` shape's, default `2 band_k + 1`); `band_terms`
//   (terms of one output entry of a band, default `band_rows`); `rows` (`B`'s
//   and `C`'s of an `mm` shape, default n); `named_only` (races only when
//   `--only` names it); `complex_only` (races the complex types alone);
//   `real_only` (the real ones alone); `sizes` (its orders, default its
//   level's);
//   `no_eigen` (the Eigen shim lacks the call's form and would abort);
// - `flops(n)`, real; a complex call counts 4 times as many;
// - `sym(p)` (default `p.name ++ name`), `Sig(p)` and `lib(p, f, w)`: the
//   Fortran-ABI call (`lookupF`); a library without it shows `-`;
// - `rstd(p, w)`, absent until rstd has the routine; `has_rstd` gates one
//   written ahead of it;
// - `residual(p, w, i, j)`: `|want - got|` at output entry (i, j) and the
//   size of its terms, null off the stored part; without it only the
//   agreement with rstd is shown.
//
// Adding a routine is adding an entry to its table.

/// Where an entry's orders come from: `l2_bytes`, `gemm_sizes`,
/// `lapack_sizes`.
pub const Level = enum { l2, l3, lapack };

/// LAPACK's orders: `gemm_sizes` less the largest, where reference LAPACK
/// and `prepare` take many seconds a call.
pub const lapack_sizes = gemm_sizes[0 .. gemm_sizes.len - 1].*;

pub const Shape = enum {
    /// `A` n by n, `x` in `b` and `y` in `c`, n long; n from `l2_bytes`
    mv,
    /// `A` in band storage, `band_rows` by n; `x` and `y` as `mv`; n from
    /// `l2_bytes` over the rows
    band,
    /// `A`, `B` and `C` n by n
    mm,
};

/// `gbmv`'s and `gbtrf`'s `kl` and `ku`.
pub const band_k = 32;

pub const Fill = enum {
    /// every float in [-1, 1]
    general,
    /// `general` with 2n added to the diagonal's real parts: strictly
    /// diagonally dominant by rows and columns, so LU with partial pivoting
    /// exchanges no rows and every triangle is well conditioned
    dominant,
    /// `dominant` made Hermitian (symmetric if real), its diagonal real:
    /// positive definite
    spd,
};

pub const Prep = enum {
    none,
    /// `A` replaced by its Cholesky factor `U`, `A = Uᴴ U` (`prepare`)
    potrf,
    /// `A` replaced by `L` and `U` of `A = L U`, pivots 1 to n (`dominant`
    /// takes no row exchange; `prepare`)
    getrf,
    /// `tgsyl`'s pencils (`work.pencils`): `A` and `D`, `B` and `E` upper
    /// triangular
    tgsyl,
    /// `A` zeroed below its subdiagonal: upper Hessenberg (`prepare`)
    hessenberg,
    /// `B` replaced by the Cholesky factor `U` of a Hermitian positive
    /// definite matrix, zero below it (`prepare`)
    sygst,
};

/// `orig` is `A` before `prep`; `a0`, `b0` and `c0` what each call starts
/// from; `s` singular values, eigenvalues or `tau`.
pub const Buf = enum { a, a0, orig, b, b0, c, c0, s, u, vt };

pub const Restore = struct { a: bool = false, b: bool = false, c: bool = false };

pub const Cols = enum { one, n };

/// The table-driven races' contestants: the libraries' Fortran-ABI routines
/// and rstd's public ones. `max_n` holds in level 3 and LAPACK only.
pub const ext_cols = lib_cols[0..libs.lib_count].* ++ [_]Col{
    .{ .label = "reference", .short = "ref", .lib = .reference, .max_n = 1024 },
    .{ .label = "eigen", .short = "eigen", .lib = .eigen },
    .{ .label = "aocl-libflame", .short = "aocl", .lib = .aoclflame },
};

pub const ext_l2 = .{ Ger, Symv, Trsv, Gbmv, Sbmv, Spmv, Tbmv, Trmv };
/// `trmm` and `trsm` on the panels of a blocked Householder back-transform
/// (issue #1067), named only: `trmm32n` to `trsm48c`.
const panels = blk: {
    var list: []const type = &.{};
    for (.{ false, true }) |solve| for (.{ 32, 48 }) |m| for (.{ false, true }) |trans| {
        list = list ++ .{TriPanel(solve, m, trans)};
    };
    break :blk list;
};
/// `gemv` on the skinny panels of the blocked bidiagonalization (issue
/// #1084), named only: `gemv1n` to `gemv32c`.
const skinny = blk: {
    var list: []const type = &.{};
    for (.{ 1, 2, 4, 8, 16, 32 }) |k| for (.{ false, true }) |trans| {
        list = list ++ .{SkinnyGemv(k, trans)};
    };
    break :blk list;
};
/// `gemm` on a blocked back-transform's panels (issue #900), named only:
/// `gemm32ct` to `gemm64nn`.
const skinny_gemm = blk: {
    var list: []const type = &.{};
    for (.{ 32, 48, 64 }) |k| for (.{ .ct, .nn }) |form| {
        list = list ++ .{SkinnyGemm(k, form)};
    };
    break :blk list;
};
/// `gemm` on OpenBLAS's small-matrix path (issue #1315), named only:
/// `gemm-small-nn` to `gemm-small-tt`.
const small_gemm = .{ SmallGemm(.nn), SmallGemm(.nt), SmallGemm(.tn), SmallGemm(.tt) };
pub const ext_l3 = .{ Gemm3, Symm, Syrk, Trmm, Trsm } ++ panels[0..panels.len].* ++ skinny[0..skinny.len].* ++ skinny_gemm[0..skinny_gemm.len].* ++ small_gemm;
/// rstd's LAPACK. An entry gates rstd's call on `@hasDecl`, so it races
/// once the routine lands; `Geqrf` races the libraries alone until its rstd
/// call is added (issue #120).
pub const lapack_ops = .{ Potrf, Getrf, Getrs, Gesv, Trtri, Potri, Lauum, Gesvd, Gesdd, Geqrf, Unmqr, Unmlq, Gehrd, Geev, GeevN, Gees, Hseqr, Syevd, SyevdN, Sytrd, Sytrf, Hetrf, Sygst, Gbtrf, Tgsyl, Trsyl };

pub fn libLapack(io: Io, gpa: std.mem.Allocator) !void {
    sectionMark("lapack");
    try clock(io, "lapack start");
    try extTable(io, gpa, .lapack, lapack_ops);
}

pub fn extTable(io: Io, gpa: std.mem.Allocator, comptime lv: Level, comptime ops: anytype) !void {
    const t = if (lv == .l2) l1_timing else l3_timing;
    std.debug.print("\n{s} GFLOP/s, best of {d} batches of at least {d} ms; ratios are over OpenBLAS. {s} {s}\n\n", .{ ext_leads[@backingInt(lv)], t.batches, @divTrunc(t.min_ns, std.time.ns_per_ms), libs.io_note, ext_note });
    printHeader("routine | p | n", "------- | - | -:", &ext_cols);
    inline for (ops) |E| {
        const named_only = @hasDecl(E, "named_only") and E.named_only;
        if (if (named_only) libs.named(E.name) else libs.wanted(E.name)) inline for (precs) |p| {
            if (comptime @hasDecl(E, "complex_only") and !p.complex) continue;
            if (comptime @hasDecl(E, "real_only") and p.complex) continue;
            try raceExt(io, gpa, E, lv, p);
        };
    }
}

pub const ext_leads = [_][]const u8{
    "Level 2 beyond `gemv`, each library's Fortran-ABI routine, unit strides, n as `gemv`'s (`A` of 32 KiB, 4 MiB, 64 MiB): `ger` `A += 1e-6 x yᵀ` (`geru` complex), `symv` `y += 1e-3 S x` (upper), `trsv` upper, no transpose, non-unit on a diagonally dominant `A`, `x` restored before each call (counted), `gbmv` `y += 1e-3 A x` with kl = ku = 32 (`A`'s band of the same bytes); rates by 2n², 2n², n², 2n (kl + ku + 1), four times as many complex.",
    "Level 3 beyond `gemm`, each library's Fortran-ABI routine, square n, `alpha` and `beta` 1: `gemm` NN, `symm` left upper, `syrk` upper NN, `trmm` and `trsm` left upper NN non-unit (`trsm` on a diagonally dominant `A`), `B` restored before each `trmm` and `trsm` call (an n² copy, counted); rates by 2n³, 2n³, n²(n + 1), n³, n³, four times as many complex; `reference` to n = 1024. Named only, `trmm` and `trsm` on a panel, `trmm32n` to `trsm48c`: left, upper, non-unit, `A`'s leading m x m (m = 32, 48) on an m x n `B` (an mn copy, counted), no transpose (`n`) or (conjugate) transposed (`c`); rates by m²n. Named only, `gemv` on a skinny panel, `gemv1n` to `gemv32c`: `y = A x` on `A`'s leading n x k (k = 1, 2, 4, 8, 16, 32), untransposed (`n`) or (conjugate) transposed (`c`), `beta` 0; rates by 2nk. Named only, `gemm` on a back-transform's panel, `gemm32ct` to `gemm64nn`: `C(0..k, :) += Aᴴ B` (`ct`) or `C += A B` (`nn`) with `A` `n x k` or `B` `k x n` (k = 32, 48, 64); rates by 2kn². Named only, `gemm` on OpenBLAS's small-matrix path, `gemm-small-nn` to `gemm-small-tt`: square `C += op(A) op(B)` at n = 4 to 64, real only; rates by 2n³.",
    "LAPACK, square n, upper where it matters: rates by LAPACK's counts, `potrf` n³/3, `getrf` 2n³/3, `getrs` 2n³ (n right-hand sides), `gesv` 2n³/3 + 2n² (one), `trtri` n³/3, `potri` 2n³/3, and nominal ones: `gesvd` and `gesdd` 22n³ (thin `U` and `Vᵀ`, Golub and Van Loan's Golub-Reinsch count), `geqrf` 4n³/3, `unmqr` and `unmlq` (`ormqr`, `ormlq` real) 2n³ (n reflectors on an n x n `C`, `gesdd`'s back-transforms: `Q C` and `C Qᴴ`), `gehrd` 10n³/3 (the whole of `A`), `geev` 10n³ with right vectors and `geevN` without, `gees` 10n³ (Schur vectors, unsorted), `hseqr` 10n³ (`S` and `I` on an upper Hessenberg `H`), `syevd` (`heevd` complex) 9n³ with vectors and `syevdN` 4n³/3 without (the reduction's), `sytrf` and `hetrf` (complex only) n³/3, `sygst` (`hegst` complex) n³ (`itype` 1, upper, `B` a Cholesky factor made here in f64), `gbtrf` 4nk² (kl = ku = k = 32, at `gemv`'s band sizes; a random band takes row exchanges, so the agreement drifts past `!` as n grows while the residuals hold), `tgsyl` 4n³ (`2mn(m + n)`, m = n, on upper triangular pencils whose eigenvalues stay near 1 and -1), `trsyl` 2n³ (`mn(m + n)`, `A X - X B = C` on `tgsyl`'s `A` and `B`, diagonals near 2n and -2n); four times as many complex. `A` is diagonally dominant for `getrf`, `getrs`, `gesv` and `trtri` (no row exchanges, so pivots agree), Hermitian positive definite for `potrf`, `potri`, `syevd`, `sytrf`, `hetrf` and `sygst`; `getrs` and `potri` start from a factorization made here in f64. Each call restores what it overwrites first (an n² copy, counted). `gesvd`, `gesdd`, `geqrf`, `syevd`, `sytrf` and `gbtrf` race the libraries until rstd has them.",
};

pub const ext_note = "`rstd err` is rstd's largest residual at the checked entries (all, or 256 sampled), in eps of the type relative to the size of its terms; `rstd-<lib>` is rstd's largest difference from that library's output in eps relative to the output's largest entry, `!` past 2 (terms + 8). `rstd bits` hashes rstd's output. Eigen runs one thread; `-` where a library lacks the routine";
