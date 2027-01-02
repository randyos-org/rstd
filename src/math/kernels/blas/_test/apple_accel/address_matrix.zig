//! No address dependence (design.md), levels 2 and 3 and LAPACK: with
//! Accelerate routing on, each routine that goes there gives the same bits
//! with any of its operands at any of `address.zig`'s offsets (issue #1070).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const blas = rstd.math.kernels.blas;
const l2 = @import("../../blas2/core.zig");
const l3 = @import("../../blas3/core.zig");
const accel = @import("../../apple_accel/__root__.zig");
const zigstd = rstd.zigstd;
const check = @import("../check.zig");
const routing_test = @import("routing.zig");
const address_test = @import("address.zig");

const Complex32 = types.Complex32;
const Complex64 = types.Complex64;
const isComplex = types.isComplex;
const Float = types.Float;
const val = routing_test.val;
const offsets = address_test.offsets;
const Placed = address_test.Placed;
const L23 = accel.L23;

/// The calls tried, each with the `L23` slot it goes by; `potrf`, `lauum`,
/// `trtri`, `potri` and `lu` (`getrf` then `getrs`) are LAPACK's, `potrf_uf` and `potrf_lf` on a matrix
/// that is not positive definite, whose `INFO` alone is checked (issue #1235).
const Call = enum { gemv_n, gemv_t, ger, gerc, symv, hemv, syr2, her2, trmv_un, trmv_lt, trsv_un, trsv_lt, tbsv, tpmv, tpsv, gemm, symm_l, symm_r, hemm, syrk, herk, syr2k, her2k, trmm_lu, trmm_rl, trsm_lu, trsm_rl, trsm_llt, potrf_u, potrf_l, potrf_uf, potrf_lf, lauum_u, lauum_l, trtri_u, trtri_l, potri_u, potri_l, lu };

fn slot(c: Call) ?L23 {
    return switch (c) {
        .gemv_n, .gemv_t => .gemv,
        .ger, .gerc => .ger,
        .trmv_un, .trmv_lt => .trmv,
        .trsv_un, .trsv_lt => .trsv,
        .symm_l, .symm_r => .symm,
        .trmm_lu, .trmm_rl => .trmm,
        .trsm_lu, .trsm_rl, .trsm_llt => .trsm,
        .potrf_u, .potrf_l, .potrf_uf, .potrf_lf, .lauum_u, .lauum_l, .trtri_u, .trtri_l, .potri_u, .potri_l, .lu => null,
        inline else => |t| @field(L23, @tagName(t)),
    };
}

/// Whether call `c` over `T` exists and goes to Accelerate here.
fn routed(comptime T: type, comptime c: Call) bool {
    const cx = comptime isComplex(T);
    switch (c) {
        .gerc, .hemv, .her2, .hemm, .herk, .her2k => if (!cx) return false,
        .symv, .syr2 => if (cx) return false,
        else => {},
    }
    return if (comptime slot(c)) |s| comptime accel.routes(s, T) else true;
}

/// The operands: `a`, `b`, `c` (`n x n`), `x`, `y` (`n`).
const nops = 5;

