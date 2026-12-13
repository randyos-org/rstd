//! ILU(0), incomplete LU without fill: `A ≈ L U` on `A`'s own pattern, by
//! Saad's IKJ algorithm (*Iterative Methods for Sparse Linear Systems*, 2nd
//! ed., algorithm 10.4; #1135), in place on a CSR copy of a square `A`.

const std = @import("std");
const ops = @import("../lapack/ops.zig");
const util = @import("util.zig");
const csc = @import("csc.zig");
const csr = @import("csr.zig");
const it = @import("iterative.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const IluError = error{ OutOfMemory, DimensionMismatch, Singular };

/// No position: a column row `i` does not store.
const none = std.math.maxInt(u32);

pub fn IncompleteLu(comptime T: type) type {
    return struct {
        /// `L` (unit, its diagonal not stored) below the diagonal, `U` on and
        /// above it, over `A`'s pattern.
        lu: csr.CompressedRows(T),
        /// Row `i`'s diagonal: `lu.value[diag[i]]`.
        diag: []u32,

        const Self = @This();

        /// ILU(0) of `a`; `error.Singular` for a diagonal entry missing, or
        /// a pivot zero.
        pub fn init(allocator: Allocator, a: csc.CompressedColumns(T)) IluError!Self {
            if (a.rows != a.cols) return error.DimensionMismatch;
            const n = a.rows;
            var lu = try a.toCompressedRows(allocator);
            errdefer lu.deinit(allocator);
            const diag = try allocator.alloc(u32, n);
            errdefer allocator.free(diag);
            // `at[j]`: column `j`'s position in the row at hand
            const at = try allocator.alloc(u32, n);
            defer allocator.free(at);
            @memset(at, none);
            for (0..n) |i| {
                const s = lu.row_start[i];
                const e = lu.row_start[i + 1];
                const cols = lu.col[s..e];
                const d = util.lowerBound(cols, i);
                if (d == cols.len or cols[d] != i) return error.Singular;
                diag[i] = s + @as(u32, @intCast(d));
                for (s..e) |p| at[lu.col[p]] = @intCast(p);
                defer {
                    for (cols) |j| at[j] = none;
                }
                // `a_ik /= a_kk`, then `a_ij -= a_ik a_kj` where `(i, j)` is stored
                for (s..diag[i]) |p| {
                    const k = lu.col[p];
                    const lik = ops.div(T, lu.value[p], lu.value[diag[k]]);
                    lu.value[p] = lik;
                    for (diag[k] + 1..lu.row_start[k + 1]) |q| {
                        const t = at[lu.col[q]];
                        if (t != none) lu.value[t] = ops.sub(T, lu.value[t], ops.mul(T, lik, lu.value[q]));
                    }
                }
                if (ops.isZero(T, lu.value[diag[i]])) return error.Singular;
            }
            return .{ .lu = lu, .diag = diag };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.lu.deinit(allocator);
            allocator.free(self.diag);
            self.* = undefined;
        }

        /// `y := (L U)⁻¹ x`, `x` and `y` of `A`'s order: the iterative
        /// solvers' `preconditioner`.
        pub fn operator(self: *const Self) it.LinearOperator(T) {
            return .{ .ctx = self, .apply = apply };
        }

        fn apply(ctx: *const anyopaque, io: Io, x: []const T, y: []T) Io.Cancelable!void {
            _ = io;
            const self: *const Self = @ptrCast(@alignCast(ctx));
            const lu = self.lu;
            @memcpy(y, x);
            for (0..lu.rows) |i| {
                var t = y[i];
                for (lu.row_start[i]..self.diag[i]) |p| t = ops.sub(T, t, ops.mul(T, lu.value[p], y[lu.col[p]]));
                y[i] = t;
            }
            var i: usize = lu.rows;
            while (i > 0) {
                i -= 1;
                var t = y[i];
                for (self.diag[i] + 1..lu.row_start[i + 1]) |p| t = ops.sub(T, t, ops.mul(T, lu.value[p], y[lu.col[p]]));
                y[i] = ops.div(T, t, lu.value[self.diag[i]]);
            }
        }
    };
}
