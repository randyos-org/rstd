//! The environment a program is launched with, as `CreateProcessW` takes
//! it: UTF-16 `NAME=value` strings, each ended by a zero, and a zero after
//! them.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{InvalidUtf8};

/// The block of `given` and the strings of `rest` that name no variable of
/// `given`'s, in `arena`.
pub fn make(arena: Allocator, given: []const []const u8, rest: []const []const []const u8) Error![]u16 {
    var out: std.ArrayList(u16) = .empty;
    for (given, 0..) |s, i| if (!names(given[i + 1 ..], s)) try append(arena, &out, s);
    for (rest) |list| for (list) |s| if (!names(given, s)) try append(arena, &out, s);
    if (out.items.len == 0) try out.append(arena, 0);
    try out.append(arena, 0);
    return out.items;
}

fn append(arena: Allocator, out: *std.ArrayList(u16), s: []const u8) Error!void {
    if (s.len == 0) return;
    try out.appendSlice(arena, try std.unicode.utf8ToUtf16LeAlloc(arena, s));
    try out.append(arena, 0);
}

/// Whether one of `list` sets the variable `s` sets.
fn names(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.ascii.eqlIgnoreCase(nameOf(x), nameOf(s))) return true;
    return false;
}

/// What is before the `=`; a drive's folder has one first (`=C:=C:\dir`).
fn nameOf(s: []const u8) []const u8 {
    return s[0 .. std.mem.findScalarPos(u8, s, 1, '=') orelse s.len];
}

test {
    _ = @import("_test/env_block.zig");
}
