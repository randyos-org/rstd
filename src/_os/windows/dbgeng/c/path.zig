//! The expressions that name a value: `first.next->at.x`, `grid[1][i]`,
//! `*p`, `&counter`, `@rax`, `module!name`, `42`. They read the program and
//! change nothing in it, so that they do for what the mouse points at;
//! anything else is the engine's own evaluator's.

const std = @import("std");
const Engine = @import("../Engine.zig");
const Language = @import("../Language.zig");
const Item = @import("item.zig").Item;
const item = @import("item.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error || error{
    /// Not an expression of this kind.
    NotAPath,
    /// It names something the program does not have here.
    NotFound,
    /// It goes through memory that cannot be read.
    Unreadable,
};

/// What `text` names in the frame `at`; the parts it is made of are in `a`.
pub fn find(e: *Engine, a: Allocator, at: ?Language.At, text: []const u8) Error!Item {
    var p: Parser = .{ .e = e, .a = a, .at = at, .text = text };
    const out = try p.unary(0);
    p.blanks();
    return if (p.i == text.len) out else error.NotAPath;
}

const Parser = struct {
    e: *Engine,
    a: Allocator,
    at: ?Language.At,
    text: []const u8,
    i: usize = 0,

    fn blanks(p: *Parser) void {
        while (p.i < p.text.len and std.ascii.isWhitespace(p.text[p.i])) p.i += 1;
    }

    fn take(p: *Parser, what: []const u8) bool {
        p.blanks();
        if (!std.mem.startsWith(u8, p.text[p.i..], what)) return false;
        p.i += what.len;
        return true;
    }

    fn unary(p: *Parser, depth: u32) Error!Item {
        if (depth == 64) return error.NotAPath;
        p.blanks();
        if (std.mem.startsWith(u8, p.text[p.i..], "&&")) return error.NotAPath;
        if (p.take("*")) return p.target(try p.unary(depth + 1));
        if (p.take("&")) {
            const of = try p.unary(depth + 1);
            if (of.kind != .value or of.bits != null or of.place != .memory) return error.NotFound;
            return .{ .kind = .address_of, .type = of.type, .place = .{ .constant = of.place.memory } };
        }
        return p.postfix(depth);
    }

    fn postfix(p: *Parser, depth: u32) Error!Item {
        var v = try p.primary(depth);
        while (true) {
            if (p.take("->")) {
                v = try p.member(try p.target(v), try p.name());
            } else if (p.take("[")) {
                const n = try p.unary(depth + 1);
                if (!p.take("]")) return error.NotAPath;
                v = try p.element(v, try p.integer(n));
            } else if (p.take(".")) {
                v = try p.member(v, try p.name());
            } else return v;
        }
    }

    fn primary(p: *Parser, depth: u32) Error!Item {
        if (p.take("(")) {
            const v = try p.unary(depth + 1);
            return if (p.take(")")) v else error.NotAPath;
        }
        if (p.take("@") or p.take("$")) {
            const name_of = try p.name();
            const lower = try std.ascii.allocLowerString(p.a, name_of);
            const r = p.e.registerValue(lower) orelse return error.NotFound;
            return .{ .kind = .number, .type = .{ .module = 0, .index = 0 }, .place = .{ .register = r } };
        }
        if (p.i < p.text.len and std.ascii.isDigit(p.text[p.i])) {
            const from = p.i;
            while (p.i < p.text.len and std.ascii.isAlphanumeric(p.text[p.i])) p.i += 1;
            const n = std.fmt.parseInt(u64, p.text[from..p.i], 0) catch return error.NotAPath;
            return .{ .kind = .number, .type = .{ .module = 0, .index = 0 }, .place = .{ .constant = n } };
        }
        return p.variable(try p.name());
    }

    fn name(p: *Parser) Error![]const u8 {
        p.blanks();
        const from = p.i;
        while (p.i < p.text.len) : (p.i += 1) {
            const c = p.text[p.i];
            if (std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80) continue;
            // a scope's or a module's name before it
            if (c == ':' and std.mem.startsWith(u8, p.text[p.i..], "::")) {
                p.i += 1;
                continue;
            }
            if (c == '!' and p.i > from and p.i + 1 < p.text.len and p.text[p.i + 1] != '=') continue;
            break;
        }
        return if (p.i == from) error.NotAPath else p.text[from..p.i];
    }

    fn variable(p: *Parser, of: []const u8) Error!Item {
        if (p.at) |at| for (try p.e.variables(p.a, at.thread, at.index)) |v| {
            if (std.mem.eql(u8, v.name, of)) return .{ .place = v.place, .type = v.type };
        };
        const g = try p.e.global(p.a, of) orelse return error.NotFound;
        return .{ .place = g.place, .type = g.type };
    }

    fn integer(p: *Parser, n: Item) Error!i64 {
        if (n.kind != .value) return @bitCast(n.int(p.e, 8) orelse return error.Unreadable);
        switch (p.e.shape(n.type)) {
            .base => |b| {
                const v = n.int(p.e, b.size) orelse return error.Unreadable;
                return if (b.kind == .int or b.kind == .char) item.signed(v, b.size * 8) else @bitCast(v);
            },
            .enumeration => |x| return item.signed(n.int(p.e, x.size) orelse return error.Unreadable, x.size * 8),
            .pointer, .array, .structure, .function, .unknown => return error.NotAPath,
        }
    }

    /// What the pointer `v`, or a reference, is to.
    fn target(p: *Parser, v: Item) Error!Item {
        switch (v.kind) {
            .address_of => return .{ .type = v.type, .place = .{ .memory = v.place.constant } },
            .number => return error.NotAPath,
            .value => {},
        }
        return switch (p.e.shape(v.type)) {
            .pointer => |to| .{ .type = to.to, .place = .{ .memory = v.int(p.e, to.size) orelse return error.Unreadable } },
            .array => |r| v.part(0, r.of, null),
            .base, .structure, .enumeration, .function, .unknown => error.NotAPath,
        };
    }

    fn element(p: *Parser, v: Item, n: i64) Error!Item {
        const array: Item = if (v.kind == .value) v else return error.NotAPath;
        const of = switch (p.e.shape(array.type)) {
            .array => |r| r.of,
            .pointer => |to| to.to,
            .base, .structure, .enumeration, .function, .unknown => return error.NotAPath,
        };
        const size = p.e.typeInfo(u64, of, .TI_GET_LENGTH) orelse return error.NotAPath;
        const first = try p.target(array);
        return first.part(@as(u64, @bitCast(n)) *% size, of, null);
    }

    fn member(p: *Parser, v: Item, of: []const u8) Error!Item {
        var s = v;
        if (s.kind != .value) return error.NotAPath;
        // a reference is what it refers to
        switch (p.e.shape(s.type)) {
            .pointer => |to| if (to.reference) {
                s = try p.target(s);
            } else return error.NotAPath,
            .structure => {},
            .base, .array, .enumeration, .function, .unknown => return error.NotAPath,
        }
        return try p.memberOf(s, of, 0) orelse error.NotFound;
    }

    /// The member of `s`, else of a class it is made from.
    fn memberOf(p: *Parser, s: Item, of: []const u8, depth: u32) Error!?Item {
        if (depth == 16) return null;
        const list = try p.e.members(p.a, s.type);
        for (list) |m| if (!m.base_class and std.mem.eql(u8, m.name, of)) return s.part(m.offset, m.type, m.bits);
        for (list) |m| {
            // one without a name has its members in it
            if (!m.base_class and m.name.len != 0) continue;
            if (try p.memberOf(s.part(m.offset, m.type, null), of, depth + 1)) |found| return found;
        }
        return null;
    }
};
