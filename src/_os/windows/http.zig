//! HTTP GET through WinHTTP: a resource's body written out as it comes,
//! no more than a limit, with progress and a way to stop. WinHTTP takes the
//! system's proxy settings and certificate store, and follows redirects,
//! never from `https` to `http` (its default policy).
const std = @import("std");
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const winhttp = win32.winhttp;
const wh = win32.networking.win_http;
const kernel32 = win32.kernel32;

/// Called as the body comes: the bytes so far, and the length the server
/// gave, if it gave one.
pub const Progress = struct {
    ctx: ?*anyopaque = null,
    func: *const fn (ctx: ?*anyopaque, received: u64, total: ?u64) void,
};

pub const Options = struct {
    /// The most bytes the body may have.
    limit: u64,
    /// Set from another thread to stop.
    cancel: ?*const std.atomic.Value(bool) = null,
    progress: ?Progress = null,
    user_agent: []const u8 = "rstd",
    /// The system's proxy settings, or none (a loopback server of a test).
    proxy: enum { system, none } = .system,
};

/// What went wrong, for a message.
pub const Diagnostic = struct {
    /// The response's status, when there was one.
    status: u32 = 0,
    /// The Windows error of the call that failed.
    win32_error: u32 = 0,
};

pub const Error = error{
    /// Not an `http://` or `https://` address WinHTTP can read.
    BadUrl,
    /// No connection, or the request or response failed.
    RequestFailed,
    /// The status was not 200.
    BadStatus,
    /// The body is longer than the limit.
    TooLarge,
    Canceled,
    WriteFailed,
} || Allocator.Error;

/// Writes the body of `url` to `out`.
pub fn get(gpa: Allocator, url: []const u8, out: *std.Io.Writer, options: Options, diag: ?*Diagnostic) Error!void {
    var d: Diagnostic = .{};
    defer if (diag) |p| {
        p.* = d;
    };
    const url16 = std.unicode.wtf8ToWtf16LeAllocZ(gpa, url) catch return error.BadUrl;
    defer gpa.free(url16);
    var parts = std.mem.zeroes(wh.URL_COMPONENTS);
    parts.dwStructSize = @sizeOf(wh.URL_COMPONENTS);
    // nonzero lengths ask for pointers into the address
    parts.dwHostNameLength = std.math.maxInt(u32);
    parts.dwUrlPathLength = std.math.maxInt(u32);
    parts.dwExtraInfoLength = std.math.maxInt(u32);
    if (winhttp.WinHttpCrackUrl(url16.ptr, @intCast(url16.len), 0, &parts) == 0) return fail(&d, error.BadUrl);
    const secure = switch (parts.nScheme) {
        .HTTPS => true,
        .HTTP => false,
        else => return error.BadUrl,
    };
    const host_ptr = parts.lpszHostName orelse return error.BadUrl;
    const host = try gpa.dupeSentinel(u16, host_ptr[0..parts.dwHostNameLength], 0);
    defer gpa.free(host);
    // the path with its query
    const path_len = parts.dwUrlPathLength + parts.dwExtraInfoLength;
    const path_ptr = parts.lpszUrlPath orelse return error.BadUrl;
    const path = if (path_len == 0) try gpa.dupeSentinel(u16, &.{'/'}, 0) else try gpa.dupeSentinel(u16, path_ptr[0..path_len], 0);
    defer gpa.free(path);
    const agent = std.unicode.wtf8ToWtf16LeAllocZ(gpa, options.user_agent) catch return error.BadUrl;
    defer gpa.free(agent);

    const session = winhttp.WinHttpOpen(agent.ptr, switch (options.proxy) {
        .system => .AUTOMATIC_PROXY,
        .none => .NO_PROXY,
    }, null, null, 0) orelse return fail(&d, error.RequestFailed);
    defer _ = winhttp.WinHttpCloseHandle(session);
    const connection = winhttp.WinHttpConnect(session, host.ptr, parts.nPort, 0) orelse return fail(&d, error.RequestFailed);
    defer _ = winhttp.WinHttpCloseHandle(connection);
    const verb = std.unicode.utf8ToUtf16LeStringLiteral("GET");
    const flags: wh.WINHTTP_OPEN_REQUEST_FLAGS = if (secure) wh.WINHTTP_FLAG_SECURE else .{};
    const request = winhttp.WinHttpOpenRequest(connection, verb, path.ptr, null, null, null, flags) orelse return fail(&d, error.RequestFailed);
    defer _ = winhttp.WinHttpCloseHandle(request);
    if (winhttp.WinHttpSendRequest(request, null, 0, null, 0, 0, 0) == 0) return fail(&d, error.RequestFailed);
    if (winhttp.WinHttpReceiveResponse(request, null) == 0) return fail(&d, error.RequestFailed);

    d.status = queryNumber(request, wh.WINHTTP_QUERY_STATUS_CODE) orelse return fail(&d, error.RequestFailed);
    if (d.status != 200) return error.BadStatus;
    const total: ?u64 = if (queryNumber(request, wh.WINHTTP_QUERY_CONTENT_LENGTH)) |t| t else null;
    if (total) |t| if (t > options.limit) return error.TooLarge;

    var buf: [64 * 1024]u8 = undefined;
    var received: u64 = 0;
    while (true) {
        if (options.cancel) |c| if (c.load(.acquire)) return error.Canceled;
        var available: u32 = 0;
        if (winhttp.WinHttpQueryDataAvailable(request, &available) == 0) return fail(&d, error.RequestFailed);
        if (available == 0) break;
        var read: u32 = 0;
        const want: u32 = @min(available, buf.len);
        if (winhttp.WinHttpReadData(request, &buf, want, &read) == 0) return fail(&d, error.RequestFailed);
        if (read == 0) break;
        received += read;
        if (received > options.limit) return error.TooLarge;
        out.writeAll(buf[0..read]) catch return error.WriteFailed;
        if (options.progress) |p| p.func(p.ctx, received, total);
    }
    // a body cut short of the length the server gave
    if (total) |t| if (received != t) return error.RequestFailed;
}

/// A header's value as a number; null when the response has none.
fn queryNumber(request: *anyopaque, info: u32) ?u32 {
    var value: u32 = 0;
    var size: u32 = @sizeOf(u32);
    if (winhttp.WinHttpQueryHeaders(request, info | wh.WINHTTP_QUERY_FLAG_NUMBER, null, &value, &size, null) == 0) return null;
    return value;
}

fn fail(d: *Diagnostic, err: Error) Error {
    d.win32_error = @backingInt(kernel32.GetLastError());
    return err;
}

test {
    _ = @import("_test/http.zig");
}
