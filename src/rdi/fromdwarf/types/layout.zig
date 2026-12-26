//! Where a record's members are, and what tells two records or enums of
//! one name apart.

const std = @import("std");
const dwarf = @import("../../../dwarf/__root__.zig");
const context = @import("../context.zig");

const AT = std.dwarf.AT;
const TAG = std.dwarf.TAG;
const OP = std.dwarf.OP;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Ref = dwarf.File.Ref;

/// The offset of a member or a base in its record; null where only a
/// running program can tell, as for a virtual base.
pub fn memberOffset(f: *const dwarf.File, r: Ref) ?u64 {
    const v = f.attr(r, AT.data_member_location) orelse return 0;
    if (v.toUnsigned()) |off| return off;
    const code = switch (v) {
        .block, .expression => |x| x,
        else => return null,
    };
    // DWARF 2 adds it to the record's address
    var it: dwarf.expr.Iterator = .init(code, f.units[r.unit].header.encoding);
    const op = (it.next() catch return null) orelse return null;
    if ((it.next() catch return null) != null) return null;
    return if (op.code == OP.plus_uconst) op.a else null;
}

/// Bits of a record: `off` in the integer at byte `at`.
pub const Bits = struct { at: u64, off: u32, len: u32 };

/// The bits of a member that is a bit field of an integer of `size` bytes;
/// null for a member of whole bytes.
pub fn bitsOf(f: *const dwarf.File, r: Ref, size: u32) ?Bits {
    const len = (f.attr(r, AT.bit_size) orelse return null).toUnsigned() orelse return null;
    if (size == 0 or len == 0 or len > @as(u64, size) * 8) return null;
    // the first bit, counted from the record's start
    var first: u64 = undefined;
    if (f.attr(r, AT.data_bit_offset)) |v| {
        first = v.toUnsigned() orelse return null;
    } else {
        // before DWARF 4: from the integer's highest bit down
        const at = std.math.mul(u64, memberOffset(f, r) orelse return null, 8) catch return null;
        const from_top = if (f.attr(r, AT.bit_offset)) |v| v.toSigned() orelse return null else 0;
        const storage = if (f.attr(r, AT.byte_size)) |v| v.toUnsigned() orelse size else size;
        const low = @as(i128, storage) * 8 - from_top - len;
        first = std.math.cast(u64, @as(i128, at) + low) orelse return null;
    }
    // the integer it lies in, or, over two of them, the byte it starts in
    const width = @as(u64, size) * 8;
    var at = first / width * size;
    if (first - at * 8 + len > width) at = first / 8;
    if (first - at * 8 + len > width) return null;
    return .{ .at = at, .off = @intCast(first - at * 8), .len = @intCast(len) };
}

/// A hash of the data members' names and places, or the enumerators, and
/// for a type `without_name` of where it is declared too.
pub fn hash(c: *Context, r: Ref, without_name: bool) Allocator.Error!u64 {
    const f = c.f;
    const u = &f.units[r.unit];
    var h: std.hash.Wyhash = .init(0);
    var it = u.children(r.die);
    while (it.next()) |die| {
        const m: Ref = .{ .unit = r.unit, .die = die };
        const at: u64 = switch (f.tag(m)) {
            TAG.member => if (f.attr(m, AT.data_bit_offset)) |v| v.toUnsigned() orelse 0 else memberOffset(f, m) orelse 0,
            TAG.enumerator => if (f.attr(m, AT.const_value)) |v| v.toUnsigned() orelse 0 else 0,
            else => continue,
        };
        h.update(f.name(m));
        h.update(std.mem.asBytes(&at));
    }
    if (without_name) {
        const line = if (u.attr(r.die, AT.decl_line)) |v| v.toUnsigned() orelse 0 else 0;
        const column = if (u.attr(r.die, AT.decl_column)) |v| v.toUnsigned() orelse 0 else 0;
        const file = if (u.attr(r.die, AT.decl_file)) |v| v.toUnsigned() orelse 0 else 0;
        const src = if (line != 0) try c.unit_states[r.unit].files.at(c.arena, &c.src_files, file) else null;
        if (src) |s| {
            h.update(s.path);
            h.update(std.mem.asBytes(&line));
            h.update(std.mem.asBytes(&column));
        } else {
            // nothing says it is another's
            h.update(std.mem.asBytes(&r.unit));
            h.update(std.mem.asBytes(&r.die));
        }
    }
    return h.final();
}
