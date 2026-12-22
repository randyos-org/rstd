//! Reading a TPI leaf as the type passes do: its bytes where its record
//! fits in the stream, the names of the kinds that have one, and the type
//! indices of an argument list. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the leaf
//! range checks and unpacking of the type passes) at d33d0a49 (MIT; Epic
//! Games Tools).

const std = @import("std");
const bytes = @import("../../../../bytes.zig");
const codeview = @import("../../../../codeview/__root__.zig");
const params = @import("../params.zig");

const leaf = codeview.leaf;
const LeafKind = codeview.LeafKind;
const TypeId = codeview.TypeId;

/// A leaf's kind and its bytes after the kind.
pub const Leaf = struct {
    kind: LeafKind,
    data: []const u8,
};

/// Leaf `itype` of `stream`, null where its record or its kind's header
/// does not fit in the stream.
pub fn at(stream: *const params.LeafStream, itype: TypeId) ?Leaf {
    const r = stream.recRange(itype);
    const kind: LeafKind = @fromBackingInt(r.hdr.kind);
    const size = stream.stream.data.len;
    if (r.hdr.size < 2 or @as(u64, r.off) + r.hdr.size > size or @as(u64, r.off) + 2 + kind.headerSize() > size) return null;
    return .{ .kind = kind, .data = stream.stream.data[r.off + 2 ..][0 .. r.hdr.size - 2] };
}

/// What a structure, class, union, enum or alias leaf names.
pub const Named = struct {
    props: u32 = 0,
    /// The size numeric of a structure, class or union.
    size: codeview.Numeric = .{},
    name: []const u8 = "",
    unique_name: []const u8 = "",
    field_itype: TypeId = 0,
    /// An enum's base type, an alias's type.
    itype: TypeId = 0,
};

/// The names and fixed parts of `l`, null for another kind or one too
/// short for its fixed part.
pub fn named(l: Leaf) ?Named {
    var n: Named = .{};
    var name_at: u64 = 0;
    switch (l.kind) {
        .class, .structure => {
            const s = bytes.readAt(leaf.Struct, l.data, 0) orelse return null;
            n.props = s.props;
            n.field_itype = s.field_itype;
            n.size = codeview.readNumeric(l.data, @sizeOf(leaf.Struct));
            name_at = @sizeOf(leaf.Struct) + n.size.encoded_size;
        },
        .class2, .struct2 => {
            const s = bytes.readAt(leaf.Struct2, l.data, 0) orelse return null;
            n.props = s.props;
            n.field_itype = s.field_itype;
            n.size = codeview.readNumeric(l.data, @sizeOf(leaf.Struct2));
            name_at = @sizeOf(leaf.Struct2) + n.size.encoded_size;
        },
        .@"union" => {
            const u = bytes.readAt(leaf.Union, l.data, 0) orelse return null;
            n.props = u.props;
            n.field_itype = u.field_itype;
            n.size = codeview.readNumeric(l.data, @sizeOf(leaf.Union));
            name_at = @sizeOf(leaf.Union) + n.size.encoded_size;
        },
        .@"enum" => {
            const e = bytes.readAt(leaf.Enum, l.data, 0) orelse return null;
            n.props = e.props;
            n.field_itype = e.field_itype;
            n.itype = e.base_itype;
            name_at = @sizeOf(leaf.Enum);
        },
        .alias => {
            const a = bytes.readAt(leaf.Alias, l.data, 0) orelse return null;
            n.itype = a.itype;
            name_at = @sizeOf(leaf.Alias);
        },
        else => return null,
    }
    n.name = bytes.cstrAt(l.data, name_at);
    n.unique_name = bytes.cstrAt(l.data, name_at + n.name.len + 1);
    return n;
}

/// The name a forward reference is resolved by: its unique name where it
/// is scoped and has one, else its name.
pub fn lookupName(n: Named) struct { name: []const u8, unique: bool } {
    const props = leaf.TypeProps;
    const unique = n.props & props.scoped != 0 and n.props & props.has_unique_name != 0;
    return .{ .name = if (unique) n.unique_name else n.name, .unique = unique };
}

/// The type indices of an ARGLIST leaf.
pub const ArgList = struct {
    data: []const u8,
    count: u32,

    pub fn get(a: ArgList, i: u32) TypeId {
        return std.mem.readInt(u32, a.data[@as(usize, i) * 4 ..][0..4], .little);
    }
};

/// The argument list `itype` of `stream`, null where it is not one or its
/// count does not fit.
pub fn argList(stream: *const params.LeafStream, itype: TypeId) ?ArgList {
    const l = at(stream, itype) orelse return null;
    if (l.kind != .arglist) return null;
    const list = bytes.readAt(leaf.ArgList, l.data, 0) orelse return null;
    const rest = l.data[@sizeOf(leaf.ArgList)..];
    if (list.count > rest.len / 4) return null;
    return .{ .data = rest, .count = list.count };
}
