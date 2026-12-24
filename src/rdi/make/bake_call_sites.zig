//! The call sites of a bake: rstd's own table (`../call_sites.zig`), which
//! the RAD Debugger's maker has not.

const std = @import("std");
const call_sites = @import("../call_sites.zig");
const format = @import("../format.zig");
const bake_state = @import("bake_state.zig");
const building = @import("building.zig");
const model = @import("model.zig");
const sections = @import("sections.zig");

const Allocator = std.mem.Allocator;
const State = bake_state.State;

/// Every site's values as symbols, for `bakeSymbols` to place with the
/// others; the sites are sorted here.
pub fn gather(s: *State) Allocator.Error!void {
    const sites = s.params.call_sites;
    std.mem.sort(model.CallSite, sites, {}, struct {
        fn f(_: void, a: model.CallSite, b: model.CallSite) bool {
            return a.return_voff < b.return_voff;
        }
    }.f);
    for (sites) |site| {
        for (site.values) |v| {
            const sym = try s.call_site_values.push(s.scratch, 1024);
            try building.locationCaseListPush(s.scratch, &sym.location_cases, v.location, .{});
        }
    }
}

/// The table, of the locations `bakeSymbols` made of `gather`'s symbols;
/// none for no sites.
pub fn bake(s: *State, placed: []const format.Symbol) Allocator.Error!void {
    const sites = s.params.call_sites;
    if (sites.len == 0) return;
    var out: std.ArrayList(u8) = .empty;
    const header: call_sites.Header = .{ .site_count = @intCast(sites.len), .value_count = @intCast(s.call_site_values.total_count) };
    try out.appendSlice(s.arena, std.mem.asBytes(&header));
    var first: u32 = 0;
    for (sites) |site| {
        const row: call_sites.Site = .{ .return_voff = site.return_voff, .value_first = first };
        try out.appendSlice(s.arena, std.mem.asBytes(&row));
        first += @intCast(site.values.len);
    }
    var i: usize = 1;
    for (sites) |site| {
        for (site.values) |v| {
            const row: call_sites.Value = .{ .location = placed[i].location, .reg_code = v.reg_code };
            try out.appendSlice(s.arena, std.mem.asBytes(&row));
            i += 1;
        }
    }
    s.bundle.call_sites = sections.makeUnpacked(out.items);
}
