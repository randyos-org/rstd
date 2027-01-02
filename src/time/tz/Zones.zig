//! The IANA Time Zone Database, read from its source: the file `tzdata.zi`,
//! or any of the files it is made of.
const std = @import("std");
const rstd = @import("rstd");
const rtime = rstd.time;
const tz = rtime.tz;
const compile = tz.compile;
const rule_time = tz.rule_time;
const constants = tz.constants;
const gregorian = rtime.gregorian;
const year_range = constants.year_range;
const greg_cycle_years = gregorian.greg_cycle_years;
const day2sec = rtime.day2sec;

const Zones = @This();

pub const Error = rule_time.Error || error{OutOfMemory};

const built_in = @embedFile("tzdata.zi");
const version_mark = "# version ";
/// One Gregorian cycle, in seconds.
const cycle_seconds = gregorian.daysFromJan1_1adToJan1(@as(i64, 1 + greg_cycle_years)) * day2sec;

/// The release, such as `2026f`.
version: []const u8,
origin: enum { built_in, kept } = .built_in,
rules: []const compile.Rule,
eras: []const compile.Era,
zones: std.array_hash_map.String(Entry),
/// The last year named by a rule or an era.
last_year: i64,

const Entry = union(enum) {
    /// Its range in `eras`.
    eras: struct { from: usize, to: usize },
    /// The zone that this is another name for.
    link: []const u8,
};

pub const Zone = struct {
    /// The offset before the first change.
    initial_offset: i64,
    changes: []const compile.Change,
    /// The changes never end; the last years stand for all after them.
    repeats: bool,

    /// Seconds that local time is ahead of Universal Time, at a time in seconds
    /// since the start of 1970.
    pub fn offsetAt(zone: Zone, seconds: i64) i64 {
        if (zone.changes.len == 0) return zone.initial_offset;
        const last = zone.changes[zone.changes.len - 1].time;
        const time = if (seconds <= last or !zone.repeats) seconds else last - @mod(last - seconds, cycle_seconds);
        const after = std.sort.upperBound(compile.Change, zone.changes, time, struct {
            fn compare(wanted: i64, change: compile.Change) std.math.Order {
                return std.math.order(wanted, change.time);
            }
        }.compare);
        return if (after == 0) zone.initial_offset else zone.changes[after - 1].offset;
    }
};

/// The built-in release.
pub fn builtIn(arena: std.mem.Allocator) error{OutOfMemory}!Zones {
    return parse(arena, built_in) catch |err| switch (err) {
        error.OutOfMemory => |it| it,
        // A test reads all of it.
        error.Malformed => unreachable,
    };
}

/// The release kept in `file`, or the built-in one if there is none, it
/// cannot be read, or it is not newer.
pub fn load(arena: std.mem.Allocator, io: std.Io, file: ?[]const u8) error{OutOfMemory}!Zones {
    const bundled = try builtIn(arena);
    const text = std.Io.Dir.cwd().readFileAlloc(io, file orelse return bundled, arena, .limited(constants.max_bytes)) catch |err| switch (err) {
        error.OutOfMemory => |it| return it,
        else => return bundled,
    };
    var saved = parse(arena, text) catch |err| switch (err) {
        error.OutOfMemory => |it| return it,
        error.Malformed => return bundled,
    };
    if (!isNewer(saved.version, bundled.version)) return bundled;
    saved.origin = .kept;
    return saved;
}

/// Compares two releases, each a year and a letter.
pub fn isNewer(version: []const u8, than: []const u8) bool {
    return std.mem.order(u8, version, than) == .gt;
}

/// `text` must outlive the result.
pub fn parse(arena: std.mem.Allocator, text: []const u8) Error!Zones {
    var rules: std.ArrayList(compile.Rule) = .empty;
    var eras: std.ArrayList(compile.Era) = .empty;
    var made: Zones = .{ .version = "", .rules = &.{}, .eras = &.{}, .zones = .empty, .last_year = year_range[0] };
    // The zone whose lines continue.
    var open_zone: ?[]const u8 = null;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |raw| {
        if (made.version.len == 0 and std.mem.startsWith(u8, raw, version_mark)) made.version = std.mem.trim(u8, raw[version_mark.len..], " ");
        var buffer: [12][]const u8 = undefined;
        const words = try split(raw, &buffer);
        if (words.len == 0) continue;
        if (open_zone) |name| {
            open_zone = if (try made.addEra(arena, &eras, name, words)) name else null;
        } else if (rule_time.isAbbreviation(words[0], "Rule")) {
            try rules.append(arena, try made.readRule(words[1..]));
        } else if (rule_time.isAbbreviation(words[0], "Zone")) {
            if (words.len < 3) return error.Malformed;
            try made.zones.put(arena, words[1], .{ .eras = .{ .from = eras.items.len, .to = eras.items.len } });
            if (try made.addEra(arena, &eras, words[1], words[2..])) open_zone = words[1];
        } else if (rule_time.isAbbreviation(words[0], "Link")) {
            if (words.len != 3) return error.Malformed;
            try made.zones.put(arena, words[2], .{ .link = words[1] });
        } else return error.Malformed;
    }
    if (open_zone != null or made.version.len == 0 or made.zones.count() == 0) return error.Malformed;
    made.rules = rules.items;
    made.eras = eras.items;
    return made;
}

