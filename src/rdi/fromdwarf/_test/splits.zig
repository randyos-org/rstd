//! An image with its `.dwo` file converts as the same program with all of
//! its DWARF in the image does.

const std = @import("std");
const bins = @import("rstd_test_bins");
const fromdwarf = @import("../__root__.zig");
const rdi = @import("../../__root__.zig");

const testing = std.testing;
const gpa = testing.allocator;

const Subset = rdi.text_dump.Subset;

/// What is about the image's own sections, whose names are strings too.
const of_image = Subset.flag(.data_sections) | Subset.flag(.top_level_info) | Subset.flag(.binary_sections) | Subset.flag(.strings);

/// The dump of what a conversion says about the program.
fn dumped(image: []const u8, dwo_files: []const []const u8) ![]u8 {
    const file = try fromdwarf.toFile(gpa, .{ .exe_name = "a.exe", .exe_data = image, .dwo_files = dwo_files, .deterministic = true });
    defer gpa.free(file);
    const parsed = try rdi.parse(file);
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try rdi.dump(gpa, &out.writer, &parsed, rdi.text_dump.all & ~of_image);
    return out.toOwnedSlice();
}

test "rdi fromdwarf: a split program converts as a whole one" {
    const all = [_][3][]const u8{
        .{ bins.split4_image, bins.split4_dwo, bins.whole4_image },
        .{ bins.split5_image, bins.split5_dwo, bins.whole5_image },
    };
    for (all) |x| {
        const split = try dumped(x[0], &.{x[1]});
        defer gpa.free(split);
        const whole = try dumped(x[2], &.{});
        defer gpa.free(whole);
        try testing.expectEqualStrings(whole, split);
    }
}

test "rdi fromdwarf: the files an image names" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][2][]const u8{ .{ bins.split4_image, bins.split4_dwo }, .{ bins.split5_image, bins.split5_dwo } }) |x| {
        const files = try fromdwarf.splitFiles(arena, x[0]);
        try testing.expectEqual(@as(usize, 1), files.len);
        try testing.expect(std.mem.endsWith(u8, files[0].path, "dwarf.dwo"));
        try testing.expect(try files[0].matches(gpa, x[1]));
        try testing.expect(!try files[0].matches(gpa, x[0]));
    }
    try testing.expectEqual(@as(usize, 0), (try fromdwarf.splitFiles(arena, bins.whole5_image)).len);
    try testing.expectEqual(@as(usize, 0), (try fromdwarf.splitFiles(arena, "nothing")).len);
}
