//! Mouse reporting: which of the mouse's doings a program asked for
//! (`CSI ? 9 h`, 1000, 1002, 1003), and the bytes a terminal sends it for
//! one, as libghostty-vt's mouse encoder makes them from the terminal's
//! modes (`mouse/encoder.h`): xterm's encodings, SGR's (1006), URXVT's
//! and UTF-8's.
const std = @import("std");
const rstd = @import("rstd");
const ghostty = @import("ghostty.zig");
const keys = rstd.vt.keys;

const c = ghostty.c;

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

/// The side of a cell the encoder is told, in its pixels.
const cell_px = 2;

/// A mouse encoder and the event it encodes, the library's.
pub const Encoder = struct {
    encoder: c.GhosttyMouseEncoder = null,
    event: c.GhosttyMouseEvent = null,

    /// With the library's allocator, which outlives it.
    pub fn init(lib_gpa: *const c.GhosttyAllocator) ghostty.Error!Encoder {
        var self: Encoder = .{};
        errdefer self.deinit();
        try ghostty.check(c.ghostty_mouse_encoder_new(lib_gpa, &self.encoder));
        try ghostty.check(c.ghostty_mouse_event_new(lib_gpa, &self.event));
        return self;
    }

    pub fn deinit(self: *Encoder) void {
        c.ghostty_mouse_event_free(self.event);
        c.ghostty_mouse_encoder_free(self.encoder);
        self.* = .{};
    }

    /// The bytes of `ev` for the program of terminal `t`, of `columns` by
    /// `rows` cells, as its modes ask, into `buf` (128 bytes suffice);
    /// empty when it is not reported, or past `buf`.
    pub fn encode(self: *Encoder, t: c.GhosttyTerminal, columns: u16, rows: u16, buf: []u8, ev: Event) []const u8 {
        const e = self.event;
        _ = c.ghostty_mouse_encoder_set_from_terminal(self.encoder, t);
        var size: c.GhosttyMouseEncoderSize = .{
            .size = @sizeOf(c.GhosttyMouseEncoderSize),
            .screen_width = @as(u32, columns) * cell_px,
            .screen_height = @as(u32, rows) * cell_px,
            .cell_width = cell_px,
            .cell_height = cell_px,
        };
        _ = c.ghostty_mouse_encoder_set(self.encoder, c.GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size);
        const held = ev.kind == .move and ev.button != .none;
        _ = c.ghostty_mouse_encoder_set(self.encoder, c.GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &held);
        _ = c.ghostty_mouse_event_set_action(e, switch (ev.kind) {
            .press => c.GHOSTTY_MOUSE_ACTION_PRESS,
            .release => c.GHOSTTY_MOUSE_ACTION_RELEASE,
            .move => c.GHOSTTY_MOUSE_ACTION_MOTION,
        });
        if (ev.button == .none) {
            _ = c.ghostty_mouse_event_clear_button(e);
        } else {
            _ = c.ghostty_mouse_event_set_button(e, switch (ev.button) {
                .left => c.GHOSTTY_MOUSE_BUTTON_LEFT,
                .middle => c.GHOSTTY_MOUSE_BUTTON_MIDDLE,
                .right => c.GHOSTTY_MOUSE_BUTTON_RIGHT,
                .wheel_up => c.GHOSTTY_MOUSE_BUTTON_FOUR,
                .wheel_down, .none => c.GHOSTTY_MOUSE_BUTTON_FIVE,
            });
        }
        _ = c.ghostty_mouse_event_set_mods(e, keys.modsOf(.{ .shift = ev.shift, .alt = ev.alt, .ctrl = ev.ctrl }));
        // the middle of the cell
        const mid: f32 = cell_px / 2;
        _ = c.ghostty_mouse_event_set_position(e, .{
            .x = @as(f32, @floatFromInt(ev.column)) * cell_px + mid,
            .y = @as(f32, @floatFromInt(ev.row)) * cell_px + mid,
        });
        var n: usize = 0;
        if (c.ghostty_mouse_encoder_encode(self.encoder, e, buf.ptr, buf.len, &n) != c.GHOSTTY_SUCCESS) return buf[0..0];
        return buf[0..n];
    }
};
