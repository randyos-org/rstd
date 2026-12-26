//! Applying blocks of Householder reflections, from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, tag `faer-v0.24.4`, MIT):
//! `faer/src/linalg/householder.rs`, its `apply_block_householder_*`. The
//! triangular products are `gemm`s on an explicit `V` and `T⁻¹` (issue #900).

const std = @import("std");
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Error = ops.Error;
const Op = blas_calls.Op;

/// One block's scratch: `V` with its unit top made explicit, `T⁻¹` when
/// `M` is at least `b` wide, and two panels `p` and `q` (`pr x pc`). This
/// turns the block's triangular products into `gemm`s, as a `b x b`
/// triangle on a wide panel runs at a fraction of `gemm`'s rate (issue
/// #900); `T⁻¹` costs `b³/3`, repaid from `b` columns. A sequence carves
/// every block's from one allocation.
fn Scratch(comptime T: type) type {
    return struct {
        ve: Mat(T),
        ti: ?Mat(T),
        p: Mat(T),
        q: Mat(T),

        const S = @This();

        /// Elements for `rows x b` reflections on `pr x pc` panels.
        fn len(rows: usize, b: usize, pr: usize, pc: usize) usize {
            return rows * b + b * b + 2 * pr * pc;
        }

        /// `pr x pc` is `b x k` (left) or `k x b` (right).
        fn init(al: Allocator, io: Io, buf: []T, v: Mat(T), t: Mat(T), pr: usize, pc: usize) Error!S {
            const r = v.rows;
            const b = v.cols;
            var s: S = .{ .ve = carve(buf, 0, r, b), .ti = null, .p = carve(buf, r * b + b * b, pr, pc), .q = carve(buf, r * b + b * b + pr * pc, pr, pc) };
            s.ve.copyFrom(v);
            for (0..b) |j| {
                for (0..j) |i| s.ve.at(i, j).* = ops.zero(T);
                s.ve.at(j, j).* = ops.one(T);
            }
            if (pr * pc >= b * b) {
                const ti = carve(buf, r * b, b, b);
                ti.identity();
                try blas_calls.tri(al, io, T, true, true, .n, false, ops.one(T), t, ti);
                s.ti = ti;
            }
            return s;
        }

        fn carve(buf: []T, at: usize, rows: usize, cols: usize) Mat(T) {
            return .{ .ptr = buf[at..].ptr, .rows = rows, .cols = cols, .ld = rows };
        }
    };
}

/// `apply_block_householder_on_the_left_in_place_generic`: `M := H M`, or
/// with `forward` `M := Hᴴ M`, where `H = I - V T⁻¹ Vᴴ` (`v.rows x b`,
/// `t` `b x b`), all conjugated with `conj`. `m` has `v.rows` rows.
pub fn applyBlock(al: Allocator, io: Io, comptime T: type, v: Mat(T), t: Mat(T), conj: bool, forward: bool, m: Mat(T)) Error!void {
    if (v.cols == 0 or m.cols == 0) return;
    const buf = try al.alloc(T, Scratch(T).len(v.rows, v.cols, v.cols, m.cols));
    defer al.free(buf);
    try blockLeft(al, io, T, buf, v, t, conj, forward, m);
}

/// `applyBlock` on scratch from `buf`.
fn blockLeft(al: Allocator, io: Io, comptime T: type, buf: []T, v: Mat(T), t: Mat(T), conj: bool, forward: bool, m: Mat(T)) Error!void {
    const b = v.cols;
    const k = m.cols;
    const s = try Scratch(T).init(al, io, buf, v, t, b, k);
    const one = ops.one(T);
    const top: Op = if (forward) .of(true, !conj) else .of(false, conj);
    // p := Vᴴ M (conjugated: Vᵀ M)
    try blas_calls.gemm(al, io, T, .of(true, !conj), .n, one, s.ve, m, ops.zero(T), s.p);
    // q := T⁻¹ p, or T⁻ᴴ p
    const q = if (s.ti) |ti| blk: {
        try blas_calls.gemm(al, io, T, top, .n, one, ti, s.p, ops.zero(T), s.q);
        break :blk s.q;
    } else blk: {
        try blas_calls.tri(al, io, T, true, true, top, false, one, t, s.p);
        break :blk s.p;
    };
    // M -= V q
    try blas_calls.gemm(al, io, T, .of(false, conj), .n, ops.neg(T, one), s.ve, q, one, m);
}

