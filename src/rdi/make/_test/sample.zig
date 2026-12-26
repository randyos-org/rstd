//! Made-up maker input for the tests: two units with line tables,
//! procedures, scopes, locals (one with a set of locations), variables,
//! a constant, types, UDTs, a namespace and an inline site.

const std = @import("std");
const model = @import("../model.zig");
const building = @import("../building.zig");
const bytecode = @import("../bytecode.zig");

const Allocator = std.mem.Allocator;

/// Pointers into the built input, for the tests to check against.
pub const Sample = struct {
    params: model.BakeParams,
    main_c: *model.SrcFile,
    util_h: *model.SrcFile,
    int_type: *model.Type,
    ptr_type: *model.Type,
    fn_type: *model.Type,
    point_type: *model.Type,
    color_type: *model.Type,
};

fn symbol(arena: Allocator, list: *model.SymbolChunkList, name: []const u8, link_name: []const u8, t: ?*model.Type) Allocator.Error!*model.Symbol {
    const s = try list.push(arena, 4);
    s.name = name;
    s.link_name = link_name;
    s.type = t;
    return s;
}

fn at(arena: Allocator, sym: *model.Symbol, loc: model.Location, min: u64, max: u64) Allocator.Error!void {
    try building.locationCaseListPush(arena, &sym.location_cases, loc, .{ .min = min, .max = max });
}

fn scope(arena: Allocator, unit: *model.Unit, proc: ?*model.Symbol, parent: ?*model.Scope, min: u64, max: u64) Allocator.Error!*model.Scope {
    const s = try unit.scopes.push(arena, 2);
    s.symbol = proc;
    s.parent_scope = parent;
    if (parent) |p| {
        if (p.last_child) |l| l.next_sibling = s else p.first_child = s;
        p.last_child = s;
    }
    try building.scopePushVoffRange(arena, &unit.scopes, s, .{ .min = min, .max = max });
    return s;
}

