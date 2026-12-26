//! Ends a stream at once, from any thread, with what waits for it on others.

const std = @import("std");
const sysinfo = @import("builtin");

const Io = std.Io;
const windows = std.os.windows;

pub fn abort(io: Io, stream: Io.net.Stream) void {
    if (sysinfo.target.os.tag != .windows) return stream.shutdown(io, .both) catch {};
    // a shutdown there leaves a read that waits as it is until the other end
    // closes; an abortive one ends it
    const info: windows.AFD.PARTIAL_DISCONNECT_INFO = .{ .DisconnectMode = .{ .SEND = true, .RECEIVE = true, .ABORTIVE = true }, .Timeout = -1 };
    _ = io.operate(.{ .device_io_control = .{
        .file = .{ .handle = stream.socket.handle, .flags = .{ .nonblocking = false } },
        .code = windows.IOCTL.AFD.PARTIAL_DISCONNECT,
        .in = @ptrCast(&info),
    } }) catch {};
}
