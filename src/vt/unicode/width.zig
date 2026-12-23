//! How many cells a character takes on a terminal's screen, as Windows
//! Terminal measures it (its default, `TextMeasurementMode::Graphemes`, in
//! `src/types/CodepointWidthDetector.cpp`, commit 852689ef of
//! microsoft/terminal; MIT, Copyright (c) Microsoft Corporation): a
//! character is a grapheme cluster (`grapheme.zig`), its width the sum of
//! its code points' (an ambiguous one narrow, U+FE0F wide), at least 1 and
//! at most 2. The code points' widths and classes are the table the build
//! makes from Unicode's data (`tools/ucdwidth.zig`, the module
//! `rstd_unicode`; `-Dunicode-data`).

const data = @import("rstd_unicode");
const grapheme = @import("grapheme.zig");

pub const Class = @import("class.zig").Class;

/// What the table says of a code point.
pub const Props = struct {
    class: Class,
    /// Its cells: 0, 1 or 2; an ambiguous one 1, as Windows Terminal has it
    /// by default.
    width: u2,
    /// A default ignorable code point (a variation selector, a joiner), which
    /// draws nothing.
    ignorable: bool,
};

pub fn props(c: u21) Props {
    if (!data.available) @compileError(data.missing);
    const v = data.values[(@as(usize, data.index[c >> data.shift]) << data.shift) | (c & ((1 << data.shift) - 1))];
    const w: u2 = @intCast((v >> 4) & 3);
    return .{
        .class = @fromBackingInt(@intCast(v & 15)),
        .width = if (w == 3) 1 else w,
        .ignorable = v & 0x40 != 0,
    };
}

/// The Unicode version of the table (`Unicode 18.0.0`).
pub fn version() []const u8 {
    if (!data.available) @compileError(data.missing);
    return data.version;
}

/// A character as its code points come: its width, and whether the next joins it.
pub const Cluster = struct {
    /// The sum of its code points' widths, up to 2.
    sum: u2,
    lead: Class,
    state: grapheme.State = .start,

    pub fn start(c: u21) Cluster {
        const p = props(c);
        return .{ .sum = cellsOf(c, p), .lead = p.class };
    }

    /// The cluster of `char` and the marks joined to it.
    pub fn of(char: u21, marks: []const u21) Cluster {
        var cl = start(char);
        for (marks) |m| _ = cl.join(m);
        return cl;
    }

    /// Whether `c` joins the character, which it then holds.
    pub fn join(self: *Cluster, c: u21) bool {
        const p = props(c);
        self.state = grapheme.joins(self.state, self.lead, p.class) orelse return false;
        self.lead = p.class;
        self.sum = @intCast(@min(2, @as(u3, self.sum) + cellsOf(c, p)));
        return true;
    }

    /// Its cells: 1 or 2.
    pub fn width(self: Cluster) u2 {
        return @max(1, self.sum);
    }
};

/// U+FE0F, emoji presentation, makes the character before it wide.
fn cellsOf(c: u21, p: Props) u2 {
    return if (c == 0xfe0f) 2 else p.width;
}
