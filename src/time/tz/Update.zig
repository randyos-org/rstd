//! Checks in the background for a newer release of the time zones, and keeps
//! it for the next time. The server is asked once a day, and at each midnight
//! in a program that keeps running.
const std = @import("std");
const rstd = @import("rstd");
const webfetch = rstd.webfetch;
const time_zone_data = rstd.time.tz.constants;
const Zones = rstd.time.tz.Zones;

const Update = @This();

const stamp_bytes = 64;

pub const Result = union(enum) {
    /// There is nothing newer.
    current,
    /// The text of a newer release, already checked; the caller frees it.
    newer: []u8,
    failed: anyerror,
};

gpa: std.mem.Allocator,
io: std.Io,
/// Where it is kept; null for nowhere. This and `version` must live until it
/// is stopped.
file: ?[]const u8,
/// The release already known.
version: []const u8,
/// Where the files are fetched from.
base_url: []const u8 = time_zone_data.base_url,
future: ?std.Io.Future(void) = null,
/// Asks even if the server answered recently.
force: bool = false,
finished: std.atomic.Value(bool) = .init(false),
/// Read only once, after it has ended.
result: ?Result = null,

/// `update` must not move until it is stopped.
pub fn start(update: *Update) void {
    update.future = update.io.concurrent(run, .{update}) catch |err| {
        update.result = .{ .failed = err };
        return update.finished.store(true, .release);
    };
}

/// Checks again, now that `version` is known.
pub fn restart(update: *Update, version: []const u8) void {
    update.stop();
    update.finished.store(false, .release);
    update.version = version;
    update.force = true;
    update.start();
}

/// Ends it if still running.
pub fn stop(update: *Update) void {
    if (update.future) |*work| work.cancel(update.io);
    update.future = null;
    if (update.result) |outcome| if (outcome == .newer) update.gpa.free(outcome.newer);
    update.result = null;
}

/// The outcome, once; null before and after.
pub fn poll(update: *Update) ?Result {
    if (!update.finished.load(.acquire)) return null;
    defer update.result = null;
    return update.result;
}

fn run(update: *Update) void {
    update.result = update.check() catch |err| .{ .failed = err };
    update.finished.store(true, .release);
}

fn check(update: *Update) !Result {
    const gpa = update.gpa;
    if (!update.force and update.checkedRecently()) return .current;
    // A few bytes, so that the rest is fetched only if useful.
    const latest = try update.get(time_zone_data.version_file, 64);
    defer gpa.free(latest);
    if (!Zones.isNewer(std.mem.trim(u8, latest, " \r\n"), update.version)) {
        try update.saveStamp(update.version);
        return .current;
    }
    const text = try update.get(time_zone_data.data_file, time_zone_data.max_bytes);
    errdefer gpa.free(text);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const zones = try Zones.parse(arena.allocator(), text);
    try zones.check();
    if (!Zones.isNewer(zones.version, update.version)) {
        gpa.free(text);
        return .current;
    }
    // If it cannot be kept, it is fetched again next time.
    if (update.file) |file| {
        if (rstd.io.save(update.io, file, text, .make)) try update.saveStamp(zones.version) else |err| if (err == error.Canceled) return err;
    }
    return .{ .newer = text };
}

/// Whether the server answered recently and had nothing newer than the known
/// release.
fn checkedRecently(update: *const Update) bool {
    var name: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buffer: [stamp_bytes]u8 = undefined;
    const stamp = std.Io.Dir.cwd().readFile(update.io, update.stampFile(&name) orelse return false, &buffer) catch return false;
    var words = std.mem.tokenizeAny(u8, stamp, " \r\n");
    const then = std.fmt.parseInt(i64, words.next() orelse return false, 10) catch return false;
    if (!std.mem.eql(u8, words.next() orelse return false, update.version)) return false;
    const now = std.Io.Clock.real.now(update.io).toSeconds();
    // A stamp from the future came from a wrong clock.
    return then <= now and now - then < time_zone_data.check_interval.toSeconds();
}

/// If this fails, the server is asked again next time.
fn saveStamp(update: *const Update, version: []const u8) error{Canceled}!void {
    var name: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var buffer: [stamp_bytes]u8 = undefined;
    const now = std.Io.Clock.real.now(update.io).toSeconds();
    const stamp = std.mem.print(&buffer, "{d} {s}\n", .{ now, version }) catch return;
    rstd.io.save(update.io, update.stampFile(&name) orelse return, stamp, .make) catch |err| if (err == error.Canceled) return error.Canceled;
}

fn stampFile(update: *const Update, buffer: []u8) ?[]const u8 {
    return std.mem.print(buffer, "{s}" ++ time_zone_data.check_file_suffix, .{update.file orelse return null}) catch null;
}

fn get(update: *Update, comptime name: []const u8, max_bytes: usize) ![]u8 {
    var buffer: [256]u8 = undefined;
    var received: std.atomic.Value(usize) = .init(0);
    return webfetch.get(update.gpa, update.io, try std.mem.print(&buffer, "{s}" ++ name, .{update.base_url}), .{ .bytes = max_bytes, .idle_timeout = time_zone_data.timeout }, &received);
}

test {
    _ = @import("_test/Update.zig");
}
