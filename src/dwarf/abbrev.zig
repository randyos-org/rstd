//! Abbreviation tables (DWARF 5, 7.5.3): the tags and the attributes with
//! their forms that entries name by code.

const std = @import("std");
const cursor = @import("cursor.zig");

const Allocator = std.mem.Allocator;
const Cursor = cursor.Cursor;

pub const Error = Allocator.Error || cursor.Error;

pub const Attr = struct {
    name: u64,
    form: u64,
    /// The value of `implicit_const`.
    implicit: i64 = 0,
};

pub const Abbrev = struct {
    tag: u64,
    has_children: bool,
    attrs: []const Attr,
};

/// The tables of a `.debug_abbrev` read so far, by offset: the units of one
/// program often share them.
pub const Tables = std.AutoHashMapUnmanaged(u64, *const Table);

/// The table at `off`, read where `tables` does not have it.
pub fn tableAt(arena: Allocator, tables: *Tables, section: []const u8, off: u64) Error!*const Table {
    if (tables.get(off)) |t| return t;
    const t = try arena.create(Table);
    t.* = try .parse(arena, section, off);
    try tables.put(arena, off, t);
    return t;
}

/// One unit's table, which others may share.
pub const Table = struct {
    /// In the order declared.
    list: []const Abbrev,
    /// The index in `list` of each code, only where a code is not its
    /// index and one, which compilers always write.
    by_code: std.AutoHashMapUnmanaged(u64, u32) = .empty,

    /// The table at `off` of `.debug_abbrev`, allocated from `arena`.
    pub fn parse(arena: Allocator, section: []const u8, off: u64) Error!Table {
        var list: std.ArrayList(Abbrev) = .empty;
        var codes: std.ArrayList(u64) = .empty;
        var attrs: std.ArrayList(Attr) = .empty;
        var c: Cursor = .at(section, off);
        var in_order = true;
        while (true) {
            const code = try c.uleb();
            if (code == 0) break;
            in_order = in_order and code == list.items.len + 1;
            const tag = try c.uleb();
            const has_children = try c.int(u8) != 0;
            attrs.clearRetainingCapacity();
            while (true) {
                const name = try c.uleb();
                const form = try c.uleb();
                if (name == 0 and form == 0) break;
                const implicit = if (form == std.dwarf.FORM.implicit_const) try c.sleb() else 0;
                try attrs.append(arena, .{ .name = name, .form = form, .implicit = implicit });
            }
            try list.append(arena, .{ .tag = tag, .has_children = has_children, .attrs = try arena.dupe(Attr, attrs.items) });
            try codes.append(arena, code);
        }
        var t: Table = .{ .list = list.items };
        if (!in_order) {
            try t.by_code.ensureTotalCapacity(arena, @intCast(codes.items.len));
            // the first declaration of a code counts
            for (codes.items, 0..) |code, i| {
                const gop = t.by_code.getOrPutAssumeCapacity(code);
                if (!gop.found_existing) gop.value_ptr.* = @intCast(i);
            }
        }
        return t;
    }

    /// The abbreviation of `code`, null for one the table does not have.
    pub fn find(t: *const Table, code: u64) ?*const Abbrev {
        if (t.by_code.count() != 0) return &t.list[t.by_code.get(code) orelse return null];
        if (code == 0 or code > t.list.len) return null;
        return &t.list[@intCast(code - 1)];
    }
};
