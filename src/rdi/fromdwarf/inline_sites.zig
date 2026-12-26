//! The inlined subroutines of a unit that have code, with the lines that
//! call them.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const context = @import("context.zig");
const spans = @import("spans.zig");

const AT = std.dwarf.AT;
const TAG = std.dwarf.TAG;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Range = dwarf.File.Range;

const none = std.math.maxInt(u32);

pub const Site = struct {
    /// Its entry in the unit, and the index past its last descendant.
    die: u32,
    die_end: u32,
    /// The site it is in, `none` for one a function's own code calls.
    parent: u32,
    ranges: []const Range,
    /// By the unit's index of files.
    call_file: u32,
    call_line: u32,
};

pub const Sites = struct {
    list: []const Site = &.{},

    /// The code of the sites in site `parent` (null for the functions'
    /// own), at the lines that call them, sorted.
    pub fn covers(s: *const Sites, arena: Allocator, parent: ?u32) Allocator.Error![]const spans.Cover {
        var out: std.ArrayList(spans.Cover) = .empty;
        const want = parent orelse none;
        const end = if (parent) |p| s.list[p].die_end else none;
        // sites are in their parents' order, so a site's own come after it
        for (s.list[if (parent) |p| p + 1 else 0..]) |site| {
            if (site.die >= end) break;
            if (site.parent != want) continue;
            // a call at no line keeps the lines of the code itself
            if (site.call_line == 0) continue;
            for (site.ranges) |r| try out.append(arena, .{ .range = r, .file = site.call_file, .line = site.call_line });
        }
        std.sort.block(spans.Cover, out.items, {}, spans.Cover.before);
        return out.items;
    }

    /// The site of entry `die`, null where it is none with code.
    pub fn find(s: *const Sites, die: u32) ?u32 {
        const i = std.sort.binarySearch(Site, s.list, die, struct {
            fn order(d: u32, site: Site) std.math.Order {
                return std.math.order(d, site.die);
            }
        }.order) orelse return null;
        return @intCast(i);
    }
};

pub fn gather(c: *const Context, unit: u32) Allocator.Error!Sites {
    const u = &c.f.units[unit];
    // the innermost site around each entry
    const around = try c.arena.alloc(u32, u.dies.len);
    var out: std.ArrayList(Site) = .empty;
    for (u.dies, 0..) |*d, i| {
        around[i] = if (d.parent == dwarf.unit.no_parent) none else around[d.parent];
        if (d.tag() != TAG.inlined_subroutine) continue;
        const die: u32 = @intCast(i);
        const ranges = try c.codeOf(.{ .unit = unit, .die = die });
        if (ranges.len == 0) continue;
        try out.append(c.arena, .{
            .die = die,
            .die_end = d.next,
            .parent = around[i],
            .ranges = ranges,
            .call_file = number(u, die, AT.call_file),
            .call_line = number(u, die, AT.call_line),
        });
        around[i] = @intCast(out.items.len - 1);
    }
    return .{ .list = out.items };
}

fn number(u: *const dwarf.Unit, die: u32, name: u64) u32 {
    const v = u.attr(die, name) orelse return 0;
    return std.math.lossyCast(u32, v.toUnsigned() orelse 0);
}
