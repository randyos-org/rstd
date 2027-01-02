//! The fonts of a list written: each icon's glyph taken from its set,
//! placed by its fit, made TrueType contours, and the fonts' license lists.

const std = @import("std");
const rstd = @import("rstd");
const types = @import("types.zig");
const sources_ = @import("sources.zig");
const fit_ = @import("fit.zig");
const license = @import("license.zig");
const write = rstd.rgl.font.sfnt.write;
const outline = rstd.rgl.font.outline;

const Allocator = std.mem.Allocator;

/// svg2ttf's bound for cubic curves made quadratic, in output units.
const error_bound = 0.3;

/// Every font of `list`, all of it in `arena`; on an error, `diag` names
/// the icon, set or file it was about.
pub fn make(arena: Allocator, list: types.List, loader: types.Loader, diag: *types.Diagnostic) types.Error![]const types.Output {
    if (list.fonts.len == 0) return error.NoFonts;
    for (list.fonts, 0..) |f, i| for (list.fonts[0..i]) |g| if (std.mem.eql(u8, f.file, g.file)) {
        diag.subject = f.file;
        return error.FontTwice;
    };
    for (list.sets, 0..) |s, i| for (list.sets[0..i]) |t| if (std.mem.eql(u8, s.id, t.id)) {
        diag.subject = s.id;
        return error.SetTwice;
    };
    for (list.icons) |icon| {
        diag.subject = icon.name;
        _ = try setOf(list, icon);
        _ = try fontOf(list, icon);
    }
    var src: sources_.Sources = .{ .arena = arena, .loader = loader };
    const out = try arena.alloc(types.Output, list.fonts.len);
    for (list.fonts, out, 0..) |font, *o, fi| {
        var glyphs: std.ArrayList(write.Glyph) = .empty;
        try glyphs.append(arena, .{ .name = ".notdef", .advance = font.units_per_em });
        var used: std.ArrayList(types.Icon) = .empty;
        for (list.icons) |icon| {
            if (try fontOf(list, icon) != fi) continue;
            diag.subject = icon.name;
            for (used.items) |u| {
                if (std.mem.eql(u8, u.name, icon.name)) return error.IconNameTwice;
                if (u.code == icon.code) return error.IconCodeTwice;
            }
            try used.append(arena, icon);
            try glyphs.append(arena, try glyphOf(arena, &src, font, try setOf(list, icon), icon, diag));
        }
        try checkReserved(list, font, used.items, diag);
        diag.subject = font.file;
        const lic = try license.text(arena, list, font, used.items, loader, diag);
        const ttf = try write.write(arena, .{
            .names = try namesOf(arena, font),
            .units_per_em = font.units_per_em,
            .ascent = font.ascent,
            .descent = font.descent,
            .revision = revisionOf(font.version),
            .glyphs = glyphs.items,
        });
        o.* = .{ .file = font.file, .ttf = ttf, .license = lic };
    }
    return out;
}

fn glyphOf(arena: Allocator, src: *sources_.Sources, font: types.Font, set: types.Set, icon: types.Icon, diag: *types.Diagnostic) types.Error!write.Glyph {
    const fit = icon.fit orelse set.fit;
    const per_em = error_bound / (fit.scale * @as(f64, @floatFromInt(font.units_per_em)));
    const g = try src.glyph(set, icon.glyph, per_em, diag);
    diag.subject = icon.name;
    const ink = outline.box(g.outline) orelse return error.GlyphEmpty;
    const placed = fit_.place(fit, font, g, ink);
    outline.apply(g.outline, placed.m);
    const advance = @round(placed.advance);
    if (!(advance >= 0 and advance <= std.math.maxInt(u16))) return error.CoordinateOutOfRange;
    return .{
        .name = icon.name,
        .advance = @intFromFloat(advance),
        .contours = try outline.toTrueType(arena, g.outline),
        .codepoints = try arena.dupe(u21, &.{icon.code}),
    };
}

pub fn setOf(list: types.List, icon: types.Icon) error{SetUnknown}!types.Set {
    for (list.sets) |s| if (std.mem.eql(u8, s.id, icon.set)) return s;
    return error.SetUnknown;
}

fn fontOf(list: types.List, icon: types.Icon) error{FontUnknown}!usize {
    const file = icon.font orelse return 0;
    for (list.fonts, 0..) |f, i| if (std.mem.eql(u8, f.file, file)) return i;
    return error.FontUnknown;
}

/// A font made from a set with a reserved font name may not carry it.
fn checkReserved(list: types.List, font: types.Font, used: []const types.Icon, diag: *types.Diagnostic) types.Error!void {
    for (used) |icon| {
        const set = try setOf(list, icon);
        for (set.reserved_names) |name| {
            if (std.ascii.findIgnoreCase(font.family, name) != null or std.ascii.findIgnoreCase(font.file, name) != null) {
                diag.subject = name;
                return error.ReservedName;
            }
        }
    }
}

fn namesOf(arena: Allocator, font: types.Font) Allocator.Error!write.Names {
    var ps: std.ArrayList(u8) = .empty;
    for (font.family) |c| if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_') try ps.append(arena, c);
    return .{
        .family = font.family,
        .unique = try arena.print("{s} {s}", .{ font.family, font.version }),
        .full = font.family,
        .version = try arena.print("Version {s}", .{font.version}),
        .postscript = ps.items,
        .copyright = font.copyright orelse "The glyphs are their authors' work, each under its set's license",
        .description = font.description orelse "Made by rstd's icon font generator, rgl.font.iconfont",
        .vendor_url = font.url,
        .license = try arena.print("Each glyph under its set's license: see {s}.license.txt", .{font.file}),
    };
}

/// "1.2" as 16.16; a version not of that shape is 1.0.
fn revisionOf(version: []const u8) u32 {
    const v = std.fmt.parseFloat(f64, version) catch return 0x10000;
    if (!(v >= 0 and v < 65536)) return 0x10000;
    return @intFromFloat(@round(v * 65536));
}
