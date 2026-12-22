//! Test-only: a small RDI file of one unit with two procedures, a nested
//! scope with a local, a global, a struct in a namespace, lines, a source
//! file and name maps.

const std = @import("std");
const format = @import("../format.zig");
const types = @import("../types.zig");
const location = @import("../location.zig");
const regs = @import("../regs.zig");
const File = @import("file.zig").File;

const Allocator = std.mem.Allocator;

/// The strings, by index.
pub const strings = [_][]const u8{
    "",           "test.exe", "main", "helper", "c:",    "src",   "a.c",
    "c:/src/a.c", "x",        "int",  "ns",     "Point", ".text", "unit_a",
    "clang",      "counter",
};

pub fn str(comptime s: []const u8) u32 {
    inline for (strings, 0..) |t, i| {
        if (comptime std.mem.eql(u8, s, t)) return i;
    }
    @compileError("no such string: " ++ s);
}

/// The sample's sections into `f`.
pub fn fill(gpa: Allocator, f: *File) Allocator.Error!void {
    var offs: [strings.len + 1]u32 = undefined;
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(gpa);
    for (strings, 0..) |s, i| {
        offs[i] = @intCast(data.items.len);
        try data.appendSlice(gpa, s);
    }
    offs[strings.len] = @intCast(data.items.len);
    try f.put(gpa, .string_data, data.items);
    try f.put(gpa, .string_table, &offs);

    var guid: format.Guid = .{};
    for (&guid.bytes, 0..) |*b, i| b.* = @intCast(i);
    try f.put(gpa, .top_level_info, &.{.{ .arch = .x64, .exe_name_string_idx = str("test.exe"), .voff_max = 0x3000, .guid = guid, .producer_name_string_idx = str("clang") }});
    try f.put(gpa, .binary_sections, &.{ .{}, .{ .name_string_idx = str(".text"), .flags = format.BinarySectionFlags.read | format.BinarySectionFlags.execute, .voff_first = 0x1000, .voff_opl = 0x2000, .foff_first = 0x400, .foff_opl = 0x1400 } });
    try f.put(gpa, .file_path_nodes, &.{
        .{},
        .{ .name_string_idx = str("c:"), .first_child = 2 },
        .{ .name_string_idx = str("src"), .parent_path_node = 1, .first_child = 3 },
        .{ .name_string_idx = str("a.c"), .parent_path_node = 2, .source_file_idx = 1 },
    });
    try f.put(gpa, .source_files, &.{ .{}, .{ .file_path_node_idx = 3, .normal_full_path_string_idx = str("c:/src/a.c"), .source_line_map_idx = 1 } });
    try f.put(gpa, .units, &.{ .{}, .{ .unit_name_string_idx = str("unit_a"), .compiler_name_string_idx = str("clang"), .source_file_path_node = 3, .language = .c, .line_table_idx = 1, .procedures_first_idx = 1, .procedures_count = 2, .global_variables_first_idx = 1, .global_variables_count = 1 } });
    try f.put(gpa, .unit_vmap, &.{ .{}, .{ .voff = 0x1000, .idx = 1 }, .{ .voff = 0x1200 } });
    try f.put(gpa, .line_tables, &.{ .{}, .{ .lines_count = 3 } });
    try f.put(gpa, .line_info_voffs, &.{ 0x1000, 0x1010, 0x1020, 0x1100 });
    try f.put(gpa, .line_info_lines, &.{ .{ .file_idx = 1, .line_num = 10 }, .{ .file_idx = 1, .line_num = 11 }, .{ .file_idx = 1, .line_num = 20 } });
    try f.put(gpa, .source_line_maps, &.{ .{}, .{ .line_count = 3, .voff_count = 3 } });
    try f.put(gpa, .source_line_map_numbers, &.{ 10, 11, 20 });
    try f.put(gpa, .source_line_map_ranges, &.{ 0, 1, 2, 3 });
    try f.put(gpa, .source_line_map_voffs, &.{ 0x1000, 0x1010, 0x1020 });
    try f.put(gpa, .type_nodes, &.{
        .{},
        .{ .kind = .s32, .byte_size = 4, .payload = .{ str("int"), 0, 0 } },
        .{ .kind = .function, .payload = types.TypeNode.constructed(1, 1, 0) },
        .{ .kind = .@"struct", .byte_size = 4, .payload = types.TypeNode.userDefined(str("Point"), 0, 1) },
    });
    try f.put(gpa, .index_runs, &.{1});
    try f.put(gpa, .udts, &.{ .{}, .{ .self_type_idx = 3, .member_count = 1, .container_flags = format.ContainerKind.namespace, .container_idx = 1 } });
    try f.put(gpa, .members, &.{.{ .kind = .data_field, .name_string_idx = str("x"), .type_idx = 1 }});
    try f.put(gpa, .namespaces, &.{ .{}, .{ .name_string_idx = str("ns") } });
    try f.put(gpa, .procedures, &.{
        .{},
        .{ .name_string_idx = str("main"), .type_idx = 2, .root_scope_idx = 1, .container_flags = format.ContainerKind.namespace, .container_idx = 1 },
        .{ .name_string_idx = str("helper"), .root_scope_idx = 3 },
    });
    try f.put(gpa, .scopes, &.{
        .{},
        .{ .proc_idx = 1, .first_child_scope_idx = 2, .voff_range_first = 0, .voff_range_opl = 2 },
        .{ .proc_idx = 1, .parent_scope_idx = 1, .voff_range_first = 2, .voff_range_opl = 4, .local_first = 1, .local_count = 1 },
        .{ .proc_idx = 2, .voff_range_first = 4, .voff_range_opl = 6 },
    });
    try f.put(gpa, .scope_voff_data, &.{ 0x1000, 0x1100, 0x1010, 0x1020, 0x1100, 0x1200 });
    try f.put(gpa, .scope_vmap, &.{ .{}, .{ .voff = 0x1000, .idx = 1 }, .{ .voff = 0x1010, .idx = 2 }, .{ .voff = 0x1020, .idx = 1 }, .{ .voff = 0x1100, .idx = 3 }, .{ .voff = 0x1200 } });
    try f.put(gpa, .local_variables, &.{ .{}, .{ .name_string_idx = str("x"), .type_idx = 1, .location = location.fromReg(.addr_reg_plus_off, @backingInt(regs.RegCodeX64.rsp), -16) } });
    try f.put(gpa, .global_variables, &.{ .{}, .{ .name_string_idx = str("counter"), .type_idx = 1, .location = location.fromVoff(0x2000) } });
    try f.put(gpa, .global_vmap, &.{ .{}, .{ .voff = 0x2000, .idx = 1 }, .{ .voff = 0x2004 } });

    // name maps by kind: procedures (4) and normal source paths (7)
    var maps: [8]format.NameMap = @splat(.{});
    maps[@backingInt(format.NameMapKind.procedures)] = .{ .bucket_count = 1, .node_count = 2 };
    maps[@backingInt(format.NameMapKind.normal_source_paths)] = .{ .bucket_base_idx = 1, .node_base_idx = 2, .bucket_count = 1, .node_count = 1 };
    try f.put(gpa, .name_maps, &maps);
    try f.put(gpa, .name_map_buckets, &.{ .{ .node_count = 2 }, .{ .node_count = 1 } });
    try f.put(gpa, .name_map_nodes, &.{
        .{ .string_idx = str("main"), .match_count = 1, .match_idx_or_idx_run_first = 1 },
        .{ .string_idx = str("helper"), .match_count = 1, .match_idx_or_idx_run_first = 2 },
        .{ .string_idx = str("c:/src/a.c"), .match_count = 1, .match_idx_or_idx_run_first = 1 },
    });
}

/// The sample as bytes, which the caller frees.
pub fn bytes(gpa: Allocator) Allocator.Error![]u8 {
    var f: File = .{};
    defer f.deinit(gpa);
    try fill(gpa, &f);
    return f.bytes(gpa);
}
