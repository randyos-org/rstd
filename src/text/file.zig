//! A buffer from a file's bytes, and a buffer written as a file, in the
//! file's encoding and with its byte order mark.

const std = @import("std");
const rstd = @import("rstd");
const format = rstd.text.format;
const Buffer = rstd.text.Buffer;

const Allocator = std.mem.Allocator;

/// A buffer of the file `bytes`, an allocation of `gpa` it takes (and
/// frees, if it fails): UTF-8 is kept as it is, after its mark; UTF-16 is
/// decoded. The format is the file's.
pub fn initFile(gpa: Allocator, bytes: []u8) format.DecodeError!Buffer {
    const encoding = format.encodingOf(bytes);
    const body = bytes[encoding.mark().len..];
    var b = switch (encoding) {
        .utf8, .utf8_bom => Buffer.initOwned(gpa, bytes, body) catch |err| {
            gpa.free(bytes);
            return err;
        },
        .utf16le, .utf16be => utf16: {
            defer gpa.free(bytes);
            const text = try format.decodeUtf16(gpa, body, encoding == .utf16be);
            errdefer gpa.free(text);
            break :utf16 try Buffer.initOwned(gpa, text, text);
        },
    };
    b.format = .{ .encoding = encoding, .line_ending = format.lineEndingOf(b.original) };
    return b;
}

/// Writes the text as a file in the buffer's format to `w`. Text that is
/// not UTF-8 is an error in a UTF-16 file, and may leave part of it
/// written.
pub fn write(self: *const Buffer, w: *std.Io.Writer) format.WriteError!void {
    const encoding = self.format.encoding;
    try w.writeAll(encoding.mark());
    // a sequence cut between two pieces is carried to the next
    var carry: [8]u8 = undefined;
    var carry_len: usize = 0;
    var at: u64 = 0;
    while (true) {
        const chunk = self.chunkAt(at);
        if (chunk.len == 0) break;
        at += chunk.len;
        var rest = chunk;
        if (carry_len != 0) {
            while (carry_len < carry.len and rest.len != 0) {
                carry[carry_len] = rest[0];
                carry_len += 1;
                rest = rest[1..];
                if (format.wholeSequences(carry[0..carry_len]) == carry_len) break;
            }
            const whole = format.wholeSequences(carry[0..carry_len]);
            if (whole == carry_len or carry_len == carry.len) {
                try format.encodePart(w, encoding, carry[0..carry_len]);
                carry_len = 0;
            }
        }
        const whole = format.wholeSequences(rest);
        try format.encodePart(w, encoding, rest[0..whole]);
        @memcpy(carry[carry_len..][0 .. rest.len - whole], rest[whole..]);
        carry_len += rest.len - whole;
    }
    try format.encodePart(w, encoding, carry[0..carry_len]);
}