/// Call `c`'s output bits, hashed; null where Accelerate does not take it.
fn digest(comptime T: type, comptime c: Call, n: usize, o: [nops][]T) !?u64 {
    const al = zigstd.testAllocator;
    const io = check.io;
    const m: isize = @intCast(n);
    const al1 = val(T, 0.75, 0.25);
    const be1 = val(T, 0.5, -0.125);
    const a = o[0].ptr;
    const b = o[1].ptr;
    const cm = o[2].ptr;
    const x = o[3].ptr;
    const y = o[4].ptr;
    const tr: types.Trans = if (comptime isComplex(T)) .c else .t;
    const k = @min(m - 1, 4);
    switch (c) {
        .gemv_n => try l2.gemv(al, io, T, .n, m, m, al1, a, m, x, 1, be1, y, 1),
        .gemv_t => try l2.gemv(al, io, T, tr, m, m, al1, a, m, x, 1, be1, y, 1),
        .ger => try l2.ger(al, io, T, m, m, al1, x, 1, y, 1, a, m),
        .gerc => try l2.gerc(al, io, T, m, m, al1, x, 1, y, 1, a, m),
        .symv => try l2.symv(al, io, T, .u, m, al1, a, m, x, 1, be1, y, 1),
        .hemv => try l2.hemv(al, io, T, .u, m, al1, a, m, x, 1, be1, y, 1),
        .syr2 => try l2.syr2(al, io, T, .u, m, al1, x, 1, y, 1, a, m),
        .her2 => try l2.her2(al, io, T, .u, m, al1, x, 1, y, 1, a, m),
        .trmv_un => try l2.trmv(al, io, T, .u, .n, .n, m, a, m, x, 1),
        .trmv_lt => try l2.trmv(al, io, T, .l, tr, .n, m, a, m, x, 1),
        .trsv_un => try l2.trsv(al, io, T, .u, .n, .n, m, a, m, x, 1),
        .trsv_lt => try l2.trsv(al, io, T, .l, tr, .n, m, a, m, x, 1),
        .tbsv => try l2.tbsv(al, io, T, .u, .n, .n, m, k, a, k + 1, x, 1),
        .tpmv => try l2.tpmv(al, io, T, .u, .n, .n, m, a, x, 1),
        .tpsv => try l2.tpsv(al, io, T, .u, .n, .n, m, a, x, 1),
        .gemm => try l3.gemm(al, io, T, .n, .n, m, m, m, al1, a, m, b, m, be1, cm, m),
        .symm_l => try l3.symm(al, io, T, .l, .u, m, m, al1, a, m, b, m, be1, cm, m),
        .symm_r => try l3.symm(al, io, T, .r, .l, m, m, al1, a, m, b, m, be1, cm, m),
        .hemm => try l3.hemm(al, io, T, .l, .u, m, m, al1, a, m, b, m, be1, cm, m),
        .syrk => try l3.syrk(al, io, T, .u, .n, m, m, al1, a, m, be1, cm, m),
        .herk => try l3.herk(al, io, T, .u, .n, m, m, 0.75, a, m, 0.5, cm, m),
        .syr2k => try l3.syr2k(al, io, T, .u, .n, m, m, al1, a, m, b, m, be1, cm, m),
        .her2k => try l3.her2k(al, io, T, .u, .n, m, m, al1, a, m, b, m, 0.5, cm, m),
        .trmm_lu => try l3.trmm(al, io, T, .l, .u, .n, .n, m, m, al1, a, m, b, m),
        .trmm_rl => try l3.trmm(al, io, T, .r, .l, .n, .n, m, m, al1, a, m, b, m),
        .trsm_lu => try l3.trsm(al, io, T, .l, .u, .n, .n, m, m, al1, a, m, b, m),
        .trsm_rl => try l3.trsm(al, io, T, .r, .l, .n, .n, m, m, al1, a, m, b, m),
        .trsm_llt => try l3.trsm(al, io, T, .l, .l, tr, .n, m, m, al1, a, m, b, m),
        .potrf_u, .potrf_l => _ = accel.potrf(T, if (c == .potrf_u) .u else .l, m, a, m) orelse return null,
        // a failure's partial factor is exempt (design.md): its `INFO` alone
        .potrf_uf, .potrf_lf => {
            const info = accel.potrf(T, if (c == .potrf_uf) .u else .l, m, a, m) orelse return null;
            return @bitCast(@as(i64, info));
        },
        .lauum_u, .lauum_l => _ = accel.lauum(T, if (c == .lauum_u) .u else .l, m, a, m) orelse return null,
        .trtri_u, .trtri_l => _ = accel.trtri(T, if (c == .trtri_u) .u else .l, .n, m, a, m) orelse return null,
        .potri_u, .potri_l => _ = accel.potri(T, if (c == .potri_u) .u else .l, m, a, m) orelse return null,
        .lu => {
            var piv: [100]usize = undefined;
            _ = accel.getrf(T, m, m, a, m, piv[0..n]) orelse return null;
            if (!try accel.getrs(al, T, .n, m, m, a, m, piv[0..n], b, m)) return null;
        },
    }
    var h: std.hash.Wyhash = .init(0);
    for (o) |s| h.update(std.mem.sliceAsBytes(s));
    return h.final();
}

