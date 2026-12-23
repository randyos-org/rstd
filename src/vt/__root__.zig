//! A terminal emulator's core, with no window and no operating system: the
//! screen a program's output draws on, read by libghostty-vt (`ghostty.zig`,
//! which a build of rstd has only with `-Dvt`, `build/vt.zig`), the text
//! selected on it, and the bytes keys and the mouse send back, which
//! libghostty-vt's encoders make (`keys`, `mouse`). A character's
//! width comes from Unicode's data (`width`), which a build of rstd has only
//! with `-Dunicode-data` (`build/unicode.zig`).

const cell = @import("cell.zig");
const ghostty = @import("ghostty.zig");

pub const History = @import("History.zig");
pub const Screen = @import("Screen.zig");
pub const Selection = @import("Selection.zig");
pub const keys = @import("keys.zig");
pub const mouse = @import("mouse.zig");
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
    if (ghostty.available) _ = @import("_test/ghostty.zig");
}
