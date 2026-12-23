//! A code point's class for joining it to the code point before it, as
//! Windows Terminal has it (`ClusterBreak` in
//! `src/tools/GraphemeTableGen/Program.cs`, commit 852689ef of
//! microsoft/terminal; MIT, Copyright (c) Microsoft Corporation): UAX #29's
//! Grapheme_Cluster_Break, with SpacingMark as Extend, CR and LF as Control,
//! and Indic_Conjunct_Break's Linker and Consonant and Extended_Pictographic
//! as classes of their own. Shared by the table's generator
//! (`tools/ucdwidth.zig`) and its readers.

pub const Class = enum(u4) {
    other,
    control,
    extend,
    ri,
    prepend,
    hangul_l,
    hangul_v,
    hangul_t,
    hangul_lv,
    hangul_lvt,
    incb_linker,
    incb_consonant,
    ext_pic,
    zwj,
};
