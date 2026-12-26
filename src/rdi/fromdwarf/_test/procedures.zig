//! Procedures, their scopes and what is inlined, against the test
//! program's source.

const std = @import("std");
const rdi = @import("../../__root__.zig");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;
const lookup = rdi.lookup;
const Parsed = rdi.Parsed;

fn voffOfLine(conv: anytype, name: []const u8) !u64 {
    const sf = conv.sourceFile("dwarf.c") orelse return error.NoSourceFile;
    const voff = lookup.firstVoffFromSourceFileLineNum(&conv.p, sf.file, common.markLine(name));
    try testing.expect(voff != 0);
    return voff;
}

fn procedureAt(p: *const Parsed, voff: u64) []const u8 {
    return p.stringFromIdx(p.procedureFromVoff(voff).name_string_idx);
}

test "rdi fromdwarf: the procedure at a line, by name and type" {
    for (common.programs) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        for ([_][2][]const u8{ .{ "add_sum", "dw_add" }, .{ "scale_body", "dw_scale" }, .{ "sum_step", "dw_sum" }, .{ "main_add", "main" } }) |w| {
            try testing.expectEqualStrings(w[1], procedureAt(p, try voffOfLine(&conv, w[0])));
        }
        const sum = lookup.procedureFromName(p, "dw_sum");
        const f = p.element(.type_nodes, sum.type_idx);
        try testing.expectEqual(rdi.types.TypeKind.function, f.kind);
        // an int and the rest
        try testing.expectEqual(@as(u32, 2), f.count());
        const last = p.idxRunFromFirstCount(f.paramIdxRunFirst(), f.count()).get(1);
        try testing.expectEqual(rdi.types.TypeKind.variadic, p.element(.type_nodes, last).kind);
        try testing.expect(sum.container_flags & rdi.format.ContainerFlags.external != 0);
        try testing.expectEqualStrings("dw_sum", p.stringFromIdx(sum.link_name_string_idx));
        // both functions that are only inlined have none
        try testing.expectEqual(@as(u32, 0), lookup.procedureFromName(p, "dw_nested").root_scope_idx);
    }
}

test "rdi fromdwarf: inlined functions, one in the other" {
    for (common.programs[0..2]) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        // the call's line, then the code of the innermost function
        const call = try voffOfLine(&conv, "main_nested");
        const main_scope = p.element(.scopes, p.procedureFromVoff(call).root_scope_idx);
        var found = false;
        var i: u64 = 1;
        const scopes = p.table(.scopes);
        while (i < scopes.len) : (i += 1) {
            const scope = scopes.get(i);
            const site = p.element(.inline_sites, scope.inline_site_idx);
            if (!std.mem.eql(u8, "dw_twice", p.stringFromIdx(site.name_string_idx))) continue;
            found = true;
            const parent = p.element(.scopes, scope.parent_scope_idx);
            const outer = p.element(.inline_sites, parent.inline_site_idx);
            try testing.expectEqualStrings("dw_nested", p.stringFromIdx(outer.name_string_idx));
            try testing.expectEqual(main_scope.proc_idx, scope.proc_idx);
            // each line table has its own function's lines
            const voff = p.element(.scope_voff_data, scope.voff_range_first);
            for ([_]struct { rdi.format.InlineSite, []const u8 }{ .{ site, "twice_body" }, .{ outer, "nested_body" } }) |w| {
                const lt = rdi.lines.parsedFromLineTable(p, p.element(.line_tables, w[0].line_table_idx));
                const l = lt.lines.get(rdi.lines.lineInfoIdxFromVoff(lt, voff));
                try testing.expectEqual(common.markLine(w[1]), l.line_num);
            }
        }
        try testing.expect(found);
    }
}

test "rdi fromdwarf: C++ procedures in their containers" {
    var conv = try common.convert(common.cpp, 1);
    defer conv.deinit();
    const p = &conv.p;
    for ([_][2][]const u8{ .{ "sum", "geo::inner::Point::sum" }, .{ "origin", "geo::inner::Point::origin" }, .{ "main", "main" } }) |w| {
        const proc = lookup.procedureFromName(p, w[0]);
        const full = try rdi.local.fullyQualifiedSymbol(gpa, p, proc);
        defer gpa.free(full);
        try testing.expectEqualStrings(w[1], full);
    }
    const sum = lookup.procedureFromName(p, "sum");
    try testing.expect(std.mem.startsWith(u8, p.stringFromIdx(sum.link_name_string_idx), "_Z"));
    try testing.expectEqualStrings("Point", p.stringFromIdx(p.element(.type_nodes, lookup.containerUdtFromProcedure(p, sum).self_type_idx).nameStringIdx()));
}
