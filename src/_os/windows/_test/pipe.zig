const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const pipe = rstd.windows.pipe;

const testing = std.testing;
const gpa = testing.allocator;

fn uniqueName(buf: []u8) ![]const u8 {
    var bytes: [8]u8 = undefined;
    testing.io.random(&bytes);
    return std.fmt.bufPrint(buf, "rstd-pipe-test-{x}", .{std.mem.readInt(u64, &bytes, .little)});
}

const Accepted = struct {
    conn: ?pipe.Connection = null,
    err: ?pipe.Error = null,

    fn run(self: *Accepted, server: *pipe.Server) void {
        self.conn = server.accept() catch |err| {
            self.err = err;
            return;
        };
    }
};

test "pipe: a client connects, bytes go both ways, the name cannot be taken again" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var name_buf: [64]u8 = undefined;
    const name = try uniqueName(&name_buf);
    const server = try pipe.Server.create(gpa, name);
    defer server.destroy(gpa);
    // a second pipe of the name is refused
    try testing.expectError(error.CannotCreate, pipe.Server.create(gpa, name));

    var accepted: Accepted = .{};
    const thread = try std.Thread.spawn(.{}, Accepted.run, .{ &accepted, server });
    const client = try pipe.connect(gpa, name);
    defer client.close();
    thread.join();
    try testing.expect(accepted.err == null);
    const conn = accepted.conn orelse return error.TestUnexpectedResult;
    defer conn.close();

    try client.writeAll("hello\n");
    var buf: [64]u8 = undefined;
    var got: usize = 0;
    while (got < 6) got += try conn.read(buf[got..]);
    try testing.expectEqualStrings("hello\n", buf[0..got]);
    try conn.writeAll("back");
    got = 0;
    while (got < 4) got += try client.read(buf[got..]);
    try testing.expectEqualStrings("back", buf[0..got]);

    const me = std.os.windows.GetCurrentProcessId();
    try testing.expectEqual(@as(?u32, me), conn.peerProcessId(true));
    try testing.expectEqual(@as(?u32, me), client.peerProcessId(false));
}

test "pipe: a read waiting is canceled, stop ends a waiting accept, a name not open is not found" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var name_buf: [64]u8 = undefined;
    const name = try uniqueName(&name_buf);
    try testing.expectError(error.NotFound, pipe.connect(gpa, name));
    const server = try pipe.Server.create(gpa, name);
    defer server.destroy(gpa);

    var accepted: Accepted = .{};
    var thread = try std.Thread.spawn(.{}, Accepted.run, .{ &accepted, server });
    const client = try pipe.connect(gpa, name);
    defer client.close();
    thread.join();
    const conn = accepted.conn orelse return error.TestUnexpectedResult;
    defer conn.close();

    const Reader = struct {
        result: ?pipe.Error = null,
        fn run(self: *@This(), c: pipe.Connection) void {
            var buf: [16]u8 = undefined;
            _ = c.read(&buf) catch |err| {
                self.result = err;
            };
        }
    };
    var reader: Reader = .{};
    const rt = try std.Thread.spawn(.{}, Reader.run, .{ &reader, conn });
    try testing.io.sleep(.fromMilliseconds(100), .awake);
    conn.cancel();
    rt.join();
    try testing.expectEqual(@as(?pipe.Error, error.Closed), reader.result);

    // the next client is waited for until stopped
    accepted = .{};
    thread = try std.Thread.spawn(.{}, Accepted.run, .{ &accepted, server });
    try testing.io.sleep(.fromMilliseconds(100), .awake);
    server.stop();
    thread.join();
    try testing.expect(accepted.conn == null and accepted.err == null);
}

test "pipe: a client gone before it was accepted is passed over for the next" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var name_buf: [64]u8 = undefined;
    const name = try uniqueName(&name_buf);
    const server = try pipe.Server.create(gpa, name);
    defer server.destroy(gpa);
    (try pipe.connect(gpa, name)).close();

    var accepted: Accepted = .{};
    const thread = try std.Thread.spawn(.{}, Accepted.run, .{ &accepted, server });
    const client = try pipe.connect(gpa, name);
    defer client.close();
    thread.join();
    const conn = accepted.conn orelse return error.TestUnexpectedResult;
    defer conn.close();
    try client.writeAll("x");
    var buf: [4]u8 = undefined;
    try testing.expectEqual(@as(usize, 1), try conn.read(&buf));
}
