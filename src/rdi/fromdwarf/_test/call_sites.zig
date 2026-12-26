//! Values as a function began, and what the calls of the test program say
//! of them, against its source.

const std = @import("std");
const bins = @import("rstd_test_bins");
const rdi = @import("../../__root__.zig");
const common = @import("common.zig");

const testing = std.testing;
const location = rdi.location;
const EvalOp = rdi.eval.EvalOp;
const rcx = @backingInt(rdi.regs.RegCodeX64.rcx);
const rdx = @backingInt(rdi.regs.RegCodeX64.rdx);

fn bytecodeOf(p: *const rdi.Parsed, loc: location.Location) []const u8 {
    return p.table(.locations_bytecode_data).data[@intCast(location.bytecodeDataOff(loc))..];
}

const programs = [_]common.dwarf_common.Program{
    .{ .version = 5, .image = bins.dwarf5_opt_c_image },
    .{ .version = 5, .image = bins.whole5_image },
};

test "rdi fromdwarf: what calls pass, by the address they return to" {
    for (programs) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        const t: rdi.call_sites.Table = .init(p);
        try testing.expect(t.sites.len != 0);
        const main_idx = p.element(.scopes, rdi.lookup.procedureFromName(p, "main").root_scope_idx).proc_idx;
        // dw_sum(3, 1, ...) in main
        var found = false;
        var before: u32 = 0;
        for (0..@intCast(t.sites.len)) |i| {
            const voff = t.sites.get(i).return_voff;
            try testing.expect(voff > before);
            before = voff;
            // the call is just before it, in some function
            const scope = p.scopeFromVoff(voff - 1);
            try testing.expect(scope.proc_idx != 0);
            const a = bytecodeOf(p, t.find(voff, rcx) orelse continue);
            const b = bytecodeOf(p, t.find(voff, rdx) orelse continue);
            const const_u8 = @backingInt(EvalOp.const_u8);
            if (std.mem.eql(u8, a[0..3], &.{ const_u8, 3, 0 }) and std.mem.eql(u8, b[0..3], &.{ const_u8, 1, 0 })) {
                found = true;
                try testing.expectEqual(main_idx, scope.proc_idx);
            }
        }
        try testing.expect(found);
    }
}

test "rdi fromdwarf: a parameter as its function began" {
    var conv = try common.convert(programs[0], 1);
    defer conv.deinit();
    const p = &conv.p;
    // `k` of dw_twice's callers aside, `first` of dw_split is lost in its loop
    const split = p.element(.scopes, rdi.lookup.procedureFromName(p, "dw_split").root_scope_idx);
    var found = false;
    for (split.local_first..split.local_first + split.local_count) |i| {
        const sym = p.element(.local_variables, i);
        if (!std.mem.eql(u8, "first", p.stringFromIdx(sym.name_string_idx))) continue;
        for (0..@intCast(location.setCount(sym.location))) |k| {
            const e = p.element(.locations_set_elements, location.setFirstIndex(sym.location) + k);
            if (location.kind(e.location) != .val_bytecode_stream) continue;
            const code = bytecodeOf(p, e.location);
            var want: [11]u8 = undefined;
            want[0] = @backingInt(EvalOp.call_site_value);
            std.mem.writeInt(u32, want[1..5], 5, .little);
            want[5] = @backingInt(EvalOp.reg_read);
            std.mem.writeInt(u32, want[6..10], rdi.eval.encodeRegReadParam(rcx, 8, 0), .little);
            want[10] = 0;
            if (std.mem.eql(u8, &want, code[0..want.len])) found = true;
        }
    }
    try testing.expect(found);
}

test "rdi fromdwarf: the dump names the calls" {
    var conv = try common.convert(programs[0], 1);
    defer conv.deinit();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try rdi.dump(testing.allocator, &out.writer, &conv.p, rdi.DumpSubset.call_sites.flag());
    try testing.expect(std.mem.find(u8, out.written(), "//~ CALL SITES") != null);
    try testing.expect(std.mem.find(u8, out.written(), "return_voff: 0x") != null);
}
