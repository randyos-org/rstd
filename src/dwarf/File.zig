//! An image's DWARF: every unit read, and what resolves attributes across
//! them, strings, addresses and references. It borrows the sections and
//! allocates from the arena it is opened with.

const std = @import("std");
const abbrev = @import("abbrev.zig");
const cursor = @import("cursor.zig");
const header = @import("header.zig");
const ranges_ = @import("ranges.zig");
const unit_ = @import("unit.zig");
const bytes = @import("../bytes.zig");
const Sections = @import("sections.zig").Sections;
const Value = @import("form.zig").Value;

const AT = std.dwarf.AT;
const Allocator = std.mem.Allocator;
const Unit = unit_.Unit;
const File = @This();

sections: Sections,
/// Those of `.debug_info` first, then those of `.debug_types`.
units: []const Unit,
/// How many are of `.debug_info`.
info_unit_count: usize,
/// How many units were left out because they do not read.
bad_unit_count: usize,
/// The type of each type unit by its signature.
types: std.AutoHashMapUnmanaged(u64, Ref),

/// An entry of a unit, both by index.
pub const Ref = struct {
    unit: u32,
    die: u32,

    pub fn eql(a: Ref, b: Ref) bool {
        return a.unit == b.unit and a.die == b.die;
    }
};

pub const Error = Allocator.Error || error{
    /// There is no `.debug_info`, or no `.debug_abbrev` to read it with.
    NoDebugInfo,
};

/// Reads every unit of `sections`. A unit that does not read is left out,
/// and what follows a length that cannot be right too.
pub fn open(arena: Allocator, sections: Sections) Error!File {
    if (!sections.hasInfo()) return error.NoDebugInfo;
    var f: File = .{ .sections = sections, .units = &.{}, .info_unit_count = 0, .bad_unit_count = 0, .types = .empty };
    var units: std.ArrayList(Unit) = .empty;
    // the units of one program often share tables
    var tables: Tables = .empty;
    try f.readUnits(arena, &units, &tables, .{ .info = sections.info });
    f.info_unit_count = units.items.len;
    try f.readUnits(arena, &units, &tables, .{ .info = sections.types, .types = true });
    f.units = units.items;
    return f;
}

const Tables = std.AutoHashMapUnmanaged(u64, *const abbrev.Table);

fn readUnits(f: *File, arena: Allocator, units: *std.ArrayList(Unit), tables: *Tables, headers: header.Iterator) Allocator.Error!void {
    var it = headers;
    while (true) {
        const h = it.next() catch |err| {
            f.bad_unit_count += 1;
            // the iterator is past a unit only its header spoils
            if (err == error.BadAddressSize) continue;
            break;
        } orelse break;
        const u = parseUnit(arena, f.sections.abbrev, it.info, tables, h) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                f.bad_unit_count += 1;
                continue;
            },
        };
        const index: u32 = @intCast(units.items.len);
        if (h.unit_type == std.dwarf.UT.type) {
            if (u.dieAt(h.off + h.type_off)) |die| try f.types.put(arena, h.type_signature, .{ .unit = index, .die = die });
        }
        try units.append(arena, u);
    }
}

fn parseUnit(arena: Allocator, abbrevs: []const u8, info: []const u8, tables: *Tables, h: header.UnitHeader) unit_.Error!Unit {
    const table = tables.get(h.abbrev_off) orelse blk: {
        const t = try arena.create(abbrev.Table);
        t.* = try .parse(arena, abbrevs, h.abbrev_off);
        try tables.put(arena, h.abbrev_off, t);
        break :blk t;
    };
    return .parse(arena, info, h, table);
}

pub fn tag(f: *const File, r: Ref) u64 {
    return f.units[r.unit].dies[r.die].tag();
}

pub fn parent(f: *const File, r: Ref) ?Ref {
    const p = f.units[r.unit].dies[r.die].parent;
    return if (p == unit_.no_parent) null else .{ .unit = r.unit, .die = p };
}

/// The entry's own attribute `which`.
pub fn attr(f: *const File, r: Ref, which: u64) ?Value {
    return f.units[r.unit].attr(r.die, which);
}

