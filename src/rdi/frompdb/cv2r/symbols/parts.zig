//! A local that optimized code keeps in parts: its DEFRANGE records name
//! the byte of it that each part begins at and no part's size, which the
//! reference takes for the whole. So a part is as large as the number the
//! type has there, and no larger than its register, or, for an integer in
//! memory, than an address, nor does it reach the next part. What no part
//! is known to hold is marked as unknown; a part that holds several numbers
//! shows its first. The sizes need the members of types, which are made
//! after the symbols, so a unit's parts wait for them.

const std = @import("std");
const pdb = @import("../../../../pdb/__root__.zig");
const eval = @import("../../../eval.zig");
const format = @import("../../../format.zig");
const model = @import("../../../make/model.zig");
const building = @import("../../../make/building.zig");
const bytecode = @import("../../../make/bytecode.zig");
const layout = @import("../../../make/type_layout.zig");
const canonical = @import("../canonical.zig");
const location = @import("../location.zig");

const Allocator = std.mem.Allocator;
const Range = model.Rng1U64;

const Register = canonical.Register;

/// An x87 register, which has any float as one of 80 bits.
fn isX87(r: Register) bool {
    return r.size == 10;
}

fn isLongDouble(ty: *const model.Type) bool {
    var it: ?*const model.Type = ty;
    while (it) |t| : (it = t.direct_type) switch (t.kind) {
        .modifier, .alias => {},
        .f80 => return true,
        else => return false,
    };
    return false;
}

/// The location of a whole variable of type `ty` in a register, null where
/// the register does not have its bytes.
pub fn inRegister(arena: Allocator, r: Register, ty: ?*const model.Type) Allocator.Error!?model.Location {
    if (ty) |t| if (if (isX87(r)) !isLongDouble(t) else t.byte_size > r.size) return null;
    if (r.pos == 0) return .{ .kind = .val_reg, .reg_code = r.code };
    var code: model.EvalBytecode = .{};
    _ = try bytecode.pushOp(arena, &code, .reg_read, eval.encodeRegReadParam(r.code, r.size, r.pos));
    return .{ .kind = .val_bytecode_stream, .bytecode = code };
}

/// Where a part is.
pub const Place = union(enum) {
    register: Register,
    /// At a register plus an offset.
    memory: struct { code: u8, off: i64 },
    /// At x86's virtual frame plus an offset.
    frame: struct { frame: pdb.frame_data.VirtualFrame, off: i64 },
    /// At the address read from a register plus an offset, plus `after`.
    indirect: struct { code: u8, off: i64, after: i64 },

    fn address(p: Place, arena: Allocator, arch: format.Arch) Allocator.Error!?model.Location {
        return switch (p) {
            .register => null,
            .memory => |m| try location.fromAddrRegOff(arena, arch, m.code, @intCast(arch.addrSize()), 0, m.off, false),
            .frame => |f| try location.fromVirtualFrame(arena, f.frame, f.off),
            .indirect => |i| try location.fromAddrAtRegOff(arena, arch, i.code, i.off, i.after),
        };
    }

    /// Where the variable is whose byte `off` is here, were it all there.
    fn before(p: Place, off: i64) ?Place {
        var q = p;
        switch (q) {
            .register => return null,
            .memory => |*m| m.off -= off,
            .frame => |*f| f.off -= off,
            .indirect => |*i| i.after -= off,
        }
        return q;
    }
};

pub const Part = struct { off: u32, place: Place, ranges: []const Range };

/// A local with its parts.
pub const Local = struct { symbol: *model.Symbol, parts: std.ArrayList(Part) = .empty };

/// The locals in parts of a unit, each one's together.
pub const Locals = std.ArrayList(Local);

/// Adds a part of `symbol` over `range` less `gaps`.
pub fn push(arena: Allocator, locals: *Locals, symbol: *model.Symbol, off: u32, place: Place, range: Range, gaps: []const u8) Allocator.Error!void {
    if (locals.items.len == 0 or locals.items[locals.items.len - 1].symbol != symbol) try locals.append(arena, .{ .symbol = symbol });
    const l = &locals.items[locals.items.len - 1];
    const ranges = try location.rangesLessGaps(arena, range, gaps);
    try l.parts.append(arena, .{ .off = off, .place = place, .ranges = ranges });
}

/// Gives each local its places, now that the types have their members; the
/// ones it has whole come first.
pub fn finish(arena: Allocator, arch: format.Arch, locals: []const Local) Allocator.Error!void {
    for (locals) |*l| try finishOne(arena, arch, l);
}

/// The bytes a value of RDI's bytecode can have.
const max_value = 64;

/// A part known to be there, with its size.
const Known = struct {
    part: *const Part,
    size: u64,

    fn before(_: void, a: Known, b: Known) bool {
        return a.part.off < b.part.off;
    }
};

