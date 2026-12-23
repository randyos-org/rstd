//! A bucket drawn again only where it differs from the last one drawn on
//! the same software surface. The surface is cut in tiles, each with a
//! hash of every rectangle instance and blur that reaches it, in order; the
//! tiles whose hash changed start from a fill and are drawn again, each
//! group clipped to them, and the rest keep their pixels. A blur reads
//! around what it writes: when what it reads changed, every tile it reads
//! is drawn again and it blurs again; else its last result is put back
//! where tiles under it are drawn again. The pixels come out as `submit`
//! gives on a surface of the fill, as long as nothing else draws on the
//! surface between frames; else call `invalidate`. `changed` and `region`
//! tell what changed without drawing, for a surface drawn elsewhere (a
//! GPU's canvas).

const std = @import("std");
const Bucket = @import("Bucket.zig");
const Surface = @import("../Surface.zig");
const blur_mod = @import("../blur.zig");
const hash = @import("damage_hash.zig");
const rect = @import("../rect.zig");
const render = @import("../render.zig");
const RGBA = @import("../color/__root__.zig").RGBA;

const Allocator = std.mem.Allocator;
const Bounds = rect.Bounds;
const Instance = rect.Instance;
const PixelBox = rect.PixelBox;

const Damage = @This();

/// The side of a tile, in pixels.
pub const tile = 32;

width: u32 = 0,
height: u32 = 0,
cols: u32 = 0,
rows: u32 = 0,
/// Each tile's hash as last drawn, row by row.
hashes: []u64 = &.{},
/// The last frame's blurs, in order.
blurs: std.ArrayList(Blurred) = .empty,
/// False when the surface does not show what `hashes` say: all is drawn.
valid: bool = false,

/// A blur's result as last drawn.
const Blurred = struct {
    /// Its parameters and the hashes of the tiles it reads, as they were
    /// before it.
    key: u64,
    box: PixelBox,
    /// The pixels of `box` after it, row by row.
    pixels: []RGBA,
};

pub const empty: Damage = .{};

pub fn deinit(self: *Damage, gpa: Allocator) void {
    gpa.free(self.hashes);
    for (self.blurs.items) |b| gpa.free(b.pixels);
    self.blurs.deinit(gpa);
    self.* = .empty;
}

/// Makes the next `submit` draw every pixel.
pub fn invalidate(self: *Damage) void {
    self.valid = false;
}

/// A blur pass of this frame.
const Planned = struct {
    key: u64,
    box: PixelBox,
    /// The tiles it reads.
    reads: TileBox,
    /// Whether it blurs again; else its last result is put back.
    again: bool = true,
};

