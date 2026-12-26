//! Types pass 3: every namespace a type's qualified name implies, each
//! prefix before a `::` outside its template arguments. Ported from the
//! RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`,
//! "types pass 3: gather all unique namespaces from types") at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const context = @import("../context.zig");
const parallel = @import("../parallel.zig");
const leaves = @import("../types/leaves.zig");
const map = @import("map.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

/// What a range of type indices gathers: its namespaces, each once, and
/// how many it met in all.
const Gathered = struct {
    names: std.StringArrayHashMapUnmanaged(void) = .empty,
    count: u64 = 0,
};

const Stage = struct {
    c: *Context,
    out: []Gathered,

    fn range(s: Stage, r: usize, lo: usize, hi: usize) Allocator.Error!void {
        const g = &s.out[r];
        const tpi = &s.c.p.tpi_leaf;
        for (lo..hi) |idx| {
            const itype: u32 = @intCast(idx);
            if (itype < s.c.types.itype_first) continue;
            const l = leaves.at(tpi, itype) orelse continue;
            const n = leaves.named(l) orelse continue;
            try gatherFromName(s.c.arena, g, n.name);
        }
    }
};

fn gatherFromName(arena: Allocator, g: *Gathered, name: []const u8) Allocator.Error!void {
    const before_templates = name[0 .. std.mem.find(u8, name, "<") orelse name.len];
    var pos: usize = 0;
    while (pos < before_templates.len) : (pos = std.mem.findPos(u8, before_templates, pos + 1, "::") orelse before_templates.len) {
        const ns = before_templates[0..pos];
        if (ns.len == 0) continue;
        g.count += 1;
        try g.names.put(arena, ns, {});
    }
}

/// The namespaces of every type, in a map with the reference's slot count:
/// a third of the namespaces met, at least one.
pub fn gather(c: *Context) Allocator.Error!map.Map {
    const n = parallel.rangeCount(c.p.thread_count, c.types.itype_opl);
    const out = try c.arena.alloc(Gathered, n);
    @memset(out, .{});
    try parallel.runRanges(c.p.thread_count, c.types.itype_opl, Stage{ .c = c, .out = out }, Stage.range);
    var total: u64 = 0;
    for (out) |g| total += g.count;
    var m: map.Map = .{ .slot_count = @max(total / 3, 1) };
    for (out) |g| {
        for (g.names.keys()) |name| try m.add(c.arena, name);
    }
    return m;
}
