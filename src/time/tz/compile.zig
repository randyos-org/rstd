//! Turns the rules of a time zone into the times at which its clocks change,
//! past and future. It reads them as zic, the compiler of the database, does;
//! the manual zic(8) describes the format.
const std = @import("std");
const rstd = @import("rstd");
const When = rstd.time.tz.rule_time.When;

/// A daylight saving rule: from the first year to the last, on that day, the
/// clocks go to `save` seconds ahead of standard time.
pub const Rule = struct { name: []const u8, first: i64, last: i64, when: When, save: i64 };

pub const Saving = union(enum) {
    /// Always this many seconds.
    fixed: i64,
    /// By the rules with this name.
    rules: []const u8,
};

pub const Until = struct { year: i64, when: When };

/// A zone line: how far its standard time is ahead of Universal Time, and
/// until when.
pub const Era = struct { standard: i64, saving: Saving, until: ?Until };

pub const Change = struct { time: i64, offset: i64 };

/// The times are in order and end in `last_year`. `rules` may include some
/// that `eras` do not name.
pub fn changes(arena: std.mem.Allocator, eras: []const Era, rules: []const Rule, last_year: i64) error{OutOfMemory}![]const Change {
    var made: std.ArrayList(Change) = .empty;
    var pending: std.ArrayList(PendingRule) = .empty;
    // Start of the era; null for the first, which has none.
    var begin: ?i64 = null;
    for (eras) |era| {
        const save = switch (era.saving) {
            .fixed => |save| blk: {
                if (begin) |time| try made.append(arena, .{ .time = time, .offset = era.standard + save });
                break :blk save;
            },
            .rules => |name| try ruleChanges(arena, &made, &pending, era, name, rules, begin, last_year),
        };
        if (era.until) |until| begin = toUniversal(until.when.inYear(until.year), until.when, era.standard, save);
    }
    return inOrder(made.items);
}

const PendingRule = struct { rule: *const Rule, time: i64 };

fn toUniversal(time: i64, when: When, standard: i64, save: i64) i64 {
    return switch (when.clock) {
        .universal => time,
        .standard => time - standard,
        .wall => time - standard - save,
    };
}

/// The changes of an era that follows rules. Returns what is saved at its
/// end.
fn ruleChanges(arena: std.mem.Allocator, made: *std.ArrayList(Change), pending: *std.ArrayList(PendingRule), era: Era, name: []const u8, rules: []const Rule, begin: ?i64, last_year: i64) error{OutOfMemory}!i64 {
    var save: i64 = 0;
    // The offset when the era begins, by the rules before that.
    var at_begin = era.standard;
    var before_begin = begin != null;
    var year: i64 = std.math.maxInt(i64);
    for (rules) |rule| if (std.mem.eql(u8, rule.name, name)) {
        year = @min(year, rule.first);
    };
    const end = if (era.until) |until| @min(until.year, last_year) else last_year;
    while (year <= end) : (year += 1) {
        pending.clearRetainingCapacity();
        for (rules) |*rule| {
            if (rule.first <= year and year <= rule.last and std.mem.eql(u8, rule.name, name)) try pending.append(arena, .{ .rule = rule, .time = rule.when.inYear(year) });
        }
        while (pending.items.len > 0) {
            // Which comes next depends on what is saved now.
            var next: usize = 0;
            var time: i64 = std.math.maxInt(i64);
            for (pending.items, 0..) |it, i| {
                const utc_time = toUniversal(it.time, it.rule.when, era.standard, save);
                if (utc_time < time) {
                    next = i;
                    time = utc_time;
                }
            }
            const rule = pending.swapRemove(next).rule;
            if (era.until) |until| if (time >= toUniversal(until.when.inYear(until.year), until.when, era.standard, save)) break;
            save = rule.save;
            if (before_begin) {
                if (time < begin.?) {
                    at_begin = era.standard + save;
                    continue;
                }
                if (time > begin.?) try made.append(arena, .{ .time = begin.?, .offset = at_begin });
                before_begin = false;
            }
            try made.append(arena, .{ .time = time, .offset = era.standard + save });
        }
    }
    if (before_begin) try made.append(arena, .{ .time = begin.?, .offset = at_begin });
    return save;
}

/// A change that is not after the previous one by the clocks replaces it, as
/// when a zone and its daylight saving time change together.
fn inOrder(made: []Change) []const Change {
    std.mem.sort(Change, made, {}, struct {
        fn before(_: void, a: Change, b: Change) bool {
            return a.time < b.time;
        }
    }.before);
    var count: usize = 0;
    for (made) |change| {
        if (count > 0) {
            const last = &made[count - 1];
            const earlier = if (count > 1) made[count - 2].offset else last.offset;
            if (change.time + last.offset <= last.time + earlier) {
                last.offset = change.offset;
                continue;
            }
            if (change.offset == last.offset) continue;
        }
        made[count] = change;
        count += 1;
    }
    return made[0..count];
}
