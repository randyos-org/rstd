//! Splits a terminal's output into what it asks of the screen: text,
//! control characters, and escape, CSI and OSC sequences, after the state
//! machine of DEC's VT500 parser (vt100.net/emu/dec_ansi_parser). Text is
//! decoded from UTF-8; a byte that is not UTF-8 prints as U+FFFD. DCS, SOS,
//! PM and APC strings are read and dropped.
const Parser = @This();

pub const max_params = 16;
pub const max_osc = 512;

pub const Csi = struct {
    /// Missing parameters are 0; `:` separates parameters as `;` does.
    params: []const u16,
    /// `?`, `>`, `<` or `=` before the parameters, or 0.
    private: u8,
    /// The last intermediate byte (0x20 to 0x2f), or 0.
    intermediate: u8,
    final: u8,

    /// Parameter `i`, or `default` where it is missing or 0.
    pub fn param(self: Csi, i: usize, default: u16) u16 {
        if (i >= self.params.len or self.params[i] == 0) return default;
        return self.params[i];
    }
};

pub const Esc = struct { intermediate: u8, final: u8 };

pub const Action = union(enum) {
    print: u21,
    /// A C0 control character (BEL, BS, HT, LF, CR and the like).
    execute: u8,
    esc: Esc,
    csi: Csi,
    /// An OSC string's data, without its ending; at most `max_osc` bytes.
    osc: []const u8,
};

const State = enum { ground, escape, escape_intermediate, csi_entry, csi_param, csi_intermediate, csi_ignore, osc, osc_escape, string, string_escape };

state: State = .ground,
params: [max_params]u16 = undefined,
count: usize = 0,
private: u8 = 0,
intermediate: u8 = 0,
osc_data: [max_osc]u8 = undefined,
osc_len: usize = 0,
utf8: [4]u8 = undefined,
utf8_len: u3 = 0,
utf8_need: u3 = 0,
/// A byte that ended a sequence and must be read again.
again: ?u8 = null,

/// What `byte` completes, if anything; slices in it last until the next call.
pub fn next(self: *Parser, byte: u8) ?Action {
    if (self.utf8_need != 0) {
        if (byte & 0xc0 == 0x80) {
            self.utf8[self.utf8_len] = byte;
            self.utf8_len += 1;
            if (self.utf8_len < self.utf8_need) return null;
            self.utf8_need = 0;
            return .{ .print = decode(self.utf8[0..self.utf8_len]) };
        }
        self.utf8_need = 0;
        self.again = byte;
        return .{ .print = 0xfffd };
    }
    // these end any sequence, from any state
    switch (byte) {
        0x18, 0x1a => {
            self.state = .ground;
            return .{ .execute = byte };
        },
        0x1b => {
            switch (self.state) {
                .osc => {
                    self.state = .osc_escape;
                    return null;
                },
                .string => {
                    self.state = .string_escape;
                    return null;
                },
                else => {},
            }
            self.enter(.escape);
            return null;
        },
        else => {},
    }
    return switch (self.state) {
        .ground => self.ground(byte),
        .escape => self.escape(byte),
        .escape_intermediate => self.escapeIntermediate(byte),
        .csi_entry, .csi_param => self.csiParam(byte),
        .csi_intermediate => self.csiIntermediate(byte),
        .csi_ignore => self.csiIgnore(byte),
        .osc => self.oscByte(byte),
        .osc_escape => self.oscEscape(byte),
        .string => self.stringByte(byte),
        .string_escape => self.stringEscape(byte),
    };
}

/// Feeds `bytes`, calling `sink.act(action)` for each action.
pub fn feed(self: *Parser, bytes: []const u8, sink: anytype) void {
    for (bytes) |b| {
        var byte: ?u8 = b;
        while (byte) |x| {
            byte = null;
            if (self.next(x)) |a| sink.act(a);
            if (self.again) |y| {
                self.again = null;
                byte = y;
            }
        }
    }
}

fn enter(self: *Parser, state: State) void {
    self.state = state;
    self.count = 0;
    self.private = 0;
    self.intermediate = 0;
    self.osc_len = 0;
}

fn ground(self: *Parser, byte: u8) ?Action {
    if (byte < 0x20) return .{ .execute = byte };
    if (byte < 0x7f) return .{ .print = byte };
    if (byte == 0x7f) return null;
    const need: u3 = if (byte & 0xe0 == 0xc0) 2 else if (byte & 0xf0 == 0xe0) 3 else if (byte & 0xf8 == 0xf0) 4 else 0;
    if (need == 0) return .{ .print = 0xfffd };
    self.utf8[0] = byte;
    self.utf8_len = 1;
    self.utf8_need = need;
    return null;
}

