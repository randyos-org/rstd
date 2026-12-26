//! What a call gave the function it called, by the address it returns to:
//! a table of rstd's own, not of the RAD Debugger's RDI format, whose
//! `CallSiteValue` operation has nothing to answer it. The table is one
//! more section after the format's own, which the reference's reader never
//! asks for; no record of the format is changed, and a file without the
//! section has no call sites. It moves when a later version of the format
//! takes its place.
//!
//! The section is a `Header`, its sites by `return_voff`, then the values.
//! A value's location is a location of the format's, and its bytecode is
//! with the others in the format's section.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const location = @import("location.zig");
const parse_ = @import("parse.zig");

const Parsed = parse_.Parsed;
const View = parse_.View;

/// Where the section is in the section table.
pub const section_kind: format.SectionKind = @fromBackingInt(@as(u32, format.SectionKind.count));

/// "rstdcall", which tells it from what a later format puts in its place.
pub const magic: u64 = std.mem.readInt(u64, "rstdcall", .little);
pub const version = 1;

pub const Header = extern struct {
    magic: u64 = magic,
    version: u32 = version,
    site_count: u32 = 0,
    value_count: u32 = 0,
    pad: u32 = 0,
};

/// A call: its values are those up to the next site's first.
pub const Site = extern struct {
    /// The image offset of the instruction the call returns to.
    return_voff: u32 = 0,
    value_first: u32 = 0,
};

/// What a register held as the called function began, computed with the
/// caller's registers.
pub const Value = extern struct {
    location: u64 align(4) = 0,
    /// RDI's code of the register.
    reg_code: u32 = 0,
};

/// The table of a file.
pub const Table = struct {
    sites: View(Site) = .{},
    values: View(Value) = .{},

    /// Empty for a file without one, or with one that does not read.
    pub fn init(p: *const Parsed) Table {
        const raw = p.sectionRawData(section_kind);
        if (raw.encoding != .unpacked) return .{};
        const h = bytes.readAt(Header, raw.data, 0) orelse return .{};
        if (h.magic != magic or h.version != version) return .{};
        const sites_end = @sizeOf(Header) + @as(u64, h.site_count) * @sizeOf(Site);
        const end = sites_end + @as(u64, h.value_count) * @sizeOf(Value);
        if (end > raw.data.len) return .{};
        return .{
            .sites = .{ .data = raw.data[@sizeOf(Header)..@intCast(sites_end)], .len = h.site_count },
            .values = .{ .data = raw.data[@intCast(sites_end)..@intCast(end)], .len = h.value_count },
        };
    }

    /// The values of the site `i`.
    pub fn valuesOf(t: *const Table, i: u64) View(Value) {
        const first = t.sites.get(i).value_first;
        const opl = if (i + 1 < t.sites.len) t.sites.get(i + 1).value_first else t.values.len;
        return t.values.sub(first, opl -| first);
    }

    /// What computes the value `reg_code` had as the function began that
    /// returns to `return_voff`; null where the table does not say.
    pub fn find(t: *const Table, return_voff: u64, reg_code: u8) ?location.Location {
        var lo: u64 = 0;
        var hi = t.sites.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (t.sites.get(mid).return_voff < return_voff) lo = mid + 1 else hi = mid;
        }
        if (lo >= t.sites.len or t.sites.get(lo).return_voff != return_voff) return null;
        const values = t.valuesOf(lo);
        for (0..@intCast(values.len)) |i| {
            const v = values.get(i);
            if (v.reg_code == reg_code) return v.location;
        }
        return null;
    }
};

test {
    _ = @import("_test/call_sites.zig");
}
