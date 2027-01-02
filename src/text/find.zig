//! Finding text in a buffer, forward or backward, with ASCII letters'
//! case ignored or not, a window of the text at a time.

const std = @import("std");
const rstd = @import("rstd");
const Buffer = rstd.text.Buffer;
const Range = rstd.text.Range;

const Allocator = std.mem.Allocator;

pub const Options = struct {
    match_case: bool = false,
};

/// The bytes read at a time, besides the needle's length.
const window = 1 << 16;

fn findIn(hay: []const u8, start: usize, needle: []const u8, opts: Options) ?usize {
    return if (opts.match_case) std.mem.findPos(u8, hay, start, needle) else std.ascii.findIgnoreCasePos(hay, start, needle);
}

/// The first match of `needle` that starts in `within`; null for none or
/// an empty needle.
pub fn forward(buf: *const Buffer, gpa: Allocator, needle: []const u8, within: Range, opts: Options) Allocator.Error!?Range {
    if (needle.len == 0) return null;
    const end = @min(within.max, buf.len());
    const scratch = try gpa.alloc(u8, window + needle.len);
    defer gpa.free(scratch);
    var at = within.min;
    while (at < end) : (at += window) {
        const n = buf.read(at, scratch[0..@intCast(@min(window + needle.len - 1, buf.len() - at))]);
        if (findIn(scratch[0..n], 0, needle, opts)) |i| {
            if (at + i < end) return .{ .min = at + i, .max = at + i + needle.len };
            return null;
        }
    }
    return null;
}

/// The last match of `needle` that starts in `within`; null for none or
/// an empty needle.
pub fn backward(buf: *const Buffer, gpa: Allocator, needle: []const u8, within: Range, opts: Options) Allocator.Error!?Range {
    if (needle.len == 0) return null;
    const end = @min(within.max, buf.len());
    const scratch = try gpa.alloc(u8, window + needle.len);
    defer gpa.free(scratch);
    var hi = end;
    while (hi > within.min) {
        const lo = if (hi - within.min > window) hi - window else within.min;
        const n = buf.read(lo, scratch[0..@intCast(@min(hi - lo + needle.len - 1, buf.len() - lo))]);
        var last: ?usize = null;
        var i: usize = 0;
        while (findIn(scratch[0..n], i, needle, opts)) |m| : (i = m + 1) {
            if (lo + m >= hi) break;
            last = m;
        }
        if (last) |m| return .{ .min = lo + m, .max = lo + m + needle.len };
        hi = lo;
    }
    return null;
}

/// The next match after `from`, going round from the start when there is
/// none before the end; backward, the one before `from`, going round from
/// the end (`rd_code_view_build`'s find, as the RAD Debugger does it).
pub fn wrapped(buf: *const Buffer, gpa: Allocator, needle: []const u8, from: u64, go_backward: bool, opts: Options) Allocator.Error!?Range {
    const n = buf.len();
    if (go_backward) {
        return try backward(buf, gpa, needle, .{ .max = from }, opts) orelse
            try backward(buf, gpa, needle, .{ .min = from, .max = n }, opts);
    }
    return try forward(buf, gpa, needle, .{ .min = from, .max = n }, opts) orelse
        try forward(buf, gpa, needle, .{ .max = from }, opts);
}
