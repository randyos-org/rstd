//! Tests of the maker's helpers: chunk lists, the run-merging sort, the
//! path tree, the string, index run and name maps, bytecode, data models.

const std = @import("std");
const types = @import("../../types.zig");
const model = @import("../model.zig");
const building = @import("../building.zig");
const sorting = @import("../sorting.zig");
const paths = @import("../paths.zig");
const strings = @import("../strings.zig");
const idx_runs = @import("../idx_runs.zig");
const names = @import("../names.zig");
const bytecode = @import("../bytecode.zig");
const data_model = @import("../data_model.zig");
const chunk_list = @import("../chunk_list.zig");

const testing = std.testing;

test "rdi make: chunk list indices survive joining" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var a: model.TypeChunkList = .{};
    var b: model.TypeChunkList = .{};
    const a0 = try a.push(arena, 2);
    const a1 = try a.push(arena, 2);
    const a2 = try a.push(arena, 2);
    const b0 = try b.push(arena, 2);
    try testing.expectEqual(@as(u64, 3), chunk_list.idxOf(a2));
    try testing.expectEqual(@as(u64, 1), chunk_list.idxOf(b0));
    a.concatInPlace(&b);
    try testing.expectEqual(@as(u64, 1), chunk_list.idxOf(a0));
    try testing.expectEqual(@as(u64, 2), chunk_list.idxOf(a1));
    try testing.expectEqual(@as(u64, 4), chunk_list.idxOf(b0));
    try testing.expectEqual(@as(u64, 4), a.total_count);
    try testing.expectEqual(@as(u64, 0), b.total_count);
    try testing.expectEqual(@as(u64, 0), chunk_list.idxOf(@as(?*model.Type, null)));

    var e: model.TypeChunkList = .{};
    e.concatInPlace(&a);
    try testing.expectEqual(@as(u64, 4), e.total_count);
    try testing.expectEqual(@as(u64, 4), chunk_list.idxOf(b0));
}

test "rdi make: the run-merging sort, ties as the reference breaks them" {
    var keys = [_]sorting.SortKey{
        .{ .key = 5, .val = 1 }, .{ .key = 9, .val = 2 },
        .{ .key = 3, .val = 3 }, .{ .key = 9, .val = 0 },
        .{ .key = 1, .val = 4 }, .{ .key = 5, .val = 5 },
    };
    var swap: [keys.len]sorting.SortKey = undefined;
    var bounds: [keys.len + 1]u64 = undefined;
    const sorted = sorting.sortKeyArray(&keys, &swap, &bounds);
    const want = [_]sorting.SortKey{
        .{ .key = 1, .val = 4 }, .{ .key = 3, .val = 3 },
        .{ .key = 5, .val = 5 }, .{ .key = 5, .val = 1 },
        .{ .key = 9, .val = 0 }, .{ .key = 9, .val = 2 },
    };
    try testing.expectEqualSlices(sorting.SortKey, &want, sorted);

    // A sorted array is its own result; a terminator before a line wins.
    var tie = [_]sorting.SortKey{ .{ .key = 4, .val = 0 }, .{ .key = 2, .val = 7 }, .{ .key = 4, .val = 8 } };
    var tie_swap: [3]sorting.SortKey = undefined;
    var tie_bounds: [4]u64 = undefined;
    const tie_sorted = sorting.sortKeyArray(&tie, &tie_swap, &tie_bounds);
    try testing.expectEqual(@as(u64, 2), tie_sorted[0].key);
    try testing.expectEqual(@as(u64, 0), tie_sorted[1].val);
    var one = [_]sorting.SortKey{ .{ .key = 1 }, .{ .key = 2 } };
    try testing.expectEqual(@as([*]sorting.SortKey, &one), sorting.sortKeyArray(&one, &tie_swap, &tie_bounds).ptr);
}

test "rdi make: the path tree" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tree: paths.BakePathTree = .{};
    const nil = try paths.treeInsert(arena, &tree, "<nil>");
    const usr_lib = try paths.treeInsert(arena, &tree, "/usr/lib");
    const c_file = try paths.treeInsert(arena, &tree, "C:\\src\\.\\x\\..\\main.c");
    try testing.expectEqual(@as(u32, 0), nil.idx);
    try testing.expectEqualStrings("lib", usr_lib.name);
    const usr = usr_lib.parent orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("/usr", usr.name);
    try testing.expectEqualStrings("main.c", c_file.name);
    const src = c_file.parent orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("src", src.name);
    try testing.expectEqual(@as(?*paths.BakePathNode, c_file), paths.nodeFromString(&tree, "C:/src/main.c"));
    try testing.expectEqual(c_file.idx, paths.nodeIdxFromString(&tree, "C:\\src\\main.c"));
    try testing.expectEqual(@as(?*paths.BakePathNode, null), paths.nodeFromString(&tree, "C:/src/other.c"));
    try testing.expectEqual(@as(u32, 0), paths.nodeIdxFromString(&tree, "D:/none"));
    // the reference would never end on a leading backslash
    const unc = try paths.treeInsert(arena, &tree, "\\\\server\\share");
    try testing.expectEqualStrings("share", unc.name);
    try testing.expectEqual(@as(u64, 9), tree.count);
}

