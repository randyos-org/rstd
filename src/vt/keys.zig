//! The bytes a terminal sends a program for a key, as libghostty-vt's key
//! encoder makes them from the terminal's modes (`key/encoder.h`): xterm's,
//! with modifyOtherKeys and the Kitty keyboard protocol when the program
//! asks for them, and Windows' key records (win32-input-mode) when the
//! host turns them on.
const std = @import("std");
const ghostty = @import("ghostty.zig");

const c = ghostty.c;
const Allocator = std.mem.Allocator;

/// A key by its place on a US keyboard (W3C's `code`), as libghostty-vt
/// names them (`GhosttyKey`).
pub const Key = enum {
    unidentified,
    backquote,
    backslash,
    bracket_left,
    bracket_right,
    comma,
    digit_0,
    digit_1,
    digit_2,
    digit_3,
    digit_4,
    digit_5,
    digit_6,
    digit_7,
    digit_8,
    digit_9,
    equal,
    a,
    b,
    c,
    d,
    e,
    f,
    g,
    h,
    i,
    j,
    k,
    l,
    m,
    n,
    o,
    p,
    q,
    r,
    s,
    t,
    u,
    v,
    w,
    x,
    y,
    z,
    minus,
    period,
    quote,
    semicolon,
    slash,
    alt_left,
    alt_right,
    backspace,
    caps_lock,
    context_menu,
    control_left,
    control_right,
    enter,
    meta_left,
    meta_right,
    shift_left,
    shift_right,
    space,
    tab,
    delete,
    end,
    home,
    insert,
    page_down,
    page_up,
    arrow_down,
    arrow_left,
    arrow_right,
    arrow_up,
    num_lock,
    numpad_0,
    numpad_1,
    numpad_2,
    numpad_3,
    numpad_4,
    numpad_5,
    numpad_6,
    numpad_7,
    numpad_8,
    numpad_9,
    numpad_add,
    numpad_decimal,
    numpad_divide,
    numpad_enter,
    numpad_multiply,
    numpad_subtract,
    escape,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    f13,
    f14,
    f15,
    f16,
    f17,
    f18,
    f19,
    f20,
    f21,
    f22,
    f23,
    f24,
    print_screen,
    scroll_lock,
    pause,

    fn code(self: Key) c.GhosttyKey {
        return switch (self) {
            inline else => |k| @field(c, "GHOSTTY_KEY_" ++ upper(@tagName(k))),
        };
    }
};

fn upper(comptime s: []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(10_000);
        var b: [s.len]u8 = undefined;
        for (s, &b) |ch, *o| o.* = std.ascii.toUpper(ch);
        const out = b;
        return &out;
    }
}

pub const Mods = struct {
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
    super: bool = false,
    /// Alt and Ctrl held are the right ones; only Windows' key records tell.
    alt_right: bool = false,
    ctrl_right: bool = false,
    caps_lock: bool = false,
    num_lock: bool = false,
};

/// A key as Windows' message gave it, for its key records; without it the
/// encoder guesses the codes from the key and the text.
pub const Win32 = struct {
    /// The virtual-key code; 0 to have it guessed.
    code: u8,
    /// 0 to have it guessed.
    scan: u8 = 0,
    extended: bool = false,
    /// The UTF-16 unit the key typed, a control character too, 0 for none;
    /// null to have it guessed.
    char: ?u16 = null,
};

pub const Action = enum { press, release, repeat };

pub const Event = struct {
    action: Action = .press,
    key: Key,
    mods: Mods = .{},
    /// What the key types, in UTF-8: with Ctrl, the character it types
    /// without it (`c` for Ctrl+C); never a control character; empty for
    /// none.
    text: []const u8 = "",
    /// The character the key types without Shift and the rest; 0 for none.
    unshifted: u21 = 0,
    win32: ?Win32 = null,
};

/// A key encoder and the event it encodes, the library's.
pub const Encoder = struct {
    encoder: c.GhosttyKeyEncoder = null,
    event: c.GhosttyKeyEvent = null,

    /// With the library's allocator, which outlives it.
    pub fn init(lib_gpa: *const c.GhosttyAllocator) ghostty.Error!Encoder {
        var self: Encoder = .{};
        errdefer self.deinit();
        try ghostty.check(c.ghostty_key_encoder_new(lib_gpa, &self.encoder));
        try ghostty.check(c.ghostty_key_event_new(lib_gpa, &self.event));
        return self;
    }

    pub fn deinit(self: *Encoder) void {
        c.ghostty_key_event_free(self.event);
        c.ghostty_key_encoder_free(self.encoder);
        self.* = .{};
    }

    /// The bytes of `ev` for the program of terminal `t`, as its modes
    /// ask, as Windows' key records if `win32`, into `buf` (128 bytes
    /// suffice); empty for a key that sends nothing, or past `buf`.
    pub fn encode(self: *Encoder, t: c.GhosttyTerminal, win32: bool, buf: []u8, ev: Event) []const u8 {
        _ = c.ghostty_key_encoder_set_from_terminal(self.encoder, t);
        _ = c.ghostty_key_encoder_set(self.encoder, c.GHOSTTY_KEY_ENCODER_OPT_WIN32_INPUT, &win32);
        const e = self.event;
        _ = c.ghostty_key_event_set_action(e, switch (ev.action) {
            .press => c.GHOSTTY_KEY_ACTION_PRESS,
            .release => c.GHOSTTY_KEY_ACTION_RELEASE,
            .repeat => c.GHOSTTY_KEY_ACTION_REPEAT,
        });
        _ = c.ghostty_key_event_set_key(e, ev.key.code());
        _ = c.ghostty_key_event_set_mods(e, modsOf(ev.mods));
        _ = c.ghostty_key_event_set_utf8(e, .{ .ptr = ev.text.ptr, .len = ev.text.len });
        // the event keeps a pointer to the text, which is the caller's
        defer _ = c.ghostty_key_event_set_utf8(e, .{});
        _ = c.ghostty_key_event_set_unshifted_codepoint(e, ev.unshifted);
        // the event keeps its codes too
        _ = c.ghostty_key_event_set_win32(e, if (ev.win32) |w| .{
            .virtual_key = w.code,
            .scan_code = w.scan,
            .extended = w.extended,
            .has_unicode_char = w.char != null,
            .unicode_char = w.char orelse 0,
        } else .{});
        var n: usize = 0;
        if (c.ghostty_key_encoder_encode(self.encoder, e, buf.ptr, buf.len, &n) != c.GHOSTTY_SUCCESS) return buf[0..0];
        return buf[0..n];
    }
};

pub fn modsOf(m: Mods) c.GhosttyMods {
    var out: c.GhosttyMods = 0;
    if (m.shift) out |= c.GHOSTTY_MODS_SHIFT;
    if (m.ctrl) out |= c.GHOSTTY_MODS_CTRL;
    if (m.alt) out |= c.GHOSTTY_MODS_ALT;
    if (m.super) out |= c.GHOSTTY_MODS_SUPER;
    if (m.alt and m.alt_right) out |= c.GHOSTTY_MODS_ALT_SIDE;
    if (m.ctrl and m.ctrl_right) out |= c.GHOSTTY_MODS_CTRL_SIDE;
    if (m.caps_lock) out |= c.GHOSTTY_MODS_CAPS_LOCK;
    if (m.num_lock) out |= c.GHOSTTY_MODS_NUM_LOCK;
    return out;
}
