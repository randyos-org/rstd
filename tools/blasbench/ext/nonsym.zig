//! The nonsymmetric eigenvalue entries (T290): `geev`, `gees`, `hseqr`.
//! The eigenvalues go in `b`: complex `w` its first n entries, real `wr`
//! then `wi`; vectors in `u`. The agreement compares the eigenvalues in
//! order, which a library may find in another (`!` past rounding).

const rstd = @import("rstd");
const bb = @import("../blas_bench.zig");
const libs = @import("../libs/__root__.zig");
const xr = @import("__root__.zig");
const pr = @import("pair.zig");
const wk = @import("work.zig");

const lapack = rstd.math.kernels.lapack;
const Prec = bb.Prec;
const cast = libs.cast;
const Num = libs.Num;
const rstd_alloc = libs.rstd_alloc;
const Buf = xr.Buf;
const Prep = xr.Prep;
const Restore = xr.Restore;
const Shape = xr.Shape;
const Ch = pr.Ch;
const In = pr.In;
const Pair = pr.Pair;
const cadd = pr.cadd;
const cdist = pr.cdist;
const cmag = pr.cmag;
const cmul = pr.cmul;
const csub = pr.csub;
const fc = pr.fc;
const one_c = pr.one_c;
const Work = wk.Work;

/// Eigenvalue j, from `b`.
fn lambda(comptime p: Prec, w: *const Work(p), j: usize) Pair {
    return if (p.complex) w.at(.b, j) else .{ w.at(.b, j)[0], w.at(.b, w.n + j)[0] };
}

/// `b` as rstd's `Eigenvalues`.
fn values(comptime p: Prec, w: *Work(p)) lapack.Eigenvalues(Num(p)) {
    const n = w.n;
    const b = cast(p, w.b.ptr);
    return if (p.complex) b[0..n] else .{ .re = b[0..n], .im = b[n .. 2 * n] };
}

/// Eigenvector j at row i; real, a complex pair in columns j and j + 1 as
/// `dgeev.f`'s `VR`.
fn vecAt(comptime p: Prec, w: *const Work(p), i: usize, j: usize) Pair {
    const n = w.n;
    if (p.complex) return w.at(.u, i + j * n);
    const im = w.at(.b, n + j)[0];
    if (im == 0) return w.at(.u, i + j * n);
    if (im > 0) return .{ w.at(.u, i + j * n)[0], w.at(.u, i + (j + 1) * n)[0] };
    return .{ w.at(.u, i + (j - 1) * n)[0], -w.at(.u, i + j * n)[0] };
}

/// `(A v)` against `λ v` for eigenvector j at row i.
fn eigAt(comptime p: Prec, w: *const Work(p), i: usize, j: usize) [2]f64 {
    var s: Pair = .{ 0, 0 };
    var mag: f64 = 0;
    for (0..w.n) |k| {
        const a = w.at(.orig, i + k * w.n);
        const v = vecAt(p, w, k, j);
        s = cadd(s, cmul(a, v));
        mag += cmag(a) * cmag(v);
    }
    const l = lambda(p, w, j);
    const v = vecAt(p, w, i, j);
    return .{ cdist(s, cmul(l, v)), mag + cmag(l) * cmag(v) };
}

/// `H Z` against `Z T` at (i, j): `H` the input (`a0`), `T` in `a`, `Z` in `u`;
/// sized by row i of `H` and column j of `T`, as `Z`'s entries are at most 1
/// and a Hessenberg `H`'s Schur vectors decay to products far below eps.
fn schurAt(comptime p: Prec, w: *const Work(p), i: usize, j: usize) [2]f64 {
    const n = w.n;
    var s: Pair = .{ 0, 0 };
    var mag: f64 = 0;
    for (0..n) |k| {
        const h = w.at(.a0, i + k * n);
        const z = w.at(.u, k + j * n);
        const zi = w.at(.u, i + k * n);
        const t = w.at(.a, k + j * n);
        s = cadd(s, csub(cmul(h, z), cmul(zi, t)));
        mag += cmag(h) + cmag(t);
    }
    return .{ cdist(s, .{ 0, 0 }), mag };
}

fn GeevSig(comptime p: Prec) type {
    const F = p.F;
    return if (p.complex)
        fn (Ch, Ch, In, [*]F, In, [*]F, [*]F, In, [*]F, In, [*]F, In, [*]F, *c_int, usize, usize) callconv(.c) void
    else
        fn (Ch, Ch, In, [*]F, In, [*]F, [*]F, [*]F, In, [*]F, In, [*]F, In, *c_int, usize, usize) callconv(.c) void;
}

fn geevLib(comptime p: Prec, f: *const GeevSig(p), w: *Work(p), jobvr: Ch) void {
    const n = w.ni();
    const lw = w.lw();
    const b = w.b.ptr;
    if (p.complex)
        f(&fc.N, jobvr, &n, w.a.ptr, &n, b, w.vt.ptr, &n, w.u.ptr, &n, w.work.ptr, &lw, w.rwork.ptr, &w.info, 1, 1)
    else
        f(&fc.N, jobvr, &n, w.a.ptr, &n, b, b + w.n, w.vt.ptr, &n, w.u.ptr, &n, w.work.ptr, &lw, &w.info, 1, 1);
}

