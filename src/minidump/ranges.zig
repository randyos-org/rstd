//! Lists of ranges of memory, sorted and apart, for what a dump written has.

const std = @import("std");
const bytes = @import("../bytes.zig");
const Source = @import("Writer.zig").Source;

const Allocator = std.mem.Allocator;
const Range = bytes.Range;

/// All that reads of `source`, neighbors as one.
pub fn readable(a: Allocator, source: Source) Allocator.Error![]const Range {
    var out: std.ArrayList(Range) = .empty;
    var at: u64 = 0;
    while (source.nextReadable(source.ctx, at)) |r| {
        if (r.max <= at or r.len() == 0) break;
        const min = @max(r.min, at);
        if (out.items.len != 0 and out.items[out.items.len - 1].max == min) {
            out.items[out.items.len - 1].max = r.max;
        } else try out.append(a, .{ .min = min, .max = r.max });
        at = r.max;
    }
    return out.items;
}

/// The parts of `list` that are in `in`, sorted, none overlapping another;
/// sorts `list`.
pub fn within(a: Allocator, list: []Range, in: []const Range) Allocator.Error![]const Range {
    std.mem.sort(Range, list, {}, struct {
        fn lessThan(_: void, x: Range, y: Range) bool {
            return x.min < y.min;
        }
    }.lessThan);
    var out: std.ArrayList(Range) = .empty;
    var i: usize = 0;
    var done: u64 = 0;
    for (list) |r| {
        while (i < in.len and in[i].max <= r.min) i += 1;
        for (in[i..]) |x| {
            if (x.min >= r.max) break;
            const min = @max(r.min, x.min, done);
            const max = @min(r.max, x.max);
            if (min >= max) continue;
            if (out.items.len != 0 and out.items[out.items.len - 1].max == min) {
                out.items[out.items.len - 1].max = max;
            } else try out.append(a, .{ .min = min, .max = max });
            done = max;
        }
    }
    return out.items;
}

/// The one of `list`, sorted, that has the byte at `vaddr`.
pub fn containing(list: []const Range, vaddr: u64) ?Range {
    var min: usize = 0;
    var max = list.len;
    while (min < max) {
        const mid = min + (max - min) / 2;
        if (list[mid].max <= vaddr) min = mid + 1 else max = mid;
    }
    return if (min < list.len and list[min].contains(vaddr)) list[min] else null;
}

pub fn size(list: []const Range) u64 {
    var n: u64 = 0;
    for (list) |r| n += r.len();
    return n;
}
