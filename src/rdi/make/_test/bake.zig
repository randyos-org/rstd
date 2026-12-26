//! Tests of the bake: the sample baked, written and read back with the
//! reader, every lookup finding what was put in; the same bytes for any
//! number of threads; input the bake refuses.

const std = @import("std");
const format = @import("../../format.zig");
const types = @import("../../types.zig");
const location = @import("../../location.zig");
const parse_ = @import("../../parse.zig");
const local = @import("../../local.zig");
const dump_ = @import("../../dump.zig");
const model = @import("../model.zig");
const sections = @import("../sections.zig");
const baking = @import("../bake.zig");
const sample = @import("sample.zig");

const testing = std.testing;
const gpa = testing.allocator;

/// The sample baked on `thread_count` threads, as a file's bytes.
fn sampleBytes(thread_count: usize) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var s = try sample.build(arena);
    const results = try baking.bake(arena, &s.params, thread_count);
    return sections.fileBytes(gpa, &results.section_bundle);
}

fn bigBytes(n: usize, thread_count: usize) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var params = try sample.buildBig(arena, n);
    const results = try baking.bake(arena, &params, thread_count);
    return sections.fileBytes(gpa, &results.section_bundle);
}

fn name(p: *const parse_.Parsed, idx: u32) []const u8 {
    return p.stringFromIdx(idx);
}

