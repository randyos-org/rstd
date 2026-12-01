//! `C := αA + βB`, all CSC, one shape: each column's two ascending row lists
//! merged, a counting pass then a filling pass, so `C` holds the union of
//! the two patterns and entries that cancel stay as stored zeros (#1128).

const std = @import("std");
const ops = @import("../lapack/ops.zig");
const util = @import("util.zig");
const csc = @import("csc.zig");

const Allocator = std.mem.Allocator;

pub fn add(comptime T: type, a: csc.CompressedColumns(T), allocator: Allocator, alpha: T, b: csc.CompressedColumns(T), beta: T) csc.AddError!csc.CompressedColumns(T) {
    if (a.rows != b.rows or a.cols != b.cols) return error.DimensionMismatch;
    var nnz: usize = 0;
    for (0..a.cols) |j| nnz += merge(T, a, b, j, null);
    _ = try util.narrow(nnz);
    const c = try csc.CompressedColumns(T).alloc(allocator, a.rows, a.cols, nnz);
    var k: u32 = 0;
    for (0..a.cols) |j| {
        c.col_start[j] = k;
        k += @intCast(merge(T, a, b, j, .{ .c = c, .at = k, .alpha = alpha, .beta = beta }));
    }
    c.col_start[a.cols] = k;
    return c;
}

/// Where `merge` writes column `j`, from position `at`.
fn Out(comptime T: type) type {
    return struct { c: csc.CompressedColumns(T), at: u32, alpha: T, beta: T };
}

/// The union of column `j`'s rows in `a` and `b`, ascending: its length,
/// and the entries into `out` unless it is null.
fn merge(comptime T: type, a: csc.CompressedColumns(T), b: csc.CompressedColumns(T), j: usize, out: ?Out(T)) usize {
    var p: usize = a.col_start[j];
    const pe: usize = a.col_start[j + 1];
    var q: usize = b.col_start[j];
    const qe: usize = b.col_start[j + 1];
    var n: usize = 0;
    while (p < pe or q < qe) : (n += 1) {
        const take_a = p < pe and (q == qe or a.row[p] <= b.row[q]);
        const take_b = q < qe and (p == pe or b.row[q] <= a.row[p]);
        if (out) |o| {
            const at = o.at + n;
            o.c.row[at] = if (take_a) a.row[p] else b.row[q];
            const x = if (take_a) ops.mul(T, o.alpha, a.value[p]) else ops.zero(T);
            const y = if (take_b) ops.mul(T, o.beta, b.value[q]) else ops.zero(T);
            o.c.value[at] = if (take_a and take_b) ops.add(T, x, y) else if (take_a) x else y;
        }
        p += @intFromBool(take_a);
        q += @intFromBool(take_b);
    }
    return n;
}
