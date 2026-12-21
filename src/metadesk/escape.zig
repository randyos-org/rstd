//! Escapes in metadesk strings, as the RAD Debugger's config writes and
//! reads them.
//!
//! After `escaped_from_raw_str8` and `raw_from_escaped_str8`
//! (`src/base/base_strings.c`), commit d33d0a49 of EpicGames/raddebugger;
//! MIT, Copyright (c) Epic Games Tools.

const std = @import("std");

const Allocator = std.mem.Allocator;

/// `string` with control characters, backslashes and double quotes
/// escaped; a zero byte is dropped (`escaped_from_raw_str8`).
pub fn escaped(gpa: Allocator, string: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (string) |b| {
        const rep: []const u8 = switch (b) {
            0 => "",
            0x07 => "\\a",
            0x08 => "\\b",
            0x0c => "\\f",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            0x0b => "\\v",
            '\\' => "\\\\",
            '"' => "\\\"",
            else => {
                try out.append(gpa, b);
                continue;
            },
        };
        try out.appendSlice(gpa, rep);
    }
    return out.toOwnedSlice(gpa);
}

/// `string` with its escapes undone; a carriage return is dropped and an
/// unknown escape becomes a zero byte (`raw_from_escaped_str8`).
pub fn raw(gpa: Allocator, string: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < string.len) : (i += 1) {
        const b = string[i];
        if (b == '\r') continue;
        if (b != '\\') {
            try out.append(gpa, b);
            continue;
        }
        const next: u8 = if (i + 1 < string.len) string[i + 1] else 0;
        try out.append(gpa, switch (next) {
            'a' => 0x07,
            'b' => 0x08,
            'e' => 0x1b,
            'f' => 0x0c,
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'v' => 0x0b,
            '\\', '\'', '"', '?' => next,
            else => 0,
        });
        i += 1;
    }
    return out.toOwnedSlice(gpa);
}
