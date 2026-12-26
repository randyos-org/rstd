//! Where each function's frame is in a program without `.pdata` (`unwind.x86_frames`):
//! a table of rstd's own beside the call sites' (`call_sites.zig`), which
//! says how the reference's reader passes over them. The section is a
//! `Header`, the rows, then the rules.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const parse_ = @import("parse.zig");
const x86_frames = @import("../unwind/x86_frames.zig");

const Allocator = std.mem.Allocator;
const Row = x86_frames.Row;
const Rule = x86_frames.Rule;
const Table = x86_frames.Table;

/// Where the section is in the section table.
pub const section_kind: format.SectionKind = @fromBackingInt(@as(u32, format.SectionKind.count + 1));

/// "rstdfram", which tells it from what a later format puts in its place.
pub const magic: u64 = std.mem.readInt(u64, "rstdfram", .little);
pub const version = 2;

pub const Header = extern struct {
    magic: u64 = magic,
    version: u32 = version,
    row_count: u32 = 0,
    rule_count: u32 = 0,
    pad: u32 = 0,
};

/// The table of a file; empty for one without, or that does not read.
pub fn table(p: *const parse_.Parsed) Table {
    const raw = p.sectionRawData(section_kind);
    if (raw.encoding != .unpacked) return .{};
    const h = bytes.readAt(Header, raw.data, 0) orelse return .{};
    if (h.magic != magic or h.version != version) return .{};
    const rows_end = @sizeOf(Header) + @as(u64, h.row_count) * @sizeOf(Row);
    const end = rows_end + @as(u64, h.rule_count) * @sizeOf(Rule);
    if (end > raw.data.len) return .{};
    return .{ .rows = raw.data[@sizeOf(Header)..@intCast(rows_end)], .rules = raw.data[@intCast(rows_end)..@intCast(end)] };
}

/// The section's bytes; none for an empty table.
pub fn sectionBytes(arena: Allocator, t: Table) Allocator.Error![]const u8 {
    if (t.rows.len == 0) return "";
    const header: Header = .{ .row_count = @intCast(t.rowCount()), .rule_count = @intCast(t.ruleCount()) };
    return std.mem.concat(arena, u8, &.{ std.mem.asBytes(&header), t.rows, t.rules });
}

test {
    _ = @import("_test/frames.zig");
}
