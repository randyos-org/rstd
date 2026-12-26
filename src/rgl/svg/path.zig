//! SVG path data read into pen moves: every command, absolute and relative,
//! repeated without its letter, smooth curves reflected, arcs made cubic.
//! The number and command grammar follows fontello/svgpath
//! `lib/path_parse.js` (MIT, Copyright (C) 2013-2015 by Vitaly Puzrin).

const std = @import("std");
const outline = @import("../font/outline/__root__.zig");
const types = @import("types.zig");
const arc = @import("arc.zig");
const xml = @import("../../xml.zig");

const Allocator = std.mem.Allocator;
const V2 = outline.V2;
const Command = types.Command;

/// Draws in an element's coordinates and records the moves through its
/// transform. After a close, the next move starts at the closed one's start.
pub const Pen = struct {
    gpa: Allocator,
    m: outline.Affine,
    commands: std.ArrayList(Command) = .empty,
    start: V2 = .{ 0, 0 },
    cur: V2 = .{ 0, 0 },
    open: bool = false,

    pub fn moveTo(self: *Pen, p: V2) Allocator.Error!void {
        try self.commands.append(self.gpa, .{ .move = self.m.apply(p) });
        self.open = true;
        self.start = p;
        self.cur = p;
    }

    pub fn lineTo(self: *Pen, p: V2) Allocator.Error!void {
        try self.begin();
        try self.commands.append(self.gpa, .{ .line = self.m.apply(p) });
        self.cur = p;
    }

    pub fn quadTo(self: *Pen, c: V2, p: V2) Allocator.Error!void {
        try self.begin();
        try self.commands.append(self.gpa, .{ .quad = .{ self.m.apply(c), self.m.apply(p) } });
        self.cur = p;
    }

    pub fn cubicTo(self: *Pen, c1: V2, c2: V2, p: V2) Allocator.Error!void {
        try self.begin();
        try self.commands.append(self.gpa, .{ .cubic = .{ self.m.apply(c1), self.m.apply(c2), self.m.apply(p) } });
        self.cur = p;
    }

    /// An elliptical arc as SVG's `A`; one that is a line is drawn as one.
    pub fn arcTo(self: *Pen, radii: V2, rotation: f64, large: bool, sweep: bool, p: V2) Allocator.Error!void {
        var buf: [4]arc.Cubic = undefined;
        const cubics = arc.toCubics(self.cur, p, radii, rotation, large, sweep, &buf);
        if (cubics.len == 0) return self.lineTo(p);
        for (cubics) |c| try self.cubicTo(c[0], c[1], c[2]);
    }

    pub fn close(self: *Pen) Allocator.Error!void {
        if (!self.open) return;
        try self.commands.append(self.gpa, .close);
        self.open = false;
        self.cur = self.start;
    }

    fn begin(self: *Pen) Allocator.Error!void {
        if (!self.open) try self.moveTo(self.cur);
    }
};

pub const Error = Allocator.Error || error{PathInvalid};

