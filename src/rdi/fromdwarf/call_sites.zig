//! What DWARF says of calls: the values the called function's parameters
//! began with, by the address the call returns to (DWARF 5, 3.4; before
//! it, GNU's extension).

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const model = @import("../make/model.zig");
const expressions = @import("expressions.zig");

const AT = std.dwarf.AT;
const OP = std.dwarf.OP;
const TAG = std.dwarf.TAG;
const Allocator = std.mem.Allocator;
const Env = expressions.Env;
const Ref = dwarf.File.Ref;

/// Takes the call site `r` of the function `env` is in, where it says a
/// value there is bytecode for.
pub fn add(env: Env, r: Ref) Allocator.Error!void {
    const c = env.c;
    const u = &c.f.units[r.unit];
    // the function a tail call goes to returns elsewhere
    if (u.hasFlag(r.die, AT.call_tail_call) or u.hasFlag(r.die, AT.GNU_tail_call)) return;
    const at = c.f.attr(r, AT.call_return_pc) orelse
        (if (c.f.tag(r) == TAG.GNU_call_site) c.f.attr(r, AT.low_pc) else null) orelse return;
    const voff = c.voffFromAddress(c.f.address(r.unit, at) orelse return) orelse return;

    var values: std.ArrayList(model.CallSiteValue) = .empty;
    var it = u.children(r.die);
    while (it.next()) |die| {
        const child: Ref = .{ .unit = r.unit, .die = die };
        switch (c.f.tag(child)) {
            TAG.call_site_parameter, TAG.GNU_call_site_parameter => {},
            else => continue,
        }
        const place = expressionOf(c.f.attr(child, AT.location)) orelse continue;
        const x = expressionOf(c.f.attr(child, AT.call_value) orelse c.f.attr(child, AT.GNU_call_site_value)) orelse continue;
        const reg = try expressions.registerOf(env, place) orelse continue;
        const loc = try expressions.toValue(env, x) orelse continue;
        try values.append(c.arena, .{ .reg_code = reg, .location = loc });
    }
    if (values.items.len == 0) return;
    // code that is in two entries is one call
    const gop = try c.call_site_voffs.getOrPut(c.arena, voff);
    if (gop.found_existing) return;
    try c.call_sites.append(c.arena, .{ .return_voff = @intCast(voff), .values = values.items });
}

fn expressionOf(v: ?dwarf.Value) ?[]const u8 {
    return switch (v orelse return null) {
        .expression, .block => |x| x,
        else => null,
    };
}
