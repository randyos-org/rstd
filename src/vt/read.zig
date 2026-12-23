//! Reading a terminal's lines out of libghostty-vt into `Cell`s, through
//! grid references (`grid_ref.h`): a cell's character and the code points
//! joined to it, the part of a wide character it holds, and its look.

const std = @import("std");
const ghostty = @import("ghostty.zig");
const cell = @import("cell.zig");

const c = ghostty.c;
const Cell = cell.Cell;
const Style = cell.Style;
const Color = cell.Color;

/// The reference to the cell at column `x` of line `y`, counted from the
/// top of the history kept (`GHOSTTY_POINT_TAG_SCREEN`); null past the grid.
pub fn ref(t: c.GhosttyTerminal, x: u16, y: u32) ?c.GhosttyGridRef {
    const p: c.GhosttyPoint = .{ .tag = c.GHOSTTY_POINT_TAG_SCREEN, .value = .{ .coordinate = .{ .x = x, .y = y } } };
    var r: c.GhosttyGridRef = .{};
    if (c.ghostty_terminal_grid_ref(t, p, &r) != c.GHOSTTY_SUCCESS) return null;
    return r;
}

/// Line `y`'s `columns` cells into `out`.
pub fn line(t: c.GhosttyTerminal, y: u32, out: []Cell) void {
    for (out, 0..) |*o, x| {
        o.* = if (ref(t, @intCast(x), y)) |r| cellOf(&r) else .{};
    }
}

/// Whether line `y` wrapped at the right edge into the next.
pub fn wrapped(t: c.GhosttyTerminal, y: u32) bool {
    const r = ref(t, 0, y) orelse return false;
    var row: c.GhosttyRow = 0;
    if (c.ghostty_grid_ref_row(&r, &row) != c.GHOSTTY_SUCCESS) return false;
    var wrap = false;
    _ = c.ghostty_row_get(row, c.GHOSTTY_ROW_DATA_WRAP, &wrap);
    return wrap;
}

/// Which part of a character the cell at `r` holds.
pub fn partOf(r: *const c.GhosttyGridRef) cell.Part {
    var raw: c.GhosttyCell = 0;
    return if (c.ghostty_grid_ref_cell(r, &raw) == c.GHOSTTY_SUCCESS) part(raw) else .whole;
}

fn part(raw: c.GhosttyCell) cell.Part {
    var wide: c.GhosttyCellWide = c.GHOSTTY_CELL_WIDE_NARROW;
    _ = c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_WIDE, &wide);
    return switch (wide) {
        c.GHOSTTY_CELL_WIDE_WIDE => .left,
        c.GHOSTTY_CELL_WIDE_SPACER_TAIL => .right,
        c.GHOSTTY_CELL_WIDE_SPACER_HEAD => .pad,
        else => .whole,
    };
}

pub fn cellOf(r: *const c.GhosttyGridRef) Cell {
    var raw: c.GhosttyCell = 0;
    if (c.ghostty_grid_ref_cell(r, &raw) != c.GHOSTTY_SUCCESS) return .{};
    var out: Cell = .{};
    var tag: c.GhosttyCellContentTag = c.GHOSTTY_CELL_CONTENT_CODEPOINT;
    _ = c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_CONTENT_TAG, &tag);
    out.part = part(raw);
    _ = c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_HAS_HYPERLINK, &out.link);
    var styled = false;
    _ = c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_HAS_STYLING, &styled);
    if (styled) {
        var s: c.GhosttyStyle = .{};
        if (c.ghostty_grid_ref_style(r, &s) == c.GHOSTTY_SUCCESS) out.style = styleOf(&s);
    }
    switch (tag) {
        c.GHOSTTY_CELL_CONTENT_CODEPOINT => {
            var cp: u32 = 0;
            _ = c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_CODEPOINT, &cp);
            if (cp != 0) out.char = codepoint(cp);
        },
        c.GHOSTTY_CELL_CONTENT_CODEPOINT_GRAPHEME => graphemes(r, &out),
        // a blank of a color, as erasing in a background leaves it
        c.GHOSTTY_CELL_CONTENT_BG_COLOR_PALETTE => {
            var i: c.GhosttyColorPaletteIndex = 0;
            _ = c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_COLOR_PALETTE, &i);
            out.style.bg = .{ .index = i };
        },
        c.GHOSTTY_CELL_CONTENT_BG_COLOR_RGB => {
            var v: c.GhosttyColorRgb = .{};
            _ = c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_COLOR_RGB, &v);
            out.style.bg = .{ .rgb = .{ v.r, v.g, v.b } };
        },
        else => {},
    }
    return out;
}

/// The cluster of the cell at `r`: its first code point, and up to
/// `max_marks` of those joined to it (the rest are dropped).
fn graphemes(r: *const c.GhosttyGridRef, out: *Cell) void {
    var buf: [64]u32 = undefined;
    var n: usize = 0;
    // a longer cluster keeps only its first code point
    if (c.ghostty_grid_ref_graphemes(r, &buf, buf.len, &n) != c.GHOSTTY_SUCCESS or n == 0) {
        var raw: c.GhosttyCell = 0;
        var cp: u32 = 0;
        if (c.ghostty_grid_ref_cell(r, &raw) == c.GHOSTTY_SUCCESS) _ = c.ghostty_cell_get(raw, c.GHOSTTY_CELL_DATA_CODEPOINT, &cp);
        if (cp != 0) out.char = codepoint(cp);
        return;
    }
    out.char = codepoint(buf[0]);
    const k = @min(n - 1, cell.max_marks);
    for (out.marks[0..k], buf[1..][0..k]) |*m, v| m.* = codepoint(v);
}

fn codepoint(v: u32) u21 {
    return if (v <= 0x10ffff) @intCast(v) else 0xfffd;
}

/// libghostty-vt's style (`style.h`) as `Style`.
pub fn styleOf(s: *const c.GhosttyStyle) Style {
    const f = s.flags;
    return .{
        .fg = colorOf(s.fg_color),
        .bg = colorOf(s.bg_color),
        .bold = f & c.GHOSTTY_STYLE_FLAG_BOLD != 0,
        .faint = f & c.GHOSTTY_STYLE_FLAG_FAINT != 0,
        .italic = f & c.GHOSTTY_STYLE_FLAG_ITALIC != 0,
        .underline = f & c.GHOSTTY_STYLE_UNDERLINE_MASK != 0,
        .blink = f & c.GHOSTTY_STYLE_FLAG_BLINK != 0,
        .inverse = f & c.GHOSTTY_STYLE_FLAG_INVERSE != 0,
        .hidden = f & c.GHOSTTY_STYLE_FLAG_INVISIBLE != 0,
        .strike = f & c.GHOSTTY_STYLE_FLAG_STRIKETHROUGH != 0,
    };
}

fn colorOf(v: c.GhosttyStyleColor) Color {
    return switch (v.tag) {
        c.GHOSTTY_STYLE_COLOR_PALETTE => .{ .index = v.value.palette },
        c.GHOSTTY_STYLE_COLOR_RGB => .{ .rgb = .{ v.value.rgb.r, v.value.rgb.g, v.value.rgb.b } },
        else => .default,
    };
}
