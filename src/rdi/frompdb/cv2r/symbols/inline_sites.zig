//! Inline sites: a scope inside the open one over the addresses the
//! site's binary annotations give, its name and types from the IPI, and
//! the next of the unit's inline site line tables. Ported from the RAD
//! Debugger's `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, the
//! INLINESITE case of symbols pass 2) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../../../../bytes.zig");
const codeview = @import("../../../../codeview/__root__.zig");
const model = @import("../../../make/model.zig");
const building = @import("../../../make/building.zig");
const src_files = @import("../src_files.zig");
const walker = @import("walker.zig");

const Allocator = std.mem.Allocator;
const Walker = walker.Walker;
const Record = codeview.Record;
const Flags = codeview.inline_site.StepFlags;
const leaf = codeview.leaf;

/// The inlinee's name, type and owner, as its FUNC_ID or MFUNC_ID says.
const Inlinee = struct {
    name: []const u8 = "",
    type: ?*model.Type = null,
    owner: ?*model.Type = null,
};

fn inlinee(w: *const Walker, id: codeview.ItemId) Inlinee {
    const c = w.c;
    const ipi = &c.p.ipi_leaf;
    if (id < ipi.itype_first or id >= ipi.itype_opl) return .{};
    const r = ipi.recRange(id);
    const rec = bytes.clampedSlice(ipi.stream.data, r.off, @as(u64, r.off) + r.hdr.size);
    if (rec.len < 2) return .{};
    const raw = rec[2..];
    switch (@as(codeview.LeafKind, @fromBackingInt(r.hdr.kind))) {
        .mfunc_id => {
            const f = bytes.readAt(leaf.MFuncId, raw, 0) orelse return .{};
            return .{
                .name = bytes.cstrAt(raw, @sizeOf(leaf.MFuncId)),
                .type = c.typeFromItype(f.itype),
                .owner = if (f.owner_itype != 0) c.typeFromItype(f.owner_itype) else null,
            };
        },
        .func_id => {
            const f = bytes.readAt(leaf.FuncId, raw, 0) orelse return .{};
            return .{
                .name = bytes.cstrAt(raw, @sizeOf(leaf.FuncId)),
                .type = c.typeFromItype(f.itype),
                .owner = if (f.scope_string_id != 0) c.typeFromItype(f.scope_string_id) else null,
            };
        },
        else => return .{},
    }
}

/// The line table after `lt` in its unit's list, null after the last.
fn nextLineTable(lt: *model.LineTable) ?*model.LineTable {
    const chunk = lt.chunk orelse return lt;
    const idx = (@intFromPtr(lt) - @intFromPtr(chunk.v.ptr)) / @sizeOf(model.LineTable);
    if (idx + 1 < chunk.count) return &chunk.v[idx + 1];
    const next = chunk.next orelse return null;
    return &next.v[0];
}

/// INLINESITE and INLINESITE2, where scopes are a subset.
pub fn inlineSite(w: *Walker, record: Record) Allocator.Error!void {
    const site = src_files.InlineSiteRecord.of(record);
    const info: Inlinee = if (site) |s| inlinee(w, s.inlinee) else .{};
    const inline_site = try w.unit.inline_sites.push(w.arena, w.caps.inline_sites);
    inline_site.name = info.name;
    inline_site.type = info.type;
    inline_site.owner = info.owner;
    inline_site.line_table = w.inline_line_table;
    if (w.inline_line_table) |lt| w.inline_line_table = nextLineTable(lt);

    const scope = try w.pushScope();
    scope.inline_site = inline_site;
    if (w.openScope()) |parent| {
        walker.appendChild(parent, scope);
        scope.parent_scope = parent;
        scope.symbol = parent.symbol;
    }
    try w.push(scope);

    const s = site orelse return;
    var decoder: codeview.InlineSiteDecoder = .init(0, 0, w.procedure_base_voff);
    decoder.separated_code_voffs = w.separated_code_voffs;
    var ranges: std.ArrayList(model.Rng1U64) = .empty;
    while (true) {
        const step = decoder.step(s.annots);
        if (step.flags & Flags.@"error" != 0) break;
        if (step.flags & Flags.emit_range != 0) try ranges.append(w.arena, .{ .min = step.range.min, .max = step.range.max });
        if (step.flags & Flags.extend_last_range != 0 and ranges.items.len != 0) ranges.items[ranges.items.len - 1].max = step.range.max;
        if (step.flags == 0) break;
    }
    if (decoder.@"error") {
        inline_site.line_table = null;
        return;
    }
    for (ranges.items) |r| try building.scopePushVoffRange(w.arena, &w.unit.scopes, scope, r);
}
