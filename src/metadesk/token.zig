//! Metadesk's tokens: text cut into whitespace, newlines, comments,
//! identifiers, numbers, string literals and symbols, with a message for
//! each comment or string left open.
//!
//! After `md_tokenize_from_text` and `md_content_string_from_token_flags_str8`
//! (`src/mdesk/mdesk.c`, `mdesk.h`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const Msg = @import("Msg.zig");

const Allocator = std.mem.Allocator;

/// `MD_TokenFlags`
pub const Flags = u32;
pub const flag = struct {
    pub const identifier: Flags = 1 << 0;
    pub const numeric: Flags = 1 << 1;
    pub const string_literal: Flags = 1 << 2;
    pub const symbol: Flags = 1 << 3;
    pub const reserved: Flags = 1 << 4;
    pub const comment: Flags = 1 << 5;
    pub const whitespace: Flags = 1 << 6;
    pub const newline: Flags = 1 << 7;
    pub const string_single_quote: Flags = 1 << 8;
    pub const string_double_quote: Flags = 1 << 9;
    pub const string_tick: Flags = 1 << 10;
    pub const string_triplet: Flags = 1 << 11;
    pub const broken_comment: Flags = 1 << 12;
    pub const broken_string_literal: Flags = 1 << 13;
    pub const bad_character: Flags = 1 << 14;

    /// `MD_TokenGroup_Label`: what names a node
    pub const label: Flags = identifier | numeric | string_literal | symbol;
};

/// A token: its bytes `start..end` of the text (`MD_Token`).
pub const Token = struct {
    start: usize,
    end: usize,
    flags: Flags,

    pub fn string(self: Token, text: []const u8) []const u8 {
        return text[self.start..self.end];
    }

    pub fn has(self: Token, f: Flags) bool {
        return self.flags & f != 0;
    }
};

pub const Result = struct { tokens: []Token, msgs: []Msg };

/// `text`'s tokens, in `arena` (`md_tokenize_from_text`).
pub fn tokenize(arena: Allocator, text: []const u8) Allocator.Error!Result {
    var tokens: std.ArrayList(Token) = .empty;
    var msgs: std.ArrayList(Msg) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const start = i;
        const f: Flags, i = scan(text, i);
        if (i > start) try tokens.append(arena, .{ .start = start, .end = i, .flags = f });
        if (f & flag.broken_comment != 0) try msgs.append(arena, .{ .kind = .err, .offset = start, .string = "Unterminated comment." });
        if (f & flag.broken_string_literal != 0) try msgs.append(arena, .{ .kind = .err, .offset = start, .string = "Unterminated string literal." });
    }
    return .{ .tokens = tokens.items, .msgs = msgs.items };
}

/// The kind of the token at `i` and where it ends.
fn scan(text: []const u8, i: usize) struct { Flags, usize } {
    const b = text[i];
    const n = text.len;
    if (isSpace(b)) return .{ flag.whitespace, skip(text, i + 1, isSpace) };
    if (b == '\n') return .{ flag.newline, i + 1 };
    if (i + 1 < n and b == '/' and text[i + 1] == '/') {
        var j = i + 2;
        var escaped = false;
        while (j < n) : (j += 1) {
            if (escaped) {
                escaped = false;
            } else if (text[j] == '\n') {
                break;
            } else if (text[j] == '\\') {
                escaped = true;
            }
        }
        return .{ flag.comment, j };
    }
    if (i + 1 < n and b == '/' and text[i + 1] == '*') {
        // the reference starts its next token at the closing `*/`; this does not
        var j = i + 2;
        while (j < n) : (j += 1) {
            if (j + 1 < n and text[j] == '*' and text[j + 1] == '/') return .{ flag.comment, j + 2 };
        }
        return .{ flag.comment | flag.broken_comment, n };
    }
    if (isIdentStart(b)) return .{ flag.identifier, skip(text, i + 1, isIdentRest) };
    const digit_next = i + 1 < n and isDigit(text[i + 1]);
    if (isDigit(b) or (b == '.' and digit_next) or (b == '-' and digit_next) or b == '_') {
        return .{ flag.numeric, skip(text, i + 1, isNumericRest) };
    }
    if (i + 2 < n and isQuote(b) and text[i + 1] == b and text[i + 2] == b) {
        const f = flag.string_literal | flag.string_triplet | quoteFlag(b);
        var j = i + 3;
        while (j < n) : (j += 1) {
            if (j + 2 < n and text[j] == b and text[j + 1] == b and text[j + 2] == b) return .{ f, j + 3 };
        }
        return .{ f | flag.broken_string_literal, n };
    }
    if (isQuote(b)) {
        const f = flag.string_literal | quoteFlag(b);
        var j = i + 1;
        var escaped = false;
        while (j < n and text[j] != '\n') : (j += 1) {
            if (!escaped and text[j] == '\\') {
                escaped = true;
            } else if (!escaped and text[j] == b) {
                return .{ f, j + 1 };
            } else if (escaped) {
                escaped = false;
            }
        }
        return .{ f | flag.broken_string_literal, j };
    }
    if (isSymbol(b)) return .{ flag.symbol, skip(text, i + 1, isSymbol) };
    if (std.mem.findScalar(u8, "{}()[]#,\\:;@", b) != null) return .{ flag.reserved, i + 1 };
    return .{ flag.bad_character, i + 1 };
}

/// A string literal's contents, without its quotes
/// (`md_content_string_from_token_flags_str8`).
pub fn contentString(f: Flags, string: []const u8) []const u8 {
    const n: usize = if (f & flag.string_triplet != 0) 3 else if (f & flag.string_literal != 0) 1 else 0;
    if (string.len < 2 * n) return string[@min(n, string.len)..];
    return string[n .. string.len - n];
}

fn skip(text: []const u8, from: usize, comptime keep: fn (u8) bool) usize {
    var j = from;
    while (j < text.len and keep(text[j])) j += 1;
    return j;
}

fn isSpace(b: u8) bool {
    return b == ' ' or b == '\t' or b == 0x0b or b == '\r';
}

fn isDigit(b: u8) bool {
    return '0' <= b and b <= '9';
}

fn isAlpha(b: u8) bool {
    return ('A' <= b and b <= 'Z') or ('a' <= b and b <= 'z');
}

/// A UTF-8 lead byte of two or more bytes (`utf8_class[b >> 3] >= 2`).
fn isUtf8Lead(b: u8) bool {
    return b >= 0xc0;
}

fn isIdentStart(b: u8) bool {
    return isAlpha(b) or b == '_' or isUtf8Lead(b);
}

fn isIdentRest(b: u8) bool {
    return isIdentStart(b) or isDigit(b);
}

fn isNumericRest(b: u8) bool {
    return isAlpha(b) or isDigit(b) or b == '_' or b == '.';
}

fn isQuote(b: u8) bool {
    return b == '"' or b == '\'' or b == '`';
}

fn quoteFlag(b: u8) Flags {
    return switch (b) {
        '\'' => flag.string_single_quote,
        '"' => flag.string_double_quote,
        else => flag.string_tick,
    };
}

fn isSymbol(b: u8) bool {
    return std.mem.findScalar(u8, "~!$%^&*-=+<.>/?|", b) != null;
}
