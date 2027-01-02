//! The lookups some features of a `GSUB` table ask for, as HarfBuzz picks
//! them (`hb-ot-map.cc`, `hb_ot_layout_table_select_script`): those of the
//! default language of the Latin script, else of the default script, with
//! the required feature; of any script where the table lists none.

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const Reader = @import("../Reader.zig");

/// HarfBuzz's scripts for Latin, in the order it looks for them.
const scripts = [_][4]u8{ "latn".*, "DFLT".*, "dflt".* };

/// The lookups of the features `tags` asks for in `t`, set in `indices`.
pub fn collect(t: Reader, tags: []const [4]u8, indices: *std.bit_set.Dynamic) Reader.Error!void {
    const features: usize = try t.int(u16, 6);
    const lang_sys = switch (try defaultLangSys(t)) {
        // the features of those tags, wherever they are
        .no_scripts => {
            for (0..try t.int(u16, features)) |f| try addFeature(t, features, @intCast(f), tags, false, indices);
            return;
        },
        .none => return,
        .at => |at| at,
    };
    const required = try t.int(u16, lang_sys + 2);
    if (required != 0xFFFF) try addFeature(t, features, required, tags, true, indices);
    for (0..try t.int(u16, lang_sys + 4)) |k| {
        try addFeature(t, features, try t.int(u16, lang_sys + 6 + 2 * k), tags, false, indices);
    }
}

const LangSys = union(enum) {
    /// The table lists no scripts.
    no_scripts,
    /// None of `scripts`, or one without a default language.
    none,
    at: usize,
};

/// The default language system of the first of `scripts` the table lists.
fn defaultLangSys(t: Reader) Reader.Error!LangSys {
    const list: usize = try t.int(u16, 4);
    if (list == 0) return .no_scripts;
    const count = try t.int(u16, list);
    for (scripts) |wanted| {
        for (0..count) |s| {
            const record = list + 2 + 6 * s;
            if (try t.int(u32, record) != bytes.getU32BE(&wanted)) continue;
            const script = list + try t.int(u16, record + 4);
            const offset = try t.int(u16, script);
            return if (offset == 0) .none else .{ .at = script + offset };
        }
    }
    return .none;
}

/// The lookups of feature `index` set in `indices`, when its tag is one of
/// `tags` or `any_tag`.
fn addFeature(t: Reader, features: usize, index: u16, tags: []const [4]u8, any_tag: bool, indices: *std.bit_set.Dynamic) Reader.Error!void {
    if (index >= try t.int(u16, features)) return;
    const record = features + 2 + 6 * @as(usize, index);
    const tag = try t.int(u32, record);
    if (!any_tag and !hasTag(tags, tag)) return;
    const feature = features + try t.int(u16, record + 4);
    for (0..try t.int(u16, feature + 2)) |k| indices.set(try t.int(u16, feature + 4 + 2 * k));
}

fn hasTag(tags: []const [4]u8, tag: u32) bool {
    for (tags) |wanted| if (bytes.getU32BE(&wanted) == tag) return true;
    return false;
}
