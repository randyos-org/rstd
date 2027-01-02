//! Connects to servers as `std` does, but on Windows reports an unreachable
//! or silent network as such. `std` treats every failure but a refusal as
//! unexpected, and a debug build prints a stack trace for each server
//! address; IPv6 addresses always fail so where there is no IPv6. Truly
//! unexpected failures are still reported as unexpected.
const std = @import("std");
const sysinfo = @import("builtin");

const windows = std.os.windows;
const net = std.Io.net;
const Threaded = std.Io.Threaded;

/// `io` with such connections; `table` must outlive their use.
pub fn withConnectErrors(io: std.Io, table: *std.Io.VTable) std.Io {
    table.* = io.vtable.*;
    if (sysinfo.target.os.tag == .windows) table.netConnectIp = connectIp;
    return .{ .userdata = io.userdata, .vtable = table };
}

fn connectIp(userdata: ?*anyopaque, address: *const net.IpAddress, options: net.IpAddress.ConnectOptions) net.IpAddress.ConnectError!net.Socket {
    const threaded: *Threaded = @ptrCast(@alignCast(userdata));
    const io = threaded.io();
    const any: net.IpAddress = switch (address.*) {
        .ip4 => .{ .ip4 = .unspecified(0) },
        .ip6 => .{ .ip6 = .unspecified(0) },
    };
    const socket = any.bind(io, .{ .mode = options.mode, .protocol = options.protocol }) catch |err| switch (err) {
        error.AddressInUse => return error.AddressUnavailable,
        else => |other| return other,
    };
    errdefer socket.close(io);
    const Request = extern struct { reserved: [3]usize = @splat(0), address: Threaded.PosixAddress };
    var request: Request = .{ .address = undefined };
    const size = @offsetOf(Request, "address") + Threaded.addressToPosix(address, &request.address);
    const done = try io.operate(.{ .device_io_control = .{
        .file = .{ .handle = socket.handle, .flags = .{ .nonblocking = true } },
        .code = windows.IOCTL.AFD.CONNECT,
        .in = @as([]const u8, @ptrCast(&request))[0..size],
    } });
    try check(done.device_io_control.u.Status);
    return socket;
}

pub fn check(status: windows.NTSTATUS) net.IpAddress.ConnectError!void {
    return switch (status) {
        .SUCCESS => {},
        .INSUFFICIENT_RESOURCES => error.SystemResources,
        .CONNECTION_REFUSED => error.ConnectionRefused,
        .CONNECTION_RESET, .CONNECTION_ABORTED => error.ConnectionResetByPeer,
        .NETWORK_UNREACHABLE => error.NetworkUnreachable,
        .HOST_UNREACHABLE, .PROTOCOL_UNREACHABLE, .PORT_UNREACHABLE => error.HostUnreachable,
        .IO_TIMEOUT => error.Timeout,
        else => windows.unexpectedStatus(status),
    };
}

test {
    _ = @import("_test/connect.zig");
}
