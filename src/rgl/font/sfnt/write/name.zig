//! The `name` table: the font's strings for Windows (platform 3, encoding 1,
//! US English), as UTF-16BE, records sorted by name ID.

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const List = bytes.ByteArrayList;

pub fn build(gpa: Allocator, names: types.Names) types.Error!List {
    try checkPostscript(names.postscript);
    const records = [_]struct { id: u16, text: ?[]const u8 }{
        .{ .id = 0, .text = names.copyright },
        .{ .id = 1, .text = names.family },
        .{ .id = 2, .text = names.subfamily },
        .{ .id = 3, .text = names.unique },
        .{ .id = 4, .text = names.full },
        .{ .id = 5, .text = names.version },
        .{ .id = 6, .text = names.postscript },
        .{ .id = 10, .text = names.description },
        .{ .id = 11, .text = names.vendor_url },
        .{ .id = 13, .text = names.license },
        .{ .id = 14, .text = names.license_url },
    };
    var storage: List = .empty;
    defer storage.deinit(gpa);
    var heads: List = .empty;
    defer heads.deinit(gpa);
    var count: u16 = 0;
    for (records) |r| {
        const text = r.text orelse continue;
        const start = storage.items.len;
        var it = (std.unicode.Utf8View.init(text) catch return error.NameInvalid).iterator();
        while (it.nextCodepoint()) |cp| {
            var units: [2]u16 = undefined;
            const n = utf16Units(cp, &units);
            for (units[0..n]) |u| try bytes.appendIntBE(gpa, &storage, u16, u);
        }
        const len = storage.items.len - start;
        if (storage.items.len > std.math.maxInt(u16)) return error.NameInvalid;
        for ([_]u16{ 3, 1, 0x409, r.id, @intCast(len), @intCast(start) }) |v| try bytes.appendIntBE(gpa, &heads, u16, v);
        count += 1;
    }
    var out: List = .empty;
    errdefer out.deinit(gpa);
    try bytes.appendIntBE(gpa, &out, u16, 0); // version
    try bytes.appendIntBE(gpa, &out, u16, count);
    try bytes.appendIntBE(gpa, &out, u16, 6 + heads.items.len);
    try out.appendSlice(gpa, heads.items);
    try out.appendSlice(gpa, storage.items);
    return out;
}

fn utf16Units(cp: u21, out: *[2]u16) usize {
    if (cp < 0x10000) {
        out[0] = @intCast(cp);
        return 1;
    }
    const v = cp - 0x10000;
    out[0] = @intCast(0xD800 + (v >> 10));
    out[1] = @intCast(0xDC00 + (v & 0x3FF));
    return 2;
}

/// A PostScript name: printable ASCII but `[](){}<>/%` and space, 1 to 63 bytes.
fn checkPostscript(name: []const u8) types.Error!void {
    if (name.len == 0 or name.len > 63) return error.NameInvalid;
    for (name) |c| {
        if (c <= ' ' or c >= 0x7f or std.mem.findScalar(u8, "[](){}<>/%", c) != null) return error.NameInvalid;
    }
}
