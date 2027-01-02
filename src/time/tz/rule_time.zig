//! Days and times as written in the source files of the IANA Time Zone
//! Database: `Mar lastSun 2:00s`, with words shortened as far as they stay
//! unambiguous.
const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;

pub const Error = error{Malformed};

pub const Clock = enum {
    /// Local clock time, daylight saving time included.
    wall,
    standard,
    universal,
};

const Day = union(enum) {
    date: i64,
    /// The last such weekday of the month; Sunday is 0.
    last: i64,
    from: struct { weekday: i64, date: i64 },
    until: struct { weekday: i64, date: i64 },
};

/// A time in any year.
pub const When = struct {
    month: u8 = 1,
    day: Day = .{ .date = 1 },
    /// Seconds from midnight; it may fall on another day.
    time: i64 = 0,
    clock: Clock = .wall,

    /// Month, day, and time; missing ones default to the first.
    pub fn parse(words: []const []const u8) Error!When {
        var when: When = .{};
        if (words.len > 3) return error.Malformed;
        if (words.len > 0) when.month = 1 + try indexOf(Month, words[0]);
        if (words.len > 1) when.day = try readDay(words[1]);
        if (words.len > 2) {
            const word = words[2];
            const clock: ?Clock = switch (word[word.len - 1]) {
                'w' => .wall,
                's' => .standard,
                'u', 'g', 'z' => .universal,
                else => null,
            };
            when.clock = clock orelse .wall;
            when.time = try readTime(if (clock == null) word else word[0 .. word.len - 1]);
        }
        return when;
    }

    /// Seconds since the start of 1970, by its own clock.
    pub fn inYear(when: When, year: i64) i64 {
        const first = dayNumber(year, when.month);
        const day = switch (when.day) {
            .date => |date| first + date - 1,
            .last => |weekday| weekdayOnOrBefore(weekday, (if (when.month == 12) dayNumber(year + 1, 1) else dayNumber(year, when.month + 1)) - 1),
            .from => |it| weekdayOnOrBefore(it.weekday, first + it.date - 1 + 6),
            .until => |it| weekdayOnOrBefore(it.weekday, first + it.date - 1),
        };
        return day * std.time.s_per_day + when.time;
    }
};

const Month = time.Month;

const Weekday = time.Weekday;

/// Whether a word is `full` or the beginning of it.
pub fn isAbbreviation(word: []const u8, full: []const u8) bool {
    return word.len > 0 and std.ascii.startsWithIgnoreCase(full, word);
}

/// The index of the only name in `Names` that begins with `word`.
fn indexOf(comptime Names: type, word: []const u8) Error!u8 {
    var found: ?u8 = null;
    for (@typeInfo(Names).@"enum".field_names, 0..) |name, i| if (isAbbreviation(word, name)) {
        if (found != null) return error.Malformed;
        found = @intCast(i);
    };
    return found orelse error.Malformed;
}

fn readDay(word: []const u8) Error!Day {
    if (std.ascii.startsWithIgnoreCase(word, "last")) return .{ .last = try indexOf(Weekday, word[4..]) };
    if (std.mem.findScalar(u8, word, '=')) |equals| {
        if (equals == 0) return error.Malformed;
        const weekday = try indexOf(Weekday, word[0 .. equals - 1]);
        const date = try readDate(word[equals + 1 ..]);
        return switch (word[equals - 1]) {
            '>' => .{ .from = .{ .weekday = weekday, .date = date } },
            '<' => .{ .until = .{ .weekday = weekday, .date = date } },
            else => error.Malformed,
        };
    }
    return .{ .date = try readDate(word) };
}

fn readDate(word: []const u8) Error!i64 {
    const date = std.fmt.parseInt(u8, word, 10) catch return error.Malformed;
    return if (date >= 1 and date <= 31) date else error.Malformed;
}

/// `h`, `h:m`, or `h:m:s`, perhaps with a minus, in seconds; `-` is 0.
pub fn readTime(word: []const u8) Error!i64 {
    if (std.mem.eql(u8, word, "-")) return 0;
    const negative = word.len > 0 and word[0] == '-';
    var each = std.mem.splitScalar(u8, if (negative) word[1..] else word, ':');
    var total: i64 = 0;
    var unit: i64 = std.time.s_per_hour;
    while (each.next()) |digits| : (unit = @divTrunc(unit, 60)) {
        if (unit == 0) return error.Malformed;
        const number = std.fmt.parseInt(u8, digits, 10) catch return error.Malformed;
        total += unit * number;
    }
    return if (negative) -total else total;
}

/// The last such weekday on or before `day`.
fn weekdayOnOrBefore(weekday: i64, day: i64) i64 {
    // Sunday is 0 here and 7 in ISO.
    const today = @mod(time.isoWeekdayOfDaysPastJan1_1ad(day + days_to_1970), 7);
    return day - @mod(today - weekday, 7);
}

/// Days from Jan 1, 1 A.D. to the start of 1970.
const days_to_1970 = blk: {
    @setEvalBranchQuota(10_000);
    break :blk time.daysPastJan1_1ad(1970, 1, 1);
};

/// The first of a month, in days since the start of 1970.
fn dayNumber(year: i64, month: u8) i64 {
    return time.daysPastJan1_1ad(year, month, 1) - days_to_1970;
}

test {
    _ = @import("_test/rule_time.zig");
}
