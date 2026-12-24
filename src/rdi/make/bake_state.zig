//! What the stages of a bake share: the parameters, the joined lists of
//! every unit's symbols, the maps built along the way, and the sections
//! made. Mirrors the locals of the RAD Debugger's `rdim_bake` in
//! `rdi_make/rdi_make_local.c` at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("../format.zig");
const model = @import("model.zig");
const strings = @import("strings.zig");
const names = @import("names.zig");
const idx_runs = @import("idx_runs.zig");
const paths = @import("paths.zig");
const sections = @import("sections.zig");

const Allocator = std.mem.Allocator;

pub const BakeError = Allocator.Error || error{
    /// A line sequence's slices are shorter than its `line_count` says.
    SequenceTooShort,
    /// A function or method type has fewer `param_types` than its `count`.
    ParamTypesTooShort,
};

/// `UnitSymbolRanges`: where a unit's symbols land in the joined tables.
pub const UnitSymbolRanges = struct {
    procedures_first_idx: u64 = 0,
    procedures_count: u64 = 0,
    global_variables_first_idx: u64 = 0,
    global_variables_count: u64 = 0,
    thread_variables_first_idx: u64 = 0,
    thread_variables_count: u64 = 0,
    constants_first_idx: u64 = 0,
    constants_count: u64 = 0,
};

pub const name_map_kind_count = format.NameMapKind.count;

pub const State = struct {
    /// The sections' memory.
    arena: Allocator,
    /// Memory for the bake's own use.
    scratch: Allocator,
    thread_count: usize,
    params: *model.BakeParams,
    make_source_line_maps: bool,

    all_global_variables: model.SymbolChunkList = .{},
    all_thread_variables: model.SymbolChunkList = .{},
    all_constants: model.SymbolChunkList = .{},
    all_procedures: model.SymbolChunkList = .{},
    all_scopes: model.ScopeChunkList = .{},
    all_inline_sites: model.InlineSiteChunkList = .{},
    /// The locals of every scope, scope by scope; made with the scopes.
    all_locals: model.SymbolChunkList = .{},
    /// The call sites' values, for their locations only.
    call_site_values: model.SymbolChunkList = .{},
    unit_symbol_ranges: []UnitSymbolRanges = &.{},

    path_tree: paths.BakePathTree = .{},
    strings: strings.StringMapTight = .{},
    name_maps_need_build: [name_map_kind_count]bool = @splat(false),
    name_map_slot_counts: [name_map_kind_count]u64 = @splat(0),
    name_maps: [name_map_kind_count]?names.NameMap = @splat(null),
    idx_runs: idx_runs.IdxRunMap = .{},

    bundle: sections.SerializedSectionBundle = .{},

    pub fn put(s: *State, kind: format.SectionKind, items: anytype) void {
        s.bundle.sections[@backingInt(kind)] = sections.makeUnpacked(items);
    }

    pub fn stringIdx(s: *const State, string: []const u8) u32 {
        return strings.idxFromString(&s.strings, string);
    }

    pub fn pathIdx(s: *State, string: []const u8) u32 {
        return paths.nodeIdxFromString(&s.path_tree, string);
    }
};

/// An array of `n` `T`s from `arena`, every byte zero.
pub fn allocZeroed(arena: Allocator, comptime T: type, n: u64) Allocator.Error![]T {
    const items = try arena.alloc(T, @intCast(n));
    @memset(std.mem.sliceAsBytes(items), 0);
    return items;
}

/// `x` truncated to 32 bits, as the reference's `(RDI_U32)` casts.
pub fn u32Of(x: u64) u32 {
    return @truncate(x);
}