fn escape(self: *Parser, byte: u8) ?Action {
    switch (byte) {
        0x00...0x17, 0x19, 0x1c...0x1f => return .{ .execute = byte },
        0x20...0x2f => {
            self.intermediate = byte;
            self.state = .escape_intermediate;
            return null;
        },
        '[' => {
            self.enter(.csi_entry);
            return null;
        },
        ']' => {
            self.enter(.osc);
            return null;
        },
        'P', 'X', '^', '_' => {
            self.enter(.string);
            return null;
        },
        0x7f => return null,
        else => {
            self.state = .ground;
            return .{ .esc = .{ .intermediate = 0, .final = byte } };
        },
    }
}

fn escapeIntermediate(self: *Parser, byte: u8) ?Action {
    switch (byte) {
        0x00...0x17, 0x19, 0x1c...0x1f => return .{ .execute = byte },
        0x20...0x2f => {
            self.intermediate = byte;
            return null;
        },
        0x7f => return null,
        else => {
            self.state = .ground;
            return .{ .esc = .{ .intermediate = self.intermediate, .final = byte } };
        },
    }
}

fn csiParam(self: *Parser, byte: u8) ?Action {
    switch (byte) {
        0x00...0x17, 0x19, 0x1c...0x1f => return .{ .execute = byte },
        '0'...'9' => {
            if (self.count == 0) self.addParam();
            const p = &self.params[self.count - 1];
            p.* = @min(@as(u32, p.*) * 10 + (byte - '0'), 0xffff);
            self.state = .csi_param;
            return null;
        },
        ';', ':' => {
            if (self.count == 0) self.addParam();
            self.addParam();
            if (self.state != .csi_ignore) self.state = .csi_param;
            return null;
        },
        '<'...'?' => {
            if (self.state != .csi_entry) {
                self.state = .csi_ignore;
                return null;
            }
            self.private = byte;
            self.state = .csi_param;
            return null;
        },
        0x20...0x2f => {
            self.intermediate = byte;
            self.state = .csi_intermediate;
            return null;
        },
        0x7f => return null,
        else => return self.dispatch(byte),
    }
}

fn csiIntermediate(self: *Parser, byte: u8) ?Action {
    switch (byte) {
        0x00...0x17, 0x19, 0x1c...0x1f => return .{ .execute = byte },
        0x20...0x2f => {
            self.intermediate = byte;
            return null;
        },
        0x30...0x3f => {
            self.state = .csi_ignore;
            return null;
        },
        0x7f => return null,
        else => return self.dispatch(byte),
    }
}

fn csiIgnore(self: *Parser, byte: u8) ?Action {
    switch (byte) {
        0x00...0x17, 0x19, 0x1c...0x1f => return .{ .execute = byte },
        0x40...0x7e => self.state = .ground,
        else => {},
    }
    return null;
}

fn addParam(self: *Parser) void {
    if (self.count == max_params) {
        self.state = .csi_ignore;
        return;
    }
    self.params[self.count] = 0;
    self.count += 1;
}

fn dispatch(self: *Parser, final: u8) ?Action {
    self.state = .ground;
    return .{ .csi = .{ .params = self.params[0..self.count], .private = self.private, .intermediate = self.intermediate, .final = final } };
}

fn oscByte(self: *Parser, byte: u8) ?Action {
    if (byte == 0x07) return self.oscEnd();
    if (byte < 0x20) return null;
    if (self.osc_len < max_osc) {
        self.osc_data[self.osc_len] = byte;
        self.osc_len += 1;
    }
    return null;
}

fn oscEscape(self: *Parser, byte: u8) ?Action {
    const done = self.oscEnd();
    // ESC \ ends the string; any other ESC starts a sequence of its own
    if (byte != '\\') {
        self.enter(.escape);
        self.again = byte;
    }
    return done;
}

fn oscEnd(self: *Parser) ?Action {
    self.state = .ground;
    return .{ .osc = self.osc_data[0..self.osc_len] };
}

fn stringByte(self: *Parser, byte: u8) ?Action {
    if (byte == 0x07) self.state = .ground;
    return null;
}

fn stringEscape(self: *Parser, byte: u8) ?Action {
    self.state = .ground;
    if (byte != '\\') {
        self.enter(.escape);
        self.again = byte;
    }
    return null;
}

fn decode(s: []const u8) u21 {
    var cp: u21 = switch (s.len) {
        2 => s[0] & 0x1f,
        3 => s[0] & 0x0f,
        else => s[0] & 0x07,
    };
    for (s[1..]) |b| cp = (cp << 6) | (b & 0x3f);
    const min: u21 = switch (s.len) {
        2 => 0x80,
        3 => 0x800,
        else => 0x10000,
    };
    if (cp < min or cp > 0x10ffff or (cp >= 0xd800 and cp <= 0xdfff)) return 0xfffd;
    return cp;
}
