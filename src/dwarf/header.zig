//! Unit headers of `.debug_info` (DWARF 5, 7.5.1), versions 2 to 5, and of
//! DWARF 4's `.debug_types` (its 7.5.1.2).

const std = @import("std");
const cursor = @import("cursor.zig");
const form = @import("form.zig");

const UT = std.dwarf.UT;
const Cursor = cursor.Cursor;

pub const Error = cursor.Error || error{
    /// A version other than 2 to 5.
    UnsupportedVersion,
    /// A unit's length runs past its section, or is one of the reserved ones.
    BadUnitLength,
    /// An address size other than 1 to 8 bytes.
    BadAddressSize,
};

/// The length that starts a unit of `.debug_info`, `.debug_line` and the
/// tables by index: how wide its offsets are and where it ends.
pub const Length = struct {
    format: std.dwarf.Format,
    /// The offset past the unit.
    end: u64,

    pub fn read(c: *Cursor) Error!Length {
        const first = try c.int(u32);
        const format: std.dwarf.Format = if (first == 0xffff_ffff) .@"64" else .@"32";
        if (format == .@"32" and first >= 0xffff_fff0) return error.BadUnitLength;
        const len = if (format == .@"64") try c.int(u64) else first;
        if (len > c.r.end - c.r.seek) return error.BadUnitLength;
        return .{ .format = format, .end = c.pos() + len };
    }
};

pub const UnitHeader = struct {
    /// Where the unit starts in its section; its own references count from
    /// here.
    off: u64,
    end: u64,
    /// Where its first entry is.
    entries_off: u64,
    encoding: form.Encoding,
    /// A `UT` value; `compile` before DWARF 5, which says no more.
    unit_type: u8,
    abbrev_off: u64,
    /// A type unit's signature, and its type's offset in the unit.
    type_signature: u64 = 0,
    type_off: u64 = 0,
    /// The identifier of a unit split in two since DWARF 5.
    dwo_id: u64 = 0,

    /// Whether the unit holds a type.
    pub fn hasType(h: *const UnitHeader) bool {
        return h.unit_type == UT.type or h.unit_type == UT.split_type;
    }

    /// The header at `off` of `.debug_info`, or of `.debug_types` if
    /// `types`.
    pub fn read(info: []const u8, off: u64, types: bool) Error!UnitHeader {
        var c: Cursor = .at(info, off);
        const length: Length = try .read(&c);
        const version = try c.int(u16);
        if (version < 2 or version > 5) return error.UnsupportedVersion;
        var h: UnitHeader = .{
            .off = off,
            .end = length.end,
            .entries_off = 0,
            .encoding = .{ .version = version, .format = length.format, .addr_size = 0 },
            .unit_type = UT.compile,
            .abbrev_off = 0,
        };
        const off_size = h.encoding.offsetSize();
        if (version >= 5) {
            h.unit_type = try c.int(u8);
            h.encoding.addr_size = try c.int(u8);
            h.abbrev_off = try c.sized(off_size);
            switch (h.unit_type) {
                UT.skeleton, UT.split_compile => h.dwo_id = try c.int(u64),
                UT.type, UT.split_type => {
                    h.type_signature = try c.int(u64);
                    h.type_off = try c.sized(off_size);
                },
                else => {},
            }
        } else {
            h.abbrev_off = try c.sized(off_size);
            h.encoding.addr_size = try c.int(u8);
            if (types) {
                h.unit_type = UT.type;
                h.type_signature = try c.int(u64);
                h.type_off = try c.sized(off_size);
            }
        }
        if (h.encoding.addr_size == 0 or h.encoding.addr_size > 8) return error.BadAddressSize;
        h.entries_off = c.pos();
        return h;
    }
};

/// Iterates the unit headers of `.debug_info`, or of `.debug_types`. A
/// unit of another version is skipped, since its length is known.
pub const Iterator = struct {
    info: []const u8,
    off: u64 = 0,
    types: bool = false,

    pub fn next(it: *Iterator) Error!?UnitHeader {
        while (it.off < it.info.len) {
            var c: Cursor = .at(it.info, it.off);
            const length: Length = try .read(&c);
            const off = it.off;
            it.off = length.end;
            // padding between units
            if (length.end == c.pos()) continue;
            return UnitHeader.read(it.info, off, it.types) catch |err| switch (err) {
                error.UnsupportedVersion => continue,
                else => return err,
            };
        }
        return null;
    }
};