/// Hermitian with a dominant real diagonal, for the solves and `potrf`; the
/// band (`tbsv`) and packed (`tpmv`, `tpsv`) diagonals dominant too.
fn prepare(comptime T: type, comptime c: Call, a: []T, n: usize) void {
    var big: Float(T) = 0;
    for (a) |v| big = @max(big, if (comptime isComplex(T)) @abs(v.re) + @abs(v.im) else @abs(v));
    const d = val(T, big * @as(Float(T), @floatFromInt(2 * n)) + 1, 0);
    for (0..n) |j| for (0..j) |i| {
        a[j + i * n] = if (comptime isComplex(T)) a[i + j * n].conjugate() else a[i + j * n];
    };
    for (0..n) |i| a[i + i * n] = d;
    const k = @min(n - 1, 4);
    switch (c) {
        .tbsv => for (0..n) |j| {
            a[k + j * (k + 1)] = d;
        },
        .tpmv, .tpsv => for (0..n) |j| {
            a[j * (j + 1) / 2 + j] = d;
        },
        // a negative pivot halfway
        .potrf_uf, .potrf_lf => a[n / 2 * (n + 1)] = val(T, -1, 0),
        else => {},
    }
}

/// Each operand alone at each offset, then all at each; true if `c` moved.
fn placements(comptime T: type, comptime c: Call, n: usize) !bool {
    const al = zigstd.testAllocator;
    const lens = [nops]usize{ n * n, n * n, n * n, n, n };
    var bufs: [nops]Placed(T) = undefined;
    var srcs: [nops][]T = undefined;
    var made: usize = 0;
    defer for (bufs[0..made], srcs[0..made]) |p, s| {
        p.deinit(al);
        al.free(s);
    };
    for (0..nops) |i| {
        bufs[i] = try .init(al, lens[i]);
        srcs[i] = al.alloc(T, lens[i]) catch |e| {
            bufs[i].deinit(al);
            return e;
        };
        made += 1;
        check.fillMixed(T, srcs[i], n * 11 + i);
    }
    prepare(T, c, srcs[0], n);
    var place: [nops]usize = @splat(0);
    const want = try run(T, c, n, &bufs, &srcs, place) orelse return false;
    for (0..nops + 1) |which| for (offsets[1..]) |off| {
        place = @splat(0);
        if (which == nops) place = @splat(off) else place[which] = off;
        if (((try run(T, c, n, &bufs, &srcs, place)) orelse 0) != want) {
            check.say("{s} {t} n {d}: operands at {any}\n", .{ @typeName(T), c, n, place });
            return true;
        }
    };
    return false;
}

fn run(comptime T: type, comptime c: Call, n: usize, bufs: *const [nops]Placed(T), srcs: *const [nops][]T, place: [nops]usize) !?u64 {
    var o: [nops][]T = undefined;
    for (&o, bufs, srcs, place) |*s, p, src, off| s.* = p.at(off, src);
    return digest(T, c, n, o);
}

test "levels 2 and 3 and LAPACK routed to Accelerate give the same bits at any operand offset" {
    @setEvalBranchQuota(20000);
    _ = blas.vtable();
    const was = accel.routing();
    defer _ = accel.route(was);
    if (!accel.route(true)) return error.SkipZigTest;
    var any = false;
    inline for (.{ f32, f64, Complex32, Complex64 }) |T| inline for (comptime std.meta.tags(Call)) |c| {
        // `lauum`, `trtri` and `potri` from their `accel.*From`, complex `trsv` from `accel.complex_trsv_from`
        const ns: []const usize = if (c == .lauum_u or c == .lauum_l or c == .trtri_u or c == .trtri_l or c == .potri_u or c == .potri_l) &.{ 64, 130, 400 } else if ((c == .trsv_un or c == .trsv_lt) and comptime isComplex(T)) &.{512} else &.{ 7, 17, 64, 100 };
        if (comptime routed(T, c)) for (ns) |n| {
            if (try placements(T, c, n)) {
                any = true;
                break;
            }
        };
    };
    if (any) return error.TestUnexpectedResult;
}