/// Draws `bucket` on `surface` where it differs from the last bucket this
/// drew there, a changed part starting from `fill`; its scratch from
/// `arena`, the blur's and what it keeps from `gpa`. The box around the
/// pixels drawn, or null when nothing changed. Fails where `submit` does.
pub fn submit(self: *Damage, gpa: Allocator, arena: Allocator, surface: *Surface, bucket: *const Bucket, fill: RGBA) !?PixelBox {
    const w = surface.width;
    const h = surface.height;
    if (w == 0 or h == 0) return null;
    const frame = try self.hashFrame(gpa, arena, w, h, bucket);
    const next = frame.next;
    const boxes = frame.boxes;
    const planned = frame.planned;
    const passes = bucket.passes.items.items;

    const dirty = try arena.alloc(bool, next.len);
    for (dirty, next, self.hashes) |*d, a, b| d.* = !self.valid or a != b;
    // a blur that reads what changed blurs again, all it reads drawn again first
    for (planned.items, 0..) |*p, i| {
        // no pixels where `region` saw it last
        p.again = !self.valid or i >= self.blurs.items.len or self.blurs.items[i].key != p.key or !std.meta.eql(self.blurs.items[i].box, p.box) or self.blurs.items[i].pixels.len == 0;
        if (p.again) self.setDirty(dirty, p.reads);
    }
    const parts = try self.rectsOf(arena, dirty);
    // what is kept is right only once all is drawn
    self.valid = false;
    if (parts.len == 0) {
        @memcpy(self.hashes, next);
        self.valid = true;
        return null;
    }

    for (parts) |part| for (part.y0..part.y1) |y| @memset(surface.impl.sw.target.row(@intCast(y))[part.x0..part.x1], fill);
    var scratch: std.ArrayList(Instance) = .empty;
    var gi: usize = 0;
    var bi: usize = 0;
    for (passes) |pass| switch (pass) {
        .ui => |ui| for (ui.rects.items) |group| {
            const list = boxes[gi];
            gi += 1;
            for (parts) |part| {
                scratch.clearRetainingCapacity();
                var k: usize = 0;
                for (group.batches.batches.items) |b| for (b.items()) |inst| {
                    if (list[k]) |box| if (box.overlaps(part)) try scratch.append(arena, inst);
                    k += 1;
                };
                if (scratch.items.len == 0) continue;
                var params = group.params;
                const pb = part.bounds();
                params.clip = if (params.clip) |c| c.intersect(pb) else pb;
                try render.drawRects(surface, params, scratch.items);
            }
        },
        .blur => |b| if (blur_mod.pixelBox(w, h, b.rect, b.clip, b.blur_size) != null) {
            const p = planned.items[bi];
            if (p.again) {
                try render.blur(gpa, surface, b.rect, b.clip, b.blur_size, b.corner_radii);
                try self.keep(gpa, bi, p, surface);
            } else {
                self.putBack(bi, parts, surface);
            }
            bi += 1;
        },
        .geo3d => {},
    };
    for (self.blurs.items[planned.items.len..]) |old| gpa.free(old.pixels);
    self.blurs.shrinkRetainingCapacity(planned.items.len);
    @memcpy(self.hashes, next);
    self.valid = true;
    var out = parts[0];
    for (parts[1..]) |p| out = out.unite(p);
    return out;
}

/// Whether `bucket` differs from the last one `submit` or this saw on a
/// `width` by `height` surface, which this then takes as drawn: for a
/// surface drawn again whole when anything changed (a GPU's, N346). Its
/// scratch from `arena`. `invalidate` before a `submit` that follows it.
pub fn changed(self: *Damage, gpa: Allocator, arena: Allocator, width: u32, height: u32, bucket: *const Bucket) !bool {
    return try self.region(gpa, arena, width, height, bucket) != null;
}

/// What a surface that keeps its last frame draws again (`region`).
pub const Change = struct {
    /// Around every tile that changed, all of them drawn again.
    box: PixelBox,
    /// By blur, in order: whether it blurs again, all it reads being in
    /// `box`; else its last result is put back where `box` crosses it.
    again: []bool,
};

/// What differs from the last bucket `submit` or this saw on a `width` by
/// `height` surface, which this then takes as drawn, for a surface that
/// keeps its pixels and draws `bucket` again only within the box (a GPU's
/// canvas, #506); null when nothing changed. Its scratch from `arena`.
/// `invalidate` before a `submit` that follows it.
pub fn region(self: *Damage, gpa: Allocator, arena: Allocator, width: u32, height: u32, bucket: *const Bucket) !?Change {
    if (width == 0 or height == 0) return null;
    const frame = try self.hashFrame(gpa, arena, width, height, bucket);
    const planned = frame.planned.items;
    const dirty = try arena.alloc(bool, frame.next.len);
    for (dirty, frame.next, self.hashes) |*d, a, b| d.* = !self.valid or a != b;
    const again = try arena.alloc(bool, planned.len);
    try self.blurs.ensureTotalCapacity(gpa, planned.len);
    for (planned, again, 0..) |p, *a, i| {
        a.* = !self.valid or i >= self.blurs.items.len or self.blurs.items[i].key != p.key or !std.meta.eql(self.blurs.items[i].box, p.box);
        if (a.*) self.setDirty(dirty, p.reads);
        // kept by key and box only: `submit`'s pixels are dropped
        if (i == self.blurs.items.len) self.blurs.appendAssumeCapacity(.{ .key = 0, .box = p.box, .pixels = &.{} });
        const b = &self.blurs.items[i];
        gpa.free(b.pixels);
        b.* = .{ .key = p.key, .box = p.box, .pixels = &.{} };
    }
    for (self.blurs.items[planned.len..]) |old| gpa.free(old.pixels);
    self.blurs.shrinkRetainingCapacity(planned.len);
    @memcpy(self.hashes, frame.next);
    self.valid = true;
    return .{ .box = self.boxOf(dirty) orelse return null, .again = again };
}

