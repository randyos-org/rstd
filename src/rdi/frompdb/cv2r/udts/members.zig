//! The members of a structure, class or union, and the values of an enum,
//! from their field lists. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "build UDTs":
//! "equip_members" and "equip_enum_vals") at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");
const bytes = @import("../../../../bytes.zig");
const codeview = @import("../../../../codeview/__root__.zig");
const types = @import("../../../types.zig");
const model = @import("../../../make/model.zig");
const building = @import("../../../make/building.zig");
const params = @import("../params.zig");
const leaves = @import("../types/leaves.zig");
const table = @import("../types/table.zig");
const field_lists = @import("field_lists.zig");

const Allocator = std.mem.Allocator;
const leaf = codeview.leaf;

/// What filling a UDT takes.
pub const Filler = struct {
    arena: Allocator,
    udts: *model.UdtChunkList,
    t: *const table.Table,
    tpi: *const params.LeafStream,
    walk: *field_lists.Walk,

    fn member(f: Filler, udt: *model.Udt, kind: types.MemberKind, name: []const u8, itype: u32, off: u64) Allocator.Error!void {
        const mem = try building.udtPushMember(f.arena, f.udts, udt);
        mem.kind = kind;
        mem.name = name;
        mem.type = f.t.fromItype(itype);
        mem.off = @truncate(off);
    }

    /// "equip_members": every member the field lists from `field_itype`
    /// hold; kinds the reference does not convert are skipped.
    pub fn members(f: Filler, udt: *model.Udt, field_itype: u32) Allocator.Error!void {
        try f.walk.start(f.arena, field_itype);
        while (try f.walk.next(f.arena, f.tpi)) |list| {
            var field: codeview.FieldIter = .{};
            while (field.nextField(list)) {
                const d = field.data;
                switch (field.kind) {
                    .index => if (bytes.readAt(leaf.Index, d, 0)) |lf| try f.walk.follow(f.arena, lf.itype),
                    .member => if (bytes.readAt(leaf.Member, d, 0)) |lf| try f.member(udt, .data_field, field.name, lf.itype, field.numeric[0].toU64()),
                    .stmember => if (bytes.readAt(leaf.StMember, d, 0)) |lf| try f.member(udt, .static_data, field.name, lf.itype, 0),
                    .method => if (bytes.readAt(leaf.Method, d, 0)) |lf| try f.methods(udt, field.name, lf.list_itype),
                    .onemethod => if (bytes.readAt(leaf.OneMethod, d, 0)) |lf| try f.member(udt, methodKind(lf.attribs), field.name, lf.itype, 0),
                    .nesttype => if (bytes.readAt(leaf.NestType, d, 0)) |lf| try f.member(udt, .nested_type, field.name, lf.itype, 0),
                    .nesttypeex => if (bytes.readAt(leaf.NestTypeEx, d, 0)) |lf| try f.member(udt, .nested_type, field.name, lf.itype, 0),
                    .bclass => if (bytes.readAt(leaf.BClass, d, 0)) |lf| try f.member(udt, .base, "", lf.itype, field.numeric[0].toU64()),
                    .vbclass, .ivbclass => if (bytes.readAt(leaf.VBClass, d, 0)) |lf| try f.member(udt, .virtual_base, "", lf.itype, 0),
                    else => {},
                }
            }
        }
    }

    /// METHOD: a member for each method of its method list, all of the
    /// field's name. The reference drops virtual methods' offsets.
    fn methods(f: Filler, udt: *model.Udt, name: []const u8, list_itype: u32) Allocator.Error!void {
        const l = leaves.at(f.tpi, list_itype) orelse return;
        if (l.kind != .methodlist) return;
        var it: codeview.FieldIter = .{};
        while (it.nextMethod(l.data)) {
            const method = bytes.readAt(leaf.MethodListMember, it.data, 0) orelse continue;
            try f.member(udt, methodKind(method.attribs), name, method.itype, 0);
        }
    }

    /// "equip_enum_vals": every value the field lists from `field_itype`
    /// hold.
    pub fn enumVals(f: Filler, udt: *model.Udt, field_itype: u32) Allocator.Error!void {
        try f.walk.start(f.arena, field_itype);
        while (try f.walk.next(f.arena, f.tpi)) |list| {
            var field: codeview.FieldIter = .{};
            while (field.nextField(list)) {
                switch (field.kind) {
                    .index => if (bytes.readAt(leaf.Index, field.data, 0)) |lf| try f.walk.follow(f.arena, lf.itype),
                    .enumerate => {
                        const val = try building.udtPushEnumVal(f.arena, f.udts, udt);
                        val.name = field.name;
                        val.val = field.numeric[0].toU64();
                    },
                    else => {},
                }
            }
        }
    }
};

/// The member kind of a method's attributes.
fn methodKind(attribs: u16) types.MemberKind {
    return switch (leaf.FieldAttribs.methodProp(attribs)) {
        .static => .static_method,
        .virtual, .pure_virtual, .intro, .pure_intro => .virtual_method,
        else => .method,
    };
}
