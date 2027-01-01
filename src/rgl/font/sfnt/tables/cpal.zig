//! `CPAL`, the palettes that `COLR` paints with (OpenType 1.9.1): colors
//! sRGB-encoded with straight alpha.

const bytes = @import("../../../../bytes.zig");
const types = @import("../types.zig");
const RGBA = @import("../../../color/__root__.zig").RGBA;

const Layout = extern struct {
    version: u16,
    num_palette_entries: u16,
    num_palettes: u16,
    num_color_records: u16,
    color_records_offset: types.Offset32,
};

pub const CpalTable = struct {
    table_data: []const u8,

    pub fn init(table_data: []const u8, check: bool) bytes.BytesError!CpalTable {
        if (check) try bytes.checkSize(table_data, 0, Layout);
        return .{ .table_data = table_data };
    }

    pub fn numPalettes(self: CpalTable) u16 {
        return types.field(Layout, "num_palettes", self.table_data);
    }

    pub fn numEntries(self: CpalTable) u16 {
        return types.field(Layout, "num_palette_entries", self.table_data);
    }

    /// Color `entry` of `palette` (0 is the default one); null for one it
    /// does not have.
    pub fn color(self: CpalTable, palette: u16, entry: u16) ?RGBA {
        if (palette >= self.numPalettes() or entry >= self.numEntries()) return null;
        const d = self.table_data;
        const first = @sizeOf(Layout) + 2 * @as(usize, palette);
        if (first + 2 > d.len) return null;
        const record = @as(usize, bytes.getU16BE(d[first..])) + entry;
        const at = types.field(Layout, "color_records_offset", d) + 4 * record;
        if (at + 4 > d.len) return null;
        // blue, green, red, alpha
        return .{ .r = d[at + 2], .g = d[at + 1], .b = d[at], .a = d[at + 3] };
    }
};
