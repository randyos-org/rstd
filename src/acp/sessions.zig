//! An agent's sessions, as it lists them ("Session List" of the Agent
//! Client Protocol, schema 1.39.1): `session/list`'s answer, a page at a
//! time, and the times in it.

const std = @import("std");
const rstd = @import("rstd");
const values = rstd.jsonrpc.values;

const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const optString = values.optString;
const reqString = values.reqString;
pub const ReadError = values.ReadError;

/// A session the agent has: its ID, its folder (absolute), its title where
/// it has one, and when it was last used, in seconds since 1970 (UTC),
/// where the agent says so.
pub const Session = struct { id: []const u8, cwd: []const u8, title: []const u8 = "", updated: ?i64 = null };

/// A page of sessions; `next` asks for the page after it, null at the end.
pub const Page = struct { sessions: []const Session, next: ?[]const u8 = null };

/// The page of the answer `v`, in `arena`.
pub fn page(arena: Allocator, v: Value) ReadError!Page {
    const items = try values.array(values.get(v, "sessions") orelse return error.BadParams);
    const out = try arena.alloc(Session, items.len);
    for (items, out) |i, *o| o.* = .{
        .id = try reqString(i, "sessionId"),
        .cwd = try reqString(i, "cwd"),
        .title = optString(i, "title") orelse "",
        .updated = if (optString(i, "updatedAt")) |t| timestamp(t) else null,
    };
    return .{ .sessions = out, .next = optString(v, "nextCursor") };
}

/// The seconds since 1970 (UTC) of an ISO 8601 date and time as agents
/// write them, `2026-12-25T18:04:05.123Z` or with an offset (`+01:00`);
/// null for anything else.
pub fn timestamp(text: []const u8) ?i64 {
    if (text.len < 20) return null;
    for ([_]usize{ 4, 7, 13, 16 }, "--::") |at, c| if (text[at] != c) return null;
    if (text[10] != 'T' and text[10] != 't' and text[10] != ' ') return null;
    const year = number(text[0..4], 9999) orelse return null;
    const month = number(text[5..7], 12) orelse return null;
    const day = number(text[8..10], 31) orelse return null;
    const hour = number(text[11..13], 24) orelse return null;
    const minute = number(text[14..16], 59) orelse return null;
    const second = number(text[17..19], 60) orelse return null;
    if (month == 0 or day == 0) return null;
    var rest = text[19..];
    if (rest[0] == '.' or rest[0] == ',') {
        const end = std.mem.findNonePos(u8, rest, 1, "0123456789") orelse return null;
        if (end == 1) return null;
        rest = rest[end..];
    }
    const local = ((days(year, month, day) * 24 + hour) * 60 + minute) * 60 + second;
    if (rest.len == 1 and (rest[0] == 'Z' or rest[0] == 'z')) return local;
    if (rest.len != 6 or rest[3] != ':') return null;
    const offset = (number(rest[1..3], 23) orelse return null) * 60 + (number(rest[4..6], 59) orelse return null);
    return switch (rest[0]) {
        '+' => local - offset * 60,
        '-' => local + offset * 60,
        else => null,
    };
}

fn number(text: []const u8, max: i64) ?i64 {
    var n: i64 = 0;
    for (text) |c| n = n * 10 + (std.fmt.charToDigit(c, 10) catch return null);
    return if (n <= max) n else null;
}

/// The days from 1970-01-01 to a date of the Gregorian calendar, the year
/// counted from March so that a leap day is its last.
fn days(year: i64, month: i64, day: i64) i64 {
    const y = if (month <= 2) year - 1 else year;
    const m = @mod(month + 9, 12);
    const of_year = @divFloor(153 * m + 2, 5) + day - 1;
    return y * 365 + @divFloor(y, 4) - @divFloor(y, 100) + @divFloor(y, 400) + of_year - 719468;
}

test {
    _ = @import("_test/sessions.zig");
}