/// `apply_block_householder_sequence_on_the_left_in_place_with_conj`:
/// `M := H(0) H(1) ... M` for the reflections in `basis`'s columns (unit
/// lower trapezoidal) and their factors in `factor` (`bs x size`), all
/// conjugated with `conj`; the last block first.
pub fn applySequence(al: Allocator, io: Io, comptime T: type, basis: Mat(T), factor: Mat(T), conj: bool, m: Mat(T)) Error!void {
    const size = factor.cols;
    const bs = factor.rows;
    if (size == 0 or m.cols == 0) return;
    const buf = try al.alloc(T, Scratch(T).len(basis.rows, bs, bs, m.cols));
    defer al.free(buf);
    var j = size;
    var b = size % bs;
    if (b == 0) b = bs;
    while (j > 0) {
        const j0 = j - b;
        b = bs;
        try blockLeft(al, io, T, buf, basis.sub(j0, j0, basis.rows - j0, j - j0), factor.sub(0, j0, j - j0, j - j0), conj, false, m.sub(j0, 0, m.rows - j0, m.cols));
        j = j0;
    }
}

/// `apply_block_householder_sequence_transpose_on_the_left_in_place_with_conj`:
/// `M := ... H(1)ᵀ H(0)ᵀ M`, conjugated with `conj` (so `Hᴴ` with it); the
/// first block first.
pub fn applySequenceTransposed(al: Allocator, io: Io, comptime T: type, basis: Mat(T), factor: Mat(T), conj: bool, m: Mat(T)) Error!void {
    const size = factor.cols;
    const bs = factor.rows;
    if (size == 0 or m.cols == 0) return;
    const buf = try al.alloc(T, Scratch(T).len(basis.rows, bs, bs, m.cols));
    defer al.free(buf);
    var j: usize = 0;
    while (j < size) {
        const b = @min(bs, size - j);
        try blockLeft(al, io, T, buf, basis.sub(j, j, basis.rows - j, b), factor.sub(0, j, b, b), !conj, true, m.sub(j, 0, m.rows - j, m.cols));
        j += b;
    }
}

/// `apply_block_householder_on_the_right_in_place_with_conj` (faer: the
/// transposed left form on `Mᵀ`): `M := M H`, or with `adjoint`
/// `M := M Hᴴ`, `H = I - V T⁻¹ Vᴴ` conjugated with `conj`. `m` has `v.rows`
/// columns.
pub fn applyBlockRight(al: Allocator, io: Io, comptime T: type, v: Mat(T), t: Mat(T), conj: bool, adjoint: bool, m: Mat(T)) Error!void {
    if (v.cols == 0 or m.rows == 0) return;
    const buf = try al.alloc(T, Scratch(T).len(v.rows, v.cols, m.rows, v.cols));
    defer al.free(buf);
    try blockRight(al, io, T, buf, v, t, conj, adjoint, m);
}

/// `applyBlockRight` on scratch from `buf`.
fn blockRight(al: Allocator, io: Io, comptime T: type, buf: []T, v: Mat(T), t: Mat(T), conj: bool, adjoint: bool, m: Mat(T)) Error!void {
    const b = v.cols;
    const k = m.rows;
    const s = try Scratch(T).init(al, io, buf, v, t, k, b);
    const one = ops.one(T);
    const top: Op = if (adjoint) .of(true, !conj) else .of(false, conj);
    // p := M V
    try blas_calls.gemm(al, io, T, .n, .of(false, conj), one, m, s.ve, ops.zero(T), s.p);
    // q := p T⁻¹, or p T⁻ᴴ
    const q = if (s.ti) |ti| blk: {
        try blas_calls.gemm(al, io, T, .n, top, one, s.p, ti, ops.zero(T), s.q);
        break :blk s.q;
    } else blk: {
        try blas_calls.triRight(al, io, T, true, true, top, false, one, t, s.p);
        break :blk s.p;
    };
    // M -= q Vᴴ
    try blas_calls.gemm(al, io, T, .n, .of(true, !conj), ops.neg(T, one), q, s.ve, one, m);
}

/// `apply_block_householder_sequence_on_the_right_in_place_with_conj`:
/// `M := M H(0) H(1) ...`, or with `adjoint` `M := M ... H(1)ᴴ H(0)ᴴ`, all
/// conjugated with `conj`.
pub fn applySequenceRight(al: Allocator, io: Io, comptime T: type, basis: Mat(T), factor: Mat(T), conj: bool, adjoint: bool, m: Mat(T)) Error!void {
    const size = factor.cols;
    const bs = factor.rows;
    if (size == 0 or m.rows == 0) return;
    const buf = try al.alloc(T, Scratch(T).len(basis.rows, bs, m.rows, bs));
    defer al.free(buf);
    if (!adjoint) {
        var j: usize = 0;
        while (j < size) {
            const b = @min(bs, size - j);
            try blockRight(al, io, T, buf, basis.sub(j, j, basis.rows - j, b), factor.sub(0, j, b, b), conj, false, m.sub(0, j, m.rows, m.cols - j));
            j += b;
        }
        return;
    }
    var j = size;
    var b = size % bs;
    if (b == 0) b = bs;
    while (j > 0) {
        const j0 = j - b;
        b = bs;
        try blockRight(al, io, T, buf, basis.sub(j0, j0, basis.rows - j0, j - j0), factor.sub(0, j0, j - j0, j - j0), conj, true, m.sub(0, j0, m.rows, m.cols - j0));
        j = j0;
    }
}
