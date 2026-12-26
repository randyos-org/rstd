//! The source files, one for each path, and each unit's by the index its
//! line program gives them.

const std = @import("std");
const line = @import("../../dwarf/line.zig");
const format = @import("../format.zig");
const local = @import("../local.zig");
const model = @import("../make/model.zig");
const paths = @import("../frompdb/cv2r/paths.zig");

const Allocator = std.mem.Allocator;

pub const Files = struct {
    list: model.SrcFileChunkList = .{},
    by_path: std.StringHashMapUnmanaged(*model.SrcFile) = .empty,

    /// The source file at `path`, made where there is none; what `entry`
    /// says of its content is kept where nothing is known yet.
    fn get(fs: *Files, arena: Allocator, path: []const u8, entry: line.SourceFile) Allocator.Error!*model.SrcFile {
        const gop = try fs.by_path.getOrPut(arena, path);
        if (!gop.found_existing) {
            const f = try fs.list.push(arena, 256);
            f.path = path;
            gop.value_ptr.* = f;
        }
        const f = gop.value_ptr.*;
        if (entry.md5) |md5| {
            if (f.checksum_kind != .md5) {
                f.checksum_kind = .md5;
                f.checksum = try arena.dupe(u8, &md5);
            }
        } else if (f.checksum_kind == .null and entry.timestamp != 0) {
            f.checksum_kind = .timestamp;
            f.checksum = try arena.dupe(u8, std.mem.asBytes(&std.mem.nativeToLittle(u64, entry.timestamp)));
        }
        return f;
    }
};

/// A unit's files, each made a source file when first asked for, so that
/// one nothing refers to is left out.
pub const UnitFiles = struct {
    comp_dir: []const u8 = "",
    table: line.Table = .{ .dirs = &.{}, .files = &.{}, .rows = &.{} },
    made: []?*model.SrcFile = &.{},

    pub fn init(arena: Allocator, comp_dir: []const u8, table: line.Table) Allocator.Error!UnitFiles {
        const made = try arena.alloc(?*model.SrcFile, table.files.len);
        @memset(made, null);
        return .{ .comp_dir = comp_dir, .table = table, .made = made };
    }

    /// The source file of the unit's file `index`, null past its last or
    /// for one without a name.
    pub fn at(u: *UnitFiles, arena: Allocator, fs: *Files, index: u64) Allocator.Error!?*model.SrcFile {
        if (index >= u.made.len) return null;
        const i: usize = @intCast(index);
        if (u.made[i]) |f| return f;
        const entry = u.table.files[i];
        if (entry.name.len == 0) return null;
        const dir = if (entry.dir < u.table.dirs.len) u.table.dirs[@intCast(entry.dir)] else "";
        const f = try fs.get(arena, try join(arena, &.{ u.comp_dir, dir, entry.name }), entry);
        u.made[i] = f;
        return f;
    }
};

/// The parts of a path from the last absolute one on, sanitized as the
/// other converter's paths are.
pub fn join(arena: Allocator, parts: []const []const u8) Allocator.Error![]const u8 {
    var first: usize = 0;
    for (parts, 0..) |p, i| {
        if (local.pathStyle(p) != .relative) first = i;
    }
    return paths.sanitize(arena, try std.mem.join(arena, "/", parts[first..]));
}