/// A frame's tile hashes, each group's instances' pixel boxes (null where
/// nothing is drawn), and its blurs.
const Frame = struct {
    next: []u64,
    boxes: [][]?PixelBox,
    planned: std.ArrayList(Planned),
};

/// `bucket`'s `Frame` on a `w` by `h` surface, the tiles made again for a
/// new size; all of it from `arena` but the tiles.
fn hashFrame(self: *Damage, gpa: Allocator, arena: Allocator, w: u32, h: u32, bucket: *const Bucket) !Frame {
    if (w != self.width or h != self.height) {
        const cols = (w + tile - 1) / tile;
        const rows = (h + tile - 1) / tile;
        self.hashes = try gpa.realloc(self.hashes, @as(usize, cols) * rows);
        self.width = w;
        self.height = h;
        self.cols = cols;
        self.rows = rows;
        self.valid = false;
    }
    const next = try arena.alloc(u64, self.hashes.len);
    @memset(next, 0);
    const passes = bucket.passes.items.items;
    // each group's instances' pixel boxes, null where nothing is drawn
    const boxes = try arena.alloc([]?PixelBox, groupCount(bucket));
    var planned: std.ArrayList(Planned) = .empty;
    var textures: hash.Textures = .{ .arena = arena };
    var gi: usize = 0;
    for (passes) |pass| switch (pass) {
        .ui => |ui| for (ui.rects.items) |group| {
            const gh = hash.group(group.params);
            const list = try arena.alloc(?PixelBox, group.batches.count);
            boxes[gi] = list;
            gi += 1;
            var k: usize = 0;
            for (group.batches.batches.items) |b| for (b.items()) |inst| {
                list[k] = rect.pixelBox(w, h, group.params, inst);
                if (list[k]) |box| self.mix(next, self.tilesOf(box), try hash.instance(gh, group.params, inst, &textures));
                k += 1;
            };
        },
        .blur => |b| if (blur_mod.pixelBox(w, h, b.rect, b.clip, b.blur_size)) |area| {
            const reads = self.tilesOf(area.reads(w, h));
            const key = self.blurKey(next, reads, hash.blur(b.*));
            try planned.append(arena, .{ .key = key, .box = area.box, .reads = reads });
            self.mix(next, self.tilesOf(area.box), key);
        },
        .geo3d => {},
    };
    return .{ .next = next, .boxes = boxes, .planned = planned };
}

/// Keeps blur `i`'s result, `p`, as drawn on `surface`.
fn keep(self: *Damage, gpa: Allocator, i: usize, p: Planned, surface: *const Surface) Allocator.Error!void {
    const bw = p.box.x1 - p.box.x0;
    const n = @as(usize, bw) * (p.box.y1 - p.box.y0);
    if (i == self.blurs.items.len) try self.blurs.append(gpa, .{ .key = 0, .box = p.box, .pixels = &.{} });
    const b = &self.blurs.items[i];
    b.pixels = try gpa.realloc(b.pixels, n);
    b.key = p.key;
    b.box = p.box;
    for (p.box.y0..p.box.y1, 0..) |y, r| @memcpy(b.pixels[r * bw ..][0..bw], surface.impl.sw.target.row(@intCast(y))[p.box.x0..p.box.x1]);
}

