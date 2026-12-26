//! What the conversion's stages share.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const pe = @import("../../pe/__root__.zig");
const model = @import("../make/model.zig");
const driver = @import("driver.zig");
const location = @import("../location.zig");
const format = @import("../format.zig");
const functions = @import("functions.zig");
const names = @import("names.zig");
const inline_sites = @import("inline_sites.zig");
const spans = @import("spans.zig");
const src_files = @import("src_files.zig");
const type_table = @import("types/table.zig");

const Allocator = std.mem.Allocator;
const Range = dwarf.File.Range;
const Ref = dwarf.File.Ref;

/// What the stages keep of a DWARF unit.
pub const UnitState = struct {
    dst: *model.Unit,
    files: src_files.UnitFiles = .{},
    /// The line program's rows in the order of addresses.
    spans: []const spans.Span = &.{},
    sites: inline_sites.Sites = .{},
};

/// A variable that is placed for the whole run.
pub const Placed = struct { kind: location.LocationKind, off: u64, name: u64 };

/// A record or enum declared in a function, whose scope comes later.
pub const LocalUdt = struct { udt: *model.Udt, ref: Ref };

pub const Context = struct {
    arena: Allocator,
    p: *const driver.Params,
    info: *const pe.BinInfo,
    f: *const dwarf.File,
    unit_states: []UnitState = &.{},
    units: model.UnitChunkList = .{},
    src_files: src_files.Files = .{},
    line_tables: model.LineTableChunkList = .{},
    types: type_table.Table = .{},
    udts: model.UdtChunkList = .{},
    local_udts: std.ArrayList(LocalUdt) = .empty,
    /// The variables of the image and of its threads made so far.
    placed: std.AutoHashMapUnmanaged(Placed, void) = .empty,
    /// The scope of each entry that has one.
    scope_of: std.AutoHashMapUnmanaged(Ref, *model.Scope) = .empty,
    namespaces: names.Namespaces = .{},
    call_sites: std.ArrayList(model.CallSite) = .empty,
    call_site_voffs: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// Those of the image's symbol table.
    functions: []const functions.Function = &.{},

    pub fn arch(c: *const Context) format.Arch {
        return if (c.info.machine == .I386) .x86 else .x64;
    }

    /// The bytes of an address.
    pub fn addressSize(c: *const Context) u8 {
        return @intCast(c.arch().addrSize());
    }

    pub fn has(c: *const Context, s: model.Subset) bool {
        return c.p.subset_flags & s.flag() != 0;
    }

    pub fn hasAny(c: *const Context, subsets: []const model.Subset) bool {
        for (subsets) |s| if (c.has(s)) return true;
        return false;
    }

    /// The virtual offset of an address; null for one outside the image's
    /// sections, which is what a linker leaves of code it dropped.
    pub fn voffFromAddress(c: *const Context, address: u64) ?u64 {
        if (address < c.info.image_base) return null;
        const voff = address - c.info.image_base;
        return if (pe.coff.sectionFromVoff(c.info.sections, voff) != null) voff else null;
    }

    /// The ranges of addresses as virtual offsets, without those of
    /// dropped code.
    pub fn voffRanges(c: *const Context, addresses: []const Range) Allocator.Error![]Range {
        var out: std.ArrayList(Range) = .empty;
        for (addresses) |r| {
            const min = c.voffFromAddress(r.min) orelse continue;
            try out.append(c.arena, .{ .min = min, .max = min + r.len() });
        }
        return out.items;
    }

    /// The code of an entry as virtual offsets; none where its ranges do
    /// not read.
    pub fn codeOf(c: *const Context, r: Ref) Allocator.Error![]Range {
        const addresses = c.f.ranges(c.arena, r) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return &.{},
        };
        return c.voffRanges(addresses);
    }
};