/// Builds the sample from `arena`.
pub fn build(arena: Allocator) !Sample {
    var p: model.BakeParams = .{ .subset_flags = model.subset_flag_all };
    p.top_level_info = .{ .arch = .x64, .exe_name = "sample.exe", .exe_hash = 0x1234, .voff_max = 0x5000, .producer_name = "rstd test" };
    const text = try building.binarySectionListPush(arena, &p.binary_sections);
    text.* = .{ .name = ".text", .flags = 5, .voff_first = 0x1000, .voff_opl = 0x3000, .foff_first = 0x400, .foff_opl = 0x2400 };
    const data = try building.binarySectionListPush(arena, &p.binary_sections);
    data.* = .{ .name = ".data", .flags = 3, .voff_first = 0x3000, .voff_opl = 0x4000, .foff_first = 0x2400, .foff_opl = 0x3400 };

    const main_c = try p.src_files.push(arena, 4);
    main_c.path = "C:\\src\\main.c";
    main_c.checksum_kind = .md5;
    main_c.checksum = "0123456789abcdef";
    const util_h = try p.src_files.push(arena, 4);
    util_h.path = "C:\\src\\util.h";
    util_h.checksum_kind = .timestamp;
    util_h.checksum = &.{ 0x78, 0x56, 0x34, 0x12, 0, 0, 0, 0 };

    // Types; the namespace and UDTs they need.
    const int_type = try p.types.push(arena, 4);
    int_type.* = .{ .chunk = int_type.chunk, .kind = .s32, .byte_size = 4, .name = "int" };
    const ptr_type = try p.types.push(arena, 4);
    ptr_type.* = .{ .chunk = ptr_type.chunk, .kind = .ptr, .byte_size = 8, .direct_type = int_type };
    const params = try arena.alloc(?*model.Type, 2);
    params[0] = int_type;
    params[1] = ptr_type;
    const fn_type = try p.types.push(arena, 4);
    fn_type.* = .{ .chunk = fn_type.chunk, .kind = .function, .count = 2, .direct_type = int_type, .param_types = params };
    const array_type = try p.types.push(arena, 4);
    array_type.* = .{ .chunk = array_type.chunk, .kind = .array, .byte_size = 16, .direct_type = int_type };
    const point_type = try p.types.push(arena, 4);
    point_type.* = .{ .chunk = point_type.chunk, .kind = .@"struct", .byte_size = 8, .name = "Point" };
    const color_type = try p.types.push(arena, 4);
    color_type.* = .{ .chunk = color_type.chunk, .kind = .@"enum", .byte_size = 4, .name = "Color", .direct_type = int_type };
    const bits_type = try p.types.push(arena, 4);
    bits_type.* = .{ .chunk = bits_type.chunk, .kind = .bitfield, .byte_size = 4, .off = 3, .count = 5, .direct_type = int_type };

    const geo = try p.namespaces.push(arena, 4);
    geo.name = "geo";
    const point = try p.udts.push(arena, 4);
    point.self_type = point_type;
    point.container_namespace = geo;
    point.src_file = main_c;
    point.line = 3;
    point_type.udt = point;
    for ([_][]const u8{ "x", "y" }, 0..) |name, i| {
        const m = try building.udtPushMember(arena, &p.udts, point);
        m.* = .{ .kind = .data_field, .name = name, .type = int_type, .off = @intCast(4 * i) };
    }
    const color = try p.udts.push(arena, 4);
    color.self_type = color_type;
    color_type.udt = color;
    for ([_][]const u8{ "Red", "Green", "Blue" }, 0..) |name, i| {
        const v = try building.udtPushEnumVal(arena, &p.udts, color);
        v.* = .{ .name = name, .val = i };
    }

    // Unit one: main.c.
    const unit_a = try p.units.push(arena, 4);
    unit_a.unit_name = "main.c";
    unit_a.compiler_name = "clang";
    unit_a.source_file = "C:\\src\\main.c";
    unit_a.object_file = "C:\\obj\\main.obj";
    unit_a.build_path = "C:\\src";
    unit_a.language = .c;
    try building.rng1u64ChunkListPush(arena, &unit_a.voff_ranges, 8, .{ .min = 0x1000, .max = 0x2000 });
    const lt1 = try p.line_tables.push(arena, 4);
    unit_a.line_table = lt1;
    const seq1 = try building.lineTablePushSequence(arena, &p.line_tables, lt1, main_c, &.{ 0x1000, 0x1010, 0x1020, 0x1040 }, &.{ 10, 11, 12 }, null);
    try building.srcFilePushLineSequence(arena, &p.src_files, main_c, seq1);
    const seq2 = try building.lineTablePushSequence(arena, &p.line_tables, lt1, util_h, &.{ 0x1040, 0x1050 }, &.{5}, null);
    try building.srcFilePushLineSequence(arena, &p.src_files, util_h, seq2);
    // A second sequence of line 11 in main.c, after helper.
    const seq3 = try building.lineTablePushSequence(arena, &p.line_tables, lt1, main_c, &.{ 0x1060, 0x1070 }, &.{11}, &.{ 1, 9 });
    try building.srcFilePushLineSequence(arena, &p.src_files, main_c, seq3);

    const main_proc = try symbol(arena, &unit_a.procedures, "main", "main", fn_type);
    const helper = try symbol(arena, &unit_a.procedures, "helper", "_helper", fn_type);
    const s1 = try scope(arena, unit_a, main_proc, null, 0x1000, 0x1040);
    const s2 = try scope(arena, unit_a, main_proc, s1, 0x1010, 0x1020);
    const s3 = try scope(arena, unit_a, helper, null, 0x1040, 0x1060);
    main_proc.root_scope = s1;
    helper.root_scope = s3;
    try building.scopePushVoffRange(arena, &unit_a.scopes, s3, .{ .min = 0x1060, .max = 0x1070 });

    const argc = try symbol(arena, &s1.locals, "argc", "", int_type);
    argc.is_param = true;
    try at(arena, argc, .{ .kind = .addr_reg_plus_off, .reg_code = 5, .offset = 8 }, 0, 0);
    const x = try symbol(arena, &s2.locals, "x", "", int_type);
    try at(arena, x, .{ .kind = .val_reg, .reg_code = 1 }, 0x1010, 0x1018);
    var bc: model.EvalBytecode = .{};
    try bytecode.pushUconst(arena, &bc, 0x3000);
    try bytecode.pushSconst(arena, &bc, -4);
    _ = try bytecode.pushOp(arena, &bc, .add, 0);
    try at(arena, x, .{ .kind = .addr_bytecode_stream, .bytecode = bc }, 0x1018, 0x1020);
    const count = try symbol(arena, &s3.locals, "count", "", int_type);
    try at(arena, count, .{ .kind = .val_reg, .reg_code = 2 }, 0x1040, 0x1050);

    const counter = try symbol(arena, &unit_a.global_variables, "counter", "counter", int_type);
    try at(arena, counter, .{ .kind = .module_off, .offset = 0x3000 }, 0, 0);
    const table = try symbol(arena, &unit_a.global_variables, "table", "table", array_type);
    try at(arena, table, .{ .kind = .module_off, .offset = 0x3010 }, 0, 0);
    const tls_var = try symbol(arena, &unit_a.thread_variables, "tls_var", "tls_var", int_type);
    try at(arena, tls_var, .{ .kind = .tls_off, .offset = 0x10 }, 0, 0);
    const answer = try symbol(arena, &unit_a.constants, "answer", "", int_type);
    try at(arena, answer, .{ .kind = .constant_data_off, .value_data = &.{ 42, 0, 0, 0 } }, 0, 0);
    const site = try unit_a.inline_sites.push(arena, 2);
    site.name = "inlined_fn";
    site.type = fn_type;
    s2.inline_site = site;

    // Unit two: util.c, with a second "helper" for a name with two matches.
    const unit_b = try p.units.push(arena, 4);
    unit_b.unit_name = "util.c";
    unit_b.compiler_name = "clang";
    unit_b.source_file = "C:\\src\\util.c";
    unit_b.object_file = "C:\\obj\\util.obj";
    unit_b.build_path = "C:\\src";
    unit_b.language = .c;
    try building.rng1u64ChunkListPush(arena, &unit_b.voff_ranges, 8, .{ .min = 0x2000, .max = 0x3000 });
    const util_fn = try symbol(arena, &unit_b.procedures, "util_fn", "util_fn", fn_type);
    util_fn.root_scope = try scope(arena, unit_b, util_fn, null, 0x2000, 0x2100);
    const helper2 = try symbol(arena, &unit_b.procedures, "helper", "helper2", fn_type);
    helper2.root_scope = try scope(arena, unit_b, helper2, null, 0x2100, 0x2200);
    const shared = try symbol(arena, &unit_b.global_variables, "shared", "shared", int_type);
    try at(arena, shared, .{ .kind = .module_off, .offset = 0x3020 }, 0, 0);

    return .{
        .params = p,
        .main_c = main_c,
        .util_h = util_h,
        .int_type = int_type,
        .ptr_type = ptr_type,
        .fn_type = fn_type,
        .point_type = point_type,
        .color_type = color_type,
    };
}

