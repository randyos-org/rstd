//! Tests: lists of features read as CSS spells them, and applied to the
//! features asked for by default.

const std = @import("std");
const rstd = @import("rstd");
const feature_settings = rstd.rgl.font.cache.feature_settings;

const testing = std.testing;
const Setting = feature_settings.Setting;

test "feature settings: tags on and off, quoted or not, and entries passed over" {
    const p = try feature_settings.parse(testing.allocator, " ss01, cv02 off,\"zero\" 1 ,, 'liga' 0, calt on, toolong, ab, dlig maybe ");
    defer testing.allocator.free(p.settings);
    try testing.expectEqualSlices(Setting, &.{
        .{ .tag = "ss01".*, .on = true },
        .{ .tag = "cv02".*, .on = false },
        .{ .tag = "zero".*, .on = true },
        .{ .tag = "liga".*, .on = false },
        .{ .tag = "calt".*, .on = true },
    }, p.settings);
    try testing.expectEqualStrings("toolong", p.first_skipped orelse return error.TestUnexpectedResult);
    const empty = try feature_settings.parse(testing.allocator, "");
    try testing.expectEqual(0, empty.settings.len);
    try testing.expect(empty.first_skipped == null);
}

test "feature settings: resolved over the defaults in their order" {
    const gpa = testing.allocator;
    const cases = .{
        .{ "", &[_][4]u8{"calt".*} },
        .{ "calt off", &[_][4]u8{} },
        .{ "ss01, calt", &[_][4]u8{ "calt".*, "ss01".* } },
        .{ "liga, calt off, liga off, calt", &[_][4]u8{"calt".*} },
        .{ "cv01, cv01, cv02 off", &[_][4]u8{ "calt".*, "cv01".* } },
    };
    inline for (cases) |c| {
        const p = try feature_settings.parse(gpa, c[0]);
        defer gpa.free(p.settings);
        const got = try feature_settings.resolve(gpa, &.{"calt".*}, p.settings);
        defer gpa.free(got);
        try testing.expectEqualSlices([4]u8, c[1], got);
    }
}
