//! A font's hinting at any size: none, its designer hints (TrueType
//! bytecode, CFF stem hints), the autohinter, or FreeType 2.14.3's default
//! choice between them (`src/base/ftobjs.c` `FT_Load_Glyph`): the designer
//! hints, unless the load is light and the face TrueType, or the TrueType
//! face has no `fpgm` and a `prep` of at most 7 bytes; never the autohinter
//! for a tricky face. Each size's TrueType instance (`fpgm` and `prep`
//! run) is made once and kept. A variable TrueType font is hinted at the
//! instance `setDesignCoordinates` sets (FreeType's
//! `FT_Set_Var_Design_Coordinates`), else at its default.

const std = @import("std");
const rstd = @import("rstd");
const fixed = rstd.rgl.font.hint.fixed;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const Glyph = rstd.rgl.font.hint.Glyph;
const truetype = rstd.rgl.font.hint.truetype;
const cff = rstd.rgl.font.hint.cff;
const auto = rstd.rgl.font.hint.auto;
const tricky_fonts = rstd.rgl.font.hint.tricky;
const vary = rstd.rgl.font.hint.vary;

const Allocator = std.mem.Allocator;
const Font = @This();

pub const Mode = enum {
    /// Outlines only scaled (`FT_LOAD_NO_HINTING`).
    none,
    /// The font's own hints (`FT_LOAD_NO_AUTOHINT`).
    designer,
    /// The autohinter (`FT_LOAD_FORCE_AUTOHINT`).
    auto,
    /// FreeType's choice (`FT_LOAD_DEFAULT`).
    default,
};

/// The rendering target, as `FT_LOAD_TARGET_*`.
pub const Target = enum { normal, light };

pub const Options = struct {
    mode: Mode = .default,
    target: Target = .normal,
};

pub const Error = vary.Blend.Error || truetype.Loader.Error || truetype.Instance.InitError || cff.LoadError || cff.Instance.Error || auto.Hinter.Error || auto.Source.InitError;

allocator: Allocator,
sfnt: *const Sfnt,
tricky: bool,
autohinter: ?auto.Hinter = null,
/// The variable font's instance, null at the default.
blend: ?*vary.Blend = null,
/// TrueType instances by size and target.
instances: std.AutoHashMapUnmanaged(Key, *truetype.Instance) = .empty,

/// `size` in 26.6 pixels per em.
const Key = struct { size: u32, target: Target };

pub fn init(allocator: Allocator, sfnt: *const Sfnt) Font {
    return .{ .allocator = allocator, .sfnt = sfnt, .tricky = tricky_fonts.isTricky(sfnt) };
}

pub fn deinit(f: *Font) void {
    f.reset();
    if (f.blend) |b| {
        b.deinit();
        f.allocator.destroy(b);
    }
}

/// Drops what was made for the instance.
fn reset(f: *Font) void {
    var it = f.instances.valueIterator();
    while (it.next()) |inst| {
        inst.*.deinit();
        f.allocator.destroy(inst.*);
    }
    f.instances.deinit(f.allocator);
    f.instances = .empty;
    if (f.autohinter) |*a| a.deinit();
    f.autohinter = null;
}

/// Hints at the instance of `design` (16.16 axis values in `fvar` order,
/// missing ones at their defaults); `error.NotVariable` without `fvar`.
pub fn setDesignCoordinates(f: *Font, design: []const i32) vary.Blend.Error!void {
    const next = try vary.Blend.init(f.allocator, f.sfnt, design);
    f.reset();
    if (f.blend) |b| {
        b.deinit();
        f.allocator.destroy(b);
        f.blend = null;
    }
    var n = next orelse return;
    errdefer n.deinit();
    const b = try f.allocator.create(vary.Blend);
    b.* = n;
    f.blend = b;
}

/// What `FT_Load_Glyph` does with a default load of this face.
pub fn defaultMode(f: *const Font, target: Target) Mode {
    if (f.tricky) return .designer;
    // the CFF engine hints lightly itself; the TrueType one does not
    if (f.sfnt.cffOutlines() == null) {
        if (target == .light) return .auto;
        const fpgm = if (f.sfnt.fpgm) |t| t.len else 0;
        const prep = if (f.sfnt.prep) |t| t.len else 0;
        if (f.sfnt.glyf != null and fpgm == 0 and prep <= 7) return .auto;
    }
    return .designer;
}

fn instance(f: *Font, size: u32, target: Target) Error!*truetype.Instance {
    const key: Key = .{ .size = size, .target = target };
    if (f.instances.get(key)) |i| return i;
    const inst = try f.allocator.create(truetype.Instance);
    errdefer f.allocator.destroy(inst);
    inst.* = try .init(f.allocator, f.sfnt, .{ .size = size, .target = if (target == .light) .light else .normal, .blend = f.blend });
    errdefer inst.deinit();
    try f.instances.put(f.allocator, key, inst);
    return inst;
}

/// Glyph `gid` at `ppem` in 26.6 pixels; the caller owns it.
pub fn load(f: *Font, allocator: Allocator, gid: u16, ppem: u16, opts: Options) Error!Glyph {
    return f.loadSize(allocator, gid, @as(u32, ppem) << 6, opts);
}

/// As `load`, at `size`, 26.6 pixels per em at 72 dpi (`FT_Set_Char_Size`),
/// which need not be whole. TrueType bytecode hints at the whole ppem when
/// the font's `head` flags ask (`truetype.Instance.init`), as DirectWrite
/// also does; the glyph's `em` says which.
pub fn loadSize(f: *Font, allocator: Allocator, gid: u16, size: u32, opts: Options) Error!Glyph {
    var mode = opts.mode;
    // a tricky face is never autohinted
    if (mode == .default or (mode == .auto and f.tricky)) mode = f.defaultMode(opts.target);
    var em = size;
    var g: Glyph = switch (mode) {
        .none, .designer => g: {
            const hinted = mode == .designer;
            if (f.sfnt.cffOutlines() != null) {
                var inst: cff.Instance = try .initSize(f.sfnt, size);
                inst.blend = f.blend;
                break :g try cff.load(allocator, &inst, @fromBackingInt(gid), hinted);
            }
            const inst = try f.instance(size, opts.target);
            if (hinted) em = inst.em;
            break :g try truetype.Loader.load(allocator, inst, gid, hinted);
        },
        .auto => g: {
            if (f.autohinter == null) f.autohinter = try .init(f.allocator, f.sfnt, f.blend);
            break :g try f.autohinter.?.loadSize(allocator, gid, size, if (opts.target == .light) .light else .normal);
        },
        .default => unreachable,
    };
    g.em = em;
    return g;
}
