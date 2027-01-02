const sysinfo = @import("builtin");
const std = @import("std");
const rstd = @import("rstd");
const buildutils_io = rstd.buildutils.io;
const windows_stdio = rstd.windows.stdio;

const impl = switch (sysinfo.target.os.tag) {
    .uefi => @import("_os/uefi/io/__root__.zig"),
    else => void,
};

/// Comptime-known `Io` value; only present for targets whose impl needs one
/// as `std_options_debug_io` (see `_os/uefi/io/__root__.zig`). `null` for
/// impls that don't provide one, so callers fall back to std's own default.
pub const io_inst: ?std.Io = if (@hasDecl(impl, "io_inst")) impl.io_inst else null;
pub const init: ?fn () void = if (@hasDecl(impl, "init")) impl.init else null;
pub const stop: ?fn () void = if (@hasDecl(impl, "stop")) impl.stop else null;
pub const cwd = std.Io.Dir.cwd;

/// The standard files, on Windows with their flags as their handles were
/// opened (`_os/windows/stdio.zig`).
pub fn stdout() std.Io.File {
    return asOpened(.stdout());
}

pub fn stderr() std.Io.File {
    return asOpened(.stderr());
}

pub fn stdin() std.Io.File {
    return asOpened(.stdin());
}

fn asOpened(file: std.Io.File) std.Io.File {
    return if (sysinfo.target.os.tag == .windows) windows_stdio.asOpened(file) else file;
}

pub fn printout(local_io: std.Io, msg: []const u8) !void {
    try stdout().writeStreamingAll(local_io, msg);
}

pub fn printerr(local_io: std.Io, msg: []const u8) !void {
    try stderr().writeStreamingAll(local_io, msg);
}

pub const fileExists = buildutils_io.fileExists;

pub fn getTimeSeconds() f64 {
    const ns = std.Io.Clock.now(.boot, std.Options.debug_io).toNanoseconds();
    if (ns == std.math.maxInt(@TypeOf(ns))) return -1;
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
}

// Files written whole or not at all: the old file stays until all of the
// new one is on the disk.

pub const CreateDirFlag = enum {
    /// Creates missing folders.
    make,
    /// A missing folder is an error.
    expect,
};

pub const SaveError = std.Io.Dir.CreateFileAtomicError || std.Io.File.Writer.Error || std.Io.File.Atomic.ReplaceError;

pub fn save(io: std.Io, file: []const u8, bytes: []const u8, folders: CreateDirFlag) SaveError!void {
    return saveFrom(io, file, Bytes{ .bytes = bytes }, folders);
}

/// `content` has `write(content, *std.Io.Writer) std.Io.Writer.Error!void`.
pub fn saveFrom(io: std.Io, file: []const u8, content: anytype, folders: CreateDirFlag) SaveError!void {
    var atomic_file = try std.Io.Dir.cwd().createFileAtomic(io, file, .{ .make_path = folders == .make, .replace = true });
    defer atomic_file.deinit(io);
    var buffer: [4096]u8 = undefined;
    var writer = atomic_file.file.writerStreaming(io, &buffer);
    fill(&writer.interface, content) catch return writer.err.?;
    try atomic_file.replace(io);
}

fn fill(out: *std.Io.Writer, content: anytype) std.Io.Writer.Error!void {
    try content.write(out);
    try out.flush();
}

const Bytes = struct {
    bytes: []const u8,

    fn write(content: Bytes, out: *std.Io.Writer) std.Io.Writer.Error!void {
        try out.writeAll(content.bytes);
    }
};

test {
    _ = @import("_test/io.zig");
}
