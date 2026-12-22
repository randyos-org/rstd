//! A source file's path as the converter keys it: whitespace trimmed, `.`
//! and `..` resolved, parts joined by `/`. Ported from the path functions
//! of the RAD Debugger's `base/base_strings.c` (`str8_skip_chop_whitespace`,
//! `str8_split_path`, `str8_path_list_resolve_dots_in_place`,
//! `str8_path_list_join_by_style`) as `rdi_from_codeview.c` uses them, at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const local = @import("../../local.zig");

const Allocator = std.mem.Allocator;

/// `char_is_space`'s characters.
const space = " \n\t\r\x0c\x0b";

/// The reference's path sanitizing in `cv2r_convert`: `path` with
/// whitespace skipped and chopped, split on either slash (empty parts
/// dropped), dots resolved by its style, and joined by `/` (led by one
/// for a Unix absolute path). The reference's resolving loses track of
/// its list once `..` has popped every part; here such a `..` drops what
/// it pops, so `a/../b` is `b`.
pub fn sanitize(arena: Allocator, path: []const u8) Allocator.Error![]u8 {
    const trimmed = std.mem.trim(u8, path, space);
    const style = local.pathStyle(trimmed);
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(arena);
    // parts below `kept` are not popped by `..`: a drive, or leading `..`s
    var kept: usize = 0;
    var it = std.mem.tokenizeAny(u8, trimmed, "/\\");
    var first = true;
    while (it.next()) |part| : (first = false) {
        if (first and style == .windows_absolute) {
            try parts.append(arena, part);
            kept = parts.items.len;
        } else if (std.mem.eql(u8, part, ".")) {
            continue;
        } else if (std.mem.eql(u8, part, "..")) {
            if (parts.items.len > kept) {
                _ = parts.pop();
            } else {
                try parts.append(arena, part);
                kept = parts.items.len;
            }
        } else {
            try parts.append(arena, part);
        }
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(arena);
    if (style == .unix_absolute) try out.append(arena, '/');
    for (parts.items, 0..) |part, i| {
        if (i != 0) try out.append(arena, '/');
        try out.appendSlice(arena, part);
    }
    return out.toOwnedSlice(arena);
}

test "rdi frompdb: path sanitizing" {
    const gpa = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "  C:\\src\\.\\a\\..\\prog.c \r\n", "C:/src/prog.c" },
        .{ "/usr//include/./stdio.h", "/usr/include/stdio.h" },
        .{ "a/../b", "b" },
        .{ "../../a/..", "../.." },
        .{ "a/../../b", "../b" },
        .{ "C:\\..\\x", "C:/../x" },
        .{ "", "" },
    };
    for (cases) |c| {
        const got = try sanitize(gpa, c[0]);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(c[1], got);
    }
}
