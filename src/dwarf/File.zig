//! An image's DWARF: every unit read, and what resolves attributes across
//! them, strings, addresses and references. A unit split in two is in one
//! piece here, its `.dwo` file's entries in the place of the image's. It
//! borrows the sections and allocates from the arena it is opened with.

const std = @import("std");
const abbrev = @import("abbrev.zig");
const header = @import("header.zig");
const ranges_ = @import("ranges.zig");
const unit_ = @import("unit.zig");
const split = @import("split.zig");
const bytes = @import("../bytes.zig");
const Sections = @import("sections.zig").Sections;
const Value = @import("form.zig").Value;

const AT = std.dwarf.AT;
const Allocator = std.mem.Allocator;
const Unit = unit_.Unit;
const File = @This();

/// The image's.
sections: *const Sections,
/// Those of the image's `.debug_info` first, then those of its
/// `.debug_types`, then the units of types of the `.dwo` files.
units: []const Unit,
/// By `Unit.source`: the image, then the `.dwo` files whose units are used.
sources: []const Source,
/// How many units were left out because they do not read.
bad_unit_count: usize,
/// The type of each type unit by its signature.
types: std.AutoHashMapUnmanaged(u64, Ref),

/// A file with a `.debug_info` of its own: its units there by offset.
pub const Source = struct { info: []const Placed };

const Placed = struct { off: u64, unit: u32 };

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
    return openSplit(arena, sections, &.{});
}

/// `open`, with the `.dwo` files the image names (`split.skeletons`), in any
/// order. One that has no unit of the image's is left out, and a unit whose
/// file is not there stays the skeleton it is.
pub fn openSplit(arena: Allocator, sections: Sections, dwos: []const Sections) Error!File {
    if (!sections.hasInfo()) return error.NoDebugInfo;
    const image = try arena.create(Sections);
    image.* = sections;
    var f: File = .{ .sections = image, .units = &.{}, .sources = &.{}, .bad_unit_count = 0, .types = .empty };
    var units: std.ArrayList(Unit) = .empty;
    var reader: Reader = .{ .arena = arena, .f = &f, .sections = image };
    try reader.read(&units, .{ .info = image.info });
    const info_count = units.items.len;
    try reader.read(&units, .{ .info = image.types, .types = true });

    var skeletons: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    for (units.items, 0..) |*u, i| {
        const index: u32 = @intCast(i);
        if (u.header.hasType()) {
            if (typeOf(u)) |die| try f.types.put(arena, u.header.type_signature, .{ .unit = index, .die = die });
        } else if (split.idOf(u)) |id| {
            const gop = try skeletons.getOrPut(arena, id);
            if (!gop.found_existing) gop.value_ptr.* = index;
        }
    }

    var sources: std.ArrayList(Source) = .empty;
    try sources.append(arena, .{ .info = &.{} });
    if (skeletons.count() != 0) for (dwos) |*dwo| {
        if (dwo.hasInfo()) try f.readDwo(arena, dwo, &units, &skeletons, &sources);
    };
    // what a file has taken the place of has no entries here
    var placed: std.ArrayList(Placed) = .empty;
    for (units.items[0..info_count], 0..) |*u, i| {
        if (u.skeleton == null) try placed.append(arena, .{ .off = u.header.off, .unit = @intCast(i) });
    }
    sources.items[0].info = placed.items;
    f.units = units.items;
    f.sources = sources.items;
    return f;
}