/// Blur `i`'s last result put back where `parts` cross it.
fn putBack(self: *const Damage, i: usize, parts: []const PixelBox, surface: *Surface) void {
    const b = self.blurs.items[i];
    const bw = b.box.x1 - b.box.x0;
    for (parts) |part| {
        const o = part.intersect(b.box) orelse continue;
        for (o.y0..o.y1) |y| {
            const from = b.pixels[(y - b.box.y0) * bw ..][o.x0 - b.box.x0 .. o.x1 - b.box.x0];
            @memcpy(surface.impl.sw.target.row(@intCast(y))[o.x0..o.x1], from);
        }
    }
}

/// A blur's parameters' hash `params` with the hashes of the tiles `reads`
/// as they are before it.
fn blurKey(self: *const Damage, hashes: []const u64, reads: TileBox, params: u64) u64 {
    var hasher: std.hash.Wyhash = .init(params);
    for (reads.r0..reads.r1) |r| hasher.update(std.mem.sliceAsBytes(hashes[r * self.cols ..][reads.c0..reads.c1]));
    return hasher.final();
}

/// Tiles from (`c0`, `r0`) up to (`c1`, `r1`), the ends excluded.
const TileBox = struct { c0: u32, r0: u32, c1: u32, r1: u32 };

fn tilesOf(self: *const Damage, box: PixelBox) TileBox {
    return .{ .c0 = box.x0 / tile, .r0 = box.y0 / tile, .c1 = @min(self.cols, (box.x1 + tile - 1) / tile), .r1 = @min(self.rows, (box.y1 + tile - 1) / tile) };
}

fn mix(self: *const Damage, hashes: []u64, tb: TileBox, h: u64) void {
    for (tb.r0..tb.r1) |r| for (hashes[r * self.cols ..][tb.c0..tb.c1]) |*t| {
        t.* = hash.mix(t.*, h);
    };
}

fn setDirty(self: *const Damage, dirty: []bool, tb: TileBox) void {
    for (tb.r0..tb.r1) |r| @memset(dirty[r * self.cols ..][tb.c0..tb.c1], true);
}

/// The box around the dirty tiles, null when none is.
fn boxOf(self: *const Damage, dirty: []const bool) ?PixelBox {
    var out: ?PixelBox = null;
    for (0..self.rows) |r| for (dirty[r * self.cols ..][0..self.cols], 0..) |d, c| {
        if (!d) continue;
        const t: PixelBox = .{ .x0 = @intCast(c * tile), .y0 = @intCast(r * tile), .x1 = @intCast(@min((c + 1) * tile, self.width)), .y1 = @intCast(@min((r + 1) * tile, self.height)) };
        out = if (out) |o| o.unite(t) else t;
    };
    return out;
}

/// The dirty tiles as pixel boxes: each row's runs, a run joined to the
/// box above it when they span the same columns.
fn rectsOf(self: *const Damage, arena: Allocator, dirty: []const bool) Allocator.Error![]PixelBox {
    var out: std.ArrayList(PixelBox) = .empty;
    for (0..self.rows) |r| {
        const row = dirty[r * self.cols ..][0..self.cols];
        var c: usize = 0;
        while (c < self.cols) {
            if (!row[c]) {
                c += 1;
                continue;
            }
            const c0 = c;
            while (c < self.cols and row[c]) c += 1;
            const box: PixelBox = .{ .x0 = @intCast(c0 * tile), .y0 = @intCast(r * tile), .x1 = @intCast(@min(c * tile, self.width)), .y1 = @intCast(@min((r + 1) * tile, self.height)) };
            for (out.items) |*a| {
                if (a.x0 == box.x0 and a.x1 == box.x1 and a.y1 == box.y0) {
                    a.y1 = box.y1;
                    break;
                }
            } else try out.append(arena, box);
        }
    }
    return out.items;
}

fn groupCount(bucket: *const Bucket) usize {
    var n: usize = 0;
    for (bucket.passes.items.items) |pass| switch (pass) {
        .ui => |ui| n += ui.rects.items.len,
        .blur, .geo3d => {},
    };
    return n;
}

test {
    _ = @import("_test/damage.zig");
}
