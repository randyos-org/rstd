//! Building location bytecode: ops with immediates, constants in the
//! smallest op that holds them, conversions, joining two streams. Ported
//! from the location building helpers of the RAD Debugger's
//! `lib_rdi_make/rdi_make.c` at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const eval = @import("../eval.zig");
const chunk_list = @import("chunk_list.zig");
const model = @import("model.zig");
const layout = @import("type_layout.zig");

const Allocator = std.mem.Allocator;
const EvalOp = eval.EvalOp;
const EvalBytecode = model.EvalBytecode;

/// `rdim_bytecode_push_op`: `op` with the immediate `p`, of the size the
/// op decodes.
pub fn pushOp(arena: Allocator, bytecode: *EvalBytecode, op: EvalOp, p: u64) Allocator.Error!*model.EvalBytecodeOp {
    const p_size: u32 = op.info().decodes;
    const node = try arena.create(model.EvalBytecodeOp);
    node.* = .{ .op = op, .p_size = p_size, .p = p };
    chunk_list.queuePush(model.EvalBytecodeOp, &bytecode.first_op, &bytecode.last_op, node);
    bytecode.op_count +%= 1;
    bytecode.encoded_size +%= 1 + p_size;
    return node;
}

/// `rdim_bytecode_push_uconst`.
pub fn pushUconst(arena: Allocator, bytecode: *EvalBytecode, x: u64) Allocator.Error!void {
    const op: EvalOp = if (x <= 0xFF) .const_u8 else if (x <= 0xFFFF) .const_u16 else if (x <= 0xFFFFFFFF) .const_u32 else .const_u64;
    _ = try pushOp(arena, bytecode, op, x);
}

/// `rdim_bytecode_push_sconst`: the constant, then a signed truncation to
/// its size where it fits in 32 bits.
pub fn pushSconst(arena: Allocator, bytecode: *EvalBytecode, x: i64) Allocator.Error!void {
    const bits: u64 = @bitCast(x);
    if (-0x80 <= x and x <= 0x7F) {
        _ = try pushOp(arena, bytecode, .const_u8, bits);
        _ = try pushOp(arena, bytecode, .trunc_signed, 8);
    } else if (-0x8000 <= x and x <= 0x7FFF) {
        _ = try pushOp(arena, bytecode, .const_u16, bits);
        _ = try pushOp(arena, bytecode, .trunc_signed, 16);
    } else if (-0x80000000 <= x and x <= 0x7FFFFFFF) {
        _ = try pushOp(arena, bytecode, .const_u32, bits);
        _ = try pushOp(arena, bytecode, .trunc_signed, 32);
    } else {
        _ = try pushOp(arena, bytecode, .const_u64, bits);
    }
}

/// The bits of a `ty` from `min` to `max` that are in no place, as pieces:
/// unknown ones, and 0 where they are padding.
pub fn pushMissing(arena: Allocator, bytecode: *EvalBytecode, ty: ?*const model.Type, min: u64, max: u64) Allocator.Error!void {
    if (min % 8 != 0 or max % 8 != 0) {
        if (min >= max) return;
        return if (layout.isPadding(ty, min, max)) pushZeroPiece(arena, bytecode, max - min) else pushUnknownPiece(arena, bytecode, max - min);
    }
    var at = min;
    while (at < max) {
        const is_padding = layout.isPadding(ty, at, at + 8);
        var end = at + 8;
        while (end < max and layout.isPadding(ty, end, end + 8) == is_padding) end += 8;
        if (is_padding) try pushZeroPiece(arena, bytecode, end - at) else try pushUnknownPiece(arena, bytecode, end - at);
        at = end;
    }
}

/// A piece of `bits` bits that is 0.
fn pushZeroPiece(arena: Allocator, bytecode: *EvalBytecode, bits: u64) Allocator.Error!void {
    if (bits == 0) return;
    try pushUconst(arena, bytecode, 0);
    if (bits % 8 == 0) {
        _ = try pushOp(arena, bytecode, .partial_value, bits / 8);
    } else _ = try pushOp(arena, bytecode, .partial_value_bit, bits << 32);
}

/// A piece of `bits` bits that is not known (`eval.unknown_piece`).
fn pushUnknownPiece(arena: Allocator, bytecode: *EvalBytecode, bits: u64) Allocator.Error!void {
    if (bits == 0) return;
    try pushUconst(arena, bytecode, 0);
    _ = try pushOp(arena, bytecode, .partial_value_bit, bits << 32 | eval.unknown_piece);
}

/// `rdim_bytecode_push_convert`.
pub fn pushConvert(arena: Allocator, bytecode: *EvalBytecode, in: eval.EvalTypeGroup, out: eval.EvalTypeGroup) Allocator.Error!void {
    const p: u64 = @as(u16, @backingInt(in)) | (@as(u16, @backingInt(out)) << 8);
    _ = try pushOp(arena, bytecode, .convert, p);
}

/// `rdim_bytecode_concat_in_place`: appends `right`'s ops to `left` and
/// empties `right`.
pub fn concatInPlace(left: *EvalBytecode, right: *EvalBytecode) void {
    const right_first = right.first_op orelse return;
    if (left.last_op) |left_last| {
        left_last.next = right_first;
        left.last_op = right.last_op;
        left.op_count +%= right.op_count;
        left.encoded_size +%= right.encoded_size;
    } else {
        left.* = right.*;
    }
    right.* = .{};
}

/// `rdim_is_bytecode_tls_dependent`.
pub fn isTlsDependent(bytecode: EvalBytecode) bool {
    var it = bytecode.first_op;
    while (it) |n| : (it = n.next) {
        if (n.op == .tls_off) return true;
    }
    return false;
}

/// Writes `bytecode`'s ops and immediates (little-endian) to `out`, which
/// holds `encoded_size` bytes, as baking lays a stream out; immediates of
/// more than eight bytes are zero past `p`. Returns the bytes written.
pub fn encode(bytecode: EvalBytecode, out: []u8) usize {
    var off: usize = 0;
    var it = bytecode.first_op;
    while (it) |n| : (it = n.next) {
        if (off >= out.len) break;
        out[off] = @backingInt(n.op);
        off += 1;
        const size: usize = @min(n.p_size, out.len - off);
        var i: usize = 0;
        while (i < size) : (i += 1) {
            out[off + i] = if (i < 8) @truncate(n.p >> @intCast(i * 8)) else 0;
        }
        off += size;
    }
    return off;
}
