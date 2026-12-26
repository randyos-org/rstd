//! Baking: the maker's input turned into the sections of an RDI file.
//! Ported from `rdim_bake` of the RAD Debugger's
//! `rdi_make/rdi_make_local.c` at d33d0a49 (MIT; Epic Games Tools), whose
//! stages are the `bake_*.zig` files here. The reference runs every stage
//! wide on its lanes; here the stages run in turn, and the ones that only
//! fill what is laid out run on `thread_count` threads, so the bytes are
//! the same for any thread count (those of the reference on one lane).
//! Counts are taken from the elements themselves, not the lists'
//! counters.

const std = @import("std");
const model = @import("model.zig");
const sections = @import("sections.zig");
const bake_state = @import("bake_state.zig");
const bake_vmaps = @import("bake_vmaps.zig");
const bake_lines = @import("bake_lines.zig");
const bake_strings = @import("bake_strings.zig");
const bake_names = @import("bake_names.zig");
const bake_files = @import("bake_files.zig");
const bake_types = @import("bake_types.zig");
const bake_symbols = @import("bake_symbols.zig");
const bake_call_sites = @import("bake_call_sites.zig");
const frames = @import("../frames.zig");

const Allocator = std.mem.Allocator;

pub const BakeError = bake_state.BakeError;

/// `rdim_bake`: the sections of the file `params` describes, allocated
/// from `arena` (which should be an arena: the bake frees nothing it
/// keeps). Moves every unit's symbol, scope and inline site lists into
/// tables of its own, leaving the units' lists empty, as the reference
/// does.
pub fn bake(arena: Allocator, params: *model.BakeParams, thread_count: usize) BakeError!sections.BakeResults {
    try validate(params);
    var scratch_state: std.heap.ArenaAllocator = .init(arena);
    defer scratch_state.deinit();
    var s: bake_state.State = .{
        .arena = arena,
        .scratch = scratch_state.allocator(),
        .thread_count = @max(thread_count, 1),
        .params = params,
        .make_source_line_maps = params.subset_flags & model.Subset.source_line_maps.flag() != 0,
    };
    try bake_vmaps.joinSymbols(&s);
    try bake_vmaps.bakeVmaps(&s);
    try bake_files.buildPathTree(&s);
    try bake_lines.bakeLineTables(&s);
    try bake_strings.buildStringMap(&s);
    try bake_names.buildNameMaps(&s);
    try bake_names.buildIdxRuns(&s);
    try bake_strings.bakeStrings(&s);
    try bake_names.bakeIdxRuns(&s);
    try bake_names.bakeNameMaps(&s);
    try bake_files.bakeSrcFiles(&s);
    try bake_types.bakeNamespaces(&s);
    try bake_types.bakeUdts(&s);
    try bake_symbols.bakeScopes(&s);
    try bake_types.bakeUnits(&s);
    try bake_types.bakeTypeNodes(&s);
    try bake_types.bakeInlineSites(&s);
    try bake_call_sites.gather(&s);
    try bake_symbols.bakeSymbols(&s);
    try bake_files.bakeFilePaths(&s);
    try bake_types.bakeTopLevel(&s);
    s.bundle.frames = sections.makeUnpacked(try frames.sectionBytes(s.arena, params.frames));
    return .{ .section_bundle = s.bundle };
}

fn checkSequence(seq: *const model.LineSequence) BakeError!void {
    const n = seq.line_count;
    if (seq.voffs.len < n + 1 or seq.line_nums.len < n) return error.SequenceTooShort;
    if (seq.col_nums) |cols| if (cols.len < 2 * n) return error.SequenceTooShort;
}

/// What the bake would otherwise read past: sequences shorter than their
/// counts, functions with fewer parameter types than their count.
fn validate(params: *const model.BakeParams) BakeError!void {
    var lt = params.line_tables.first;
    while (lt) |n| : (lt = n.next) {
        for (n.items()) |*t| {
            var seq = t.first_seq;
            while (seq) |sn| : (seq = sn.next) try checkSequence(&sn.v);
        }
    }
    var sf = params.src_files.first;
    while (sf) |n| : (sf = n.next) {
        for (n.items()) |*f| {
            var frag = f.first_line_map_fragment;
            while (frag) |fr| : (frag = fr.next) try checkSequence(fr.seq);
        }
    }
    var ty = params.types.first;
    while (ty) |n| : (ty = n.next) {
        for (n.items()) |*t| {
            if ((t.kind == .function or t.kind == .method) and t.param_types.len < t.count) return error.ParamTypesTooShort;
        }
    }
}