test "rdi make: units, procedures, scopes and globals by address" {
    const data = try sampleBytes(1);
    defer gpa.free(data);
    const p = try parse_.parse(data);
    try testing.expect(!p.hasCompressedSections());

    const info = p.element(.top_level_info, 0);
    try testing.expectEqual(format.Arch.x64, info.arch);
    try testing.expectEqualStrings("sample.exe", name(&p, info.exe_name_string_idx));
    try testing.expectEqualStrings("rstd test", name(&p, info.producer_name_string_idx));
    try testing.expectEqual(@as(u64, 0x1234), info.exe_hash);
    try testing.expectEqual(@as(u64, 0x5000), info.voff_max);
    const text = p.element(.binary_sections, 1);
    try testing.expectEqualStrings(".text", name(&p, text.name_string_idx));
    try testing.expectEqual(@as(u64, 0x3000), text.voff_opl);
    try testing.expectEqualStrings(".data", name(&p, p.element(.binary_sections, 2).name_string_idx));

    try testing.expectEqualStrings("main.c", name(&p, p.unitFromVoff(0x1500).unit_name_string_idx));
    try testing.expectEqualStrings("util.c", name(&p, p.unitFromVoff(0x2500).unit_name_string_idx));
    try testing.expectEqual(@as(u64, 0), p.unitIdxFromVoff(0x4000));
    const unit_a = p.element(.units, 1);
    try testing.expectEqualStrings("clang", name(&p, unit_a.compiler_name_string_idx));
    try testing.expectEqual(format.Language.c, unit_a.language);
    try testing.expectEqual(@as(u32, 2), unit_a.procedures_count);
    try testing.expectEqual(@as(u32, 1), unit_a.procedures_first_idx);
    try testing.expectEqual(@as(u32, 3), p.element(.units, 2).procedures_first_idx);
    const obj = try local.pathFromPathNodeIdx(gpa, &p, unit_a.object_file_path_node);
    defer gpa.free(obj);
    try testing.expectEqualStrings("C:/obj/main.obj", obj);

    try testing.expectEqualStrings("main", p.nameFromProcedure(p.procedureFromVoff(0x1015)));
    try testing.expectEqualStrings("helper", p.nameFromProcedure(p.procedureFromVoff(0x1045)));
    try testing.expectEqualStrings("helper", p.nameFromProcedure(p.procedureFromVoff(0x1065)));
    try testing.expectEqualStrings("util_fn", p.nameFromProcedure(p.procedureFromVoff(0x2050)));
    const helper2 = p.procedureFromVoff(0x2150);
    try testing.expectEqualStrings("helper2", name(&p, helper2.link_name_string_idx));
    try testing.expectEqual(@as(u64, 0x2100), p.firstVoffFromProcedure(helper2));
    try testing.expectEqual(@as(u64, 0x2200), p.oplVoffFromProcedure(helper2));
    try testing.expectEqual(@as(u32, 3), p.procedureFromVoff(0x1015).type_idx);

    // The inner scope of main, its inline site and its parent.
    const inner = p.scopeFromVoff(0x1012);
    try testing.expectEqual(@as(u64, 0x1010), p.firstVoffFromScope(inner));
    try testing.expectEqualStrings("inlined_fn", name(&p, p.inlineSiteFromScope(inner).name_string_idx));
    try testing.expectEqual(@as(u64, 0x1000), p.firstVoffFromScope(p.parentFromScope(inner)));
    try testing.expectEqualStrings("main", p.nameFromProcedure(p.procedureFromScope(inner)));
    try testing.expectEqual(@as(u32, 1), inner.local_count);
    const x = p.element(.local_variables, inner.local_first);
    try testing.expectEqualStrings("x", name(&p, x.name_string_idx));
    try testing.expectEqual(location.LocationKind.set, location.kind(x.location));
    try testing.expectEqual(@as(u64, 2), location.setCount(x.location));
    const in_reg = p.locationFromLocationVoff(x.location, 0x1012);
    try testing.expectEqual(location.LocationKind.val_reg, location.kind(in_reg));
    try testing.expectEqual(@as(u8, 1), location.regCode(in_reg));
    const by_code = p.locationFromLocationVoff(x.location, 0x101a);
    try testing.expectEqual(location.LocationKind.addr_bytecode_stream, location.kind(by_code));
    // where one case ends and the next begins, and past the last
    try testing.expectEqual(by_code, p.locationFromLocationVoff(x.location, 0x1018));
    try testing.expectEqual(@as(u64, 0), p.locationFromLocationVoff(x.location, 0x1020));
    const code = p.table(.locations_bytecode_data).data[@intCast(location.bytecodeDataOff(by_code))..];
    // uconst 0x3000; sconst -4 as a byte sign-extended; add; stop
    try testing.expectEqualSlices(u8, &.{ 12, 0x00, 0x30, 11, 0xfc, 42, 8, 21, 0, 0 }, code[0..10]);

    const main_scope = p.rootScopeFromProcedure(p.procedureFromVoff(0x1000));
    const argc = p.element(.local_variables, main_scope.local_first);
    try testing.expectEqualStrings("argc", name(&p, argc.name_string_idx));
    try testing.expect(argc.symbol_flags & format.SymbolFlags.is_param != 0);
    try testing.expectEqual(location.LocationKind.addr_reg_plus_off, location.kind(argc.location));
    try testing.expectEqual(@as(u8, 5), location.regCode(argc.location));
    try testing.expectEqual(@as(i64, 8), location.regOff(argc.location));
    // one case for a range holds there alone
    const count = p.element(.local_variables, p.scopeFromVoff(0x1045).local_first);
    try testing.expectEqualStrings("count", name(&p, count.name_string_idx));
    try testing.expectEqual(location.fromReg(.val_reg, 2, 0), p.locationFromLocationVoff(count.location, 0x1045));
    try testing.expectEqual(@as(u64, 0), p.locationFromLocationVoff(count.location, 0x1050));

    // each global covers its type's size
    try testing.expectEqual(@as(u32, 0), p.globalVariableFromVoff(0x3004).name_string_idx);
    try testing.expectEqualStrings("counter", name(&p, p.globalVariableFromVoff(0x3003).name_string_idx));
    try testing.expectEqualStrings("table", name(&p, p.globalVariableFromVoff(0x3014).name_string_idx));
    try testing.expectEqualStrings("shared", name(&p, p.globalVariableFromVoff(0x3020).name_string_idx));
    try testing.expectEqual(@as(u64, 0x3010), location.voff(p.globalVariableFromVoff(0x3014).location));

    const tls = p.element(.thread_variables, 1);
    try testing.expectEqualStrings("tls_var", name(&p, tls.name_string_idx));
    try testing.expectEqual(@as(u64, 0x10), location.toff(tls.location));
    const answer = p.element(.constants, 1);
    try testing.expectEqualStrings("answer", name(&p, answer.name_string_idx));
    const value_off: usize = @intCast(location.constantDataOff(answer.location));
    try testing.expectEqualSlices(u8, &.{ 42, 0, 0, 0 }, p.table(.locations_constant_data).data[value_off..][0..4]);
}

