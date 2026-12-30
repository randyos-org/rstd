//! Runtime CPU dispatch: the level of the running CPU, chosen once, and calls
//! into the copy of a module built for it (`rstdbuild.cpu.addMultiversion`).
//! Windows x64 only for now; elsewhere the level is the program's own and a
//! call is a plain call (design.md, "Runtime CPU dispatch").

const std = @import("std");
const sysinfo = @import("builtin");
const dispatch = @import("dispatch.zig");
const report = @import("report.zig");

pub const levels = @import("levels.zig");
pub const x86 = @import("x86.zig");

/// The levels of this target's architecture.
pub const Level = levels.Of(sysinfo.target.cpu.arch);

/// Whether this target detects its CPU and chooses among copies at run time.
pub const dispatching = sysinfo.target.cpu.arch == .x86_64 and sysinfo.target.os.tag == .windows;

/// The level the program itself is built for, which every CPU it runs on has.
pub const floor: Level = levels.ofCpu(Level, sysinfo.target.cpu);

/// The environment variable that caps the level: `v1` to `v4`.
pub const env_name = "RSTD_CPU_LEVEL";

pub const call = dispatch.call;
pub const callAt = dispatch.callAt;
pub const chosen = dispatch.chosen;
pub const reportSkip = dispatch.reportSkip;
pub const writeLevels = report.writeLevels;
pub const writeCopies = report.writeCopies;

// 0 until known, else the level's value plus one
var detected_cache: std.atomic.Value(u8) = .init(0);
var level_cache: std.atomic.Value(u8) = .init(0);
// 0 until read, 1 for none, else the level's value plus two
var cap_cache: std.atomic.Value(u8) = .init(0);

fn load(cache: *std.atomic.Value(u8)) ?Level {
    const v = cache.load(.monotonic);
    if (v == 0) return null;
    const l: Level = @fromBackingInt(@intCast(v - 1));
    return l;
}

fn store(cache: *std.atomic.Value(u8), l: Level) void {
    cache.store(@backingInt(l) + 1, .monotonic);
}

/// The highest level this CPU runs and its OS saves the state of; at least
/// the floor.
pub fn detected() Level {
    if (comptime !dispatching) return floor;
    if (load(&detected_cache)) |l| return l;
    const found = x86.levelOf(x86.probe());
    const l = if (@backingInt(found) < @backingInt(floor)) floor else found;
    store(&detected_cache, l);
    return l;
}

/// Whether this CPU runs code built for `l`.
pub fn runnable(l: Level) bool {
    return @backingInt(l) <= @backingInt(detected());
}

/// The cap `forceLevel` set, else the one `RSTD_CPU_LEVEL` names, read once;
/// null where neither names a level.
pub fn cap() ?Level {
    if (comptime !dispatching) return null;
    const v = cap_cache.load(.monotonic);
    if (v == 1) return null;
    if (v >= 2) {
        const l: Level = @fromBackingInt(@intCast(v - 2));
        return l;
    }
    const read = capFromEnvironment();
    setCap(read);
    return read;
}

fn setCap(l: ?Level) void {
    cap_cache.store(if (l) |x| @backingInt(x) + 2 else 1, .monotonic);
}

/// `RSTD_CPU_LEVEL`'s level, without allocating.
fn capFromEnvironment() ?Level {
    const w = std.process.Environ.getWindows(.{ .block = .global }, std.unicode.wtf8ToWtf16LeStringLiteral(env_name)) orelse return null;
    var buf: [8]u8 = undefined;
    if (w.len > buf.len) return null;
    for (w, 0..) |c, i| buf[i] = if (c < 0x80) @intCast(c) else 0;
    return levels.parse(Level, buf[0..w.len]);
}

/// Caps the level at `l` (null: no cap), over `RSTD_CPU_LEVEL`; for a
/// program's own setting, before its first call, and for tests.
pub fn forceLevel(l: ?Level) void {
    if (comptime !dispatching) return;
    setCap(l);
    level_cache.store(0, .monotonic);
}

/// The level calls run at: the detected one, capped (`cap`), never below the
/// floor. Chosen once, at the first call; threads that race compute the same.
pub fn level() Level {
    if (comptime !dispatching) return floor;
    if (load(&level_cache)) |l| return l;
    const d = detected();
    const c = cap() orelse d;
    const l = if (@backingInt(c) < @backingInt(d)) c else d;
    const kept = if (@backingInt(l) < @backingInt(floor)) floor else l;
    store(&level_cache, kept);
    return kept;
}

test {
    _ = levels;
    _ = x86;
    _ = @import("_test/levels.zig");
    _ = @import("_test/choice.zig");
    _ = @import("_test/dispatch.zig");
    _ = @import("_test/multiversion.zig");
    _ = @import("_test/report.zig");
}