fn geevRstd(comptime p: Prec, w: *Work(p), jobvr: lapack.VectorJob) !void {
    const T = Num(p);
    const n = w.in();
    try lapack.geev(rstd_alloc, libs.rstd_io, T, .none, jobvr, w.n, libs.matrix(T, cast(p, w.a.ptr), n, n, n), w.n, values(p, w), cast(p, w.vt.ptr)[0..0], 1, libs.matrix(T, cast(p, w.u.ptr), n, n, n), w.n, null);
}

/// `geev` with right vectors, nominal 10n³.
pub const Geev = struct {
    pub const name = "geev";
    pub const shape: Shape = .mm;
    pub const restore: Restore = .{ .a = true };
    pub const out: Buf = .b;
    pub fn flops(n: f64) f64 {
        return 10 * n * n * n;
    }
    pub const Sig = GeevSig;
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        geevLib(p, f, w, &fc.V);
    }
    pub const has_rstd = @hasDecl(lapack, "geev");
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        try geevRstd(p, w, .compute);
    }
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
        return eigAt(p, w, i, j);
    }
};

/// `geev`'s values alone, nominal 10n³; only the agreement shows.
pub const GeevN = struct {
    pub const name = "geevN";
    pub const shape: Shape = .mm;
    pub const restore: Restore = .{ .a = true };
    pub const out: Buf = .b;
    pub fn flops(n: f64) f64 {
        return 10 * n * n * n;
    }
    pub fn sym(comptime p: Prec) []const u8 {
        return p.name ++ "geev";
    }
    pub const Sig = GeevSig;
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        geevLib(p, f, w, &fc.N);
    }
    pub const has_rstd = @hasDecl(lapack, "geev");
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        try geevRstd(p, w, .none);
    }
};

/// `gees` with Schur vectors, unsorted, nominal 10n³; rstd's multishift QR
/// from n = 150 (100 complex).
pub const Gees = struct {
    pub const name = "gees";
    pub const shape: Shape = .mm;
    pub const restore: Restore = .{ .a = true };
    pub const out: Buf = .b;
    pub fn flops(n: f64) f64 {
        return 10 * n * n * n;
    }
    pub fn Sig(comptime p: Prec) type {
        const F = p.F;
        return if (p.complex)
            fn (Ch, Ch, ?*const anyopaque, In, [*]F, In, *c_int, [*]F, [*]F, In, [*]F, In, [*]F, [*]c_int, *c_int, usize, usize) callconv(.c) void
        else
            fn (Ch, Ch, ?*const anyopaque, In, [*]F, In, *c_int, [*]F, [*]F, [*]F, In, [*]F, In, [*]c_int, *c_int, usize, usize) callconv(.c) void;
    }
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        const n = w.ni();
        const lw = w.lw();
        const b = w.b.ptr;
        var sdim: c_int = 0;
        if (p.complex)
            f(&fc.V, &fc.N, null, &n, w.a.ptr, &n, &sdim, b, w.u.ptr, &n, w.work.ptr, &lw, w.rwork.ptr, w.iwork.ptr, &w.info, 1, 1)
        else
            f(&fc.V, &fc.N, null, &n, w.a.ptr, &n, &sdim, b, b + w.n, w.u.ptr, &n, w.work.ptr, &lw, w.iwork.ptr, &w.info, 1, 1);
    }
    pub const has_rstd = @hasDecl(lapack, "gees");
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const T = Num(p);
        const n = w.in();
        _ = try lapack.gees(rstd_alloc, libs.rstd_io, T, .compute, null, w.n, libs.matrix(T, cast(p, w.a.ptr), n, n, n), w.n, values(p, w), libs.matrix(T, cast(p, w.u.ptr), n, n, n), w.n, null);
    }
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
        return schurAt(p, w, i, j);
    }
};

/// `hseqr` `S` and `I` on a random upper Hessenberg `H`, nominal 10n³;
/// rstd's is `lahqr` at every n (its multishift needs `gees`' allocator).
pub const Hseqr = struct {
    pub const name = "hseqr";
    pub const shape: Shape = .mm;
    pub const prep: Prep = .hessenberg;
    pub const restore: Restore = .{ .a = true };
    pub const out: Buf = .b;
    pub fn flops(n: f64) f64 {
        return 10 * n * n * n;
    }
    pub fn Sig(comptime p: Prec) type {
        const F = p.F;
        return if (p.complex)
            fn (Ch, Ch, In, In, In, [*]F, In, [*]F, [*]F, In, [*]F, In, *c_int, usize, usize) callconv(.c) void
        else
            fn (Ch, Ch, In, In, In, [*]F, In, [*]F, [*]F, [*]F, In, [*]F, In, *c_int, usize, usize) callconv(.c) void;
    }
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        const n = w.ni();
        const lw = w.lw();
        const b = w.b.ptr;
        if (p.complex)
            f(&fc.S, &fc.I, &n, &one_c, &n, w.a.ptr, &n, b, w.u.ptr, &n, w.work.ptr, &lw, &w.info, 1, 1)
        else
            f(&fc.S, &fc.I, &n, &one_c, &n, w.a.ptr, &n, b, b + w.n, w.u.ptr, &n, w.work.ptr, &lw, &w.info, 1, 1);
    }
    pub const has_rstd = @hasDecl(lapack, "hseqr");
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const T = Num(p);
        const n = w.in();
        try lapack.hseqr(libs.rstd_io, T, .schur_form, .from_identity, w.n, 0, w.n, libs.matrix(T, cast(p, w.a.ptr), n, n, n), w.n, values(p, w), libs.matrix(T, cast(p, w.u.ptr), n, n, n), w.n, null);
    }
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
        return schurAt(p, w, i, j);
    }
};