/// The words of a line, up to a `#`.
fn split(line: []const u8, buffer: *[12][]const u8) rule_time.Error![]const []const u8 {
    var count: usize = 0;
    var each = std.mem.tokenizeAny(u8, line, " \t");
    while (each.next()) |word| : (count += 1) {
        if (word[0] == '#') break;
        if (count == buffer.len) return error.Malformed;
        buffer[count] = word;
    }
    return buffer[0..count];
}

/// Fields: name, first and last year, a blank, month, day, time, what is
/// saved, and letters.
fn readRule(zones: *Zones, words: []const []const u8) rule_time.Error!compile.Rule {
    if (words.len < 8) return error.Malformed;
    const first = try zones.readYear(words[1], null);
    var save = words[7];
    // A suffix may say whether it counts as daylight saving time.
    if (save.len > 1 and (save[save.len - 1] == 's' or save[save.len - 1] == 'd')) save = save[0 .. save.len - 1];
    return .{
        .name = words[0],
        .first = first,
        .last = try zones.readYear(words[2], first),
        .when = try .parse(words[4..7]),
        .save = try rule_time.readTime(save),
    };
}

fn readYear(zones: *Zones, word: []const u8, first: ?i64) rule_time.Error!i64 {
    if (first) |year| if (rule_time.isAbbreviation(word, "only")) return year;
    if (word.len > 1 and rule_time.isAbbreviation(word, "minimum")) return year_range[0];
    if (word.len > 1 and rule_time.isAbbreviation(word, "maximum")) return std.math.maxInt(i64);
    const year = std.fmt.parseInt(i64, word, 10) catch return error.Malformed;
    if (year < year_range[0] or year > year_range[1]) return error.Malformed;
    zones.last_year = @max(zones.last_year, year);
    return year;
}

/// Fields: standard time, rules, a name, and until when. True if the era
/// ends.
fn addEra(zones: *Zones, arena: std.mem.Allocator, eras: *std.ArrayList(compile.Era), name: []const u8, words: []const []const u8) Error!bool {
    if (words.len < 3) return error.Malformed;
    const rules = words[1];
    const fixed = rules[0] == '-' or std.ascii.isDigit(rules[0]);
    try eras.append(arena, .{
        .standard = try rule_time.readTime(words[0]),
        .saving = if (fixed) .{ .fixed = try rule_time.readTime(rules) } else .{ .rules = rules },
        .until = if (words.len > 3) .{ .year = try zones.readYear(words[3], null), .when = try .parse(words[4..]) } else null,
    });
    zones.zones.getPtr(name).?.eras.to = eras.items.len;
    return words.len > 3;
}

/// Finds a zone by any of its names, such as `US/Central` or
/// `America/Chicago`, ignoring case. Null if there is no such zone.
pub fn find(zones: *const Zones, arena: std.mem.Allocator, name: []const u8) error{OutOfMemory}!?Zone {
    const index = for (zones.zones.keys(), 0..) |one, i| {
        if (std.ascii.eqlIgnoreCase(one, name)) break i;
    } else return null;
    var entry = zones.zones.values()[index];
    // A link may lead to another.
    for (0..4) |_| switch (entry) {
        .link => |to| entry = zones.zones.get(to) orelse return null,
        .eras => |it| {
            const eras = zones.eras[it.from..it.to];
            const last_year = zones.last_year + 1 + greg_cycle_years;
            const made = try compile.changes(arena, eras, zones.rules, last_year);
            return .{
                .initial_offset = eras[0].standard + switch (eras[0].saving) {
                    .fixed => |save| save,
                    .rules => 0,
                },
                .changes = made,
                .repeats = made.len > 0 and made[made.len - 1].time > (rule_time.When{}).inYear(zones.last_year + 2),
            };
        },
    };
    return null;
}

/// All names in alphabetical order, except `Factory`, which stands for a zone
/// that is not set.
pub fn list(zones: *const Zones, arena: std.mem.Allocator) error{OutOfMemory}![]const []const u8 {
    var all: std.ArrayList([]const u8) = try .initCapacity(arena, zones.zones.count());
    for (zones.zones.keys()) |name| if (!std.mem.eql(u8, name, "Factory")) all.appendAssumeCapacity(name);
    const names = all.items;
    std.mem.sortUnstable([]const u8, names, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.ascii.lessThanIgnoreCase(a, b);
        }
    }.before);
    return names;
}

/// Checks that all rules and links are there: a truncated file may still
/// parse.
pub fn check(zones: *const Zones) rule_time.Error!void {
    for (zones.eras) |era| switch (era.saving) {
        .fixed => {},
        .rules => |name| for (zones.rules) |rule| {
            if (std.mem.eql(u8, rule.name, name)) break;
        } else return error.Malformed,
    };
    for (zones.zones.values()) |entry| switch (entry) {
        .eras => {},
        .link => |to| if (!zones.zones.contains(to)) return error.Malformed,
    };
}

test {
    _ = @import("_test/Zones.zig");
}
