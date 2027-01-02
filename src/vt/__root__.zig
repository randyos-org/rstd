//! A terminal emulator's core, with no window and no operating system: the
//! screen a program's output draws on, read by libghostty-vt (`ghostty.zig`,
//! which a build of rstd has only with `-Dvt`, `build/vt.zig`), the text
//! selected on it, and the bytes keys and the mouse send back, which
//! libghostty-vt's encoders make (`keys`, `mouse`), and what a view
//! drawing the cells asks of a code point (`width`).

const cell = @import("cell.zig");
const ghostty = @import("ghostty.zig");

pub const History = @import("History.zig");
pub const Screen = @import("Screen.zig");
pub const Selection = @import("Selection.zig");
pub const host = @import("host.zig");
pub const keys = @import("keys.zig");
pub const mouse = @import("mouse.zig");
pub const replay = @import("replay.zig");
pub const sgr = @import("sgr.zig");
pub const width = @import("width.zig");

pub const Cell = cell.Cell;
pub const Color = cell.Color;
pub const Part = cell.Part;
pub const Style = cell.Style;
pub const paletteRgb = cell.paletteRgb;
pub const max_marks = cell.max_marks;

const rstd = @import("rstd");
const zigstd = rstd.zigstd;

test {
    // without libghostty-vt (no `-Dvt`, or a target it does not build for,
    // such as 32-bit x86) only what needs none of it
    if (ghostty.available) {
        zigstd.testRefAllDecls(@This());
        _ = @import("_test/ghostty.zig");
    } else {
        _ = cell;
        _ = sgr;
    }
}