/// A larger input for the thread tests: `n` units of a few procedures,
/// scopes, locals, lines and globals each, sharing source files and types.
pub fn buildBig(arena: Allocator, n: usize) !model.BakeParams {
    var p: model.BakeParams = .{ .subset_flags = model.subset_flag_all };
    p.top_level_info = .{ .arch = .x64, .exe_name = "big.exe" };
    const int_type = try p.types.push(arena, 64);
    int_type.* = .{ .chunk = int_type.chunk, .kind = .s32, .byte_size = 4, .name = "int" };
    for (0..n) |u| {
        const base: u64 = 0x10000 + u * 0x1000;
        const file = try p.src_files.push(arena, 16);
        file.path = try arena.print("src/dir{d}/file{d}.c", .{ u % 7, u });
        const t = try p.types.push(arena, 64);
        t.* = .{ .chunk = t.chunk, .kind = .ptr, .byte_size = 8, .direct_type = int_type, .name = "" };
        const unit = try p.units.push(arena, 16);
        unit.unit_name = file.path;
        unit.source_file = file.path;
        try building.rng1u64ChunkListPush(arena, &unit.voff_ranges, 8, .{ .min = base, .max = base + 0x1000 });
        const lt = try p.line_tables.push(arena, 16);
        unit.line_table = lt;
        for (0..4) |k| {
            const proc_base = base + k * 0x400;
            const name = try arena.print("proc{d}", .{(u * 4 + k) % 50});
            const proc = try symbol(arena, &unit.procedures, name, name, int_type);
            const sc = try scope(arena, unit, proc, null, proc_base, proc_base + 0x400);
            proc.root_scope = sc;
            const inner = try scope(arena, unit, proc, sc, proc_base + 0x10, proc_base + 0x80);
            const local = try symbol(arena, &inner.locals, "i", "", int_type);
            try at(arena, local, .{ .kind = .addr_reg_plus_off, .reg_code = 5, .offset = 16 }, 0, 0);
            const voffs = try arena.alloc(u64, 5);
            const nums = try arena.alloc(u32, 4);
            for (0..4) |j| {
                voffs[j] = proc_base + (3 - j) * 0x100;
                nums[j] = @intCast(10 + j + k);
            }
            voffs[4] = proc_base + 0x400;
            const seq = try building.lineTablePushSequence(arena, &p.line_tables, lt, file, voffs, nums, null);
            try building.srcFilePushLineSequence(arena, &p.src_files, file, seq);
            const g = try symbol(arena, &unit.global_variables, try arena.print("g{d}", .{u * 4 + k}), "", int_type);
            try at(arena, g, .{ .kind = .module_off, .offset = 0x900000 + (u * 4 + k) * 8 }, 0, 0);
        }
    }
    return p;
}