/// The entry a reference of unit `unit` names, null where there is none.
pub fn target(f: *const File, unit: u32, v: Value) ?Ref {
    switch (v) {
        .unit_ref => |o| {
            const u = &f.units[unit];
            return .{ .unit = unit, .die = u.dieAt(u.header.off +% o) orelse return null };
        },
        .info_ref => |o| {
            // the last unit that starts at or before it
            const i = std.sort.upperBound(Unit, f.units[0..f.info_unit_count], o, struct {
                fn order(off: u64, u: Unit) std.math.Order {
                    return std.math.order(off, u.header.off);
                }
            }.order);
            if (i == 0) return null;
            return .{ .unit = @intCast(i - 1), .die = f.units[i - 1].dieAt(o) orelse return null };
        },
        .type_signature => |s| return f.types.get(s),
        else => return null,
    }
}

/// The entry that attribute `which` of `r` refers to.
pub fn attrTarget(f: *const File, r: Ref, which: u64) ?Ref {
    return f.target(r.unit, f.attr(r, which) orelse return null);
}

/// The entry that says more about `r`: its abstract instance, or the
/// declaration it completes.
pub fn origin(f: *const File, r: Ref) ?Ref {
    return f.attrTarget(r, AT.abstract_origin) orelse f.attrTarget(r, AT.specification);
}

/// References from origin to origin are followed no further than this.
const max_origins = 8;

/// An attribute with the entry that has it, whose unit resolves it.
pub const Found = struct { ref: Ref, value: Value };

/// Attribute `which` of `r`, or of the entries it completes or is an
/// instance of.
pub fn find(f: *const File, r: Ref, which: u64) ?Found {
    var at = r;
    for (0..max_origins) |_| {
        if (f.attr(at, which)) |v| return .{ .ref = at, .value = v };
        at = f.origin(at) orelse return null;
    }
    return null;
}

/// The string of a value of unit `unit`, null for a form that is none.
pub fn string(f: *const File, unit: u32, v: Value) ?[]const u8 {
    const s = &f.sections;
    return switch (v) {
        .string => |x| x,
        .string_offset => |o| bytes.cstrAt(s.str, o),
        .line_string_offset => |o| bytes.cstrAt(s.line_str, o),
        .string_index => |i| {
            const u = &f.units[unit];
            const size = u.header.encoding.offsetSize();
            const o = tableEntry(s.str_offsets, u.str_offsets_base, i, size) orelse return null;
            return bytes.cstrAt(s.str, o);
        },
        else => null,
    };
}

/// The entry's name `find`s, empty for none.
pub fn name(f: *const File, r: Ref) []const u8 {
    const n = f.find(r, AT.name) orelse return "";
    return f.string(n.ref.unit, n.value) orelse "";
}

/// The address of a value of unit `unit`, null for a form that is none.
pub fn address(f: *const File, unit: u32, v: Value) ?u64 {
    return switch (v) {
        .address => |a| a,
        .address_index => |i| f.addressAt(unit, i),
        else => null,
    };
}

/// Address `index` of unit `unit`'s part of `.debug_addr`.
pub fn addressAt(f: *const File, unit: u32, index: u64) ?u64 {
    const u = &f.units[unit];
    return tableEntry(f.sections.addr, u.addr_base, index, u.header.encoding.addr_size);
}

/// Entry `index`, of `size` bytes, of a table that starts at `base`.
pub fn tableEntry(section: []const u8, base: u64, index: u64, size: u8) ?u64 {
    const off = std.math.add(u64, base, std.math.mul(u64, index, size) catch return null) catch return null;
    if (off >= section.len) return null;
    var c: cursor.Cursor = .at(section, off);
    return c.sized(size) catch null;
}

pub const Range = bytes.Range;

/// The addresses the entry covers, by its range list or its low and high
/// addresses; none for one with no code. An empty range is left out.
pub fn ranges(f: *const File, arena: Allocator, r: Ref) ranges_.Error![]const Range {
    return ranges_.ofEntry(arena, f, r);
}
