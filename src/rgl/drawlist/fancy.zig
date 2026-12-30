//! Fancy strings: pieces of text, each with its font, size, color and
//! lines, and the runs they lay out as. The list is an array in the frame
//! arena where the reference links nodes.
//!
//! After `DR_FStrParams`, `DR_FStr`, `DR_FStrList`, `DR_FRun`,
//! `DR_FRunList`, the `dr_fstrs_*` functions, `dr_string_from_fstrs`,
//! `dr_fruns_from_fstrs` and `dr_dim_from_fstrs` (`src/draw/draw.h`,
//! `draw.c`), commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c)
//! Epic Games Tools.

const std = @import("std");
const font = @import("../font/cache/__root__.zig");

const Allocator = std.mem.Allocator;
const PointF32 = @import("../geometry.zig").PointF32;
const RGBAf32 = @import("../color/__root__.zig").RGBAf32;

/// `DR_FStrParams`
pub const FStrParams = struct {
    font: font.Tag,
    raster_flags: font.RasterFlags = .{},
    /// Linear light, straight alpha.
    color: RGBAf32,
    /// In points.
    size: f32,
    underline_thickness: f32 = 0,
    strikethrough_thickness: f32 = 0,
};

/// What `FStrList.pushNew` changes of the parameters it is given; null
/// keeps a parameter (the reference keeps those given as zero).
pub const FStrOverrides = struct {
    font: ?font.Tag = null,
    raster_flags: ?font.RasterFlags = null,
    color: ?RGBAf32 = null,
    size: ?f32 = null,
    underline_thickness: ?f32 = null,
    strikethrough_thickness: ?f32 = null,
};

/// `DR_FStr`
pub const FStr = struct {
    string: []const u8,
    params: FStrParams,
    /// Beyond the reference: the line the string is part of, for contextual
    /// alternates; null where its line is it and the strings beside it in
    /// its list of the same font, with contextual alternates and no line.
    context: ?font.Context = null,
};

/// `DR_FStrList`
pub const FStrList = struct {
    items: std.ArrayList(FStr) = .empty,
    /// The strings' bytes.
    total_size: usize = 0,

    pub const empty: FStrList = .{};

    /// `dr_fstrs_push`
    pub fn push(self: *FStrList, arena: Allocator, str: FStr) Allocator.Error!void {
        try self.items.append(arena, str);
        self.total_size += str.string.len;
    }

    /// `dr_fstrs_push_front`
    pub fn pushFront(self: *FStrList, arena: Allocator, str: FStr) Allocator.Error!void {
        try self.items.insert(arena, 0, str);
        self.total_size += str.string.len;
    }

    /// `string` with `params` and `overrides` over them (`dr_fstrs_push_new`).
    pub fn pushNew(self: *FStrList, arena: Allocator, params: FStrParams, overrides: FStrOverrides, string: []const u8) Allocator.Error!void {
        var p = params;
        if (overrides.font) |v| p.font = v;
        if (overrides.raster_flags) |v| p.raster_flags = v;
        if (overrides.color) |v| p.color = v;
        if (overrides.size) |v| p.size = v;
        if (overrides.underline_thickness) |v| p.underline_thickness = v;
        if (overrides.strikethrough_thickness) |v| p.strikethrough_thickness = v;
        try self.push(arena, .{ .string = string, .params = p });
    }

    /// Moves `to_push`'s strings to the end of this list, leaving it empty
    /// (`dr_fstrs_concat_in_place`).
    pub fn concatInPlace(self: *FStrList, arena: Allocator, to_push: *FStrList) Allocator.Error!void {
        try self.items.appendSlice(arena, to_push.items.items);
        self.total_size += to_push.total_size;
        to_push.* = .empty;
    }

    /// The list with its strings copied (`dr_fstrs_copy`).
    pub fn copy(self: *const FStrList, arena: Allocator) Allocator.Error!FStrList {
        var dst: FStrList = .empty;
        try dst.items.ensureTotalCapacity(arena, self.items.items.len);
        // a line the strings before share copied once
        var line: struct { from: []const u8 = "", to: []const u8 = "" } = .{};
        for (self.items.items) |s| {
            var context = s.context;
            if (context) |*c| {
                if (c.line.ptr != line.from.ptr or c.line.len != line.from.len) line = .{ .from = c.line, .to = try arena.dupe(u8, c.line) };
                c.line = line.to;
            }
            dst.items.appendAssumeCapacity(.{ .string = try arena.dupe(u8, s.string), .params = s.params, .context = context });
        }
        dst.total_size = self.total_size;
        return dst;
    }

    /// The strings not in `icon_font` joined, without the outer whitespace
    /// (`dr_string_from_fstrs`).
    pub fn toString(self: *const FStrList, arena: Allocator, icon_font: ?font.Tag) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = try .initCapacity(arena, self.total_size);
        for (self.items.items) |s| {
            if (!isIcon(s.params.font, icon_font)) out.appendSliceAssumeCapacity(s.string);
        }
        return std.mem.trim(u8, out.items, &std.ascii.whitespace);
    }
};

