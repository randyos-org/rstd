//! Calls into the copies of a module that `rstdbuild.cpu.addMultiversion`
//! made: its generated root's `copies` (modules) and `levels` (each copy's
//! level), lowest first. A copy serves its level and those above it up to the
//! next copy's.

const std = @import("std");
const rstd = @import("rstd");
const cpu = rstd.cpu;

const Level = cpu.Level;

/// The index of the copy of `kernels` that serves `l`.
fn copyAt(comptime kernels: type, l: Level) usize {
    var index: usize = 0;
    inline for (kernels.levels, 0..) |copy_level, i| {
        if (@backingInt(@as(Level, copy_level)) <= @backingInt(l)) index = i;
    }
    return index;
}

/// What `name` of `kernels` returns for arguments of type `Args`.
pub fn Result(comptime kernels: type, comptime name: []const u8, comptime Args: type) type {
    return @TypeOf(@call(.auto, @field(kernels.copies[0], name), @as(Args, undefined)));
}

/// Calls `name` with `args` in the copy of `kernels` for `level()`: a direct
/// call after a switch on the copy. Around a whole loop, not each element.
pub fn call(comptime kernels: type, comptime name: []const u8, args: anytype) Result(kernels, name, @TypeOf(args)) {
    if (comptime kernels.copies.len == 1) return @call(.auto, @field(kernels.copies[0], name), args);
    return callCopy(kernels, copyAt(kernels, cpu.level()), name, args);
}

/// Calls `name` in the copy of `kernels` that serves `l`, as `call` does at
/// level `l`; null where this CPU cannot run `l` (`cpu.runnable`).
pub fn callAt(comptime kernels: type, l: Level, comptime name: []const u8, args: anytype) ?Result(kernels, name, @TypeOf(args)) {
    if (!cpu.runnable(l)) return null;
    return callCopy(kernels, copyAt(kernels, l), name, args);
}

fn callCopy(comptime kernels: type, index: usize, comptime name: []const u8, args: anytype) Result(kernels, name, @TypeOf(args)) {
    inline for (kernels.copies, 0..) |copy, i| {
        if (i == index) return @call(.auto, @field(copy, name), args);
    }
    unreachable;
}

/// The level of the copy of `kernels` that `call` runs.
pub fn chosen(comptime kernels: type) Level {
    const index = copyAt(kernels, cpu.level());
    inline for (kernels.levels, 0..) |copy_level, i| {
        if (i == index) return copy_level;
    }
    unreachable;
}

/// Says on stderr that a test skipped `l`, which this CPU cannot run.
pub fn reportSkip(l: Level) void {
    std.debug.print("skipped {t}: this CPU runs up to {t}\n", .{ l, cpu.detected() });
}
