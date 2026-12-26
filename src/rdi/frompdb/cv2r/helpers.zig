//! The CodeView converter's small helpers: container names, address
//! hashing, section offsets made virtual, and record headers. Ported from
//! the RAD Debugger's `rdi_from_codeview/rdi_from_codeview.c` ("Basic
//! Helpers") at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../../../bytes.zig");
const codeview = @import("../../../codeview/__root__.zig");
const params = @import("params.zig");

/// `cv2r_end_of_cplusplus_container_name`: the index past the last `::` of
/// `str` outside template brackets, 0 for none. `str[0..result - 2]` is the
/// container's name and `str[result..]` the leaf name.
pub fn endOfCplusplusContainerName(str: []const u8) usize {
    if (str.len < 2) return 0;
    var depth: i64 = 0;
    var i = str.len;
    while (i >= 2) : (i -= 1) {
        if (depth == 0 and str[i - 2] == ':' and str[i - 1] == ':') return i;
        if (str[i - 1] == '>') {
            depth += 1;
        } else if (str[i - 1] == '<') {
            depth = @max(depth - 1, 0);
        }
    }
    return 0;
}

/// The container's name of `str`, before its last `::` (empty for none),
/// and where the leaf name starts: the reference's
/// `str8_chop(str8_prefix(name, opl), 2)`.
pub const ContainerName = struct {
    name: []const u8,
    opl: usize,

    pub fn of(str: []const u8) ContainerName {
        const opl = endOfCplusplusContainerName(str);
        return .{ .name = str[0..(opl -| 2)], .opl = opl };
    }
};

/// `cv2r_hash_from_voff`.
pub fn hashFromVoff(voff: u64) u64 {
    return (voff >> 3) ^ ((7 & voff) << 6);
}

/// `cv2r_voff_from_soff`: offset `soff` of section `sec_num` (counted from
/// one) as a virtual offset, 0 for a section out of range.
pub fn voffFromSoff(sections: []const params.Section, sec_num: u64, soff: u64) u64 {
    if (sec_num == 0 or sec_num > sections.len) return 0;
    return sections[@intCast(sec_num - 1)].voff +% soff;
}

/// `cv2r_rec_has_header` and the cast after it: the record's fixed part,
/// null where the record is too short for it.
pub fn recHeader(comptime T: type, record: codeview.Record) ?T {
    return bytes.readAt(T, record.data, 0);
}

/// The symbol kind of a record.
pub fn symKind(record: codeview.Record) codeview.SymKind {
    return @fromBackingInt(record.header.kind);
}

/// `str8_skip_last_slash`: what follows the last `/` or `\` of `str`, all
/// of it where there is none.
pub fn skipLastSlash(str: []const u8) []const u8 {
    const at = std.mem.findLastAny(u8, str, "/\\") orelse return str;
    return str[at + 1 ..];
}
