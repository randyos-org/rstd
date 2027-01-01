//! A small pattern matcher: what regular expressions and Lua patterns
//! share, as tree-sitter queries' `#match?` and `#lua-match?` use it. `^`
//! and `$` anchor, `.` is any byte, `[...]` a set (ranges, `^` negating),
//! `\d` or `%d` a class (`d`, `w`, `a`, `s`, `l`, `u`, `x`; upper case
//! negates), another escaped byte itself, and `*`, `+` and `?` repeat the
//! byte before, greedily. Groups, alternatives and counts are not had.

const std = @import("std");

pub const Error = error{BadPattern};

/// Whether `pattern` matches in `s`: anywhere, or at its start after `^`.
pub fn matches(pattern: []const u8, s: []const u8) Error!bool {
    return try find(pattern, s, 0, false) != null;
}

/// The first match of `pattern` in `s` that starts at `from` or after, as
/// its start and end, the repeats taking all they can; ASCII letters'
/// case ignored where `fold`.
pub fn find(pattern: []const u8, s: []const u8, from: usize, fold: bool) Error!?[2]usize {
    if (pattern.len > 0 and pattern[0] == '^') {
        if (from != 0) return null;
        return if (try here(pattern[1..], s, 0, fold)) |end| .{ 0, end } else null;
    }
    var i = from;
    while (i <= s.len) : (i += 1) if (try here(pattern, s, i, fold)) |end| return .{ i, end };
    return null;
}

/// The bytes the atom at the start of `p` takes.
fn atomLen(p: []const u8) Error!usize {
    switch (p[0]) {
        '\\', '%' => return if (p.len < 2) error.BadPattern else 2,
        '[' => {
            var i: usize = 1;
            if (i < p.len and p[i] == '^') i += 1;
            // a `]` first is itself
            if (i < p.len and p[i] == ']') i += 1;
            while (i < p.len and p[i] != ']') : (i += 1) {
                if (p[i] == '\\' or p[i] == '%') i += 1;
            }
            return if (i >= p.len) error.BadPattern else i + 1;
        },
        '(', ')', '|', '{', '}' => return error.BadPattern,
        else => return 1,
    }
}

/// Whether `c` is in the class `cls` after `esc`; null when `cls` is no
/// class, and the escape stands for the byte itself.
fn inClass(esc: u8, cls: u8, c: u8) ?bool {
    const yes = switch (std.ascii.toLower(cls)) {
        'd' => std.ascii.isDigit(c),
        // the regular expression's word has `_`, Lua's does not
        'w' => std.ascii.isAlphanumeric(c) or (esc == '\\' and c == '_'),
        'a' => std.ascii.isAlphabetic(c),
        's' => std.ascii.isWhitespace(c),
        'l' => std.ascii.isLower(c),
        'u' => std.ascii.isUpper(c),
        'x' => std.ascii.isHex(c),
        else => return null,
    };
    return if (std.ascii.isUpper(cls)) !yes else yes;
}

fn inSet(set: []const u8, c: u8) bool {
    var inner = set[1 .. set.len - 1];
    const negate = inner.len > 0 and inner[0] == '^';
    if (negate) inner = inner[1..];
    var found = false;
    var i: usize = 0;
    while (i < inner.len) {
        if ((inner[i] == '\\' or inner[i] == '%') and i + 1 < inner.len) {
            found = found or (inClass(inner[i], inner[i + 1], c) orelse (c == inner[i + 1]));
            i += 2;
        } else if (i + 2 < inner.len and inner[i + 1] == '-') {
            found = found or (inner[i] <= c and c <= inner[i + 2]);
            i += 3;
        } else {
            found = found or c == inner[i];
            i += 1;
        }
    }
    return found != negate;
}

fn atomMatches(atom: []const u8, c: u8, fold: bool) bool {
    if (fold and std.ascii.isAlphabetic(c)) return atomMatches(atom, std.ascii.toLower(c), false) or atomMatches(atom, std.ascii.toUpper(c), false);
    return switch (atom[0]) {
        '.' => true,
        '\\', '%' => inClass(atom[0], atom[1], c) orelse (c == atom[1]),
        '[' => inSet(atom, c),
        else => c == atom[0],
    };
}

/// Where the match of `p` in `s` from `i` ends, if it matches there.
fn here(p: []const u8, s: []const u8, i: usize, fold: bool) Error!?usize {
    if (p.len == 0) return i;
    if (p.len == 1 and p[0] == '$') return if (i == s.len) i else null;
    const n = try atomLen(p);
    const atom = p[0..n];
    const rest = p[n..];
    if (rest.len > 0 and (rest[0] == '*' or rest[0] == '+' or rest[0] == '?')) {
        const min: usize = @intFromBool(rest[0] == '+');
        const max: usize = if (rest[0] == '?') 1 else s.len;
        var count: usize = 0;
        while (count < max and i + count < s.len and atomMatches(atom, s[i + count], fold)) count += 1;
        while (count >= min) : (count -= 1) {
            if (try here(rest[1..], s, i + count, fold)) |end| return end;
            if (count == 0) break;
        }
        return null;
    }
    if (i < s.len and atomMatches(atom, s[i], fold)) return here(rest, s, i + 1, fold);
    return null;
}
