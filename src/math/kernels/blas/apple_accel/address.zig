//! Where Accelerate's bits follow its operands' addresses, so rstd runs the
//! call (design.md, Apple Accelerate, "No address dependence"; issue #1055).
//! arm64, macOS 27 on the M6 (2026-11-29), each call at element offsets 0 to
//! 8 against offset 0: the unit-stride calls below differ; their strided
//! calls, the rest of level 1, levels 2 and 3, `potrf`, `getrf` and `getrs`
//! do not. x86_64, macOS 15.8 on the Intel Mac (2026-11-29), level 1 by
//! `_test/apple_accel/address.zig`: unit-stride `ddot`, `dasum`, `dzasum`
//! and `caxpby` differ (#1063).

const std = @import("std");
const portable = @import("../portable.zig");
const binding = @import("binding.zig");
const speed = @import("speed.zig");

const L1 = speed.L1;

/// The letters whose unit-stride calls follow the address.
const Letters = struct { s: bool = false, d: bool = false, c: bool = false, z: bool = false };

/// By routine; `sdot` and `rot` over `c` are `cblas_sdot` and `cblas_csrot`.
const unit_follows: std.enums.EnumFieldStruct(L1, Letters, .{}) = if (binding.x86_64) .{
    .dot = .{ .d = true },
    .asum = .{ .d = true, .z = true },
    .axpby = .{ .c = true },
} else .{
    .dot = .{ .s = true, .d = true },
    .asum = .{ .s = true, .d = true },
    .rot = .{ .d = true, .c = true },
    .rotm = .{ .d = true },
    .axpby = .{ .s = true, .d = true },
};

/// Whether `r` over `T`, every stride 1 if `unit`, follows the address.
pub inline fn follows(comptime r: L1, comptime T: type, unit: bool) bool {
    return unit and comptime @field(@field(unit_follows, @tagName(r)), portable.letter(T).?);
}

/// Whether a level-1 call goes to Accelerate: `speed`'s table sends it and
/// its bits do not follow the address.
pub inline fn sent(comptime r: L1, comptime T: type, unit: bool) bool {
    return speed.sent(r, T, unit) and !follows(r, T, unit);
}
