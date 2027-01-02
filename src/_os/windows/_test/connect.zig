//! Tests of `../connect.zig`.

const std = @import("std");
const sysinfo = @import("builtin");
const rstd = @import("rstd");
const connect = rstd.windows.connect;

const testing = std.testing;
const net = std.Io.net;

test "connect: a server on this computer, one that is not there, and no network" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    var table: std.Io.VTable = undefined;
    const io = connect.withConnectErrors(testing.io, &table);
    const here: net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try here.listen(io, .{});
    const stream = try server.socket.address.connect(io, .{ .mode = .stream });
    stream.close(io);
    const gone = server.socket.address;
    server.deinit(io);
    try testing.expectError(error.ConnectionRefused, gone.connect(io, .{ .mode = .stream }));

    try testing.expectError(error.NetworkUnreachable, connect.check(.NETWORK_UNREACHABLE));
    try testing.expectError(error.HostUnreachable, connect.check(.HOST_UNREACHABLE));
    try testing.expectError(error.Timeout, connect.check(.IO_TIMEOUT));
    try connect.check(.SUCCESS);
}
