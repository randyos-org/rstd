//! Types pass 2: per type index, the chain of indices it depends on,
//! deepest first, so that types are made after what they refer to and
//! refer only backward. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "types pass 2:
//! produce per-itype itype chain") at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../../../../bytes.zig");
const codeview = @import("../../../../codeview/__root__.zig");
const params = @import("../params.zig");
const context = @import("../context.zig");
const parallel = @import("../parallel.zig");
const leaves = @import("leaves.zig");
const table = @import("table.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;
const leaf = codeview.leaf;
const no_parent = std.math.maxInt(u32);

/// A dependency to walk, and the index in the walk of the one it came
/// from.
const Task = struct {
    itype: u32,
    parent: u32,
};

/// The scratch a range of type indices reuses.
const Scratch = struct {
    tasks: std.ArrayList(Task) = .empty,
    pushed: std.ArrayList(u32) = .empty,
    deps: std.ArrayList(u32) = .empty,
};

/// Fills `c.types.chains`.
pub fn fill(c: *Context) Allocator.Error!void {
    try parallel.runRanges(c.p.thread_count, c.types.itype_opl, c, range);
}

fn range(c: *Context, _: usize, lo: usize, hi: usize) Allocator.Error!void {
    var s: Scratch = .{};
    for (lo..hi) |idx| {
        const itype: u32 = @intCast(idx);
        try chainOf(c.arena, &s, &c.types, &c.p.tpi_leaf, itype);
        // the reference pushes onto a stack, so the chain is read back last
        // pushed first
        const chain = try c.arena.alloc(u32, s.pushed.items.len);
        for (chain, 0..) |*d, i| d.* = s.pushed.items[s.pushed.items.len - 1 - i];
        c.types.chains[idx] = chain;
    }
}

/// The indices pushed for `itype`, in push order, into `s.pushed`: itself,
/// then each dependency as the breadth-first walk reaches it.
fn chainOf(arena: Allocator, s: *Scratch, t: *const table.Table, tpi: *const params.LeafStream, itype: u32) Allocator.Error!void {
    s.pushed.clearRetainingCapacity();
    try s.pushed.append(arena, itype);
    if (itype < tpi.itype_first) return;
    s.tasks.clearRetainingCapacity();
    try s.tasks.append(arena, .{ .itype = itype, .parent = no_parent });
    var i: usize = 0;
    while (i < s.tasks.items.len) : (i += 1) {
        const task = s.tasks.items[i];
        if (task.itype >= t.itype_opl) continue;
        const walk_itype = t.fwd(task.itype);
        if (walk_itype < tpi.itype_first or tpi.itype_opl <= walk_itype) continue;
        if (onCycle(s.tasks.items, t, task.parent, walk_itype)) continue;
        const l = leaves.at(tpi, walk_itype) orelse continue;
        s.deps.clearRetainingCapacity();
        try dependencies(arena, &s.deps, tpi, l);
        for (s.deps.items) |dep| {
            try s.pushed.append(arena, dep);
            try s.tasks.append(arena, .{ .itype = dep, .parent = @intCast(i) });
        }
    }
}

/// Whether `walk_itype` is already on the walk from the root to `parent`.
fn onCycle(tasks: []const Task, t: *const table.Table, parent: u32, walk_itype: u32) bool {
    var p = parent;
    while (p != no_parent) : (p = tasks[p].parent) {
        if (t.fwd(tasks[p].itype) == walk_itype) return true;
    }
    return false;
}

/// The indices leaf `l` refers to, in the reference's order.
fn dependencies(arena: Allocator, out: *std.ArrayList(u32), tpi: *const params.LeafStream, l: leaves.Leaf) Allocator.Error!void {
    switch (l.kind) {
        .modifier => {
            const lf = bytes.readAt(leaf.Modifier, l.data, 0) orelse return;
            try out.append(arena, lf.itype);
        },
        .pointer => {
            const lf = bytes.readAt(leaf.Pointer, l.data, 0) orelse return;
            try out.append(arena, lf.itype);
        },
        .procedure => {
            const lf = bytes.readAt(leaf.Procedure, l.data, 0) orelse return;
            try out.append(arena, lf.ret_itype);
            try appendArgs(arena, out, tpi, lf.arg_itype);
        },
        .mfunction => {
            const lf = bytes.readAt(leaf.MFunction, l.data, 0) orelse return;
            try out.appendSlice(arena, &.{ lf.ret_itype, lf.arg_itype, lf.this_itype });
            try appendArgs(arena, out, tpi, lf.arg_itype);
        },
        .bitfield => {
            const lf = bytes.readAt(leaf.BitField, l.data, 0) orelse return;
            try out.append(arena, lf.itype);
        },
        .array => {
            const lf = bytes.readAt(leaf.Array, l.data, 0) orelse return;
            try out.appendSlice(arena, &.{ lf.entry_itype, lf.index_itype });
        },
        .@"enum" => {
            const lf = bytes.readAt(leaf.Enum, l.data, 0) orelse return;
            try out.append(arena, lf.base_itype);
        },
        else => {},
    }
}

fn appendArgs(arena: Allocator, out: *std.ArrayList(u32), tpi: *const params.LeafStream, arg_itype: u32) Allocator.Error!void {
    const args = leaves.argList(tpi, arg_itype) orelse return;
    for (0..args.count) |i| try out.append(arena, args.get(@intCast(i)));
}
