//! For a program that loads a library again each time a build writes a new
//! one: `Watch` finds that the file is another and no longer written to,
//! `copy` puts it with its PDB in a numbered folder of its own, to be opened
//! from there (`dll.Dll.open`), and `prune` deletes the older folders.
//!
//! Windows lets nobody write to a loaded library or to a PDB a debugger has
//! open, so a build could not finish while its own output runs; and an image
//! names its PDB by the file's name alone, so each copy needs its own beside
//! it. A library stays loaded for as long as anything points into it, which
//! for most programs is to their end: nothing here closes one.

const std = @import("std");
const zigstd = @import("../../zigstd.zig");
const pe = @import("../../pe/__root__.zig");
const pdb = @import("../pdb/__root__.zig");

const Allocator = zigstd.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;

/// What tells one build's file from another's.
pub const Stamp = struct {
    size: u64,
    /// The last write's time in nanoseconds.
    written: i96,

    pub fn of(io: Io, path: []const u8) ?Stamp {
        const st = Dir.cwd().statFile(io, path, .{}) catch return null;
        return .{ .size = st.size, .written = st.mtime.nanoseconds };
    }

    pub fn eql(a: Stamp, b: Stamp) bool {
        return a.size == b.size and a.written == b.written;
    }
};

/// A file looked at from time to time.
pub const Watch = struct {
    path: []const u8,
    /// The file that was taken last, or that was there at the start.
    taken: ?Stamp,
    /// The file as the last look found it.
    seen: ?Stamp = null,

    /// `path` must outlive the watch.
    pub fn init(io: Io, path: []const u8) Watch {
        return .{ .path = path, .taken = Stamp.of(io, path) };
    }

    /// The file's stamp if it is not the one taken and is as the last look
    /// found it; looks a few hundred milliseconds apart so pass over a file
    /// still being written. It is given again until `take`.
    pub fn look(w: *Watch, io: Io) ?Stamp {
        const now = Stamp.of(io, w.path);
        const before = w.seen;
        w.seen = now;
        const stamp = now orelse return null;
        if (w.taken) |t| if (t.eql(stamp)) return null;
        const last = before orelse return null;
        return if (last.eql(stamp)) stamp else null;
    }

    /// Passes over the file `look` gave from now on.
    pub fn take(w: *Watch, stamp: Stamp) void {
        w.taken = stamp;
    }
};

pub const CopyError = error{
    /// The image is cut off, or the PDB beside it is of another build: the
    /// build has not finished writing them.
    NotWhole,
    /// Every number is taken.
    TooManyCopies,
} || Dir.CopyFileError || Dir.CreateDirPathError || Dir.ReadFileAllocError || Allocator.Error;

/// Copies the library at `source`, and the PDB of its name if one is beside
/// it, to the folder `folder/N`, N one above the highest number there.
/// Returns the copy's path, the caller's to free. A copy that is not whole
/// is deleted again.
pub fn copy(gpa: Allocator, io: Io, source: []const u8, folder: []const u8) CopyError![]u8 {
    const cwd = Dir.cwd();
    try cwd.createDirPath(io, folder);
    var n = (highest(io, folder) orelse 0) +| 1;
    const place = while (n < std.math.maxInt(u32)) : (n += 1) {
        const p = try gpa.print("{s}/{d}", .{ folder, n });
        // another copy of the program may take the same number
        cwd.createDir(io, p, .default_dir) catch |err| {
            gpa.free(p);
            if (err == error.PathAlreadyExists) continue;
            return err;
        };
        break p;
    } else return error.TooManyCopies;
    defer gpa.free(place);
    errdefer cwd.deleteTree(io, place) catch {};

    const path = try gpa.print("{s}/{s}", .{ place, Dir.path.basename(source) });
    errdefer gpa.free(path);
    try cwd.copyFile(source, cwd, path, io, .{});
    const from = try pdbPath(gpa, source);
    defer gpa.free(from);
    const to = try pdbPath(gpa, path);
    defer gpa.free(to);
    const has_pdb = if (cwd.copyFile(from, cwd, to, io, .{})) true else |err| switch (err) {
        error.FileNotFound => false,
        else => return err,
    };
    if (!try whole(gpa, io, path, if (has_pdb) to else null)) return error.NotWhole;
    return path;
}

