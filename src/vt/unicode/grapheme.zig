//! Whether a code point joins the character before it, by the classes of
//! the two: UAX #29's extended grapheme clusters as Windows Terminal reads
//! them, a table of pairs (`joinRules` in
//! `src/tools/GraphemeTableGen/Program.cs`, commit 852689ef of
//! microsoft/terminal; MIT, Copyright (c) Microsoft Corporation). As there,
//! GB9c and GB11 look at the pair alone (`× InCB=Linker`, `Linker ×
//! Consonant`, `ZWJ × Extended_Pictographic`), and regional indicators
//! join in pairs; CR and LF never reach a cell, so GB3 is left out.

const Class = @import("class.zig").Class;

/// How far a character has come: `ri_pair` once two regional indicators
/// have joined, so that a third does not.
pub const State = enum(u1) { start, ri_pair };

/// The state after `trail` joins a character whose last code point is of
/// class `lead`; null if it does not join.
pub fn joins(state: State, lead: Class, trail: Class) ?State {
    const v = rules[@backingInt(state)][@backingInt(lead)][@backingInt(trail)];
    return if (v == x) null else @fromBackingInt(@intCast(v));
}

/// Does not join.
const x: u2 = 3;

/// Per state, lead (the rows) and trail (the columns), both in `Class`'s
/// order: the next state, or `x`.
const rules = [2][14][14]u2{
    .{
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // other
        .{ x, x, x, x, x, x, x, x, x, x, x, x, x, x }, // control
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // extend
        .{ x, x, 0, 1, x, x, x, x, x, x, 0, x, x, 0 }, // ri
        .{ 0, x, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, // prepend
        .{ x, x, 0, x, x, 0, 0, x, 0, 0, 0, x, x, 0 }, // hangul_l
        .{ x, x, 0, x, x, x, 0, 0, x, x, 0, x, x, 0 }, // hangul_v
        .{ x, x, 0, x, x, x, x, 0, x, x, 0, x, x, 0 }, // hangul_t
        .{ x, x, 0, x, x, x, 0, 0, x, x, 0, x, x, 0 }, // hangul_lv
        .{ x, x, 0, x, x, x, x, 0, x, x, 0, x, x, 0 }, // hangul_lvt
        .{ x, x, 0, x, x, x, x, x, x, x, 0, 0, x, 0 }, // incb_linker
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // incb_consonant
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // ext_pic
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, 0, 0 }, // zwj
    },
    .{
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // other
        .{ x, x, x, x, x, x, x, x, x, x, x, x, x, x }, // control
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // extend
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // ri
        .{ 0, x, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, // prepend
        .{ x, x, 0, x, x, 0, 0, x, 0, 0, 0, x, x, 0 }, // hangul_l
        .{ x, x, 0, x, x, x, 0, 0, x, x, 0, x, x, 0 }, // hangul_v
        .{ x, x, 0, x, x, x, x, 0, x, x, 0, x, x, 0 }, // hangul_t
        .{ x, x, 0, x, x, x, 0, 0, x, x, 0, x, x, 0 }, // hangul_lv
        .{ x, x, 0, x, x, x, x, 0, x, x, 0, x, x, 0 }, // hangul_lvt
        .{ x, x, 0, x, x, x, x, x, x, x, 0, 0, x, 0 }, // incb_linker
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // incb_consonant
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, x, 0 }, // ext_pic
        .{ x, x, 0, x, x, x, x, x, x, x, 0, x, 0, 0 }, // zwj
    },
};
