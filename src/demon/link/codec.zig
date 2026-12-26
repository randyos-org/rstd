//! The numbers, texts and handles of the link's messages, little-endian. A
//! reader checks each length against what is left, so that what comes from
//! the other end is an error at worst, and nothing is allocated by its word.

const std = @import("std");
const demon = @import("../__root__.zig");

const Allocator = std.mem.Allocator;
const Handle = demon.Handle;

pub const Writer = struct {
    gpa: Allocator,
    list: std.ArrayList(u8) = .empty,

    pub fn deinit(w: *Writer) void {
        w.list.deinit(w.gpa);
    }

    pub fn int(w: *Writer, comptime T: type, v: T) Allocator.Error!void {
        var buf: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &buf, v, .little);
        try w.list.appendSlice(w.gpa, &buf);
    }

    pub fn flag(w: *Writer, v: bool) Allocator.Error!void {
        try w.int(u8, @intFromBool(v));
    }

    pub fn raw(w: *Writer, bytes: []const u8) Allocator.Error!void {
        try w.list.appendSlice(w.gpa, bytes);
    }

    pub fn text(w: *Writer, s: []const u8) Allocator.Error!void {
        try w.int(u32, @intCast(s.len));
        try w.raw(s);
    }

    pub fn handle(w: *Writer, h: Handle) Allocator.Error!void {
        try w.int(u32, h.index);
        try w.int(u32, h.gen);
    }
};

pub const Error = error{
    /// Not a message this protocol has.
    BadMessage,
};

/// What it gives is within `bytes`.
pub const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    pub fn left(r: *const Reader) usize {
        return r.bytes.len - r.at;
    }

    pub fn raw(r: *Reader, len: usize) Error![]const u8 {
        if (len > r.left()) return error.BadMessage;
        defer r.at += len;
        return r.bytes[r.at..][0..len];
    }

    pub fn int(r: *Reader, comptime T: type) Error!T {
        const b = try r.raw(@sizeOf(T));
        return std.mem.readInt(T, b[0..@sizeOf(T)], .little);
    }

    pub fn flag(r: *Reader) Error!bool {
        return switch (try r.int(u8)) {
            0 => false,
            1 => true,
            else => error.BadMessage,
        };
    }

    /// A tag of an enum of a byte.
    pub fn tag(r: *Reader, comptime E: type) Error!E {
        return std.enums.fromInt(E, try r.int(u8)) orelse error.BadMessage;
    }

    pub fn text(r: *Reader) Error![]const u8 {
        return r.raw(try r.int(u32));
    }

    pub fn handle(r: *Reader) Error!Handle {
        return .{ .index = try r.int(u32), .gen = try r.int(u32) };
    }

    /// The count of a list whose items have at least `least` bytes each.
    pub fn count(r: *Reader, least: usize) Error!usize {
        const n = try r.int(u32);
        if (n > r.left() / least) return error.BadMessage;
        return n;
    }

    /// Nothing is to be left of a message.
    pub fn end(r: *const Reader) Error!void {
        if (r.left() != 0) return error.BadMessage;
    }
};
