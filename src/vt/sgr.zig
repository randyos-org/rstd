//! Select Graphic Rendition (`CSI ... m`): the parameters' changes to the
//! style of the text printed after them.
const cell = @import("cell.zig");

const Style = cell.Style;
const Color = cell.Color;

/// `style` after the parameters `params` (none is a reset).
pub fn apply(style: Style, params: []const u16) Style {
    var s = style;
    if (params.len == 0) return .{};
    var i: usize = 0;
    while (i < params.len) : (i += 1) {
        const p = params[i];
        switch (p) {
            0 => s = .{},
            1 => s.bold = true,
            2 => s.faint = true,
            3 => s.italic = true,
            4, 21 => s.underline = true,
            5, 6 => s.blink = true,
            7 => s.inverse = true,
            8 => s.hidden = true,
            9 => s.strike = true,
            22 => {
                s.bold = false;
                s.faint = false;
            },
            23 => s.italic = false,
            24 => s.underline = false,
            25 => s.blink = false,
            27 => s.inverse = false,
            28 => s.hidden = false,
            29 => s.strike = false,
            30...37 => s.fg = .{ .index = @intCast(p - 30) },
            38 => s.fg = extended(params, &i) orelse s.fg,
            39 => s.fg = .default,
            40...47 => s.bg = .{ .index = @intCast(p - 40) },
            48 => s.bg = extended(params, &i) orelse s.bg,
            49 => s.bg = .default,
            90...97 => s.fg = .{ .index = @intCast(p - 90 + 8) },
            100...107 => s.bg = .{ .index = @intCast(p - 100 + 8) },
            else => {},
        }
    }
    return s;
}

/// The color of `38;5;N` or `38;2;R;G;B` at `i.*`, moving `i` past it.
fn extended(params: []const u16, i: *usize) ?Color {
    if (i.* + 1 >= params.len) return null;
    switch (params[i.* + 1]) {
        5 => {
            if (i.* + 2 >= params.len) return null;
            i.* += 2;
            return .{ .index = @truncate(params[i.*]) };
        },
        2 => {
            if (i.* + 4 >= params.len) return null;
            const c: Color = .{ .rgb = .{ @truncate(params[i.* + 2]), @truncate(params[i.* + 3]), @truncate(params[i.* + 4]) } };
            i.* += 4;
            return c;
        },
        else => return null,
    }
}
