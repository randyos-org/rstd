//! A font's license list, as Fontello's `LICENSE.ejs` lists the fonts a
//! build took glyphs from (fontello/fontello, MIT, Copyright (C) 2011 by
//! Vitaly Puzrin): each set with its authors, copyright, license, home page,
//! the wording it asks for and the glyphs taken, then the license texts.

const std = @import("std");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;

pub fn text(arena: Allocator, list: types.List, font: types.Font, used: []const types.Icon, loader: types.Loader, diag: *types.Diagnostic) types.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "{s} {s}: its icons and where they come from\n\n", .{ font.family, font.version });
    try out.appendSlice(arena,
        \\The font file is made by rstd's icon font generator (rgl.font.iconfont)
        \\from the glyphs below. Each glyph remains its authors' work under the
        \\license of the set it comes from, given with the set.
        \\
    );
    var files: std.ArrayList([]const u8) = .empty;
    for (list.sets) |set| {
        var any = false;
        for (used) |icon| any = any or std.mem.eql(u8, icon.set, set.id);
        if (!any) continue;
        try out.print(arena, "\n## {s}", .{set.title});
        if (set.version) |v| try out.print(arena, " {s}", .{v});
        try out.appendSlice(arena, "\n\n");
        if (set.author) |v| try out.print(arena, "   Author: {s}\n", .{v});
        if (set.copyright) |v| try out.print(arena, "   Copyright: {s}\n", .{v});
        try out.print(arena, "   License: {s}", .{set.license});
        if (set.license_url) |v| try out.print(arena, " ({s})", .{v});
        try out.append(arena, '\n');
        if (set.homepage) |v| try out.print(arena, "   Homepage: {s}\n", .{v});
        if (set.notes) |v| try out.print(arena, "   {s}\n", .{v});
        try out.appendSlice(arena, "   Glyphs:\n");
        for (used) |icon| {
            if (!std.mem.eql(u8, icon.set, set.id)) continue;
            try out.print(arena, "     U+{X:0>4} {s}: ", .{ icon.code, icon.name });
            switch (icon.glyph) {
                .codepoint => |cp| try out.print(arena, "U+{X:0>4}", .{cp}),
                .name, .svg => |n| try out.appendSlice(arena, n),
            }
            if (icon.note) |n| try out.print(arena, " ({s})", .{n});
            if (icon.provisional) try out.appendSlice(arena, ", provisional");
            try out.append(arena, '\n');
        }
        for (set.license_files) |f| {
            for (files.items) |g| {
                if (std.mem.eql(u8, f, g)) break;
            } else try files.append(arena, f);
        }
    }
    const bodies = try arena.alloc([]const u8, files.items.len);
    for (files.items, bodies, 0..) |f, *body, i| {
        diag.subject = f;
        body.* = try lfOnly(arena, try loader.read(arena, f));
        try out.print(arena, "\n\n==== {s} ====\n\n", .{f});
        // a text that two sets ship word for word is given once
        for (bodies[0..i], files.items[0..i]) |earlier, g| {
            if (std.mem.eql(u8, earlier, body.*)) {
                try out.print(arena, "The same text as {s}.\n", .{g});
                break;
            }
        } else try out.appendSlice(arena, body.*);
    }
    return out.items;
}

/// The text with LF line ends whatever the checkout made them, ending in one.
fn lfOnly(arena: Allocator, body: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (std.mem.trimEnd(u8, body, "\r\n")) |c| if (c != '\r') try out.append(arena, c);
    try out.append(arena, '\n');
    return out.items;
}
