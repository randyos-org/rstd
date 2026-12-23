//! `iconfont LIST SOURCES OUTDIR DEPFILE`: the fonts of the ZON list LIST
//! (`rgl.font.iconfont.List`) made from files under the folder SOURCES,
//! each written to OUTDIR as `<file>.ttf` and `<file>.license.txt`, and the
//! files read listed in DEPFILE for the build (rstd N324).

const std = @import("std");
const rstd = @import("rstd");
const iconfont = rstd.rgl.font.iconfont;

const Io = std.Io;

const Files = struct {
    io: Io,
    dir: Io.Dir,
    root: []const u8,
    read_paths: std.ArrayList([]const u8) = .empty,

    fn read(ctx: *anyopaque, arena: std.mem.Allocator, path: []const u8) iconfont.LoadError![]const u8 {
        const self: *Files = @ptrCast(@alignCast(ctx));
        try self.read_paths.append(arena, try arena.print("{s}/{s}", .{ self.root, path }));
        return self.dir.readFileAlloc(self.io, path, arena, .limited(1 << 28)) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.SourceNotFound,
        };
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 5) {
        std.debug.print("usage: iconfont LIST SOURCES OUTDIR DEPFILE\n", .{});
        std.process.exit(2);
    }
    const cwd = Io.Dir.cwd();
    const text = try cwd.readFileAllocOptions(io, args[1], arena, .limited(1 << 24), .of(u8), 0);
    var zon_diag: std.zon.parse.Diagnostics = undefined;
    const list = iconfont.parse(init.gpa, arena, text, &zon_diag) catch |err| switch (err) {
        error.ListInvalid => {
            zon_diag.log(args[1]);
            std.process.exit(1);
        },
        else => return err,
    };
    var files: Files = .{ .io = io, .dir = try cwd.openDir(io, args[2], .{}), .root = args[2] };
    var diag: iconfont.Diagnostic = .{};
    const fonts = iconfont.make(arena, list, .{ .ctx = &files, .readFn = Files.read }, &diag) catch |err| {
        if (diag.svg.found.len != 0)
            std.debug.print("{s}: {t} ({s}: {s}, at byte {d})\n", .{ args[1], err, diag.subject, diag.svg.found, diag.svg.offset })
        else
            std.debug.print("{s}: {t} ({s})\n", .{ args[1], err, diag.subject });
        std.process.exit(1);
    };
    const out = try cwd.createDirPathOpen(io, args[3], .{});
    var dep: std.ArrayList(u8) = .empty;
    for (fonts) |f| {
        const ttf = try arena.print("{s}.ttf", .{f.file});
        try out.writeFile(io, .{ .sub_path = ttf, .data = f.ttf });
        try out.writeFile(io, .{ .sub_path = try arena.print("{s}.license.txt", .{f.file}), .data = f.license });
        if (dep.items.len == 0) {
            try depPath(arena, &dep, try arena.print("{s}/{s}", .{ args[3], ttf }));
            try dep.append(arena, ':');
        }
    }
    try dep.append(arena, ' ');
    try depPath(arena, &dep, args[1]);
    for (files.read_paths.items) |p| {
        try dep.appendSlice(arena, " \\\n  ");
        try depPath(arena, &dep, p);
    }
    try dep.append(arena, '\n');
    try cwd.writeFile(io, .{ .sub_path = args[4], .data = dep.items });
}

/// A path for a make rule: forward slashes, spaces escaped.
fn depPath(arena: std.mem.Allocator, out: *std.ArrayList(u8), path: []const u8) !void {
    for (path) |c| switch (c) {
        '\\' => try out.append(arena, '/'),
        ' ', '#' => try out.appendSlice(arena, &.{ '\\', c }),
        '$' => try out.appendSlice(arena, "$$"),
        else => try out.append(arena, c),
    };
}
