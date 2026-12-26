//! Split DWARF (DWARF 5, 7.3.2, and GCC's form of it before, the
//! `DW_AT_GNU_dwo_*` attributes): an image keeps a skeleton of each unit,
//! and the file of its own that it names (`.dwo`) has the rest.

const std = @import("std");
const abbrev = @import("abbrev.zig");
const header = @import("header.zig");
const unit_ = @import("unit.zig");
const Sections = @import("sections.zig").Sections;

const AT = std.dwarf.AT;
const UT = std.dwarf.UT;
const Allocator = std.mem.Allocator;
const Unit = unit_.Unit;

/// A unit of an image whose entries are in a file of its own.
pub const Skeleton = struct {
    /// What the image's unit and the file's have in common; it changes with
    /// their content.
    id: u64,
    /// The file as the compiler named it, from `comp_dir` where relative.
    name: []const u8,
    comp_dir: []const u8,
};

/// The skeletons of an image, read from each unit's first entry alone.
/// What they point to is of `sections`; the list is allocated from `arena`.
pub fn skeletons(arena: Allocator, sections: *const Sections) Allocator.Error![]const Skeleton {
    var out: std.ArrayList(Skeleton) = .empty;
    var it: Roots = .{ .arena = arena, .sections = sections, .headers = .{ .info = sections.info } };
    while (try it.next()) |u| {
        const id = idOf(&u) orelse continue;
        const name = nameOf(&u);
        if (name.len == 0) continue;
        try out.append(arena, .{ .id = id, .name = name, .comp_dir = u.rootString(AT.comp_dir) });
    }
    return out.items;
}

/// Whether the file whose sections are `sections` has the unit `id`.
pub fn hasUnit(arena: Allocator, sections: *const Sections, id: u64) Allocator.Error!bool {
    var it: Roots = .{ .arena = arena, .sections = sections, .headers = .{ .info = sections.info } };
    while (try it.next()) |u| if (idOf(&u)) |x| if (x == id) return true;
    return false;
}

/// The unit's `.dwo` identifier; null for one that is not split.
pub fn idOf(u: *const Unit) ?u64 {
    return switch (u.header.unit_type) {
        UT.skeleton, UT.split_compile => u.header.dwo_id,
        else => (u.attr(0, AT.GNU_dwo_id) orelse return null).toUnsigned(),
    };
}

fn nameOf(u: *const Unit) []const u8 {
    const name = u.rootString(AT.dwo_name);
    return if (name.len != 0) name else u.rootString(AT.GNU_dwo_name);
}

/// Iterates units with no entry but the first, those that do not read left
/// out.
const Roots = struct {
    arena: Allocator,
    sections: *const Sections,
    headers: header.Iterator,
    tables: abbrev.Tables = .empty,

    fn next(it: *Roots) Allocator.Error!?Unit {
        while (true) {
            const h = it.headers.next() catch |err| switch (err) {
                error.BadAddressSize => continue,
                else => return null,
            } orelse return null;
            const table = abbrev.tableAt(it.arena, &it.tables, it.sections.abbrev, h.abbrev_off) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => continue,
            };
            return Unit.parse(it.arena, it.sections, it.headers.info, h, table, .root) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => continue,
            };
        }
    }
};
