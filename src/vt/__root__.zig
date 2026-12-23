//! A terminal emulator's core, with no window and no operating system: a
//! parser of a program's output (VT sequences, as xterm reads them), the
//! screen it draws on, and the bytes keys send back.

const cell = @import("cell.zig");

pub const History = @import("History.zig");
pub const Parser = @import("Parser.zig");
pub const Screen = @import("Screen.zig");
pub const Selection = @import("Selection.zig");
pub const charset = @import("charset.zig");
pub const keys = @import("keys.zig");
pub const mouse = @import("mouse.zig");
pub const sgr = @import("sgr.zig");

pub const Cell = cell.Cell;
pub const Color = cell.Color;
pub const Style = cell.Style;
pub const paletteRgb = cell.paletteRgb;

const zigstd = @import("../zigstd.zig");

test {
    zigstd.testRefAllDecls(@This());
}
