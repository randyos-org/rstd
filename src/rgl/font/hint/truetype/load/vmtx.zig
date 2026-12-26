//! A glyph's vertical metrics from `vhea` and `vmtx`, as FreeType 2.14.3
//! reads them (`src/sfnt/sfobjs.c`'s `vertical_info`; `src/sfnt/ttmtx.c`
//! `tt_face_load_hhea`, `tt_face_load_hmtx` and `tt_face_get_metrics`,
//! vertical).

const std = @import("std");

pub const Metrics = struct { bearing: i16 = 0, advance: u16 = 0 };

/// The tables, if FreeType reads them: `vhea`'s 36 bytes and a `vmtx`.
pub fn tables(vhea: ?[]const u8, vmtx: ?[]const u8) ?[2][]const u8 {
    const h = vhea orelse return null;
    const m = vmtx orelse return null;
    return if (h.len >= 36) .{ h, m } else null;
}

/// Glyph `gid`'s top side bearing and advance height; zero where `vmtx`
/// runs out.
pub fn get(vhea: []const u8, vmtx: []const u8, gid: u16) Metrics {
    const k = std.mem.readInt(u16, vhea[34..36], .big);
    if (k == 0) return .{};
    if (gid < k) {
        const at = 4 * @as(usize, gid);
        if (at + 4 > vmtx.len) return .{};
        return .{ .advance = read(u16, vmtx, at), .bearing = read(i16, vmtx, at + 2) };
    }
    const at = 4 * @as(usize, k - 1);
    if (at + 2 > vmtx.len) return .{};
    const bearing_at = at + 4 + 2 * @as(usize, gid - k);
    return .{ .advance = read(u16, vmtx, at), .bearing = if (bearing_at + 2 > vmtx.len) 0 else read(i16, vmtx, bearing_at) };
}

fn read(comptime T: type, data: []const u8, at: usize) T {
    return std.mem.readInt(T, data[at..][0..2], .big);
}
