//! The table of call sites: made with the others, found again, and left
//! out of a file that has none.

const std = @import("std");
const rdi = @import("../__root__.zig");
const call_sites = @import("../call_sites.zig");
const location = @import("../location.zig");
const sample = @import("../make/_test/sample.zig");

const testing = std.testing;
const make = rdi.make;
const rcx = @backingInt(rdi.regs.RegCodeX64.rcx);
const rdx = @backingInt(rdi.regs.RegCodeX64.rdx);

fn number(arena: std.mem.Allocator, x: u64) !make.Location {
    var code: make.EvalBytecode = .{};
    try make.bytecode.pushUconst(arena, &code, x);
    return .{ .kind = .val_bytecode_stream, .bytecode = code };
}

fn sampleFile(arena: std.mem.Allocator, sites: []make.CallSite, packed_: bool) ![]u8 {
    var s = try sample.build(arena);
    s.params.call_sites = sites;
    var results = try make.bake(arena, &s.params, 1);
    if (packed_) results.section_bundle = try make.compress(arena, &results.section_bundle, .lzb, 1);
    return make.fileBytes(arena, &results.section_bundle);
}

fn expectNumber(p: *const rdi.Parsed, want: u8, loc: ?location.Location) !void {
    const l = loc orelse return error.NoValue;
    try testing.expectEqual(.val_bytecode_stream, location.kind(l));
    const code = p.table(.locations_bytecode_data).data[@intCast(location.bytecodeDataOff(l))..];
    try testing.expectEqualSlices(u8, &.{ @backingInt(rdi.eval.EvalOp.const_u8), want, 0 }, code[0..3]);
}

test "rdi call sites: made, packed and found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]bool{ false, true }) |packed_| {
        var sites = [_]make.CallSite{
            .{ .return_voff = 0x2010, .values = &.{ .{ .reg_code = rcx, .location = try number(arena, 7) }, .{ .reg_code = rdx, .location = try number(arena, 8) } } },
            .{ .return_voff = 0x1010, .values = &.{.{ .reg_code = rdx, .location = try number(arena, 9) }} },
        };
        const file = try sampleFile(arena, &sites, packed_);
        const parsed = try rdi.parse(file);
        const p = try rdi.parse(try parsed.decompressAlloc(arena));
        const t: call_sites.Table = .init(&p);
        try testing.expectEqual(@as(u64, 2), t.sites.len);
        try expectNumber(&p, 7, t.find(0x2010, rcx));
        try expectNumber(&p, 8, t.find(0x2010, rdx));
        try expectNumber(&p, 9, t.find(0x1010, rdx));
        try testing.expectEqual(null, t.find(0x1010, rcx));
        for ([_]u64{ 0, 0x100F, 0x1011, 0x3000 }) |voff| try testing.expectEqual(null, t.find(voff, rdx));
    }
}

test "rdi call sites: a file without them is the format's, and reads" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const plain = try rdi.parse(try sampleFile(arena, &.{}, false));
    try testing.expectEqual(@as(u64, rdi.SectionKind.count), plain.sections_count);
    const t: call_sites.Table = .init(&plain);
    try testing.expectEqual(null, t.find(0x1010, rdx));

    // the format's own sections are the same with the table
    var sites = [_]make.CallSite{.{ .return_voff = 0x1010, .values = &.{.{ .reg_code = rdx, .location = try number(arena, 9) }} }};
    const file = try sampleFile(arena, &sites, false);
    const p = try rdi.parse(file);
    try testing.expectEqual(plain.sections_count + 1, p.sections_count);
    for (0..rdi.SectionKind.count) |i| {
        const kind: rdi.SectionKind = @fromBackingInt(@as(u32, @intCast(i)));
        const a = plain.sectionRawData(kind).data;
        const b = p.sectionRawData(kind).data;
        // the values' bytecode is after the others'
        try testing.expectEqualSlices(u8, a, b[0..a.len]);
        if (kind != .locations_bytecode_data) try testing.expectEqual(a.len, b.len);
    }

    // a later format's section in its place
    const at: usize = @intCast(p.section(rdi.SectionKind.count).off);
    file[at] ^= 1;
    try testing.expectEqual(@as(u64, 0), call_sites.Table.init(&p).sites.len);
    file[at] ^= 1;
    // more sites than there are bytes
    std.mem.writeInt(u32, file[at + 12 ..][0..4], 0xFFFF_FFFF, .little);
    try testing.expectEqual(@as(u64, 0), call_sites.Table.init(&p).sites.len);
}
