//! Location lists: `.debug_loc` up to DWARF 4 (its 2.6.2) and
//! `.debug_loclists` since (DWARF 5, 2.6.2 and 7.29).

const std = @import("std");
const cursor = @import("cursor.zig");
const form = @import("form.zig");
const ranges = @import("ranges.zig");
const File = @import("File.zig");
const Unit = @import("unit.zig").Unit;

const LLE = std.dwarf.LLE;
const Allocator = std.mem.Allocator;
const Cursor = cursor.Cursor;

/// GCC's own entry of two view numbers, which say nothing here.
const gnu_view_pair = 0x09;

/// The entry kinds of `.debug_loc.dwo` (GCC's `DW_LLE_GNU_*`), which
/// `std.dwarf` lacks.
const gnu_split = struct {
    const end_of_list = 0;
    const base_address = 1;
    const start_end = 2;
    const start_length = 3;
    const offset_pair = 4;
};

pub const Error = Allocator.Error || cursor.Error || error{
    /// An index past its table, or an entry kind this does not know.
    BadLocationList,
};

pub const Entry = struct {
    /// The addresses it holds for; null for everywhere no other does.
    range: ?File.Range,
    expression: []const u8,
};

/// The list that `v` of unit `unit` names, allocated from `arena`. An
/// entry with no addresses is left out.
pub fn read(arena: Allocator, f: *const File, unit: u32, v: form.Value) Error![]const Entry {
    const u = &f.units[unit];
    const enc = u.header.encoding;
    var out: std.ArrayList(Entry) = .empty;
    var base = ranges.baseAddress(u);
    if (enc.version < 5) {
        var c: Cursor = .at(u.sections.loc, v.toOffset() orelse return error.BadLocationList);
        if (u.skeleton != null) return readSplit(arena, u, &c, base);
        // the largest address says that the other one is a new base
        const largest = ranges.largestAddress(enc.addr_size);
        while (true) {
            const first = try c.sized(enc.addr_size);
            const last = try c.sized(enc.addr_size);
            if (first == 0 and last == 0) break;
            if (first == largest) {
                base = last;
                continue;
            }
            const expression = try c.bytes(try c.int(u16));
            try add(arena, &out, base +% first, base +% last, expression);
        }
        return out.items;
    }
    const section = u.sections.loclists;
    var c: Cursor = .at(section, ranges.listOffset(section, u.loclists_base, enc, v) orelse return error.BadLocationList);
    while (true) {
        var min: u64 = undefined;
        var max: u64 = undefined;
        switch (try c.int(u8)) {
            LLE.end_of_list => break,
            LLE.base_addressx => {
                base = try indexed(u, &c);
                continue;
            },
            LLE.base_address => {
                base = try c.sized(enc.addr_size);
                continue;
            },
            gnu_view_pair => {
                _ = try c.uleb();
                _ = try c.uleb();
                continue;
            },
            LLE.default_location => {
                try out.append(arena, .{ .range = null, .expression = try c.bytes(try c.uleb()) });
                continue;
            },
            LLE.startx_endx => {
                min = try indexed(u, &c);
                max = try indexed(u, &c);
            },
            LLE.startx_length => {
                min = try indexed(u, &c);
                max = min +% try c.uleb();
            },
            LLE.offset_pair => {
                min = base +% try c.uleb();
                max = base +% try c.uleb();
            },
            LLE.start_end => {
                min = try c.sized(enc.addr_size);
                max = try c.sized(enc.addr_size);
            },
            LLE.start_length => {
                min = try c.sized(enc.addr_size);
                max = min +% try c.uleb();
            },
            else => return error.BadLocationList,
        }
        try add(arena, &out, min, max, try c.bytes(try c.uleb()));
    }
    return out.items;
}

/// `.debug_loc.dwo`, a split unit's before DWARF 5: each entry begins with
/// its kind, as since, and has a fixed size but for its expression.
fn readSplit(arena: Allocator, u: *const Unit, c: *Cursor, unit_base: u64) Error![]const Entry {
    var out: std.ArrayList(Entry) = .empty;
    var base = unit_base;
    while (true) {
        var min: u64 = undefined;
        var max: u64 = undefined;
        switch (try c.int(u8)) {
            gnu_split.end_of_list => break,
            gnu_split.base_address => {
                base = try indexed(u, c);
                continue;
            },
            gnu_split.start_end => {
                min = try indexed(u, c);
                max = try indexed(u, c);
            },
            gnu_split.start_length => {
                min = try indexed(u, c);
                max = min +% try c.int(u32);
            },
            gnu_split.offset_pair => {
                min = base +% try c.int(u32);
                max = base +% try c.int(u32);
            },
            else => return error.BadLocationList,
        }
        try add(arena, &out, min, max, try c.bytes(try c.int(u16)));
    }
    return out.items;
}

fn indexed(u: *const Unit, c: *Cursor) Error!u64 {
    return u.addressAt(try c.uleb()) orelse error.BadLocationList;
}

fn add(arena: Allocator, out: *std.ArrayList(Entry), min: u64, max: u64, expression: []const u8) Allocator.Error!void {
    if (min < max) try out.append(arena, .{ .range = .{ .min = min, .max = max }, .expression = expression });
}
