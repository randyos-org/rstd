//! One screen made to follow another, as one in another process: all that is
//! done to a screen (`Screen.follow`) as bytes, which `apply` does to the
//! other, and a screen as it is written the same way (`snapshot`), for one
//! that comes later. Where the two are alike before, they are after.
//!
//! The bytes are operations one after another: the kind (1 byte), the length
//! of what follows (4, the lowest first), and that.

const std = @import("std");
const rstd = @import("rstd");
const ghostty = @import("ghostty.zig");
const host = rstd.vt.host;
const Screen = rstd.vt.Screen;

const Allocator = std.mem.Allocator;

pub const Op = union(enum) {
    /// Output, as `Screen.feed` reads it.
    text: []const u8,
    /// `host.set`, or, where not `lasting`, the mode's value now alone.
    mode: struct { mode: host.Mode, value: bool, lasting: bool },
    title: []const u8,
    size: struct { columns: u16, rows: u16 },
    /// `Screen.reset`.
    reset,
};

const Kind = enum(u8) { text = 1, mode = 2, title = 3, size = 4, reset = 5, _ };

const head = 5;

/// Told of what is done to a screen, by whoever does it.
pub const Follower = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque, op: Op) void,
};

/// Gathers operations as bytes, up to `limit`: past it, or without memory,
/// they are dropped and `lost` is set, and the other screen needs a
/// `snapshot`. Used with the lock of the screen it follows.
pub const Recorder = struct {
    gpa: Allocator,
    limit: usize = std.math.maxInt(usize),
    bytes: std.ArrayList(u8) = .empty,
    /// Where the last operation is, if it is a text, which another joins.
    text_at: ?usize = null,
    lost: bool = false,

    pub fn deinit(self: *Recorder) void {
        self.bytes.deinit(self.gpa);
    }

    pub fn follower(self: *Recorder) Follower {
        return .{ .ctx = self, .func = told };
    }

    fn told(ctx: *anyopaque, op: Op) void {
        const self: *Recorder = @ptrCast(@alignCast(ctx));
        self.add(op);
    }

    pub fn add(self: *Recorder, op: Op) void {
        if (self.lost) return;
        self.append(op) catch {
            self.bytes.clearRetainingCapacity();
            self.text_at = null;
            self.lost = true;
        };
    }

    fn append(self: *Recorder, op: Op) (Allocator.Error || error{Full})!void {
        switch (op) {
            .text => |t| return self.text(t),
            .mode => |m| try self.one(.mode, &.{ @truncate(m.mode.number), @truncate(m.mode.number >> 8), @intFromBool(m.mode.ansi), @intFromBool(m.value), @intFromBool(m.lasting) }),
            .title => |t| try self.one(.title, t),
            .size => |s| try self.one(.size, &.{ @truncate(s.columns), @truncate(s.columns >> 8), @truncate(s.rows), @truncate(s.rows >> 8) }),
            .reset => try self.one(.reset, ""),
        }
    }

    fn text(self: *Recorder, t: []const u8) (Allocator.Error || error{Full})!void {
        if (t.len == 0) return;
        if (self.text_at) |at| {
            try self.room(t.len);
            self.bytes.appendSliceAssumeCapacity(t);
            const len = self.bytes.items[at + 1 ..][0..4];
            std.mem.writeInt(u32, len, std.mem.readInt(u32, len, .little) + @as(u32, @intCast(t.len)), .little);
            return;
        }
        const at = self.bytes.items.len;
        try self.one(.text, t);
        self.text_at = at;
    }

    fn one(self: *Recorder, kind: Kind, payload: []const u8) (Allocator.Error || error{Full})!void {
        try self.room(head + payload.len);
        var h: [head]u8 = undefined;
        h[0] = @backingInt(kind);
        std.mem.writeInt(u32, h[1..], @intCast(payload.len), .little);
        self.bytes.appendSliceAssumeCapacity(&h);
        self.bytes.appendSliceAssumeCapacity(payload);
        self.text_at = null;
    }

    fn room(self: *Recorder, n: usize) (Allocator.Error || error{Full})!void {
        if (self.bytes.items.len + n > @min(self.limit, std.math.maxInt(u32))) return error.Full;
        try self.bytes.ensureUnusedCapacity(self.gpa, n);
    }

    /// Forgets all, `lost` too, keeping the memory.
    pub fn clear(self: *Recorder) void {
        self.bytes.clearRetainingCapacity();
        self.text_at = null;
        self.lost = false;
    }
};

pub const ApplyError = Allocator.Error || error{
    /// Not whole operations, or one that is not known.
    BadOperation,
};

/// Does the operations in `bytes` to `screen`. What the text asks is not
/// answered, as the screen that is followed does.
pub fn apply(screen: *Screen, bytes: []const u8) ApplyError!void {
    var rest = bytes;
    defer screen.effects.replies.clearRetainingCapacity();
    while (rest.len != 0) {
        if (rest.len < head) return error.BadOperation;
        const len = std.mem.readInt(u32, rest[1..head], .little);
        if (rest.len - head < len) return error.BadOperation;
        const p = rest[head..][0..len];
        switch (@as(Kind, @fromBackingInt(rest[0]))) {
            .text => {
                screen.feed(p);
                screen.effects.replies.clearRetainingCapacity();
            },
            .mode => {
                if (len < 5) return error.BadOperation;
                const mode: host.Mode = .{ .number = std.mem.readInt(u16, p[0..2], .little), .ansi = p[2] != 0 };
                if (p[4] != 0) host.set(screen, mode, p[3] != 0) else host.setNow(screen, mode, p[3] != 0);
            },
            .title => host.setTitle(screen, p),
            .size => {
                if (len < 4) return error.BadOperation;
                try screen.resize(std.mem.readInt(u16, p[0..2], .little), std.mem.readInt(u16, p[2..4], .little));
            },
            .reset => screen.reset(),
            _ => return error.BadOperation,
        }
        rest = rest[head + len ..];
    }
}

pub const snapshot = @import("snapshot.zig").write;
pub const remains = @import("snapshot.zig").remains;
pub const SnapshotError = @import("snapshot.zig").Error;

test {
    if (ghostty.available) _ = @import("_test/replay.zig");
}
