//! The patterns of a `.gitignore` file, read as git reads them
//! (`gitignore(5)`): a pattern a line, blank lines and those that begin
//! with `#` skipped, spaces at the end taken out unless escaped; `!`
//! negates, a `/` at the end matches folders alone, and a `/` at the
//! start or in the middle matches the path from the file's folder, where
//! a pattern without one matches a name at any depth. `*` matches within
//! a name, `?` one byte of one, `[...]` a set (`!` or `^` negating), `**`
//! any folders, `\` escapes. The last pattern that matches decides; a path
//! under an ignored folder is the caller's to treat as ignored.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Rule = struct {
    glob: []const u8,
    negate: bool = false,
    dir_only: bool = false,
    /// Matched against the whole path, not the name alone.
    anchored: bool = false,
};

pub const Ignore = struct {
    rules: []const Rule = &.{},

    /// The rules of `text`, a `.gitignore` file's, in `arena`.
    pub fn parse(arena: Allocator, text: []const u8) Allocator.Error!Ignore {
        var rules: std.ArrayList(Rule) = .empty;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            var line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len == 0 or line[0] == '#') continue;
            // spaces at the end, unless the last is escaped
            while (line.len > 0 and line[line.len - 1] == ' ' and !(line.len > 1 and line[line.len - 2] == '\\')) line = line[0 .. line.len - 1];
            var r: Rule = .{ .glob = line };
            if (r.glob.len > 0 and r.glob[0] == '!') {
                r.negate = true;
                r.glob = r.glob[1..];
            } else if (r.glob.len > 1 and r.glob[0] == '\\' and (r.glob[1] == '!' or r.glob[1] == '#')) r.glob = r.glob[1..];
            if (r.glob.len > 0 and r.glob[r.glob.len - 1] == '/') {
                r.dir_only = true;
                r.glob = r.glob[0 .. r.glob.len - 1];
            }
            if (std.mem.findScalar(u8, r.glob, '/') != null) r.anchored = true;
            if (r.glob.len > 0 and r.glob[0] == '/') r.glob = r.glob[1..];
            if (r.glob.len == 0) continue;
            try rules.append(arena, r);
        }
        return .{ .rules = rules.items };
    }

    /// Whether `path`, from the file's folder with `/` between names, is
    /// ignored; null where no pattern speaks of it.
    pub fn match(self: Ignore, path: []const u8, is_dir: bool) ?bool {
        const name = if (std.mem.findScalarLast(u8, path, '/')) |i| path[i + 1 ..] else path;
        var i = self.rules.len;
        while (i > 0) {
            i -= 1;
            const r = self.rules[i];
            if (r.dir_only and !is_dir) continue;
            if (glob(r.glob, if (r.anchored) path else name)) return !r.negate;
        }
        return null;
    }
};

/// Whether `s` matches the pattern `p`, `*` and `?` not matching a `/`.
pub fn glob(p: []const u8, s: []const u8) bool {
    var pi: usize = 0;
    var si: usize = 0;
    while (pi < p.len) {
        switch (p[pi]) {
            '*' => {
                const double = pi + 1 < p.len and p[pi + 1] == '*';
                const after = if (double) pi + 2 else pi + 1;
                // `**` as a whole name: any folders, or anything at the end
                if (double and (pi == 0 or p[pi - 1] == '/') and (after == p.len or p[after] == '/')) {
                    if (after == p.len) return true;
                    const rest = p[after + 1 ..];
                    var k = si;
                    while (true) {
                        if (glob(rest, s[k..])) return true;
                        k = (std.mem.findScalarPos(u8, s, k, '/') orelse return false) + 1;
                    }
                }
                const rest = p[after..];
                var k = si;
                while (true) : (k += 1) {
                    if (glob(rest, s[k..])) return true;
                    if (k >= s.len or s[k] == '/') return false;
                }
            },
            '?' => {
                if (si >= s.len or s[si] == '/') return false;
                pi += 1;
                si += 1;
            },
            '[' => {
                const end = setEnd(p, pi) orelse {
                    if (si >= s.len or s[si] != '[') return false;
                    pi += 1;
                    si += 1;
                    continue;
                };
                if (si >= s.len or s[si] == '/' or !inSet(p[pi + 1 .. end], s[si])) return false;
                pi = end + 1;
                si += 1;
            },
            else => {
                var c = p[pi];
                if (c == '\\' and pi + 1 < p.len) {
                    pi += 1;
                    c = p[pi];
                }
                if (si >= s.len or s[si] != c) return false;
                pi += 1;
                si += 1;
            },
        }
    }
    return si == s.len;
}

/// Where the set that begins at `p[start]` ends, at its `]`; null where it
/// does not, and the `[` is itself.
fn setEnd(p: []const u8, start: usize) ?usize {
    var i = start + 1;
    if (i < p.len and (p[i] == '!' or p[i] == '^')) i += 1;
    // a `]` first is itself
    if (i < p.len and p[i] == ']') i += 1;
    while (i < p.len and p[i] != ']') : (i += 1) {
        if (p[i] == '\\') i += 1;
    }
    return if (i < p.len) i else null;
}

/// Whether `c` is in `set`, the bytes between the brackets.
fn inSet(set: []const u8, c: u8) bool {
    var s = set;
    const negated = s.len > 0 and (s[0] == '!' or s[0] == '^');
    if (negated) s = s[1..];
    var found = false;
    var i: usize = 0;
    while (i < s.len) {
        var lo = s[i];
        if (lo == '\\' and i + 1 < s.len) {
            i += 1;
            lo = s[i];
        }
        i += 1;
        var hi = lo;
        if (i + 1 < s.len and s[i] == '-') {
            hi = s[i + 1];
            if (hi == '\\' and i + 2 < s.len) {
                hi = s[i + 2];
                i += 1;
            }
            i += 2;
        }
        if (c >= lo and c <= hi) found = true;
    }
    return found != negated;
}

/// Whether `rel` (names between `/`) under the folder `root` is ignored by
/// the `.gitignore` files of `root` and of the folders between, as git
/// reads them: the nearest that speaks of a path decides, and all under an
/// ignored folder is ignored. Their rules are kept in `arena`; a file
/// that cannot be read is taken as none.
pub fn ignoredIn(arena: Allocator, io: std.Io, root: std.Io.Dir, rel: []const u8) Allocator.Error!bool {
    const Scope = struct { ignore: Ignore, start: usize };
    var scopes: std.ArrayList(Scope) = .empty;
    try scopes.append(arena, .{ .ignore = try readAt(arena, io, root, ""), .start = 0 });
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, rel, i, '/')) |slash| : (i = slash + 1) {
        if (decide(scopes.items, rel[0..slash], true)) return true;
        try scopes.append(arena, .{ .ignore = try readAt(arena, io, root, rel[0..slash]), .start = slash + 1 });
    }
    return decide(scopes.items, rel, false);
}

fn decide(scopes: anytype, rel: []const u8, is_dir: bool) bool {
    var i = scopes.len;
    while (i > 0) {
        i -= 1;
        if (scopes[i].ignore.match(rel[scopes[i].start..], is_dir)) |v| return v;
    }
    return false;
}

/// The `.gitignore` of the folder `dir` under `root`; none if unread.
fn readAt(arena: Allocator, io: std.Io, root: std.Io.Dir, dir: []const u8) Allocator.Error!Ignore {
    const file = if (dir.len == 0) ".gitignore" else try std.mem.concat(arena, u8, &.{ dir, "/.gitignore" });
    const text = root.readFileAlloc(io, file, arena, .limited(1 << 20)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{},
    };
    return .parse(arena, text);
}