test "rdi make: lines, source files and their line maps" {
    const data = try sampleBytes(1);
    defer gpa.free(data);
    const p = try parse_.parse(data);

    const line = p.lineFromVoff(0x1015);
    try testing.expectEqual(@as(u32, 11), line.line_num);
    try testing.expectEqualStrings("c:/src/main.c", p.normalPathFromSourceFile(p.sourceFileFromLine(line)));
    try testing.expectEqual(@as(u32, 10), p.lineFromVoff(0x1000).line_num);
    const in_header = p.lineFromVoff(0x1045);
    try testing.expectEqual(@as(u32, 5), in_header.line_num);
    try testing.expectEqualStrings("c:/src/util.h", p.normalPathFromSourceFile(p.sourceFileFromLine(in_header)));
    try testing.expectEqual(@as(u32, 11), p.lineFromVoff(0x1065).line_num);
    const lt = p.lineTableFromUnit(p.element(.units, 1));
    // as in the reference, columns are not baked
    try testing.expectEqual(@as(u32, 0), lt.cols_count);

    const main_c = p.sourceFileFromNormalPath("c:/src/main.c");
    try testing.expectEqual(@as(u64, 0x1010), p.firstVoffFromSourceFileLineNum(main_c, 11));
    try testing.expectEqual(@as(u64, 0x1020), p.firstVoffFromSourceFileLineNum(main_c, 12));
    try testing.expectEqual(@as(u64, 0x1000), p.firstVoffFromSourceFileLineNum(main_c, 10));
    try testing.expectEqual(format.ChecksumKind.md5, main_c.checksum_kind);
    try testing.expectEqualSlices(u8, "0123456789abcdef", &p.element(.md5_checksums, main_c.checksum_idx).bytes);
    const path = try local.pathFromPathNodeIdx(gpa, &p, main_c.file_path_node_idx);
    defer gpa.free(path);
    try testing.expectEqualStrings("C:/src/main.c", path);
    try testing.expectEqualStrings("main.c", p.nameFromFilePathNode(p.filePathNodeFromSourceFile(main_c)));

    const util_h = p.sourceFileFromNormalPath("c:/src/util.h");
    try testing.expectEqual(format.ChecksumKind.timestamp, util_h.checksum_kind);
    try testing.expectEqual(@as(u64, 0x12345678), p.element(.timestamps, util_h.checksum_idx));
    try testing.expectEqual(@as(u64, 0x1040), p.firstVoffFromSourceFileLineNum(util_h, 5));
    try testing.expectEqual(@as(u32, 0), p.sourceFileIdxFromNormalPath("c:/src/none.c"));
}

test "rdi make: names, types and user-defined types" {
    const data = try sampleBytes(1);
    defer gpa.free(data);
    const p = try parse_.parse(data);

    const map = p.nameMap(p.element(.name_maps, @backingInt(format.NameMapKind.procedures)));
    const helpers = p.matchesFromMapNode(p.nameMapLookup(map, "helper"));
    try testing.expectEqual(@as(u64, 2), helpers.len);
    try testing.expectEqual(@as(u32, 4), helpers.get(0));
    try testing.expectEqual(@as(u32, 2), helpers.get(1));
    try testing.expectEqualStrings("main", p.nameFromProcedure(p.procedureFromName("main")));
    try testing.expectEqual(@as(?format.NameMapNode, null), p.nameMapLookup(map, "nothing"));
    const links = p.nameMap(p.element(.name_maps, @backingInt(format.NameMapKind.link_name_procedures)));
    try testing.expectEqual(@as(u32, 2), p.matchesFromMapNode(p.nameMapLookup(links, "_helper")).get(0));
    const unit_map = p.nameMap(p.element(.name_maps, @backingInt(format.NameMapKind.units)));
    try testing.expectEqual(@as(u32, 2), p.matchesFromMapNode(p.nameMapLookup(unit_map, "util.c")).get(0));
    const type_map = p.nameMap(p.element(.name_maps, @backingInt(format.NameMapKind.types)));
    try testing.expectEqual(@as(u32, 5), p.matchesFromMapNode(p.nameMapLookup(type_map, "Point")).get(0));
    const globals = p.nameMap(p.element(.name_maps, @backingInt(format.NameMapKind.global_variables)));
    try testing.expectEqual(@as(u32, 3), p.matchesFromMapNode(p.nameMapLookup(globals, "shared")).get(0));

    const int_node = p.element(.type_nodes, 1);
    try testing.expectEqual(types.TypeKind.s32, int_node.kind);
    try testing.expectEqualStrings("int", name(&p, int_node.nameStringIdx()));
    try testing.expectEqual(@as(u32, 1), p.element(.type_nodes, 2).directTypeIdx());
    const fn_node = p.element(.type_nodes, 3);
    try testing.expectEqual(types.TypeKind.function, fn_node.kind);
    try testing.expectEqual(@as(u32, 2), fn_node.count());
    const params = p.idxRunFromFirstCount(fn_node.paramIdxRunFirst(), fn_node.count());
    try testing.expectEqual(@as(u32, 1), params.get(0));
    try testing.expectEqual(@as(u32, 2), params.get(1));
    try testing.expectEqual(@as(u32, 4), p.element(.type_nodes, 4).count());

    const point_node = p.element(.type_nodes, 5);
    try testing.expectEqualStrings("Point", name(&p, point_node.nameStringIdx()));
    const point = p.element(.udts, point_node.udtIdx());
    try testing.expectEqual(@as(u32, 5), point.self_type_idx);
    try testing.expectEqual(@as(u32, 2), point.member_count);
    try testing.expectEqual(@as(u32, 3), point.line);
    try testing.expectEqualStrings("c:/src/main.c", p.normalPathFromSourceFile(p.element(.source_files, point.file_idx)));
    const y = p.element(.members, point.member_first + 1);
    try testing.expectEqualStrings("y", name(&p, y.name_string_idx));
    try testing.expectEqual(@as(u32, 4), y.off);
    try testing.expectEqual(types.MemberKind.data_field, y.kind);
    const qualified = try local.fullyQualifiedUdt(gpa, &p, point);
    defer gpa.free(qualified);
    try testing.expectEqualStrings("geo::Point", qualified);

    const color = p.element(.udts, p.element(.type_nodes, 6).udtIdx());
    try testing.expect(color.flags & types.UdtFlags.enum_members != 0);
    try testing.expectEqual(@as(u32, 3), color.member_count);
    const blue = p.element(.enum_members, color.member_first + 2);
    try testing.expectEqualStrings("Blue", name(&p, blue.name_string_idx));
    try testing.expectEqual(@as(u64, 2), blue.val);

    const bits = p.element(.type_nodes, 7);
    try testing.expectEqual(@as(u32, 3), bits.bitfieldOff());
    try testing.expectEqual(@as(u32, 5), bits.bitfieldSize());
    try testing.expectEqual(@as(u32, 1), bits.directTypeIdx());

    // The text dump reads the whole file.
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try dump_.dump(gpa, &out.writer, &p, 0xffff_ffff);
    try testing.expect(std.mem.find(u8, out.written(), "geo") != null);
}