/// Puts the units of a `.dwo` file in the places of their skeletons, and
/// its types that no other file had after `units`.
fn readDwo(f: *File, arena: Allocator, dwo: *const Sections, units: *std.ArrayList(Unit), skeletons: *const std.AutoHashMapUnmanaged(u64, u32), sources: *std.ArrayList(Source)) Allocator.Error!void {
    const own = try arena.create(Sections);
    own.* = dwo.*;
    // what the linker places is in the image alone
    own.addr = f.sections.addr;
    own.ranges = f.sections.ranges;
    const source: u32 = @intCast(sources.items.len);
    var reader: Reader = .{ .arena = arena, .f = f, .sections = own };
    var read: std.ArrayList(Unit) = .empty;
    try reader.read(&read, .{ .info = own.info });
    const info_count = read.items.len;
    try reader.read(&read, .{ .info = own.types, .types = true });

    // a file older or newer than the image has types that may not be its own
    const used = for (read.items) |*u| {
        if (placeOf(u, units.items, skeletons) != null) break true;
    } else false;
    if (!used) return;

    var placed: std.ArrayList(Placed) = .empty;
    for (read.items, 0..) |*u, i| {
        u.source = source;
        // no header is before the offsets that GCC wrote
        if (u.header.encoding.version < 5) u.str_offsets_base = 0;
        var index: u32 = @intCast(units.items.len);
        if (u.header.hasType()) {
            const gop = try f.types.getOrPut(arena, u.header.type_signature);
            if (gop.found_existing) continue;
            const die = typeOf(u) orelse {
                _ = f.types.remove(u.header.type_signature);
                continue;
            };
            gop.value_ptr.* = .{ .unit = index, .die = die };
            try units.append(arena, u.*);
        } else {
            index = placeOf(u, units.items, skeletons) orelse continue;
            const skeleton = try arena.create(Unit);
            skeleton.* = units.items[index];
            u.skeleton = skeleton;
            u.addr_base = skeleton.addr_base;
            if (skeleton.attr(0, AT.GNU_addr_base)) |v| u.addr_base = v.toOffset() orelse 0;
            if (skeleton.attr(0, AT.GNU_ranges_base)) |v| u.ranges_base = v.toOffset() orelse 0;
            units.items[index] = u.*;
        }
        if (i < info_count) try placed.append(arena, .{ .off = u.header.off, .unit = index });
    }
    try sources.append(arena, .{ .info = placed.items });
}

/// The index of the skeleton that `u` belongs to, null where there is none
/// or another file has taken its place.
fn placeOf(u: *const Unit, units: []const Unit, skeletons: *const std.AutoHashMapUnmanaged(u64, u32)) ?u32 {
    if (u.header.hasType()) return null;
    const index = skeletons.get(split.idOf(u) orelse return null) orelse return null;
    return if (units[index].skeleton == null) index else null;
}

/// The entry of the type that `u` holds.
fn typeOf(u: *const Unit) ?u32 {
    return u.dieAt(u.header.off + u.header.type_off);
}

/// Reads the units of one file's sections.
const Reader = struct {
    arena: Allocator,
    /// Its count of units that do not read is kept.
    f: *File,
    sections: *const Sections,
    tables: abbrev.Tables = .empty,

    fn read(r: *Reader, out: *std.ArrayList(Unit), headers: header.Iterator) Allocator.Error!void {
        var it = headers;
        while (true) {
            const h = it.next() catch |err| {
                r.f.bad_unit_count += 1;
                // the iterator is past a unit only its header spoils
                if (err == error.BadAddressSize) continue;
                return;
            } orelse return;
            const u = r.parse(it.info, h) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    r.f.bad_unit_count += 1;
                    continue;
                },
            };
            try out.append(r.arena, u);
        }
    }

    fn parse(r: *Reader, info: []const u8, h: header.UnitHeader) unit_.Error!Unit {
        const table = try abbrev.tableAt(r.arena, &r.tables, r.sections.abbrev, h.abbrev_off);
        return .parse(r.arena, r.sections, info, h, table, .all);
    }
};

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
            // the last unit of the same file that starts at or before it
            const info = f.sources[f.units[unit].source].info;
            const i = std.sort.upperBound(Placed, info, o, struct {
                fn order(off: u64, p: Placed) std.math.Order {
                    return std.math.order(off, p.off);
                }
            }.order);
            if (i == 0) return null;
            const index = info[i - 1].unit;
            return .{ .unit = index, .die = f.units[index].dieAt(o) orelse return null };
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
    return f.units[unit].string(v);
}

/// The entry's name `find`s, empty for none.
pub fn name(f: *const File, r: Ref) []const u8 {
    const n = f.find(r, AT.name) orelse return "";
    return f.string(n.ref.unit, n.value) orelse "";
}

/// The address of a value of unit `unit`, null for a form that is none.
pub fn address(f: *const File, unit: u32, v: Value) ?u64 {
    return f.units[unit].address(v);
}

/// Address `index` of unit `unit`'s part of `.debug_addr`.
pub fn addressAt(f: *const File, unit: u32, index: u64) ?u64 {
    return f.units[unit].addressAt(index);
}

pub const Range = bytes.Range;

/// The addresses the entry covers, by its range list or its low and high
/// addresses; none for one with no code. An empty range is left out.
pub fn ranges(f: *const File, arena: Allocator, r: Ref) ranges_.Error![]const Range {
    return ranges_.ofEntry(arena, f, r);
}