fn finishOne(arena: Allocator, arch: format.Arch, l: *const Local) Allocator.Error!void {
    const ty = l.symbol.type orelse return;
    // where the set of parts may change
    var bounds: std.ArrayList(u64) = .empty;
    for (l.parts.items) |p| for (p.ranges) |r| try bounds.appendSlice(arena, &.{ r.min, r.max });
    std.mem.sort(u64, bounds.items, {}, std.sort.asc(u64));

    var last: std.ArrayList(Known) = .empty;
    var from: u64 = 0;
    for (bounds.items, 0..) |at, i| {
        const next = if (i + 1 < bounds.items.len) bounds.items[i + 1] else at;
        if (next == at and i + 1 != bounds.items.len) continue;
        var now: std.ArrayList(Known) = .empty;
        if (next != at) for (l.parts.items) |*p| {
            if (!holds(p, at) or has(now.items, p.off)) continue;
            if (isShared(l.parts.items, p, at)) continue;
            const size = sizeOf(arch, ty, l.parts.items, p);
            if (size != 0) try now.append(arena, .{ .part = p, .size = size });
        };
        if (now.items.len == last.items.len and same(now.items, last.items)) continue;
        try pushCase(arena, arch, l.symbol, ty, last.items, .{ .min = from, .max = at });
        last = now;
        from = at;
    }
}

fn holds(p: *const Part, voff: u64) bool {
    for (p.ranges) |r| if (r.min <= voff and voff < r.max) return true;
    return false;
}

/// Whether another part is said to be in the same register at `voff`: LLVM
/// says so of parts it computes from one, and which of them is in it, if
/// any, is not known.
fn isShared(all: []const Part, p: *const Part, voff: u64) bool {
    if (p.place != .register) return false;
    for (all) |*o| {
        if (o.off == p.off or o.place != .register or !holds(o, voff)) continue;
        if (o.place.register.code == p.place.register.code and o.place.register.pos == p.place.register.pos) return true;
    }
    return false;
}

/// Whether a part from `off` on is there already; the first one stands.
fn has(known: []const Known, off: u32) bool {
    for (known) |k| if (k.part.off == off) return true;
    return false;
}

fn same(a: []const Known, b: []const Known) bool {
    for (a, b) |x, y| if (x.part != y.part) return false;
    return true;
}

fn sizeOf(arch: format.Arch, ty: *const model.Type, all: []const Part, p: *const Part) u64 {
    const scalar = layout.scalarAt(ty, p.off) orelse return 0;
    var size = scalar.end - p.off;
    for (all) |o| {
        if (o.off > p.off) size = @min(size, o.off - p.off);
    }
    switch (p.place) {
        .register => |r| {
            if (!isX87(r)) return @min(size, r.size);
            // only all of a long double is as it is in the register
            return if (scalar.is_float and size >= 10) 10 else 0;
        },
        .memory, .frame, .indirect => return if (scalar.is_float) size else @min(size, arch.addrSize()),
    }
}

/// The variable where `known` are its parts, sorted here.
fn pushCase(arena: Allocator, arch: format.Arch, symbol: *model.Symbol, ty: *const model.Type, known: []Known, range: Range) Allocator.Error!void {
    if (known.len == 0 or range.min == range.max) return;
    std.mem.sort(Known, known, {}, Known.before);
    const loc = try inOnePlace(arena, arch, ty, known) orelse try inPieces(arena, arch, ty, known) orelse return;
    try building.locationCaseListPush(arena, &symbol.location_cases, loc, range);
}

/// The variable's own address where all of it is in memory in its order.
fn inOnePlace(arena: Allocator, arch: format.Arch, ty: *const model.Type, known: []const Known) Allocator.Error!?model.Location {
    const place = known[0].part.place.before(known[0].part.off) orelse return null;
    var at: u64 = 0;
    for (known) |k| {
        const other = k.part.place.before(k.part.off) orelse return null;
        if (!std.meta.eql(place, other)) return null;
        if (at < k.part.off and !layout.isPadding(ty, at * 8, @as(u64, k.part.off) * 8)) return null;
        at = k.part.off + k.size;
    }
    if (!layout.isPadding(ty, at * 8, @as(u64, ty.byte_size) * 8)) return null;
    return place.address(arena, arch);
}

/// The value of its pieces, null where none of them fits one.
fn inPieces(arena: Allocator, arch: format.Arch, ty: *const model.Type, known: []const Known) Allocator.Error!?model.Location {
    var code: model.EvalBytecode = .{};
    const end = @min(ty.byte_size, max_value);
    var at: u64 = 0;
    for (known) |k| {
        if (k.part.off >= end) break;
        try bytecode.pushMissing(arena, &code, ty, at * 8, @as(u64, k.part.off) * 8);
        const size = @min(k.size, end - k.part.off);
        if (k.part.place == .register) {
            const r = k.part.place.register;
            _ = try bytecode.pushOp(arena, &code, .reg_read, eval.encodeRegReadParam(r.code, @intCast(size), r.pos));
        } else {
            const loc = try k.part.place.address(arena, arch) orelse return null;
            try location.pushAddress(arena, &code, arch, loc);
            _ = try bytecode.pushOp(arena, &code, .mem_read, size);
        }
        _ = try bytecode.pushOp(arena, &code, .partial_value, size);
        at = k.part.off + size;
    }
    if (code.op_count == 0) return null;
    try bytecode.pushMissing(arena, &code, ty, at * 8, @as(u64, end) * 8);
    return .{ .kind = .val_bytecode_stream, .bytecode = code };
}
