//! Metadesk, the text format of the RAD Debugger's config: labels
//! (identifiers, numbers, strings, symbols) with children after a colon,
//! delimited by braces, brackets or parentheses or by the line's end, and
//! tags. Text to tokens to a tree, and a tree back to text.
//!
//! Ported from `src/mdesk` and the writer of `src/config`, commit d33d0a49
//! of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const parse_mod = @import("parse.zig");
const token_mod = @import("token.zig");
const write_mod = @import("write.zig");

pub const escape = @import("escape.zig");
pub const Msg = @import("Msg.zig");
pub const Node = @import("Node.zig");

pub const Token = token_mod.Token;
pub const token_flag = token_mod.flag;
pub const TokenFlags = token_mod.Flags;
pub const tokenize = token_mod.tokenize;
pub const contentString = token_mod.contentString;

pub const ParseResult = parse_mod.Result;
pub const parseText = parse_mod.parseText;
pub const parseTokens = parse_mod.parseTokens;

pub const text = write_mod.text;
pub const indented = write_mod.indented;

test {
    _ = @import("_test/token.zig");
    _ = @import("_test/parse.zig");
    _ = @import("_test/write.zig");
}
