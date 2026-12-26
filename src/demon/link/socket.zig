//! A stream read and written where another thread may shut it down at any
//! time. On Windows the first read after that gets a status that `std.Io`
//! takes for one that cannot be and traces in a debug build; here it is the
//! stream's end, as when the other side closes it. Elsewhere it is
//! `std.Io.net.Stream`'s own reader and writer.

const std = @import("std");
const sysinfo = @import("builtin");

const Io = std.Io;
const Stream = Io.net.Stream;
const windows = std.os.windows;
const AFD = windows.AFD;

const on_windows = sysinfo.target.os.tag == .windows;

pub const Reader = if (on_windows) WindowsReader else Stream.Reader;
pub const Writer = if (on_windows) WindowsWriter else Stream.Writer;

/// `in` is the operation's own structure.
fn control(io: Io, stream: Stream, code: windows.CTL_CODE, in: []const u8) Io.Cancelable!windows.IO_STATUS_BLOCK {
    const result = try io.operate(.{ .device_io_control = .{
        .file = .{ .handle = stream.socket.handle, .flags = .{ .nonblocking = true } },
        .code = code,
        .in = in,
    } });
    return result.device_io_control;
}

fn length(n: usize) u32 {
    return @intCast(@min(n, std.math.maxInt(u32)));
}

const WindowsReader = struct {
    io: Io,
    stream: Stream,
    interface: Io.Reader,

    pub fn init(stream: Stream, io: Io, buffer: []u8) WindowsReader {
        return .{ .io = io, .stream = stream, .interface = .{ .vtable = &.{ .stream = streamTo, .readVec = readVec }, .buffer = buffer, .seek = 0, .end = 0 } };
    }

    fn streamTo(r: *Io.Reader, w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
        var data: [1][]u8 = .{limit.slice(try w.writableSliceGreedy(1))};
        const n = try readVec(r, &data);
        w.advance(n);
        return n;
    }

    fn readVec(r: *Io.Reader, data: [][]u8) Io.Reader.Error!usize {
        const self: *WindowsReader = @alignCast(@fieldParentPtr("interface", r));
        var slices: [4][]u8 = undefined;
        // one is left for the reader's own buffer
        const count, const size = try r.writableVector(&slices, data[0..@min(data.len, slices.len - 1)]);
        var bufs: [slices.len]AFD.WSABUF(.@"var") = undefined;
        for (bufs[0..count], slices[0..count]) |*b, s| b.* = .{ .len = length(s.len), .buf = s.ptr };
        const status = control(self.io, self.stream, windows.IOCTL.AFD.RECEIVE, @ptrCast(&AFD.RECV_INFO{
            .BufferArray = &bufs,
            .BufferCount = @intCast(count),
            .AfdFlags = .{ .NO_FAST_IO = true, .OVERLAPPED = true },
            .TdiFlags = .{ .NORMAL = true },
        })) catch return error.ReadFailed;
        switch (status.u.Status) {
            .SUCCESS => {},
            // shut down on this side
            .PIPE_DISCONNECTED, .LOCAL_DISCONNECT => return error.EndOfStream,
            else => return error.ReadFailed,
        }
        const n = status.Information;
        if (n == 0) return error.EndOfStream;
        if (n <= size) return n;
        r.end += n - size;
        return size;
    }
};

const WindowsWriter = struct {
    io: Io,
    stream: Stream,
    interface: Io.Writer,

    pub fn init(stream: Stream, io: Io, buffer: []u8) WindowsWriter {
        return .{ .io = io, .stream = stream, .interface = .{ .vtable = &.{ .drain = drain }, .buffer = buffer } };
    }

    fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const self: *WindowsWriter = @alignCast(@fieldParentPtr("interface", w));
        const first = if (w.end != 0) w.buffered() else for (data, 1..) |d, i| {
            if (d.len != 0 and (i != data.len or splat != 0)) break d;
        } else return 0;
        const buf: AFD.WSABUF(.@"const") = .{ .len = length(first.len), .buf = first.ptr };
        const status = control(self.io, self.stream, windows.IOCTL.AFD.SEND, @ptrCast(&AFD.SEND_INFO{
            .BufferArray = @ptrCast(&buf),
            .BufferCount = 1,
            .AfdFlags = .{ .NO_FAST_IO = true, .OVERLAPPED = true },
            .TdiFlags = .{},
        })) catch return error.WriteFailed;
        if (status.u.Status != .SUCCESS) return error.WriteFailed;
        return w.consume(status.Information);
    }
};
