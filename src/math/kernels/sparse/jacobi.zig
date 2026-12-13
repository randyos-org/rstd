//! The Jacobi preconditioner, `M = D⁻¹` for `D` the diagonal of a square
//! `A` (Saad, *Iterative Methods for Sparse Linear Systems*, 2nd ed., 10.2;
//! #1134).

const std = @import("std");
const ops = @import("../lapack/ops.zig");
const util = @import("util.zig");
const csc = @import("csc.zig");
const it = @import("iterative.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const JacobiError = error{ OutOfMemory, DimensionMismatch, Singular };

pub fn JacobiPreconditioner(comptime T: type) type {
    return struct {
        inv_diag: []T,

        const Self = @This();

        /// `D⁻¹` of `a`; `error.Singular` for a diagonal entry missing or zero.
        pub fn init(allocator: Allocator, a: csc.CompressedColumns(T)) JacobiError!Self {
            if (a.rows != a.cols) return error.DimensionMismatch;
            const inv = try allocator.alloc(T, a.cols);
            errdefer allocator.free(inv);
            for (0..a.cols) |j| {
                const s = a.col_start[j];
                const rows = a.row[s..a.col_start[j + 1]];
                const k = util.lowerBound(rows, j);
                if (k == rows.len or rows[k] != j or ops.isZero(T, a.value[s + k])) return error.Singular;
                inv[j] = ops.div(T, ops.one(T), a.value[s + k]);
            }
            return .{ .inv_diag = inv };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.inv_diag);
            self.* = undefined;
        }

        /// `y := D⁻¹ x`, `x` and `y` of `A`'s order: the iterative solvers'
        /// `preconditioner`.
        pub fn operator(self: *const Self) it.LinearOperator(T) {
            return .{ .ctx = self, .apply = apply };
        }

        fn apply(ctx: *const anyopaque, io: Io, x: []const T, y: []T) Io.Cancelable!void {
            _ = io;
            const self: *const Self = @ptrCast(@alignCast(ctx));
            for (y, x, self.inv_diag) |*yi, xi, di| yi.* = ops.mul(T, di, xi);
        }
    };
}
