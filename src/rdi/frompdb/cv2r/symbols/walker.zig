//! The symbols of one unit: the walk over its records that makes its
//! procedures, variables, constants, scopes and locals, keeping the stack
//! of open scopes. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "produce
//! symbols from all streams": symbols passes 0 and 2, and the END,
//! SEPCODE, BLOCK32 and INLINESITE_END cases) at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const model = @import("../../../make/model.zig");
const building = @import("../../../make/building.zig");
const params = @import("../params.zig");
const helpers = @import("../helpers.zig");
const sepcode = @import("../sepcode.zig");
const context = @import("../context.zig");
const procs = @import("procs.zig");
const globals = @import("globals.zig");
const locals = @import("locals.zig");
const defranges = @import("defranges.zig");
const parts = @import("parts.zig");
const constant_syms = @import("constants.zig");
const typedefs = @import("typedefs.zig");
const inline_site_syms = @import("inline_sites.zig");
const frameproc_map = @import("frameprocs.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;
const Record = codeview.Record;

/// Chunk capacities of a unit's lists, from counts of its records
/// ("symbols pass 0").
pub const Caps = struct {
    procedures: u64 = 1,
    global_variables: u64 = 1,
    thread_variables: u64 = 1,
    constants: u64 = 1,
    scopes: u64 = 1,
    inline_sites: u64 = 1,

    pub fn predict(c: *const Context, sym: codeview.SymbolStream) Caps {
        var procedures: u64 = 0;
        var global_variables: u64 = 0;
        var thread_variables: u64 = 0;
        var constants: u64 = 0;
        var scopes: u64 = 0;
        var inline_sites: u64 = 0;
        const scoped = c.has(.scopes);
        var it = codeview.RecIter.initEx(sym.data, .symbol, sym.sym_align);
        while (it.next()) |record| {
            switch (helpers.symKind(record)) {
                .lproc32, .gproc32, .thunk32 => {
                    procedures += 1;
                    scopes += 1;
                },
                .block32 => if (scoped) {
                    scopes += 1;
                },
                .inlinesite, .inlinesite2 => if (scoped) {
                    scopes += 1;
                    inline_sites += 1;
                },
                .ldata32, .gdata32 => global_variables += 1,
                .constant => constants += 1,
                .lthread32, .gthread32 => thread_variables += 1,
                else => {},
            }
        }
        return .{
            .procedures = @max(1, procedures),
            .global_variables = @max(1, global_variables),
            .thread_variables = @max(1, thread_variables),
            .constants = @max(1, constants),
            .scopes = @max(1, scopes),
            .inline_sites = @max(1, inline_sites),
        };
    }
};

/// The state of the walk over a unit's records.
pub const Walker = struct {
    c: *const Context,
    arena: Allocator,
    unit_idx: usize,
    unit: *model.Unit,
    caps: Caps,
    sep_map: sepcode.Map,
    frameprocs: frameproc_map.Frameprocs,
    /// The line table of the next inline site.
    inline_line_table: ?*model.LineTable,
    /// The open scopes, innermost last; an entry may be null where the
    /// scope was not made.
    stack: std.ArrayList(?*model.Scope) = .empty,
    procedure_num: u64 = 0,
    next_procedure_num: u64 = 0,
    procedure_base_voff: u64 = 0,
    separated_code_voffs: []const u64 = &.{},
    proc_flags: u8 = 0,
    regrel_idx: u64 = 0,
    curr_proc_symbol: ?*model.Symbol = null,
    defrange_target: ?*model.Symbol = null,
    /// The locals in parts so far.
    parts: parts.Locals = .empty,

    pub fn sections(w: *const Walker) []const params.Section {
        return w.c.sections();
    }

    /// The innermost open scope's entry, null where none is open.
    pub fn top(w: *const Walker) ?*?*model.Scope {
        if (w.stack.items.len == 0) return null;
        return &w.stack.items[w.stack.items.len - 1];
    }

    /// The innermost open scope, null where none is open or it was not
    /// made.
    pub fn openScope(w: *const Walker) ?*model.Scope {
        const t = w.top() orelse return null;
        return t.*;
    }

    pub fn push(w: *Walker, scope: ?*model.Scope) Allocator.Error!void {
        try w.stack.append(w.arena, scope);
    }

    fn pop(w: *Walker) void {
        _ = w.stack.pop();
        w.defrange_target = null;
    }

    pub fn pushScope(w: *Walker) Allocator.Error!*model.Scope {
        return w.unit.scopes.push(w.arena, w.caps.scopes);
    }

    pub fn pushScopeRange(w: *Walker, scope: *model.Scope, min: u64, max: u64) Allocator.Error!void {
        try building.scopePushVoffRange(w.arena, &w.unit.scopes, scope, .{ .min = min, .max = max });
    }

    /// Converts every record of `sym` ("symbols pass 2").
    pub fn run(w: *Walker, sym: codeview.SymbolStream) Allocator.Error!void {
        const scoped = w.c.has(.scopes);
        var it = codeview.RecIter.initEx(sym.data, .symbol, sym.sym_align);
        while (it.next()) |record| {
            const kind = helpers.symKind(record);
            // without scopes only procedures' root scopes are made, but
            // the stack stays balanced
            if (!scoped and (kind == .block32 or kind == .inlinesite or kind == .inlinesite2)) {
                try w.push(w.openScope());
                w.defrange_target = null;
                continue;
            }
            switch (kind) {
                .end, .inlinesite_end => w.pop(),
                .sepcode => try w.sepcodeRecord(record),
                .block32 => try w.block32(record),
                .ldata32, .gdata32 => if (w.c.make_global_vars) try globals.data32(w, record),
                .lproc32, .gproc32 => try procs.proc32(w, record),
                .thunk32 => if (w.c.make_procedures) try procs.thunk32(w, record),
                .udt => try typedefs.typedef(w, record),
                .regrel32 => try locals.regrel32(w, record),
                .bprel32 => if (w.c.arch == .x86) try locals.bprel32(w, record),
                .lthread32, .gthread32 => if (w.c.make_thread_vars) try globals.thread32(w, record),
                .local => try locals.localRecord(w, record),
                .defrange_register, .defrange_framepointer_rel, .defrange_subfield_register, .defrange_framepointer_rel_full_scope, .defrange_register_rel, .defrange_register_rel_indir => try defranges.defrange(w, record),
                // a global modification is not made, here as in the reference
                .filestatic => w.defrange_target = null,
                .inlinesite, .inlinesite2 => try inline_site_syms.inlineSite(w, record),
                .constant => try constant_syms.constant(w, record),
                else => {},
            }
        }
    }

    /// SEPCODE: a separated chunk has its own END, even after its parent's,
    /// so its parent's root scope is opened again for its locals and
    /// scopes.
    fn sepcodeRecord(w: *Walker, record: Record) Allocator.Error!void {
        const sep = helpers.recHeader(codeview.sym.Sepcode, record) orelse return;
        const chunks = w.sep_map.fromParent(sep.sec_parent, sep.sec_parent_off);
        w.procedure_base_voff = helpers.voffFromSoff(w.sections(), sep.sec_parent, sep.sec_parent_off);
        w.separated_code_voffs = &.{};
        w.procedure_num = 0;
        w.proc_flags = 0;
        w.curr_proc_symbol = null;
        w.defrange_target = null;
        w.regrel_idx = 0;
        var root_scope: ?*model.Scope = null;
        if (chunks) |ch| {
            w.separated_code_voffs = ch.voffs;
            root_scope = ch.root_scope;
            w.procedure_num = ch.procedure_num;
            w.proc_flags = ch.proc_flags;
            if (root_scope) |rs| w.curr_proc_symbol = rs.symbol;
        }
        if (w.c.make_procedures or w.c.has(.scopes)) {
            // an unknown parent still takes a stack entry to balance its
            // END; its empty scope gets no address
            if (root_scope == null and w.c.has(.scopes)) root_scope = try w.pushScope();
            try w.push(root_scope);
        }
    }

    /// BLOCK32: a scope inside the innermost one.
    fn block32(w: *Walker, record: Record) Allocator.Error!void {
        const block = helpers.recHeader(codeview.sym.Block32, record) orelse return;
        const scope = try w.pushScope();
        if (w.top()) |t| {
            if (t.*) |parent| {
                appendChild(parent, scope);
                scope.parent_scope = parent;
                scope.symbol = parent.symbol;
            }
        }
        const voff_first = helpers.voffFromSoff(w.sections(), block.sec, block.off);
        if (voff_first != 0) try w.pushScopeRange(scope, voff_first, voff_first + block.len);
        try w.push(scope);
    }
};

/// `SLLQueuePush_N` on a scope's children.
pub fn appendChild(parent: *model.Scope, child: *model.Scope) void {
    child.next_sibling = null;
    if (parent.last_child) |l| l.next_sibling = child else parent.first_child = child;
    parent.last_child = child;
}

/// Every symbol of unit `unit_idx` converted into `unit`.
pub fn convertUnit(c: *const Context, arena: Allocator, unit_idx: usize, unit: *model.Unit) Allocator.Error!void {
    const sym = c.p.comp_units[unit_idx].sym;
    var w: Walker = .{
        .c = c,
        .arena = arena,
        .unit_idx = unit_idx,
        .unit = unit,
        .caps = .predict(c, sym),
        .sep_map = try .init(arena, sym, c.sections()),
        .frameprocs = try frameproc_map.gather(arena, sym),
        .inline_line_table = c.unit_first_inline_line_tables[unit_idx],
    };
    try w.run(sym);
    c.unit_parts[unit_idx] = w.parts;
}
