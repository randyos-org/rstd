//! A terminal emulator's core, with no window and no operating system: a
//! parser of a program's output (VT sequences, as xterm reads them), the
//! screen it draws on, and the bytes keys send back. A character's width
//! comes from Unicode's data (`width`), which a build of rstd has only with
//! `-Dunicode-data` (`build/unicode.zig`).

const cell = @import("cell.zig");

pub const History = @import("History.zig");
pub const Parser = @import("Parser.zig");
pub const Screen = @import("Screen.zig");
pub const Selection = @import("Selection.zig");
pub const charset = @import("charset.zig");
pub const keys = @import("keys.zig");
pub const mouse = @import("mouse.zig");
pub const sgr = @import("sgr.zig");
pub const width = @import("unicode/width.zig");

pub const Cell = cell.Cell;
pub const Color = cell.Color;
pub const Part = cell.Part;
pub const Style = cell.Style;
pub const paletteRgb = cell.paletteRgb;
pub const max_marks = cell.max_marks;

const zigstd = @import("../zigstd.zig");

test {
    zigstd.testRefAllDecls(@This());
}
