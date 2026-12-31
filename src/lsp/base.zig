//! The Language Server Protocol's base protocol: each message is a header
//! part (`Content-Length: N`, and optionally `Content-Type`, each line
//! ended by `\r\n`), an empty line, and a body of N bytes. `frame` writes
//! one; `Reader` takes a stream's bytes as they come and gives each whole
//! body.

const std = @import("std");

const Allocator = std.mem.Allocator;

/// `body` with its header, in `gpa`.
pub fn frame(gpa: Allocator, body: []const u8) Allocator.Error![]u8 {
    return gpa.print("Content-Length: {d}\r\n\r\n{s}", .{ body.len, body });
}

pub const Reader = struct {
    buf: std.ArrayList(u8) = .empty,
    /// The bytes at the start of `buf` already given out.
    used: usize = 0,

    /// The largest body taken.
    pub const max_body = 256 << 20;

    pub const Error = error{
        /// A header part without `Content-Length`.
        MissingContentLength,
        /// A header line without a colon, or a length that is not a number.
        BadHeader,
        /// A length over `max_body`.
        MessageTooLarge,
    };

    pub fn deinit(self: *Reader, gpa: Allocator) void {
        self.buf.deinit(gpa);
    }

    /// Takes the next bytes of the stream.
    pub fn feed(self: *Reader, gpa: Allocator, bytes: []const u8) Allocator.Error!void {
        self.compact();
        try self.buf.appendSlice(gpa, bytes);
    }

    fn compact(self: *Reader) void {
        if (self.used == 0) return;
        const rest = self.buf.items[self.used..];
        std.mem.copyForwards(u8, self.buf.items[0..rest.len], rest);
        self.buf.shrinkRetainingCapacity(rest.len);
        self.used = 0;
    }

    /// The next whole body, valid until the next call to `feed` or
    /// `next`; null until one has come. After an error the stream cannot
    /// be read on.
    pub fn next(self: *Reader) Error!?[]const u8 {
        const data = self.buf.items[self.used..];
        const end = std.mem.find(u8, data, "\r\n\r\n") orelse return null;
        var length: ?usize = null;
        var lines = std.mem.splitSequence(u8, data[0..end], "\r\n");
        while (lines.next()) |line| {
            const colon = std.mem.findScalar(u8, line, ':') orelse return error.BadHeader;
            const name = std.mem.trim(u8, line[0..colon], " ");
            if (!std.ascii.eqlIgnoreCase(name, "Content-Length")) continue;
            // a number past `usize` is too large, as on any target it is past `max_body`
            length = std.fmt.parseInt(usize, std.mem.trim(u8, line[colon + 1 ..], " "), 10) catch |err| switch (err) {
                error.Overflow => return error.MessageTooLarge,
                error.InvalidCharacter => return error.BadHeader,
            };
        }
        const n = length orelse return error.MissingContentLength;
        if (n > max_body) return error.MessageTooLarge;
        const start = end + 4;
        if (data.len - start < n) return null;
        self.used += start + n;
        return data[start .. start + n];
    }
};

test {
    _ = @import("_test/base.zig");
}
