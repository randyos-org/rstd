//! RDI, the RAD Debugger's debug information format: its layout, reading
//! a file in place, unpacking its compressed sections, the lookups a
//! debugger makes (address to unit, procedure, scope and line; name to
//! symbol; line to address), a text dump, the maker that writes one
//! (`make`), and the converters from a PDB (`frompdb`) and
//! from an image with DWARF (`fromdwarf`). Ported from the RAD
//! Debugger's `lib_rdi`, `rdi`, `lib_rdi_make`, `rdi_make`,
//! `rdi_from_pdb` and `rdi_from_codeview` layers at d33d0a49 (MIT; Epic
//! Games Tools); the format is encoding version 27.

pub const format = @import("format.zig");
pub const types = @import("types.zig");
pub const location = @import("location.zig");
pub const regs = @import("regs.zig");
pub const eval = @import("eval.zig");
pub const reader = @import("parse.zig");
pub const decompress = @import("decompress.zig");
pub const lzb = @import("lzb.zig");
pub const lines = @import("lines.zig");
pub const lookup = @import("lookup.zig");
pub const call_sites = @import("call_sites.zig");
pub const frames = @import("frames.zig");
pub const local = @import("local.zig");
pub const text_dump = @import("dump.zig");
pub const make = @import("make/__root__.zig");
pub const fromdwarf = @import("fromdwarf/__root__.zig");
pub const frompdb = @import("frompdb/__root__.zig");

pub const Parsed = reader.Parsed;
pub const ParseError = reader.ParseError;
pub const View = reader.View;
pub const parse = reader.parse;
pub const SectionKind = format.SectionKind;
pub const DumpSubset = text_dump.Subset;
pub const dump = text_dump.dump;

test {
    _ = format;
    _ = types;
    _ = location;
    _ = regs;
    _ = eval;
    _ = reader;
    _ = decompress;
    _ = lzb;
    _ = lines;
    _ = lookup;
    _ = call_sites;
    _ = frames;
    _ = local;
    _ = text_dump;
    _ = make;
    _ = fromdwarf;
    _ = frompdb;
    _ = @import("dump_records.zig");
    _ = @import("_test/rdi.zig");
}
