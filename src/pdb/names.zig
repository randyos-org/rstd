//! The lookups of a PDB that read CodeView records: types by name through
//! the TPI hash, and the symbol names the symbol indices hash. Ported from
//! the RAD Debugger's `pdb/pdb_parse.c` (`pdb_tpi_itypes_from_name`,
//! `pdb_tpi_first_itype_from_name`; the names of
//! `pdb_gsi_symbol_from_string`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const codeview = @import("../codeview/__root__.zig");
const tpi = @import("tpi.zig");

const Allocator = std.mem.Allocator;
const TypeId = codeview.TypeId;

/// A symbol's name, for `Gsi.symbolFromName`: `raw` is the record after
/// its size and kind (`cv_name_from_symbol`).
pub fn symbolName(kind: u16, raw: []const u8) []const u8 {
    return codeview.nameFromSymbol(@fromBackingInt(kind), raw);
}

/// The name a structure, union or enum leaf is found by: its unique name
/// when `compare_unique_name`, else its name; empty for a forward
/// reference or another kind.
fn leafName(kind: codeview.LeafKind, data: []const u8, compare_unique_name: bool) []const u8 {
    var props: u32 = 0;
    var name_at: u64 = 0;
    switch (kind) {
        .class, .structure => {
            const s = bytes.readAt(codeview.leaf.Struct, data, 0) orelse return "";
            props = s.props;
            name_at = @sizeOf(codeview.leaf.Struct) + codeview.readNumeric(data, @sizeOf(codeview.leaf.Struct)).encoded_size;
        },
        .class2, .struct2 => {
            const s = bytes.readAt(codeview.leaf.Struct2, data, 0) orelse return "";
            props = s.props;
            name_at = @sizeOf(codeview.leaf.Struct2) + codeview.readNumeric(data, @sizeOf(codeview.leaf.Struct2)).encoded_size;
        },
        .@"union" => {
            const u = bytes.readAt(codeview.leaf.Union, data, 0) orelse return "";
            props = u.props;
            name_at = @sizeOf(codeview.leaf.Union) + codeview.readNumeric(data, @sizeOf(codeview.leaf.Union)).encoded_size;
        },
        .@"enum" => {
            const e = bytes.readAt(codeview.leaf.Enum, data, 0) orelse return "";
            props = e.props;
            name_at = @sizeOf(codeview.leaf.Enum);
        },
        else => return "",
    }
    if (props & codeview.leaf.TypeProps.fwd_ref != 0) return "";
    const name = bytes.cstrAt(data, name_at);
    if (!compare_unique_name) return name;
    if (props & codeview.leaf.TypeProps.has_unique_name == 0) return "";
    return bytes.cstrAt(data, name_at + name.len + 1);
}

/// The types named `name`, in the hash chain's order, at most `cap` of
/// them (`pdb_tpi_itypes_from_name`). `leaves` is the TPI's leaf stream,
/// whose first type is `itype_first`.
pub fn itypesFromName(gpa: Allocator, hash: *const tpi.TpiHash, leaves: codeview.LeafStream, itype_first: TypeId, name: []const u8, compare_unique_name: bool, cap: u32) Allocator.Error![]TypeId {
    var out: std.ArrayList(TypeId) = .empty;
    errdefer out.deinit(gpa);
    if (hash.bucket_count == 0) return out.toOwnedSlice(gpa);
    for (hash.bucket(hash.bucketIndex(name))) |itype| {
        if (itype < itype_first or itype - itype_first >= leaves.count()) continue;
        const r = leaves.recRange(itype - itype_first);
        if (r.hdr.size < 2 or @as(u64, r.off) + r.hdr.size > leaves.data.len) continue;
        const data = leaves.data[r.off + 2 ..][0 .. r.hdr.size - 2];
        if (!std.mem.eql(u8, leafName(@fromBackingInt(r.hdr.kind), data, compare_unique_name), name)) continue;
        try out.append(gpa, itype);
        if (out.items.len == cap) break;
    }
    return out.toOwnedSlice(gpa);
}

/// The first type named `name`, 0 where none is
/// (`pdb_tpi_first_itype_from_name`).
pub fn firstItypeFromName(gpa: Allocator, hash: *const tpi.TpiHash, leaves: codeview.LeafStream, itype_first: TypeId, name: []const u8, compare_unique_name: bool) Allocator.Error!TypeId {
    const found = try itypesFromName(gpa, hash, leaves, itype_first, name, compare_unique_name, 1);
    defer gpa.free(found);
    return if (found.len != 0) found[0] else 0;
}
