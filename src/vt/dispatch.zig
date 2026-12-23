//! What the parser's actions do to a screen: the control characters, and
//! the escape, CSI and OSC sequences of xterm's that programs use most.
//! The rest are read and passed over.
const std = @import("std");
const Parser = @import("Parser.zig");
const Screen = @import("Screen.zig");
const charset = @import("charset.zig");
const mouse = @import("mouse.zig");
const sgr = @import("sgr.zig");

pub fn act(s: *Screen, action: Parser.Action) void {
    switch (action) {
        .print => |c| s.print(c),
        .execute => |c| execute(s, c),
        .esc => |e| esc(s, e),
        .csi => |c| csi(s, c),
        .osc => |o| osc(s, o),
    }
}

fn execute(s: *Screen, c: u8) void {
    switch (c) {
        0x07 => s.bell = true,
        0x08 => s.backspace(),
        0x09 => s.tab(1),
        0x0a, 0x0b, 0x0c => s.lineFeed(),
        0x0d => s.carriageReturn(),
        0x0e => s.cursor.shifted_out = true,
        0x0f => s.cursor.shifted_out = false,
        else => {},
    }
}

fn esc(s: *Screen, e: Parser.Esc) void {
    // G0 and G1; the 94-character sets of G2 and G3 are passed over
    switch (e.intermediate) {
        0 => {},
        '(', ')' => {
            if (charset.ofFinal(e.final)) |set| s.cursor.charsets[@intFromBool(e.intermediate == ')')] = set;
            return;
        },
        else => return,
    }
    switch (e.final) {
        '7' => s.saveCursor(),
        '8' => s.restoreCursor(),
        'D' => s.lineFeed(),
        'E' => {
            s.carriageReturn();
            s.lineFeed();
        },
        'M' => s.reverseIndex(),
        'c' => s.reset(),
        else => {},
    }
}

fn csi(s: *Screen, c: Parser.Csi) void {
    if (c.private == '?') return privateMode(s, c);
    if (c.private == 0 and c.intermediate == ' ' and c.final == 'q') return cursorStyle(s, c.param(0, 0));
    if (c.private != 0 or c.intermediate != 0) return;
    const n = c.param(0, 1);
    switch (c.final) {
        '@' => s.insertChars(n),
        'A' => s.moveRows(-@as(i32, n)),
        'B', 'e' => s.moveRows(n),
        'C', 'a' => s.moveColumns(n),
        'D' => s.moveColumns(-@as(i32, n)),
        'E' => {
            s.moveRows(n);
            s.carriageReturn();
        },
        'F' => {
            s.moveRows(-@as(i32, n));
            s.carriageReturn();
        },
        'G', '`' => s.moveTo(rowInRegion(s), n - 1),
        'H', 'f' => s.moveTo(n - 1, c.param(1, 1) - 1),
        'I' => s.tab(n),
        'J' => if (erase(c)) |w| s.eraseInDisplay(w) else if (c.param(0, 0) == 3) s.history.clear(),
        'K' => if (erase(c)) |w| s.eraseInLine(w),
        'L' => s.insertLines(n),
        'M' => s.deleteLines(n),
        'P' => s.deleteChars(n),
        'S' => s.scrollUp(n),
        'T' => s.scrollDown(n),
        'X' => s.eraseChars(n),
        'Z' => s.backTab(n),
        'd' => s.moveTo(n - 1, s.cursor.column),
        'h' => ansiMode(s, c, true),
        'l' => ansiMode(s, c, false),
        'm' => s.cursor.style = sgr.apply(s.cursor.style, c.params),
        'n' => report(s, c.param(0, 0)),
        'c' => if (c.param(0, 0) == 0) s.reply("\x1b[?1;2c"),
        'r' => s.setRegion(n - 1, c.param(1, s.rows) - 1),
        's' => s.saveCursor(),
        'u' => s.restoreCursor(),
        else => {},
    }
}

/// The cursor's row as `moveTo` counts it.
fn rowInRegion(s: *const Screen) u16 {
    return if (s.cursor.origin) s.cursor.row -| s.top else s.cursor.row;
}

fn erase(c: Parser.Csi) ?Screen.Erase {
    return switch (c.param(0, 0)) {
        0 => .after,
        1 => .before,
        2 => .all,
        else => null,
    };
}

fn report(s: *Screen, what: u16) void {
    switch (what) {
        5 => s.reply("\x1b[0n"),
        6 => {
            var buf: [32]u8 = undefined;
            const r = std.fmt.bufPrint(&buf, "\x1b[{d};{d}R", .{ rowInRegion(s) + 1, s.cursor.column + 1 }) catch return;
            s.reply(r);
        },
        else => {},
    }
}

fn ansiMode(s: *Screen, c: Parser.Csi, on: bool) void {
    for (c.params) |p| {
        if (p == 4) s.modes.insert = on;
    }
}

fn privateMode(s: *Screen, c: Parser.Csi) void {
    const on = switch (c.final) {
        'h' => true,
        'l' => false,
        else => return,
    };
    for (c.params) |p| switch (p) {
        1 => s.modes.application_cursor = on,
        6 => {
            s.cursor.origin = on;
            s.moveTo(0, 0);
        },
        7 => s.modes.autowrap = on,
        12 => s.modes.cursor_blink = on,
        25 => s.modes.cursor_visible = on,
        47, 1047 => s.useAlternate(on, false),
        1049 => s.useAlternate(on, true),
        9 => track(s, .x10, on),
        1000 => track(s, .normal, on),
        1002 => track(s, .button, on),
        1003 => track(s, .any, on),
        1006 => s.modes.mouse_sgr = on,
        1004 => s.modes.focus_events = on,
        2004 => s.modes.bracketed_paste = on,
        else => {},
    };
}

/// Mouse tracking `t` on, or off if it is the one on.
fn track(s: *Screen, t: mouse.Tracking, on: bool) void {
    if (on) s.modes.mouse = t else if (s.modes.mouse == t) s.modes.mouse = .off;
}

/// DECSCUSR: 1 to 6 a blinking or steady block, underline or bar; 0 the defaults.
fn cursorStyle(s: *Screen, ps: u16) void {
    if (ps > 6) return;
    if (ps == 0) {
        const d: Screen.Modes = .{};
        s.modes.cursor_shape = d.cursor_shape;
        s.modes.cursor_blink = d.cursor_blink;
        return;
    }
    s.modes.cursor_shape = switch ((ps + 1) / 2) {
        1 => .block,
        2 => .underline,
        else => .bar,
    };
    s.modes.cursor_blink = ps % 2 == 1;
}

fn osc(s: *Screen, data: []const u8) void {
    const semi = std.mem.findScalar(u8, data, ';') orelse return;
    const what = data[0..semi];
    if (std.mem.eql(u8, what, "0") or std.mem.eql(u8, what, "2")) s.setTitle(data[semi + 1 ..]);
}
