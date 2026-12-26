//! PDB to RDI: a PDB's units, source files, line tables, types, UDTs,
//! namespaces, procedures with their scopes, locals and inline sites,
//! global and thread variables, constants and link names made into the
//! maker's bake parameters, and those baked into an RDI file. A port of
//! the RAD Debugger's converter, `rdi_from_pdb/rdi_from_pdb.{h,c}` (the
//! driver, `driver.zig`) and `rdi_from_codeview/rdi_from_codeview.{h,c}`
//! (`cv2r_convert`, the files of `cv2r/`), at d33d0a49 (MIT; Epic Games
//! Tools). The reference runs its stages on its lanes; here the stages
//! that work unit by unit or type by type run on `Params.thread_count`
//! threads, and the bytes are the same for any count.

const std = @import("std");
const make = @import("../make/__root__.zig");
const driver = @import("driver.zig");

const Allocator = std.mem.Allocator;

pub const cv2r = struct {
    pub const params = @import("cv2r/params.zig");
    pub const helpers = @import("cv2r/helpers.zig");
    pub const canonical = @import("cv2r/canonical.zig");
    pub const paths = @import("cv2r/paths.zig");
    pub const convert = @import("cv2r/convert.zig");
};

pub const Params = driver.Params;
pub const Error = driver.Error;

/// `p2r_convert2`: the bake parameters of the PDB `p.pdb_data`. Everything
/// is allocated from `arena` and points into it or into `p`'s slices;
/// free it all at once (it should be an arena). With more than one
/// thread, `arena` must be safe to use from several threads
/// (`std.heap.ArenaAllocator` over a thread-safe allocator is).
pub fn convert(arena: Allocator, p: Params) Error!make.BakeParams {
    return driver.convert(arena, p);
}

pub const FileError = Error || make.BakeError;

/// The RDI file of the PDB `p.pdb_data`: converted, baked and laid out,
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
    _ = cv2r.params;
    _ = cv2r.helpers;
    _ = cv2r.canonical;
    _ = cv2r.paths;
    _ = cv2r.convert;
    _ = @import("cv2r/units.zig");
    _ = @import("_test/frompdb.zig");
    _ = @import("_test/types_scopes.zig");
    _ = @import("_test/defranges.zig");
    _ = @import("_test/parts.zig");
    _ = @import("_test/virtual_frame.zig");
}
