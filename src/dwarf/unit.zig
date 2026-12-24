//! A unit's entries as a flat tree in the order of the section, and the
//! bases its attributes are resolved with (DWARF 5, 3.1 and 7.5).

const std = @import("std");
const abbrev = @import("abbrev.zig");
const cursor = @import("cursor.zig");
const form = @import("form.zig");
const header = @import("header.zig");

const AT = std.dwarf.AT;
const Allocator = std.mem.Allocator;
const Cursor = cursor.Cursor;
const Value = form.Value;

pub const Error = abbrev.Error || form.Error || header.Error || error{
    /// An entry names a code its unit's abbreviations do not have.
    UnknownAbbreviation,
    /// A unit with no entry.
    EmptyUnit,
};

/// A debugging information entry.
pub const Die = struct {
    /// Its offset in the unit's section, and its first attribute's value's.
    off: u64,
    attrs_off: u64,
    abbrev: *const abbrev.Abbrev,
    /// The index of the entry it is in; `no_parent` for the root.
    parent: u32,
    /// The index past its last descendant: its next sibling, if any.
    next: u32,

    pub fn tag(d: *const Die) u64 {
        return d.abbrev.tag;
    }
};

pub const no_parent = std.math.maxInt(u32);

pub const Attr = struct { name: u64, value: Value };

/// Iterates an entry's attributes in their order.
pub const AttrIterator = struct {
    c: Cursor,
    attrs: []const abbrev.Attr,
    enc: form.Encoding,

    /// Null after the last. The values read once when the unit was
    /// parsed, so none fails here.
    pub fn next(it: *AttrIterator) ?Attr {
        if (it.attrs.len == 0) return null;
        const a = it.attrs[0];
        it.attrs = it.attrs[1..];
        const value = form.read(&it.c, a.form, a.implicit, it.enc) catch return null;
        return .{ .name = a.name, .value = value };
    }
};

/// Iterates an entry's children by index.
pub const ChildIterator = struct {
    dies: []const Die,
    at: u32,
    end: u32,

    pub fn next(it: *ChildIterator) ?u32 {
        if (it.at >= it.end) return null;
        const i = it.at;
        it.at = it.dies[i].next;
        return i;
    }
};

pub const Unit = struct {
    header: header.UnitHeader,
    /// The section it is in.
    info: []const u8,
    /// The root is the first.
    dies: []const Die,
    str_offsets_base: u64,
    addr_base: u64,
    rnglists_base: u64,
    loclists_base: u64,

    /// Reads every entry of the unit `h`, allocated from `arena`.
    /// `table` is its abbreviations.
    pub fn parse(arena: Allocator, info: []const u8, h: header.UnitHeader, table: *const abbrev.Table) Error!Unit {
        var dies: std.ArrayList(Die) = .empty;
        const enc = h.encoding;
        var c: Cursor = .at(info[0..@intCast(h.end)], h.entries_off);
        var parent: u32 = no_parent;
        while (!c.atEnd()) {
            const off = c.pos();
            const code = try c.uleb();
            if (code == 0) {
                // the end of a parent's children; past the root's, padding
                if (parent == no_parent) break;
                const p = &dies.items[parent];
                p.next = @intCast(dies.items.len);
                parent = p.parent;
                if (parent == no_parent) break;
                continue;
            }
            const a = table.find(code) orelse return error.UnknownAbbreviation;
            const index: u32 = @intCast(dies.items.len);
            try dies.append(arena, .{ .off = off, .attrs_off = c.pos(), .abbrev = a, .parent = parent, .next = index + 1 });
            for (a.attrs) |at| _ = try form.read(&c, at.form, at.implicit, enc);
            if (a.has_children) parent = index else if (parent == no_parent) break;
        }
        // children cut short end with the unit
        while (parent != no_parent) {
            const p = &dies.items[parent];
            p.next = @intCast(dies.items.len);
            parent = p.parent;
        }
        if (dies.items.len == 0) return error.EmptyUnit;

        // without a base, the first table of its section, after its header
        const wide = enc.format == .@"64";
        var u: Unit = .{
            .header = h,
            .info = info,
            .dies = try dies.toOwnedSlice(arena),
            .str_offsets_base = if (wide) 16 else 8,
            .addr_base = if (wide) 16 else 8,
            .rnglists_base = if (wide) 20 else 12,
            .loclists_base = if (wide) 20 else 12,
        };
        var it = u.attrs(0);
        while (it.next()) |at| {
            const base = at.value.toOffset() orelse continue;
            switch (at.name) {
                AT.str_offsets_base => u.str_offsets_base = base,
                AT.addr_base => u.addr_base = base,
                AT.rnglists_base => u.rnglists_base = base,
                AT.loclists_base => u.loclists_base = base,
                else => {},
            }
        }
        return u;
    }

    pub fn attrs(u: *const Unit, die: u32) AttrIterator {
        const d = &u.dies[die];
        return .{ .c = .at(u.info, d.attrs_off), .attrs = d.abbrev.attrs, .enc = u.header.encoding };
    }

    /// The value of the entry's own attribute `name`.
    pub fn attr(u: *const Unit, die: u32, name: u64) ?Value {
        var it = u.attrs(die);
        while (it.next()) |a| if (a.name == name) return a.value;
        return null;
    }

    pub fn hasFlag(u: *const Unit, die: u32, name: u64) bool {
        const v = u.attr(die, name) orelse return false;
        return (v.toUnsigned() orelse 0) != 0;
    }

    pub fn children(u: *const Unit, die: u32) ChildIterator {
        return .{ .dies = u.dies, .at = die + 1, .end = u.dies[die].next };
    }

    /// The entry at `off` of the unit's section, null where none starts
    /// there.
    pub fn dieAt(u: *const Unit, off: u64) ?u32 {
        const i = std.sort.binarySearch(Die, u.dies, off, struct {
            fn order(o: u64, d: Die) std.math.Order {
                return std.math.order(o, d.off);
            }
        }.order) orelse return null;
        return @intCast(i);
    }
};