test "rdi make: the same bytes on one thread and on several" {
    const one = try sampleBytes(1);
    defer gpa.free(one);
    for ([_]usize{ 2, 4, 8 }) |n| {
        const many = try sampleBytes(n);
        defer gpa.free(many);
        try testing.expectEqualSlices(u8, one, many);
    }

    const big_one = try bigBytes(40, 1);
    defer gpa.free(big_one);
    for ([_]usize{ 3, 8 }) |n| {
        const big_many = try bigBytes(40, n);
        defer gpa.free(big_many);
        try testing.expectEqualSlices(u8, big_one, big_many);
    }
    const p = try parse_.parse(big_one);
    try testing.expectEqual(@as(u64, 41), p.table(.units).len);
    try testing.expectEqual(@as(u64, 161), p.table(.procedures).len);
    // unit 7's second procedure, its lines written in reverse
    const voff: u64 = 0x10000 + 7 * 0x1000 + 0x400;
    try testing.expectEqualStrings("proc29", p.nameFromProcedure(p.procedureFromVoff(voff + 0x20)));
    try testing.expectEqual(@as(u32, 14), p.lineFromVoff(voff + 0x20).line_num);
    try testing.expectEqual(@as(u32, 11), p.lineFromVoff(voff + 0x310).line_num);
    const file = p.sourceFileFromNormalPath("src/dir0/file7.c");
    // line 11 is also the first procedure's second line
    try testing.expectEqual(voff - 0x200, p.firstVoffFromSourceFileLineNum(file, 11));
    try testing.expectEqual(voff, p.firstVoffFromSourceFileLineNum(file, 14));
    const procs = p.nameMap(p.element(.name_maps, @backingInt(format.NameMapKind.procedures)));
    try testing.expectEqual(@as(u64, 4), p.matchesFromMapNode(p.nameMapLookup(procs, "proc3")).len);
}

test "rdi make: the bake refuses sequences and functions short of their counts" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var s = try sample.build(arena);
    s.fn_type.param_types = s.fn_type.param_types[0..1];
    try testing.expectError(error.ParamTypesTooShort, baking.bake(arena, &s.params, 1));

    var t = try sample.build(arena);
    const table_node = t.params.line_tables.first orelse return error.TestUnexpectedResult;
    const lt = table_node.items()[0].first_seq orelse return error.TestUnexpectedResult;
    lt.v.voffs = lt.v.voffs[0..2];
    try testing.expectError(error.SequenceTooShort, baking.bake(arena, &t.params, 1));

    // Nothing at all bakes to a file of nil elements.
    var empty: model.BakeParams = .{};
    const results = try baking.bake(arena, &empty, 2);
    const data = try sections.fileBytes(gpa, &results.section_bundle);
    defer gpa.free(data);
    const p = try parse_.parse(data);
    try testing.expectEqual(@as(u64, 1), p.table(.units).len);
    try testing.expectEqual(@as(u64, 0), p.unitIdxFromVoff(0x1000));
    try testing.expectEqualStrings("", p.nameFromProcedure(p.procedureFromName("main")));
}
