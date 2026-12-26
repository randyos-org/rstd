//! Reading DWARF, the debug information GCC and Clang write into an image:
//! versions 2 to 5 as 32 and 64-bit, for little-endian targets, from the
//! sections of a PE image and of the `.dwo` files it names. Written after the RAD Debugger's `dwarf/` at
//! d33d0a49 (MIT; Epic Games Tools) and the DWARF 5 standard, whose
//! constants are `std.dwarf`'s; `std.debug.Dwarf` keeps only what a stack
//! trace needs. Compressed sections are not read.

pub const cursor = @import("cursor.zig");
pub const sections = @import("sections.zig");
pub const form = @import("form.zig");
pub const abbrev = @import("abbrev.zig");
pub const header = @import("header.zig");
pub const unit = @import("unit.zig");
pub const split = @import("split.zig");
pub const debug_link = @import("debug_link.zig");
pub const ranges = @import("ranges.zig");
pub const line = @import("line.zig");
pub const loclist = @import("loclist.zig");
pub const expr = @import("expr.zig");

pub const File = @import("File.zig");
pub const Sections = sections.Sections;
pub const Value = form.Value;
pub const Encoding = form.Encoding;
pub const UnitHeader = header.UnitHeader;
pub const Unit = unit.Unit;
pub const Skeleton = split.Skeleton;
pub const Die = unit.Die;

test {
    _ = @import("debug_link.zig");
    _ = @import("_test/encodings.zig");
    _ = @import("_test/programs.zig");
    _ = @import("_test/entries.zig");
    _ = @import("_test/lines.zig");
    _ = @import("_test/locations.zig");
    _ = @import("_test/splits.zig");
}
