//! Where Accelerate's bits follow its operands' addresses, so rstd runs the
//! call (design.md, Apple Accelerate, "No address dependence"; issue #1055).
//! arm64, macOS 27 on the M6 (2026-11-29), each call at element offsets 0 to
//! 8 against offset 0: the unit-stride calls below differ; their strided
//! calls, the rest of level 1, levels 2 and 3, `potrf`, `getrf`, `getrs`
//! and the upper `lauum` do not, a lower `lauum` does (#1119). x86_64,
//! macOS 15.8 on the Intel Mac (2026-11-29), each operand
//! placed on purpose at element offsets 0 to 15 and on to a page's end
//! against offset 0 (#1063, #1070): unit-stride `ddot`, `dasum`, `dzasum`
//! and `caxpby` differ, and so does the partial factor a real upper `potrf`
//! leaves when it fails; the strided calls, levels 2 and 3, `potrf` that
//! succeeds or is lower, `getrf` and `getrs` do not.

const std = @import("std");
const types = @import("../types.zig");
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

/// Whether `potrf` over `T` on the upper triangle if `upper` follows the
/// address: on x86_64 a real upper one that fails, so every real upper one.
pub inline fn potrfFollows(comptime T: type, upper: bool) bool {
    return binding.x86_64 and upper and !types.isComplex(T);
}

/// Whether `lauum` on the upper triangle if `upper` follows the address: on
/// arm64 a lower one with `A` one element off (`s` at n = 64, `d` at 130;
/// issue #1119), so every lower one.
pub inline fn lauumFollows(upper: bool) bool {
    return !upper;
}

/// Whether `potri` on the upper triangle if `upper` follows the address: on
/// arm64 a real lower one at 4 to 6 of 8 element offsets, `d` from n = 7
/// (issue #1243; `?lauum_`'s lower form inside, as #1119), so every lower one.
pub inline fn potriFollows(upper: bool) bool {
    return !upper;
}
