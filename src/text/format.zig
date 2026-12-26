//! How a text file is written: its encoding, told by its byte order mark,
//! and its line endings. A buffer holds UTF-8 with the file's own line
//! endings, so that a file read and written again keeps its bytes.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Encoding = enum {
    utf8,
    /// UTF-8 after a byte order mark.
    utf8_bom,
    utf16le,
    utf16be,

    /// Its byte order mark.
    pub fn mark(self: Encoding) []const u8 {
        return switch (self) {
            .utf8 => "",
            .utf8_bom => "\xef\xbb\xbf",
            .utf16le => "\xff\xfe",
            .utf16be => "\xfe\xff",
        };
    }
};

pub const LineEnding = enum {
    lf,
    crlf,

    pub fn bytes(self: LineEnding) []const u8 {
        return switch (self) {
            .lf => "\n",
            .crlf => "\r\n",
        };
    }
};

pub const Format = struct {
    encoding: Encoding = .utf8,
    /// What a new line is written as: the ending most of the file's lines
    /// have, `lf` when there are none.
    line_ending: LineEnding = .lf,
};

/// The encoding `bytes` start with the mark of; UTF-8 without one.
pub fn encodingOf(bytes: []const u8) Encoding {
    for ([_]Encoding{ .utf8_bom, .utf16le, .utf16be }) |e| {
        if (std.mem.startsWith(u8, bytes, e.mark())) return e;
    }
    return .utf8;
}

/// The ending most of the lines of `text` have.
pub fn lineEndingOf(text: []const u8) LineEnding {
    var crlf: u64 = 0;
    var lf: u64 = 0;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, text, i, '\n')) |at| : (i = at + 1) {
        if (at > 0 and text[at - 1] == '\r') crlf += 1 else lf += 1;
    }
    return if (crlf > lf) .crlf else .lf;
}

pub const DecodeError = Allocator.Error || error{InvalidUtf16};

/// The UTF-8 text of a file's UTF-16 `bytes` after their mark, in `gpa`.
/// An odd last byte is an error, as is a surrogate without its pair.
pub fn decodeUtf16(gpa: Allocator, bytes: []const u8, big_endian: bool) DecodeError![]u8 {
    if (bytes.len % 2 != 0) return error.InvalidUtf16;
    const units = try gpa.alloc(u16, bytes.len / 2);
    defer gpa.free(units);
    for (units, 0..) |*u, i| {
        const pair = bytes[i * 2 ..][0..2].*;
        u.* = if (big_endian) std.mem.readInt(u16, &pair, .big) else std.mem.readInt(u16, &pair, .little);
    }
    return std.unicode.utf16LeToUtf8Alloc(gpa, units) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidUtf16,
    };
}

/// The length of the start of `bytes` that holds whole UTF-8 sequences: a
/// sequence cut at the end is left out, up to three bytes of it.
pub fn wholeSequences(bytes: []const u8) usize {
    var back: usize = 0;
    while (back < @min(bytes.len, 3)) : (back += 1) {
        const b = bytes[bytes.len - 1 - back];
        if (b & 0xc0 != 0x80) {
            // a lead byte: is its sequence whole?
            const need = std.unicode.utf8ByteSequenceLength(b) catch return bytes.len;
            return if (need > back + 1) bytes.len - 1 - back else bytes.len;
        }
    }
    return bytes.len;
}

pub const WriteError = std.Io.Writer.Error || error{InvalidUtf8};

/// Writes UTF-8 `text`, a part of a file, in `encoding` (without its
/// mark) to `w`; `text` holds whole sequences.
pub fn encodePart(w: *std.Io.Writer, encoding: Encoding, text: []const u8) WriteError!void {
    switch (encoding) {
        .utf8, .utf8_bom => try w.writeAll(text),
        .utf16le, .utf16be => {
            var it = (std.unicode.Utf8View.init(text) catch return error.InvalidUtf8).iterator();
            while (it.nextCodepoint()) |c| {
                var units: [2]u16 = undefined;
                const n: usize = if (c < 0x10000) one: {
                    units[0] = @intCast(c);
                    break :one 1;
                } else two: {
                    const v = c - 0x10000;
                    units[0] = @intCast(0xd800 + (v >> 10));
                    units[1] = @intCast(0xdc00 + (v & 0x3ff));
                    break :two 2;
                };
                for (units[0..n]) |u| {
                    var b: [2]u8 = undefined;
                    std.mem.writeInt(u16, &b, u, if (encoding == .utf16be) .big else .little);
                    try w.writeAll(&b);
                }
            }
        },
    }
}

/// `text` with each line break (`\r\n`, `\n` or `\r`) made `ending`, in `gpa`.
pub fn withLineEndings(gpa: Allocator, text: []const u8, ending: LineEnding) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, text.len);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == '\r' or c == '\n') {
            if (c == '\r' and i + 1 < text.len and text[i + 1] == '\n') i += 1;
            try out.appendSlice(gpa, ending.bytes());
        } else {
            try out.append(gpa, c);
        }
    }
    return out.toOwnedSlice(gpa);
}
