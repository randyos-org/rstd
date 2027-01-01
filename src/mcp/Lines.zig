//! MCP's stdio framing: a message a line, ended by a line feed, with no
//! line feed inside it (JSON escapes its own). Bytes go in as they are
//! read; whole messages come out.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Lines = @This();

/// The longest message kept; a longer line is dropped whole.
pub const max_line = 64 << 20;

pending: std.ArrayList(u8) = .empty,
/// Where the next message starts in `pending`.
start: usize = 0,
/// Set while a line too long is being skipped.
skipping: bool = false,

pub fn deinit(self: *Lines, gpa: Allocator) void {
    self.pending.deinit(gpa);
}

/// Keeps `bytes`, as read.
pub fn feed(self: *Lines, gpa: Allocator, bytes: []const u8) Allocator.Error!void {
    if (self.start != 0) {
        const rest = self.pending.items.len - self.start;
        std.mem.copyForwards(u8, self.pending.items[0..rest], self.pending.items[self.start..]);
        self.pending.shrinkRetainingCapacity(rest);
        self.start = 0;
    }
    try self.pending.appendSlice(gpa, bytes);
}

/// The next whole message, without its line end (a carriage return before
/// it too), valid until the next `feed`; empty lines are skipped.
pub fn next(self: *Lines) ?[]const u8 {
    while (true) {
        const rest = self.pending.items[self.start..];
        const end = std.mem.findScalar(u8, rest, '\n') orelse {
            if (rest.len > max_line) {
                self.skipping = true;
                self.start = self.pending.items.len;
            }
            return null;
        };
        self.start += end + 1;
        if (self.skipping) {
            self.skipping = false;
            continue;
        }
        const line = std.mem.trimEnd(u8, rest[0..end], "\r");
        if (line.len == 0 or line.len > max_line) continue;
        return line;
    }
}

/// `body` framed as a line, in `gpa`.
pub fn frame(gpa: Allocator, body: []const u8) Allocator.Error![]u8 {
    return std.mem.concat(gpa, u8, &.{ body, "\n" });
}

test {
    _ = @import("_test/Lines.zig");
}
