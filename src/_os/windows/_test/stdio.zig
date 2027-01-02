const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const pipe = rstd.windows.pipe;
const stdio = rstd.windows.stdio;

const testing = std.testing;
const gpa = testing.allocator;
const File = std.Io.File;

/// More than a pipe holds, so that writes wait for the reader.
const size = 1 << 20;

fn byteAt(i: usize) u8 {
    return @truncate(i *% 31 +% i / 256);
}

const Reader = struct {
    conn: pipe.Connection,
    got: usize = 0,
    right: bool = true,

    fn run(self: *Reader) void {
        var buf: [5000]u8 = undefined;
        while (self.got < size) {
            const n = self.conn.read(&buf) catch return;
            for (buf[0..n], self.got..) |c, i| self.right = self.right and c == byteAt(i);
            self.got += n;
        }
    }
};

const Accepted = struct {
    conn: ?pipe.Connection = null,

    fn run(self: *Accepted, server: *pipe.Server) void {
        self.conn = server.accept() catch null;
    }
};

test "stdio: an overlapped pipe is written, read and found closed" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const io = testing.io;
    var random: [8]u8 = undefined;
    io.random(&random);
    var name_buf: [64]u8 = undefined;
    const name = try std.fmt.bufPrint(&name_buf, "rstd-stdio-test-{x}", .{std.mem.readInt(u64, &random, .little)});
    const server = try pipe.Server.create(gpa, name);
    defer server.destroy(gpa);
    var accepted: Accepted = .{};
    const accepting = try std.Thread.spawn(.{}, Accepted.run, .{ &accepted, server });
    const client = try pipe.connect(gpa, name);
    defer client.close();
    accepting.join();
    const conn = accepted.conn orelse return error.TestUnexpectedResult;

    const given: File = .{ .handle = client.handle, .flags = .{ .nonblocking = false } };
    const file = stdio.asOpened(given);
    try testing.expect(file.flags.nonblocking);

    {
        defer conn.close();
        const bytes = try gpa.alloc(u8, size);
        defer gpa.free(bytes);
        for (bytes, 0..) |*b, i| b.* = byteAt(i);
        var reader: Reader = .{ .conn = conn };
        const reading = try std.Thread.spawn(.{}, Reader.run, .{&reader});
        var buf: [4096]u8 = undefined;
        var writer = file.writerStreaming(io, &buf);
        const written = writer.interface.writeAll(bytes);
        const flushed = writer.interface.flush();
        reading.join();
        try written;
        try flushed;
        try testing.expectEqual(size, reader.got);
        try testing.expect(reader.right);

        try conn.writeAll("back");
        var got: [16]u8 = undefined;
        try testing.expectEqual(4, try file.readStreaming(io, &.{&got}));
        try testing.expectEqualStrings("back", got[0..4]);
    }
    try testing.expectError(error.BrokenPipe, file.writeStreamingAll(io, "more"));
}

test "stdio: a file opened for synchronous use stays so" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var file = try tmp.dir.createFile(io, "out.txt", .{});
    defer file.close(io);
    try testing.expect(!stdio.asOpened(file).flags.nonblocking);
    try testing.expect(!stdio.isOverlapped(std.os.windows.INVALID_HANDLE_VALUE));
}
