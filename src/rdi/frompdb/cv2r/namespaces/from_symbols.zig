//! The namespaces the symbols say about: which of the types' namespaces
//! are procedures' names, and the namespaces only global symbols' names
//! imply. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "set bit in all
//! namespace nodes that correspond to scopes" and "gather all namespaces
//! which are only encoded in symbols") at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const helpers = @import("../helpers.zig");
const context = @import("../context.zig");
const parallel = @import("../parallel.zig");
const map = @import("map.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

/// Marks each namespace named as an LPROC32 or GPROC32 names its
/// procedure.
pub fn markScopes(c: *Context) Allocator.Error!void {
    try parallel.run(c.p.thread_count, c.p.comp_units.len, c, markUnit);
}

fn markUnit(c: *Context, i: usize) Allocator.Error!void {
    const sym = c.p.comp_units[i].sym;
    var it = codeview.RecIter.initEx(sym.data, .symbol, sym.sym_align);
    while (it.next()) |record| {
        const kind = helpers.symKind(record);
        switch (kind) {
            .lproc32, .gproc32 => map.markScope(&c.namespaces, codeview.nameFromSymbol(kind, record.data)),
            else => {},
        }
    }
}

const GatherStage = struct {
    c: *const Context,
    out: []std.StringArrayHashMapUnmanaged(void),

    /// The containers of a unit's global variables, procedures and thread
    /// variables that the types do not name.
    fn each(s: GatherStage, i: usize) Allocator.Error!void {
        const sym = s.c.p.comp_units[i].sym;
        var it = codeview.RecIter.initEx(sym.data, .symbol, sym.sym_align);
        while (it.next()) |record| {
            const kind = helpers.symKind(record);
            switch (kind) {
                .gdata32, .gproc32, .gthread32 => {},
                else => continue,
            }
            const container: helpers.ContainerName = .of(codeview.nameFromSymbol(kind, record.data));
            if (container.name.len == 0 or s.c.namespaces.find(container.name) != null) continue;
            try s.out[i].put(s.c.arena, container.name, {});
        }
    }
};

/// Adds the namespaces only symbols imply, unit by unit.
pub fn gatherOnlyInSymbols(c: *Context) Allocator.Error!void {
    const out = try c.arena.alloc(std.StringArrayHashMapUnmanaged(void), c.p.comp_units.len);
    @memset(out, .empty);
    try parallel.run(c.p.thread_count, c.p.comp_units.len, GatherStage{ .c = c, .out = out }, GatherStage.each);
    for (out) |names| {
        for (names.keys()) |name| try c.namespaces.add(c.arena, name);
    }
}
