//! The physical memory of a kernel dump: which pages of the machine are in
//! the file, and where. What runs past the end of the file is left out.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const runs = @import("../minidump/runs.zig");

const Allocator = std.mem.Allocator;
const Memory = runs.Memory;
const page_size = format.page_size;

/// The most a page's number may be: a physical address has 52 bits.
const max_page = 1 << 40;

pub const Error = error{
    /// What follows the header is not what the dump's kind has there.
    BadPageList,
} || Allocator.Error;

/// The runs of physical memory of a dump of `kind`, by address.
pub fn read(arena: Allocator, data: []const u8, header: *const format.Header, kind: enum { runs, bitmap, ranges }) Error![]const Memory {
    var out: std.ArrayList(Memory) = .empty;
    switch (kind) {
        .runs => try readRuns(arena, &out, data, &header.physical_memory),
        .bitmap => try readBitmap(arena, &out, data),
        .ranges => try readRanges(arena, &out, data),
    }
    return runs.separate(out.items);
}

fn addPages(arena: Allocator, out: *std.ArrayList(Memory), data: []const u8, page: u64, count: u64, foff: u64) Allocator.Error!void {
    if (page >= max_page) return;
    try runs.add(arena, out, data, page * page_size, @min(count, max_page - page) * page_size, foff);
}

/// The pages of the header's runs, one after the other.
fn readRuns(arena: Allocator, out: *std.ArrayList(Memory), data: []const u8, d: *const format.Descriptor) Error!void {
    if (d.run_count == 0 or d.run_count > format.max_runs) return error.BadPageList;
    var foff: u64 = @sizeOf(format.Header);
    for (d.runs[0..d.run_count]) |r| {
        try addPages(arena, out, data, r.base_page, r.page_count, foff);
        foff +|= r.page_count *| page_size;
    }
}

fn readBitmap(arena: Allocator, out: *std.ArrayList(Memory), data: []const u8) Error!void {
    const b = bytes.readAt(format.Bitmap, data, @sizeOf(format.Header)) orelse return error.BadPageList;
    for (format.bitmap_signatures) |s| {
        if (std.mem.eql(u8, &b.signature, s)) break;
    } else return error.BadPageList;
    const at = @sizeOf(format.Header) + @sizeOf(format.Bitmap);
    if (!std.mem.eql(u8, &b.valid_dump, format.valid32) or b.first_page < at or b.first_page > data.len) return error.BadPageList;
    const bits = data[at..@intCast(b.first_page)];
    const count = @min(b.pages, bits.len * 8);
    var foff = b.first_page;
    var page: u64 = 0;
    while (page < count and foff < data.len) {
        const from = nextBit(bits, page, count, true);
        if (from == count) break;
        page = nextBit(bits, from, count, false);
        try addPages(arena, out, data, from, page - from, foff);
        foff += (page - from) * page_size;
    }
}

/// The first bit from `at` on that is `set`, or `count`.
fn nextBit(bits: []const u8, at: u64, count: u64, set: bool) u64 {
    var i = at;
    const skip: u8 = if (set) 0 else 0xff;
    while (i < count) {
        const byte = bits[@intCast(i / 8)] ^ skip;
        const rest = byte >> @intCast(i % 8);
        if (rest != 0) return @min(count, i + @ctz(rest));
        i = (i / 8 + 1) * 8;
    }
    return count;
}

fn readRanges(arena: Allocator, out: *std.ArrayList(Memory), data: []const u8) Error!void {
    const r = bytes.readAt(format.Ranges, data, @sizeOf(format.Header)) orelse return error.BadPageList;
    const at = @sizeOf(format.Header) + @sizeOf(format.Ranges);
    if (!std.mem.eql(u8, &r.signature, format.ranges_signature) or !std.mem.eql(u8, &r.valid_dump, format.valid32) or
        r.first_page < at or r.first_page > data.len) return error.BadPageList;
    var foff = r.first_page;
    var off: u64 = at;
    // a range at page 0 ends the list: what is left of its room is zero
    while (off + @sizeOf(format.Run) <= r.first_page and foff < data.len) : (off += @sizeOf(format.Run)) {
        const run = bytes.readAt(format.Run, data, off) orelse break;
        if (run.base_page == 0) break;
        try addPages(arena, out, data, run.base_page, run.page_count, foff);
        foff +|= run.page_count *| page_size;
    }
}