test "rdi make: string, index run and name maps" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var loose = try strings.stringMapLooseMake(arena, 4);
    for ([_][]const u8{ "beta", "alpha", "", "beta", "gamma" }) |s| try strings.stringMapLooseInsert(arena, &loose, s);
    const tight = try strings.tightFromLoose(arena, &loose, 2);
    try testing.expectEqual(@as(u64, 3), tight.total_count);
    var seen: [4]bool = @splat(false);
    for ([_][]const u8{ "alpha", "beta", "gamma" }) |s| {
        const idx = strings.idxFromString(&tight, s);
        try testing.expect(idx >= 1 and idx <= 3 and !seen[idx]);
        seen[idx] = true;
    }
    try testing.expectEqual(@as(u32, 0), strings.idxFromString(&tight, ""));
    try testing.expectEqual(@as(u32, 0), strings.idxFromString(&tight, "delta"));
    try testing.expectEqualStrings("c:/src/a.c", try strings.normalizedFromPath(arena, "C:\\Src\\A.c"));

    var runs = try idx_runs.idxRunMapLooseMake(arena, 3);
    const r1 = [_]u32{ 1, 2, 3 };
    const r2 = [_]u32{ 4, 5 };
    try idx_runs.idxRunMapLooseInsert(arena, &runs, &r1);
    try idx_runs.idxRunMapLooseInsert(arena, &runs, &r2);
    try idx_runs.idxRunMapLooseInsert(arena, &runs, &r1);
    try idx_runs.idxRunMapLooseInsert(arena, &runs, &.{});
    const run_map = try idx_runs.tightFromLoose(arena, &runs, 1);
    const flat = try idx_runs.bakeIdxRuns(arena, &run_map);
    try testing.expectEqual(@as(usize, 5), flat.len);
    const at1 = idx_runs.idxFromIdxRun(&run_map, &r1);
    const at2 = idx_runs.idxFromIdxRun(&run_map, &r2);
    try testing.expectEqualSlices(u32, &r1, flat[at1..][0..3]);
    try testing.expectEqualSlices(u32, &r2, flat[at2..][0..2]);
    try testing.expectEqual(@as(u32, 0), idx_runs.idxFromIdxRun(&run_map, &.{9}));
    try testing.expectEqual(@as(u64, 5381), idx_runs.hashFromIdxRun(&.{}));

    var map = try names.nameMapMake(arena, 1);
    try names.nameMapInsert(arena, &map, "f", 2);
    try names.nameMapInsert(arena, &map, "e", 1);
    try names.nameMapInsert(arena, &map, "f", 7);
    try names.nameMapInsert(arena, &map, "f", 2);
    try names.nameMapInsert(arena, &map, "", 3);
    names.sortSlots(&map, 1);
    var it: names.MatchIterator = .{ .items = map.slots[0].items };
    const e = it.next() orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("e", e.string);
    const f = it.next() orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 2), f.names.len);
    try testing.expectEqual(@as(u64, 7), f.names[0].idx);
    try testing.expectEqual(@as(u64, 2), f.names[1].idx);
    try testing.expectEqual(@as(?names.MatchIterator.Match, null), it.next());
}

test "rdi make: bytecode and line sequences" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var bc: model.EvalBytecode = .{};
    try bytecode.pushUconst(arena, &bc, 0x3000);
    try bytecode.pushSconst(arena, &bc, -4);
    try bytecode.pushSconst(arena, &bc, 0x1_0000_0000);
    try testing.expectEqual(@as(u32, 4), bc.op_count);
    var buf: [32]u8 = undefined;
    const n = bytecode.encode(bc, &buf);
    try testing.expectEqual(@as(usize, bc.encoded_size), n);
    try testing.expectEqualSlices(u8, &.{ 12, 0x00, 0x30, 11, 0xfc, 42, 8, 14, 0, 0, 0, 0, 1, 0, 0, 0 }, buf[0..n]);
    try testing.expect(!bytecode.isTlsDependent(bc));
    var tls: model.EvalBytecode = .{};
    _ = try bytecode.pushOp(arena, &tls, .tls_off, 8);
    bytecode.concatInPlace(&bc, &tls);
    try testing.expect(bytecode.isTlsDependent(bc));
    try testing.expectEqual(@as(u32, 5), bc.op_count);
    try testing.expectEqual(@as(?*model.EvalBytecodeOp, null), tls.first_op);

    var tables: model.LineTableChunkList = .{};
    const lt = try tables.push(arena, 1);
    try testing.expectError(error.SequenceSizesDiffer, building.lineTablePushSequence(arena, &tables, lt, null, &.{ 1, 2 }, &.{ 1, 2 }, null));
    try testing.expectError(error.SequenceSizesDiffer, building.lineTablePushSequence(arena, &tables, lt, null, &.{ 1, 2 }, &.{1}, &.{1}));
    _ = try building.lineTablePushSequence(arena, &tables, lt, null, &.{ 1, 2 }, &.{1}, &.{ 1, 2 });
    try testing.expectEqual(@as(u64, 2), tables.extra.total_col_count);
}

test "rdi make: integer types by data model" {
    try testing.expectEqual(types.TypeKind.s32, data_model.longTypeKind(data_model.fromOsArch(.windows, .x86_64)));
    try testing.expectEqual(types.TypeKind.s64, data_model.longTypeKind(data_model.fromOsArch(.macos, .x86_64)));
    try testing.expectEqual(types.TypeKind.u32, data_model.pointerSizeTypeKind(data_model.fromOsArch(.linux, .x86)));
    try testing.expectEqual(model.DataModel.null, data_model.fromOsArch(.macos, .aarch64));
    try testing.expectEqual(types.TypeKind.s64, data_model.shortTypeKind(.silp64));
    try testing.expectEqual(types.TypeKind.u64, data_model.unsignedIntTypeKind(.ilp64));
    try testing.expectEqual(types.TypeKind.null, data_model.longLongTypeKind(.null));
}