/// Draws the path data `d` with `pen`.
pub fn draw(pen: *Pen, d: []const u8) Error!void {
    var s: Scanner = .{ .s = d };
    s.spaces();
    // the control of the last curve, to reflect for `S` and `T`
    var cubic_ctrl: ?V2 = null;
    var quad_ctrl: ?V2 = null;
    var first = true;
    while (s.i < d.len) {
        var cmd = d[s.i];
        const count = paramCount(cmd) orelse return error.PathInvalid;
        if (first and cmd | 0x20 != 'm') return error.PathInvalid;
        first = false;
        s.i += 1;
        s.spaces();
        if (count == 0) {
            try pen.close();
            cubic_ctrl = null;
            quad_ctrl = null;
            continue;
        }
        while (true) {
            var v: [7]f64 = undefined;
            for (0..count) |k| {
                v[k] = if (cmd | 0x20 == 'a' and (k == 3 or k == 4)) try s.flag() else try s.number();
                s.separator();
            }
            const rel = cmd >= 'a';
            const base: V2 = if (rel) pen.cur else .{ 0, 0 };
            var next_cubic: ?V2 = null;
            var next_quad: ?V2 = null;
            switch (cmd | 0x20) {
                'm' => {
                    try pen.moveTo(base + V2{ v[0], v[1] });
                    // more pairs after a move are lines
                    cmd = if (rel) 'l' else 'L';
                },
                'l' => try pen.lineTo(base + V2{ v[0], v[1] }),
                'h' => try pen.lineTo(.{ v[0] + base[0], pen.cur[1] }),
                'v' => try pen.lineTo(.{ pen.cur[0], v[0] + base[1] }),
                'c' => {
                    const c2 = base + V2{ v[2], v[3] };
                    next_cubic = c2;
                    try pen.cubicTo(base + V2{ v[0], v[1] }, c2, base + V2{ v[4], v[5] });
                },
                's' => {
                    const c1 = reflect(pen.cur, cubic_ctrl);
                    const c2 = base + V2{ v[0], v[1] };
                    next_cubic = c2;
                    try pen.cubicTo(c1, c2, base + V2{ v[2], v[3] });
                },
                'q' => {
                    const c = base + V2{ v[0], v[1] };
                    next_quad = c;
                    try pen.quadTo(c, base + V2{ v[2], v[3] });
                },
                't' => {
                    const c = reflect(pen.cur, quad_ctrl);
                    next_quad = c;
                    try pen.quadTo(c, base + V2{ v[0], v[1] });
                },
                'a' => try pen.arcTo(.{ v[0], v[1] }, v[2], v[3] != 0, v[4] != 0, base + V2{ v[5], v[6] }),
                else => unreachable,
            }
            cubic_ctrl = next_cubic;
            quad_ctrl = next_quad;
            if (s.i >= d.len or !isNumberStart(d[s.i])) break;
        }
    }
}

/// The control point `c` reflected through `p`, or `p` with none.
fn reflect(p: V2, c: ?V2) V2 {
    const ctrl = c orelse return p;
    return p + p - ctrl;
}

fn paramCount(cmd: u8) ?usize {
    return switch (cmd | 0x20) {
        'z' => 0,
        'h', 'v' => 1,
        'm', 'l', 't' => 2,
        's', 'q' => 4,
        'c' => 6,
        'a' => 7,
        else => null,
    };
}

fn isNumberStart(c: u8) bool {
    return (c >= '0' and c <= '9') or c == '+' or c == '-' or c == '.';
}

/// Numbers as SVG writes them: lists split by spaces or a comma, and signs
/// or a second point starting the next number.
pub const Scanner = struct {
    s: []const u8,
    i: usize = 0,

    pub fn spaces(self: *Scanner) void {
        while (self.i < self.s.len and xml.isSpace(self.s[self.i])) self.i += 1;
    }

    /// Spaces, at most one comma, spaces.
    pub fn separator(self: *Scanner) void {
        self.spaces();
        if (self.i < self.s.len and self.s[self.i] == ',') {
            self.i += 1;
            self.spaces();
        }
    }

    pub fn atEnd(self: *Scanner) bool {
        return self.i >= self.s.len;
    }

    /// `scanParam`: a sign, digits, a point and digits, an exponent.
    pub fn number(self: *Scanner) error{PathInvalid}!f64 {
        const s = self.s;
        const start = self.i;
        var i = start;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        const int_start = i;
        while (i < s.len and isDigit(s[i])) i += 1;
        var digits = i - int_start;
        if (i < s.len and s[i] == '.') {
            i += 1;
            const frac_start = i;
            while (i < s.len and isDigit(s[i])) i += 1;
            digits += i - frac_start;
        }
        if (digits == 0) return error.PathInvalid;
        if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
            i += 1;
            if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
            const exp_start = i;
            while (i < s.len and isDigit(s[i])) i += 1;
            if (i == exp_start) return error.PathInvalid;
        }
        self.i = i;
        return std.fmt.parseFloat(f64, s[start..i]) catch error.PathInvalid;
    }

    /// `scanFlag`: one digit, 0 or 1, needing nothing after it.
    pub fn flag(self: *Scanner) error{PathInvalid}!f64 {
        if (self.i >= self.s.len) return error.PathInvalid;
        const c = self.s[self.i];
        if (c != '0' and c != '1') return error.PathInvalid;
        self.i += 1;
        return @floatFromInt(c - '0');
    }
};

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}