/// Deletes the folders `copy` made but for the `keep` newest and those whose
/// library is loaded, by any process.
pub fn prune(gpa: Allocator, io: Io, folder: []const u8, keep: usize) Allocator.Error!void {
    var dir = Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var numbers: std.ArrayList(u32) = .empty;
    defer numbers.deinit(gpa);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| if (number(e)) |n| try numbers.append(gpa, n);
    std.mem.sort(u32, numbers.items, {}, std.sort.desc(u32));
    for (numbers.items[@min(keep, numbers.items.len)..]) |n| {
        var buf: [16]u8 = undefined;
        const name = std.mem.print(&buf, "{d}", .{n}) catch unreachable;
        remove(io, dir, name) catch {};
    }
}

/// The library goes first: where it is loaded Windows refuses, and its PDB
/// is left beside it.
fn remove(io: Io, dir: Dir, name: []const u8) !void {
    {
        var place = try dir.openDir(io, name, .{ .iterate = true });
        defer place.close(io);
        var it = place.iterate();
        while (try it.next(io)) |e| {
            if (!isPdb(e.name)) try place.deleteFile(io, e.name);
        }
    }
    try dir.deleteTree(io, name);
}

fn highest(io: Io, folder: []const u8) ?u32 {
    var dir = Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var out: ?u32 = null;
    var it = dir.iterate();
    while (it.next(io) catch null) |e| if (number(e)) |n| {
        out = @max(out orelse 0, n);
    };
    return out;
}

fn number(e: Dir.Entry) ?u32 {
    if (e.kind != .directory) return null;
    for (e.name) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(u32, e.name, 10) catch null;
}

fn isPdb(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(Dir.path.extension(name), ".pdb");
}

fn pdbPath(gpa: Allocator, library: []const u8) Allocator.Error![]u8 {
    return gpa.print("{s}.pdb", .{library[0 .. library.len - Dir.path.extension(library).len]});
}

/// Whether the image has all its sections, and the PDB is the one it names.
/// A library of another format is taken as it is.
fn whole(gpa: Allocator, io: Io, library: []const u8, pdb_path: ?[]const u8) CopyError!bool {
    const image = try Dir.cwd().readFileAlloc(io, library, gpa, .unlimited);
    defer gpa.free(image);
    if (image.len == 0) return false;
    if (!pe.BinInfo.checkMagic(image)) return !std.mem.startsWith(u8, image, "MZ");
    var info = pe.BinInfo.init(gpa, image) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer info.deinit(gpa);
    for (info.sections) |s| {
        if (@as(u64, s.pointer_to_raw_data) + s.size_of_raw_data > image.len) return false;
    }
    const entries = try pe.debugInfos(gpa, image, info.directory(image, .debug) catch return false);
    defer gpa.free(entries);
    const p = pdb_path orelse return true;
    for (entries) |e| {
        if (e.cv_magic != pe.format.codeview_pdb70_magic) continue;
        const guid = try pdbGuid(gpa, io, p) orelse return false;
        return guid.eql(e.guid);
    }
    return true;
}

/// Null where the file is no PDB, or not a whole one.
fn pdbGuid(gpa: Allocator, io: Io, path: []const u8) CopyError!?pe.Guid {
    const data = try Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
    defer gpa.free(data);
    var streams = pdb.msf.RawStreamTable.init(gpa, data) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer streams.deinit(gpa);
    const sn = pdb.FixedStream.info;
    const stream = streams.streamData(gpa, data, sn, .{ .min = 0, .max = streams.streamSize(sn) }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer gpa.free(stream);
    const parsed = pdb.info.infoParse(stream);
    return if (parsed.version == 0) null else parsed.guid;
}

test {
    _ = @import("_test/reload.zig");
}
