//! Locals, globals and constants with where they are, against the test
//! program's source.

const std = @import("std");
const rdi = @import("../../__root__.zig");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;
const lookup = rdi.lookup;
const location = rdi.location;
const Parsed = rdi.Parsed;
const Symbol = rdi.format.Symbol;

/// The local `name` in scope `scope_idx` or a scope in it.
fn localIn(p: *const Parsed, scope_idx: u32, name: []const u8) ?Symbol {
    const s = p.element(.scopes, scope_idx);
    const locals = p.table(.local_variables).sub(s.local_first, s.local_count);
    for (0..@intCast(locals.len)) |i| {
        const l = locals.get(i);
        if (std.mem.eql(u8, p.stringFromIdx(l.name_string_idx), name)) return l;
    }
    var child = s.first_child_scope_idx;
    while (child != 0) : (child = p.element(.scopes, child).next_sibling_scope_idx) {
        if (localIn(p, child, name)) |l| return l;
    }
    return null;
}

fn symbolNamed(p: *const Parsed, comptime table: rdi.SectionKind, name: []const u8) !Symbol {
    const all = p.table(table);
    var i: u64 = 1;
    while (i < all.len) : (i += 1) {
        if (std.mem.eql(u8, p.stringFromIdx(all.get(i).name_string_idx), name)) return all.get(i);
    }
    return error.NoSymbol;
}

test "rdi fromdwarf: locals and parameters in the frame" {
    for (common.programs[0..2]) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        for ([_]struct { []const u8, []const u8, bool }{
            .{ "main", "argc", true }, .{ "main", "last", false },   .{ "main", "bits", false },   .{ "main", "doubled", false },
            .{ "main", "w", true },    .{ "dw_sum", "count", true }, .{ "dw_sum", "step", false },
        }) |w| {
            const l = localIn(p, lookup.procedureFromName(p, w[0]).root_scope_idx, w[1]) orelse return error.NoLocal;
            try testing.expectEqual(w[2], l.symbol_flags & rdi.format.SymbolFlags.is_param != 0);
            try testing.expectEqual(location.LocationKind.addr_reg_plus_off, location.kind(l.location));
            try testing.expect(l.type_idx != 0);
        }
        // a static one is not in the frame
        try testing.expectEqual(null, localIn(p, lookup.procedureFromName(p, "main").root_scope_idx, "calls"));
        const calls = try rdi.local.fullyQualifiedSymbol(gpa, p, try symbolNamed(p, .global_variables, "calls"));
        defer gpa.free(calls);
        try testing.expectEqualStrings("main::calls", calls);
    }
}

test "rdi fromdwarf: an optimized local where it is one" {
    var conv = try common.convert(common.programs[2], 1);
    defer conv.deinit();
    const p = &conv.p;
    const sf = conv.sourceFile("dwarf.c") orelse return error.NoSourceFile;
    const main = lookup.procedureFromName(p, "main");
    const root = p.element(.scopes, main.root_scope_idx);
    const first = p.element(.scope_voff_data, root.voff_range_first);
    const argv = localIn(p, main.root_scope_idx, "argv") orelse return error.NoLocal;
    // the second argument's register as it starts, then only what the caller
    // knows
    const loc = p.locationFromLocationVoff(argv.location, first);
    try testing.expectEqual(location.LocationKind.val_reg, location.kind(loc));
    try testing.expectEqual(@backingInt(rdi.regs.RegCodeX64.rdx), location.regCode(loc));
    const later = p.locationFromLocationVoff(argv.location, lookup.firstVoffFromSourceFileLineNum(p, sf.file, common.markLine("main_nested")));
    try testing.expectEqual(location.LocationKind.val_bytecode_stream, location.kind(later));
    const code = p.table(.locations_bytecode_data).data[@intCast(location.bytecodeDataOff(later))..];
    try testing.expectEqual(@backingInt(rdi.eval.EvalOp.call_site_value), code[0]);
}

test "rdi fromdwarf: an optimized record in two registers" {
    var conv = try common.convert(common.programs[2], 1);
    defer conv.deinit();
    const p = &conv.p;
    const sf = conv.sourceFile("dwarf.c") orelse return error.NoSourceFile;
    // in the loop's end: after it only a part is left
    const at = lookup.firstVoffFromSourceFileLineNum(p, sf.file, common.markLine("split_done")) - 1;
    const s = localIn(p, lookup.procedureFromName(p, "dw_split").root_scope_idx, "s") orelse return error.NoLocal;
    const loc = p.locationFromLocationVoff(s.location, at);
    try testing.expectEqual(location.LocationKind.val_bytecode_stream, location.kind(loc));
    const code = p.table(.locations_bytecode_data).data[@intCast(location.bytecodeDataOff(loc))..];
    const Op = rdi.eval.EvalOp;
    // the padding last
    const want = [_]Op{ .reg_read, .partial_value, .reg_read, .partial_value, .const_u8, .partial_value, .stop };
    var off: usize = 0;
    for (want) |w| {
        const op: Op = @fromBackingInt(code[off]);
        try testing.expectEqual(w, op);
        off += 1 + op.info().decodes;
    }
}

test "rdi fromdwarf: globals, thread variables and constants" {
    for (common.programs) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        const counter = try symbolNamed(p, .global_variables, "dw_counter");
        try testing.expectEqual(location.LocationKind.module_off, location.kind(counter.location));
        // its first value in the image
        try testing.expectEqual(@as(u32, 7), try common.imageInt(prog.image, location.voff(counter.location)));
        try testing.expect(counter.container_flags & rdi.format.ContainerFlags.external != 0);

        const first_tls = try symbolNamed(p, .thread_variables, "dw_first_tls");
        const tls = try symbolNamed(p, .thread_variables, "dw_tls");
        try testing.expectEqual(@as(u32, 1), try common.imageTlsInt(prog.image, location.toff(first_tls.location)));
        try testing.expectEqual(@as(u32, 3), try common.imageTlsInt(prog.image, location.toff(tls.location)));
        if (prog.optimized) continue;

        const minus = try symbolNamed(p, .constants, "shade_minus");
        const off: usize = @intCast(location.constantDataOff(minus.location));
        const data = p.table(.locations_constant_data).data;
        try testing.expectEqual(@as(i64, -2), std.mem.readInt(i64, data[off..][0..8], .little));
    }
}

test "rdi fromdwarf: C++ variables in their containers" {
    var conv = try common.convert(common.cpp, 1);
    defer conv.deinit();
    const p = &conv.p;
    for ([_][2][]const u8{ .{ "counter", "geo::counter" }, .{ "made", "geo::inner::Point::made" } }) |w| {
        const full = try rdi.local.fullyQualifiedSymbol(gpa, p, try symbolNamed(p, .global_variables, w[0]));
        defer gpa.free(full);
        try testing.expectEqualStrings(w[1], full);
    }
    const left = try rdi.local.fullyQualifiedSymbol(gpa, p, try symbolNamed(p, .constants, "left"));
    defer gpa.free(left);
    try testing.expectEqualStrings("geo::inner::Point::Side::left", left);
    const this = localIn(p, lookup.procedureFromName(p, "sum").root_scope_idx, "this") orelse return error.NoLocal;
    try testing.expect(this.symbol_flags & rdi.format.SymbolFlags.is_param != 0);
}
