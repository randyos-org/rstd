//! Address ranges: `.debug_ranges` up to DWARF 4 (its 2.17.3) and
//! `.debug_rnglists` since (DWARF 5, 2.17.3 and 7.25).

const std = @import("std");
const bytes = @import("../bytes.zig");
const cursor = @import("cursor.zig");
const form = @import("form.zig");
const File = @import("File.zig");
const Unit = @import("unit.zig").Unit;
const tableEntry = @import("sections.zig").tableEntry;

const AT = std.dwarf.AT;
const RLE = std.dwarf.RLE;
const Allocator = std.mem.Allocator;
const Cursor = cursor.Cursor;
const Range = bytes.Range;

pub const Error = Allocator.Error || cursor.Error || error{
    /// An index past its table, or an entry kind this does not know.
    BadRangeList,
};

/// `File.ranges`.
pub fn ofEntry(arena: Allocator, f: *const File, r: File.Ref) Error![]const Range {
    var u = &f.units[r.unit];
    // the code of a split unit is its skeleton's to say
    if (r.die == 0) if (u.skeleton) |s| {
        if (s.attr(0, AT.ranges) != null or s.attr(0, AT.low_pc) != null) u = s;
    };
    if (u.attr(r.die, AT.ranges)) |v| return ofList(arena, u, v);
    const low = u.address(u.attr(r.die, AT.low_pc) orelse return &.{}) orelse return &.{};
    const high_value = u.attr(r.die, AT.high_pc) orelse return &.{};
    // an address, or since DWARF 4 a size
    const high = u.address(high_value) orelse low +% (high_value.toUnsigned() orelse return &.{});
    if (high <= low) return &.{};
    return arena.dupe(Range, &.{.{ .min = low, .max = high }});
}

/// The address a unit's lists are relative to until they say another.
pub fn baseAddress(u: *const Unit) u64 {
    const low = u.rootAttr(AT.low_pc) orelse return 0;
    return low.unit.address(low.value) orelse 0;
}

/// Where the list that `v` names starts in a section of lists, whose
/// table of offsets for the unit starts at `base`.
pub fn listOffset(section: []const u8, base: u64, enc: form.Encoding, v: form.Value) ?u64 {
    return switch (v) {
        .range_list_index, .location_list_index => |i| base +% (tableEntry(section, base, i, enc.offsetSize()) orelse return null),
        else => v.toOffset(),
    };
}

fn ofList(arena: Allocator, u: *const Unit, v: form.Value) Error![]const Range {
    const enc = u.header.encoding;
    var out: std.ArrayList(Range) = .empty;
    var base = baseAddress(u);
    if (enc.version < 5) {
        const off = v.toOffset() orelse return error.BadRangeList;
        var c: Cursor = .at(u.sections.ranges, u.ranges_base +% off);
        // the largest address says that the other one is a new base
        const largest = largestAddress(enc.addr_size);
        while (true) {
            const first = try c.sized(enc.addr_size);
            const last = try c.sized(enc.addr_size);
            if (first == 0 and last == 0) break;
            if (first == largest) base = last else try add(arena, &out, base +% first, base +% last);
        }
        return out.items;
    }
    const section = u.sections.rnglists;
    var c: Cursor = .at(section, listOffset(section, u.rnglists_base, enc, v) orelse return error.BadRangeList);
    while (true) {
        switch (try c.int(u8)) {
            RLE.end_of_list => break,
            RLE.base_addressx => base = try indexed(u, &c),
            RLE.startx_endx => {
                const min = try indexed(u, &c);
                try add(arena, &out, min, try indexed(u, &c));
            },
            RLE.startx_length => {
                const min = try indexed(u, &c);
                try add(arena, &out, min, min +% try c.uleb());
            },
            RLE.offset_pair => {
                const min = base +% try c.uleb();
                try add(arena, &out, min, base +% try c.uleb());
            },
            RLE.base_address => base = try c.sized(enc.addr_size),
            RLE.start_end => {
                const min = try c.sized(enc.addr_size);
                try add(arena, &out, min, try c.sized(enc.addr_size));
            },
            RLE.start_length => {
                const min = try c.sized(enc.addr_size);
                try add(arena, &out, min, min +% try c.uleb());
            },
            else => return error.BadRangeList,
        }
    }
    return out.items;
}

pub fn largestAddress(addr_size: u8) u64 {
    return @as(u64, std.math.maxInt(u64)) >> @intCast(64 - 8 * @as(u7, @intCast(addr_size)));
}

fn indexed(u: *const Unit, c: *Cursor) Error!u64 {
    return u.addressAt(try c.uleb()) orelse error.BadRangeList;
}

fn add(arena: Allocator, out: *std.ArrayList(Range), min: u64, max: u64) Allocator.Error!void {
    if (min < max) try out.append(arena, .{ .min = min, .max = max });
}