/// `DR_FRun`
pub const FRun = struct {
    run: font.Run,
    color: RGBAf32,
    underline_thickness: f32 = 0,
    strikethrough_thickness: f32 = 0,
    /// Whether the run is in the icon font.
    icon: bool = false,
};

/// `DR_FRunList`
pub const FRunList = struct {
    items: std.ArrayList(FRun) = .empty,
    /// The widths added, the heights' largest.
    dim: PointF32 = .zero,
};

/// Each string laid out after the one before (`dr_fruns_from_fstrs`). The
/// runs are valid until `cache`'s next frame; panics on a tag `cache` did
/// not make.
pub fn frunsFromFstrs(arena: Allocator, cache: *font.Cache, icon_font: ?font.Tag, tab_size_px: f32, strs: *const FStrList) font.Error!FRunList {
    var list: FRunList = .{};
    const all = strs.items.items;
    try list.items.ensureTotalCapacity(arena, all.len);
    var base_align_px: f32 = 0;
    var line: font.Context = .{ .line = "", .start = 0 };
    var line_end: usize = 0;
    for (all, 0..) |s, k| {
        const p = s.params;
        var context = s.context;
        if (context == null and p.raster_flags.contextual_alternates) {
            if (k >= line_end) {
                line_end = lineEnd(all, k);
                line = .{ .line = try joined(arena, all[k..line_end]), .start = 0 };
            }
            context = line;
            line.start += s.string.len;
        }
        const run = try cache.runFromStringIn(p.font, p.size, base_align_px, tab_size_px, p.raster_flags, s.string, context);
        list.items.appendAssumeCapacity(.{
            .run = run,
            .color = p.color,
            .underline_thickness = p.underline_thickness,
            .strikethrough_thickness = p.strikethrough_thickness,
            .icon = isIcon(p.font, icon_font),
        });
        list.dim.x += run.dim.x;
        list.dim.y = @max(list.dim.y, run.dim.y);
        base_align_px += run.dim.x;
    }
    return list;
}

/// The end of the strings from `all[k]` on whose context is their line.
fn lineEnd(all: []const FStr, k: usize) usize {
    var end = k + 1;
    while (end < all.len and all[end].context == null and all[end].params.font == all[k].params.font and all[end].params.raster_flags.contextual_alternates) end += 1;
    return end;
}

fn joined(arena: Allocator, strs: []const FStr) Allocator.Error![]const u8 {
    if (strs.len == 1) return strs[0].string;
    var out: std.ArrayList(u8) = .empty;
    for (strs) |s| try out.appendSlice(arena, s.string);
    return out.items;
}

/// `dr_dim_from_fstrs`
pub fn dimFromFstrs(arena: Allocator, cache: *font.Cache, tab_size_px: f32, strs: *const FStrList) font.Error!PointF32 {
    return (try frunsFromFstrs(arena, cache, null, tab_size_px, strs)).dim;
}

fn isIcon(tag: font.Tag, icon_font: ?font.Tag) bool {
    return if (icon_font) |icon| tag == icon else false;
}
