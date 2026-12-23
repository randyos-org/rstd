//! Mouse reporting: which of the mouse's doings a program asked for
//! (`CSI ? 9 h`, 1000, 1002, 1003) and the bytes a terminal sends it for
//! one, in xterm's encodings, the first (`CSI M`) and SGR's (1006), as
//! xterm's `ctlseqs` describes them ("Mouse Tracking").
const std = @import("std");

/// What is reported (`CSI ? Ps h`): presses (9), presses and releases
/// (1000), and moves too while a button is held (1002) or always (1003).
pub const Tracking = enum { off, x10, normal, button, any };

pub const Button = enum { left, middle, right, none, wheel_up, wheel_down };

pub const Kind = enum { press, release, move };

pub const Event = struct {
    kind: Kind,
    /// The button pressed or released, or held while moving; `none` for a
    /// move with none.
    button: Button,
    /// The cell, from 0.
    column: u16,
    row: u16,
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
};

/// The bytes of `ev` under `tracking`, in the SGR encoding if `sgr`, into
/// `buf` (32 bytes suffice); empty when it is not reported.
pub fn encode(buf: []u8, ev: Event, tracking: Tracking, sgr: bool) []const u8 {
    const wheel = ev.button == .wheel_up or ev.button == .wheel_down;
    switch (tracking) {
        .off => return "",
        .x10 => if (ev.kind != .press or wheel) return "",
        .normal => if (ev.kind == .move) return "",
        .button => if (ev.kind == .move and ev.button == .none) return "",
        .any => {},
    }
    // a wheel has no release
    if (wheel and ev.kind != .press) return "";
    var code: u8 = switch (ev.button) {
        .left => 0,
        .middle => 1,
        .right => 2,
        .none => 3,
        .wheel_up => 64,
        .wheel_down => 65,
    };
    // the first encoding cannot say which button was let go
    if (ev.kind == .release and !sgr) code = 3;
    if (ev.kind == .move) code += 32;
    if (tracking != .x10) {
        if (ev.shift) code += 4;
        if (ev.alt) code += 8;
        if (ev.ctrl) code += 16;
    }
    const x = @as(u32, ev.column) + 1;
    const y = @as(u32, ev.row) + 1;
    if (sgr) {
        const final: u8 = if (ev.kind == .release) 'm' else 'M';
        return std.fmt.bufPrint(buf, "\x1b[<{d};{d};{d}{c}", .{ code, x, y, final }) catch "";
    }
    // one byte each, past 32: cells beyond 223 cannot be said
    if (x > 223 or y > 223) return "";
    if (buf.len < 6) return "";
    buf[0..3].* = "\x1b[M".*;
    buf[3] = 32 + code;
    buf[4] = @intCast(32 + x);
    buf[5] = @intCast(32 + y);
    return buf[0..6];
}
