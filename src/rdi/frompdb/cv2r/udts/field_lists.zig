//! The field lists of a record or enum: the first, and each an INDEX
//! field continues it in, each taken once it is new. Ported from the RAD
//! Debugger's `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`,
//! "build UDTs": "gather all fields", `FieldListTask`) at d33d0a49 (MIT;
//! Epic Games Tools).

const std = @import("std");
const params = @import("../params.zig");
const leaves = @import("../types/leaves.zig");

const Allocator = std.mem.Allocator;

/// The walk: a stack of field lists to read, and those taken.
pub const Walk = struct {
    todo: std.ArrayList(u32) = .empty,
    done: std.ArrayList(u32) = .empty,

    /// A walk from field list `itype`.
    pub fn start(w: *Walk, arena: Allocator, itype: u32) Allocator.Error!void {
        w.todo.clearRetainingCapacity();
        w.done.clearRetainingCapacity();
        try w.todo.append(arena, itype);
    }

    /// The next field list's fields, null once there are no more; one
    /// that is out of range or not a field list is taken and skipped.
    pub fn next(w: *Walk, arena: Allocator, tpi: *const params.LeafStream) Allocator.Error!?[]const u8 {
        while (w.todo.pop()) |itype| {
            try w.done.append(arena, itype);
            if (itype < tpi.itype_first or tpi.itype_opl <= itype) continue;
            const l = leaves.at(tpi, itype) orelse continue;
            if (l.kind != .fieldlist) continue;
            return l.data;
        }
        return null;
    }

    /// An INDEX field: its field list is read later unless it was taken.
    pub fn follow(w: *Walk, arena: Allocator, itype: u32) Allocator.Error!void {
        if (std.mem.findScalar(u32, w.done.items, itype) != null) return;
        try w.todo.append(arena, itype);
    }
};
