//! Fetches files from the web with `std.http`, on every system, giving up on
//! a server that goes silent.
const std = @import("std");
const rstd = @import("rstd");
const connect = rstd.windows.connect;

const poll_interval: std.Io.Duration = .fromMilliseconds(100);
const chunk_size = 1 << 16;

pub const Limits = struct {
    /// A larger file is an error.
    bytes: usize,
    /// Gives up on a server that sends nothing for this long.
    idle_timeout: std.Io.Duration,
    /// Sent to the server as `User-Agent`.
    user_agent: []const u8 = "rstd",
};

/// Fetches `address`; the caller frees the result. `received` counts the
/// bytes as they arrive.
pub fn get(gpa: std.mem.Allocator, io: std.Io, address: []const u8, limits: Limits, received: *std.atomic.Value(usize)) ![]u8 {
    return getWith(gpa, io, address, &.{}, limits, received);
}

/// The same, with more headers for the server.
pub fn getWith(gpa: std.mem.Allocator, io: std.Io, address: []const u8, headers: []const std.http.Header, limits: Limits, received: *std.atomic.Value(usize)) ![]u8 {
    received.store(0, .monotonic);
    var attempt: Attempt = .{ .gpa = gpa, .io = io, .address = address, .headers = headers, .max_bytes = limits.bytes, .user_agent = limits.user_agent, .received = received };
    var work = try io.concurrent(Attempt.run, .{&attempt});
    errdefer if (attempt.result) |bytes| gpa.free(bytes) else |_| {};
    defer work.cancel(io);
    var last_count: usize = 0;
    var last_progress = std.Io.Clock.awake.now(io);
    while (!attempt.finished.load(.acquire)) {
        try io.sleep(poll_interval, .awake);
        const count = received.load(.monotonic);
        const now = std.Io.Clock.awake.now(io);
        if (count != last_count) {
            last_count = count;
            last_progress = now;
        } else if (last_progress.durationTo(now).toNanoseconds() > limits.idle_timeout.toNanoseconds()) return error.NoAnswer;
    }
    return attempt.result;
}

/// Runs alongside the task that watches it.
const Attempt = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    address: []const u8,
    headers: []const std.http.Header,
    max_bytes: usize,
    user_agent: []const u8,
    received: *std.atomic.Value(usize),
    finished: std.atomic.Value(bool) = .init(false),
    result: anyerror![]u8 = error.NoAnswer,

    fn run(attempt: *Attempt) void {
        attempt.result = attempt.fetch();
        attempt.finished.store(true, .release);
    }

    fn fetch(attempt: *Attempt) ![]u8 {
        var table: std.Io.VTable = undefined;
        var client: std.http.Client = .{ .allocator = attempt.gpa, .io = connect.withConnectErrors(attempt.io, &table) };
        defer client.deinit();
        // As stored: a packed file stays packed.
        var request = try client.request(.GET, try .parse(attempt.address), .{ .extra_headers = attempt.headers, .headers = .{ .accept_encoding = .{ .override = "identity" }, .user_agent = .{ .override = attempt.user_agent } } });
        defer request.deinit();
        try request.sendBodiless();
        var redirects: [8 * 1024]u8 = undefined;
        var response = try request.receiveHead(&redirects);
        if (response.head.status != .ok) return error.NotFound;
        var buffer: [4096]u8 = undefined;
        const reader = response.reader(&buffer);
        var bytes: std.Io.Writer.Allocating = .init(attempt.gpa);
        defer bytes.deinit();
        while (true) {
            const count = reader.stream(&bytes.writer, .limited(chunk_size)) catch |err| switch (err) {
                error.EndOfStream => break,
                else => |other| return other,
            };
            if (attempt.received.fetchAdd(count, .monotonic) + count > attempt.max_bytes) return error.StreamTooLong;
        }
        return bytes.toOwnedSlice();
    }
};
