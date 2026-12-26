//! Just enough XML for SVG files and gdb target descriptions: elements and their attributes, entities
//! in attribute values, comments, processing instructions, CDATA and a
//! document type without an internal subset. Text is skipped but where it is
//! asked for.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{ XmlInvalid, DtdUnsupported };

pub const Attribute = struct { name: []const u8, value: []const u8 };

pub const Element = struct {
    name: []const u8,
    attributes: []const Attribute,

    /// The value of the attribute `name`, if there is one.
    pub fn get(self: Element, name: []const u8) ?[]const u8 {
        for (self.attributes) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
        return null;
    }
};

pub const Event = union(enum) {
    open: Element,
    close: []const u8,
};

pub const Reader = struct {
    src: []const u8,
    i: usize = 0,
    /// The close of an empty element (`<a/>`), given after its open.
    pending_close: ?[]const u8 = null,
    depth: usize = 0,

    /// The text from here to the next tag, as it is written; right after an
    /// element opened, what it begins with.
    pub fn text(self: *const Reader) []const u8 {
        if (self.pending_close != null) return "";
        const end = std.mem.findScalarPos(u8, self.src, self.i, '<') orelse self.src.len;
        return self.src[self.i..end];
    }

    /// The next element opened or closed, null at the end. Names point into
    /// the source; attribute values with entities are decoded into `arena`.
    pub fn next(self: *Reader, arena: Allocator) Error!?Event {
        if (self.pending_close) |closed| {
            self.pending_close = null;
            self.depth -= 1;
            return .{ .close = closed };
        }
        while (true) {
            const lt = std.mem.findScalarPos(u8, self.src, self.i, '<') orelse {
                self.i = self.src.len;
                if (self.depth != 0) return error.XmlInvalid;
                return null;
            };
            self.i = lt + 1;
            const rest = self.src[self.i..];
            if (std.mem.startsWith(u8, rest, "!--")) {
                try self.skipPast("-->");
            } else if (std.mem.startsWith(u8, rest, "![CDATA[")) {
                try self.skipPast("]]>");
            } else if (std.mem.startsWith(u8, rest, "!")) {
                try self.doctype();
            } else if (std.mem.startsWith(u8, rest, "?")) {
                try self.skipPast("?>");
            } else if (std.mem.startsWith(u8, rest, "/")) {
                self.i += 1;
                const name = self.readName();
                if (name.len == 0 or self.depth == 0) return error.XmlInvalid;
                self.spaces();
                try self.expect('>');
                self.depth -= 1;
                return .{ .close = name };
            } else {
                return try self.open(arena);
            }
        }
    }

    fn open(self: *Reader, arena: Allocator) Error!Event {
        const name = self.readName();
        if (name.len == 0) return error.XmlInvalid;
        var attrs: std.ArrayList(Attribute) = .empty;
        while (true) {
            self.spaces();
            if (self.i >= self.src.len) return error.XmlInvalid;
            switch (self.src[self.i]) {
                '>' => {
                    self.i += 1;
                    break;
                },
                '/' => {
                    self.i += 1;
                    try self.expect('>');
                    self.pending_close = name;
                    break;
                },
                else => {},
            }
            const attr = self.readName();
            if (attr.len == 0) return error.XmlInvalid;
            self.spaces();
            try self.expect('=');
            self.spaces();
            if (self.i >= self.src.len) return error.XmlInvalid;
            const quote = self.src[self.i];
            if (quote != '"' and quote != '\'') return error.XmlInvalid;
            const end = std.mem.findScalarPos(u8, self.src, self.i + 1, quote) orelse return error.XmlInvalid;
            const raw = self.src[self.i + 1 .. end];
            self.i = end + 1;
            try attrs.append(arena, .{ .name = attr, .value = try decode(arena, raw) });
        }
        self.depth += 1;
        return .{ .open = .{ .name = name, .attributes = attrs.items } };
    }

    /// `<!DOCTYPE ...>`, refused when it declares anything of its own.
    fn doctype(self: *Reader) Error!void {
        while (self.i < self.src.len) : (self.i += 1) switch (self.src[self.i]) {
            '[' => return error.DtdUnsupported,
            '>' => {
                self.i += 1;
                return;
            },
            '"', '\'' => |q| self.i = std.mem.findScalarPos(u8, self.src, self.i + 1, q) orelse return error.XmlInvalid,
            else => {},
        };
        return error.XmlInvalid;
    }

    fn skipPast(self: *Reader, end: []const u8) Error!void {
        const at = std.mem.findPos(u8, self.src, self.i, end) orelse return error.XmlInvalid;
        self.i = at + end.len;
    }

    fn readName(self: *Reader) []const u8 {
        const start = self.i;
        while (self.i < self.src.len) : (self.i += 1) switch (self.src[self.i]) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', ':', '-', '.' => {},
            else => if (self.src[self.i] < 0x80) break,
        };
        return self.src[start..self.i];
    }

    fn spaces(self: *Reader) void {
        while (self.i < self.src.len and isSpace(self.src[self.i])) self.i += 1;
    }

    fn expect(self: *Reader, c: u8) Error!void {
        if (self.i >= self.src.len or self.src[self.i] != c) return error.XmlInvalid;
        self.i += 1;
    }
};

pub fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

/// An attribute value with its entities and character references replaced.
fn decode(arena: Allocator, raw: []const u8) Error![]const u8 {
    if (std.mem.findScalar(u8, raw, '&') == null) return raw;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] != '&') {
            try out.append(arena, raw[i]);
            i += 1;
            continue;
        }
        const semi = std.mem.findScalarPos(u8, raw, i, ';') orelse return error.XmlInvalid;
        const ent = raw[i + 1 .. semi];
        i = semi + 1;
        if (ent.len > 1 and ent[0] == '#') {
            const cp = (if (ent[1] == 'x')
                std.fmt.parseInt(u21, ent[2..], 16)
            else
                std.fmt.parseInt(u21, ent[1..], 10)) catch return error.XmlInvalid;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &buf) catch return error.XmlInvalid;
            try out.appendSlice(arena, buf[0..n]);
            continue;
        }
        const c: u8 = if (std.mem.eql(u8, ent, "amp")) '&' else if (std.mem.eql(u8, ent, "lt")) '<' else if (std.mem.eql(u8, ent, "gt")) '>' else if (std.mem.eql(u8, ent, "quot")) '"' else if (std.mem.eql(u8, ent, "apos")) '\'' else return error.XmlInvalid;
        try out.append(arena, c);
    }
    return out.items;
}
