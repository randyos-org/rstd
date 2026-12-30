//! A list of OpenType features to turn on or off, as CSS's
//! `font-feature-settings` spells it, the quotes optional: entries separated
//! by commas, each a tag of four characters followed by `on`, `off`, `1` or
//! `0`, on where nothing follows (`ss01, cv02 off, "zero"`). `resolve` makes
//! of it the features a cache draws by (`Cache.setFeatures`).

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Setting = struct { tag: [4]u8, on: bool };

pub const Parsed = struct {
    /// The caller's.
    settings: []Setting,
    /// The first entry passed over, as `text` has it: not a tag of four
    /// characters, or followed by something else than on or off.
    first_skipped: ?[]const u8 = null,
};

/// The settings of `text`, in its order; entries that are not settings are
/// passed over, and so are empty ones.
pub fn parse(gpa: Allocator, text: []const u8) Allocator.Error!Parsed {
    var out: std.ArrayList(Setting) = .empty;
    errdefer out.deinit(gpa);
    var first_skipped: ?[]const u8 = null;
    var entries = std.mem.splitScalar(u8, text, ',');
    while (entries.next()) |raw| {
        const entry = std.mem.trim(u8, raw, " \t\r\n");
        if (entry.len == 0) continue;
        if (settingOf(entry)) |s| {
            try out.append(gpa, s);
        } else if (first_skipped == null) first_skipped = entry;
    }
    return .{ .settings = try out.toOwnedSlice(gpa), .first_skipped = first_skipped };
}

fn settingOf(entry: []const u8) ?Setting {
    var words = std.mem.tokenizeAny(u8, entry, " \t");
    const name = words.next() orelse return null;
    const value = words.next() orelse "on";
    if (words.next() != null) return null;
    const unquoted = if (name.len == 6 and (name[0] == '"' or name[0] == '\'') and name[5] == name[0]) name[1..5] else name;
    if (unquoted.len != 4) return null;
    for (unquoted) |c| if (c < 0x21 or c > 0x7E or c == '"' or c == '\'') return null;
    const on = if (std.mem.eql(u8, value, "on") or std.mem.eql(u8, value, "1"))
        true
    else if (std.mem.eql(u8, value, "off") or std.mem.eql(u8, value, "0"))
        false
    else
        return null;
    return .{ .tag = unquoted[0..4].*, .on = on };
}

/// The features `defaults` with `settings` applied in their order: one on
/// added once, one off taken out; the caller's.
pub fn resolve(gpa: Allocator, defaults: []const [4]u8, settings: []const Setting) Allocator.Error![][4]u8 {
    var out: std.ArrayList([4]u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, defaults);
    for (settings) |s| {
        const at = for (out.items, 0..) |t, i| {
            if (std.mem.eql(u8, &t, &s.tag)) break i;
        } else null;
        if (s.on and at == null) try out.append(gpa, s.tag);
        if (!s.on) if (at) |i| {
            _ = out.orderedRemove(i);
        };
    }
    return out.toOwnedSlice(gpa);
}
