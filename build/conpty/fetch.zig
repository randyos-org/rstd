//! `fetch <url> <sha256> <folder>`: downloads the zip archive at `url`,
//! checks its SHA-256 and unpacks it into `folder`. For a package that Zig's
//! own fetch does not take: it tells an archive by its content type or file
//! ending, and nuget.org and GitHub serve a `.nupkg` as
//! `application/octet-stream`.

const std = @import("std");

const Sha256 = std.crypto.hash.sha2.Sha256;

/// An IPv6 address tried where there is no route prints no stack trace.
pub const std_options: std.Options = .{ .unexpected_error_tracing = false };

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4) {
        std.debug.print("usage: fetch <url> <sha256> <folder>\n", .{});
        return error.WrongArgumentCount;
    }

    var client: std.http.Client = .{ .allocator = init.gpa, .io = io };
    defer client.deinit();
    try client.initDefaultProxies(arena, init.environ_map);
    var body: std.Io.Writer.Allocating = .init(arena);
    const result = try client.fetch(.{ .location = .{ .url = args[1] }, .response_writer = &body.writer });
    if (result.status != .ok) {
        std.debug.print("{s}: HTTP status {d}\n", .{ args[1], @backingInt(result.status) });
        return error.NotDownloaded;
    }

    var hash: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(body.written(), &hash, .{});
    const hex = std.fmt.bytesToHex(hash, .lower);
    if (!std.mem.eql(u8, &hex, args[2])) {
        std.debug.print("{s}: SHA-256 {s}, expected {s}\n", .{ args[1], hex, args[2] });
        return error.WrongHash;
    }

    var folder = try std.Io.Dir.cwd().createDirPathOpen(io, args[3], .{});
    defer folder.close(io);
    const name = "package.zip";
    try folder.writeFile(io, .{ .sub_path = name, .data = body.written() });
    {
        const file = try folder.openFile(io, name, .{});
        defer file.close(io);
        var buf: [4096]u8 = undefined;
        var reader = file.reader(io, &buf);
        try std.zip.extract(folder, &reader, .{});
    }
    try folder.deleteFile(io, name);
}
