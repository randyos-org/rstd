//! DWARF to RDI: the units, source files and line tables of a PE image
//! with DWARF made into the maker's bake parameters, and those baked into
//! an RDI file. Written after the RAD Debugger's
//! `rdi_from_dwarf/rdi_from_dwarf.{h,c}` (`d2r_convert`) at d33d0a49 (MIT;
//! Epic Games Tools), which is in the middle of a rewrite: the regressions
//! its header lists are not repeated, and DWARF 5 decides there. The
//! conversion is on one thread; the bake is on `Params.thread_count`.

const std = @import("std");
const make = @import("../make/__root__.zig");
const driver = @import("driver.zig");

const Allocator = std.mem.Allocator;

pub const Params = driver.Params;
pub const Error = driver.Error;
pub const hasDwarf = driver.hasDwarf;
pub const SplitFile = driver.SplitFile;
pub const splitFiles = driver.splitFiles;

/// `d2r_convert`: the bake parameters of the image `p.exe_data`. All is
/// allocated from `arena` and points into it or into `p`'s slices; free it
/// at once (it should be an arena).
pub fn convert(arena: Allocator, p: Params) Error!make.BakeParams {
    return driver.convert(arena, p);
}

pub const FileError = Error || make.BakeError;

/// The RDI file of the image `p.exe_data`: converted, baked and laid out,
/// in one allocation of `gpa` the caller frees. `gpa` must be thread-safe
/// when `p.thread_count` is more than one.
pub fn toFile(gpa: Allocator, p: Params) FileError![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var bake_params = try convert(arena, p);
    const results = try make.bake(arena, &bake_params, p.thread_count);
    return make.fileBytes(gpa, &results.section_bundle);
}

test {
    _ = @import("spans.zig");
    _ = @import("types/basics.zig");
    _ = @import("_test/units_lines.zig");
    _ = @import("_test/types.zig");
    _ = @import("_test/type_units.zig");
    _ = @import("_test/procedures.zig");
    _ = @import("_test/expressions.zig");
    _ = @import("_test/pieces.zig");
    _ = @import("_test/functions.zig");
    _ = @import("_test/variables.zig");
    _ = @import("_test/splits.zig");
    _ = @import("_test/debug_links.zig");
    _ = @import("_test/call_sites.zig");
    _ = @import("frames.zig");
    _ = @import("_test/x86.zig");
    _ = @import("_test/elf.zig");
}
