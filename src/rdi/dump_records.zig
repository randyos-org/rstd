//! The dump's subsets of types, symbols, scopes and names. Ported from
//! `rdi_dump_list_from_parsed` in the RAD Debugger's `rdi/rdi_local.c` at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("format.zig");
const types = @import("types.zig");
const location = @import("location.zig");
const call_sites = @import("call_sites.zig");
const frame_table = @import("frames.zig");
const x86_frames = @import("../unwind/x86_frames.zig");
const local = @import("local.zig");
const dump_ = @import("dump.zig");
const parse_ = @import("parse.zig");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Parsed = parse_.Parsed;
const DumpError = dump_.DumpError;

pub fn typeNodes(gpa: Allocator, w: *Writer, p: *const Parsed) DumpError!void {
    const v = p.table(.type_nodes);
    for (0..@intCast(v.len)) |idx| {
        const t = v.get(idx);
        try w.print("\n  // type[{d}]\n  {{\n", .{idx});
        try w.print("    kind: {s}\n", .{t.kind.name() orelse ""});
        if (t.kind == .modifier) {
            try w.writeAll("    flags: ");
            try local.writeFlags(w, t.flags, types.TypeModifierFlags.names);
            try w.writeByte('\n');
        } else if (t.flags != 0) {
            try w.writeAll("    flags: ");
            try local.writeHexAlt(w, t.flags, 0);
            try w.writeAll(" (missing stringizer path)\n");
        }
        try w.print("    byte_size: {d}\n", .{t.byte_size});
        if (t.kind.isBuiltIn()) {
            try w.print("    name: '{s}'\n", .{p.stringFromIdx(t.nameStringIdx())});
        } else if (t.kind == .array) {
            try w.print("    constructed__direct_type: {d}\n", .{t.directTypeIdx()});
            try w.print("    constructed__array_count: {d}\n", .{t.count()});
        } else if (t.kind == .function or t.kind == .method) {
            const run = p.idxRunFromFirstCount(t.paramIdxRunFirst(), t.count());
            var first: u64 = 0;
            if (t.kind == .method) {
                try w.writeAll("    constructed__this_type: ");
                if (run.len > 0) {
                    try w.print("{d}", .{run.get(0)});
                    first = 1;
                } else try w.writeAll("???");
                try w.print(" // idx_run[{d}]\n", .{t.paramIdxRunFirst()});
            }
            try w.writeAll("    constructed__params: [");
            var i = first;
            while (i < run.len) : (i += 1) {
                if (i > first) try w.writeAll(", ");
                try w.print("{d}", .{run.get(i)});
            }
            try w.print("] // idx_run[{d}]\n", .{t.paramIdxRunFirst()});
            try w.print("    return_type: {d}\n", .{t.directTypeIdx()});
        } else if (t.kind.isConstructed()) {
            try w.print("    constructed__direct_type: {d}\n", .{t.directTypeIdx()});
        } else if (t.kind.isUserDefined()) {
            const name = try local.fullyQualifiedType(gpa, p, t);
            defer gpa.free(name);
            try w.print("    name: '{s}'\n", .{name});
            try w.print("    user_defined__direct_type: {d}\n", .{t.directTypeIdx()});
            try w.print("    user_defined__udt: {d}\n", .{t.udtIdx()});
        } else if (t.kind == .bitfield) {
            try w.print("    bitfield__off: {d}\n", .{t.bitfieldOff()});
            try w.print("    bitfield__size: {d}\n", .{t.bitfieldSize()});
        }
        try w.writeAll("  }\n");
    }
}

/// The line naming a record's container, where it has one.
fn writeContainer(w: *Writer, container_idx: u32, container_flags: u8) Writer.Error!void {
    if (container_idx == 0) return;
    const what = switch (container_flags & format.ContainerFlags.kind_mask) {
        format.ContainerKind.type_kind => "udt",
        format.ContainerKind.scope => "scope",
        format.ContainerKind.namespace => "namespace",
        else => return,
    };
    try w.print("    container_{s}_idx: {d}\n", .{ what, container_idx });
}

pub fn udts(gpa: Allocator, w: *Writer, p: *const Parsed) DumpError!void {
    const v = p.table(.udts);
    const members = p.table(.members);
    const enum_members = p.table(.enum_members);
    for (0..@intCast(v.len)) |idx| {
        const udt = v.get(idx);
        const name = try local.fullyQualifiedUdt(gpa, p, udt);
        defer gpa.free(name);
        try w.print("\n  // udt[{d}]\n  '{s}':\n  {{\n", .{ idx, name });
        try w.print("    self_type: {d}\n", .{udt.self_type_idx});
        try w.writeAll("    flags: `");
        try local.writeFlags(w, udt.flags, types.UdtFlags.names);
        try w.writeAll("`\n");
        try writeContainer(w, udt.container_idx, udt.container_flags);
        if (udt.file_idx != 0) try w.print("    loc: {{file: {d}, line: {d}, col: {d}}}\n", .{ udt.file_idx, udt.line, udt.col });
        const is_enum = udt.flags & types.UdtFlags.enum_members != 0;
        const all_count = if (is_enum) enum_members.len else members.len;
        const hi = @min(@as(u64, udt.member_first) + udt.member_count, all_count);
        const lo = @min(udt.member_first, hi);
        if (lo < hi) {
            try w.writeAll(if (is_enum) "    enum_members:\n    {\n" else "    members:\n    {\n");
            for (@intCast(lo)..@intCast(hi)) |i| {
                if (is_enum) {
                    const m = enum_members.get(i);
                    try w.print("      '{s}': {d}\n", .{ p.stringFromIdx(m.name_string_idx), m.val });
                } else {
                    const m = members.get(i);
                    try w.print("      '{s}': {{ kind: ", .{p.stringFromIdx(m.name_string_idx)});
                    try local.writeMemberKind(w, m.kind);
                    try w.print(", type: {d}, off: {d} }}\n", .{ m.type_idx, m.off });
                }
            }
            try w.writeAll("    }\n");
        }
        try w.writeAll("  }\n");
    }
}

pub fn symbols(gpa: Allocator, w: *Writer, p: *const Parsed, subset: dump_.Subset, comptime kind: format.SectionKind) DumpError!void {
    const tli = p.element(.top_level_info, 0);
    const v = p.table(kind);
    for (0..@intCast(v.len)) |idx| {
        const sym = v.get(idx);
        const name = try local.fullyQualifiedSymbol(gpa, p, sym);
        defer gpa.free(name);
        try w.print("\n  '{s}': // {s}[{d}]\n  {{\n", .{ name, subset.lowercaseName(), idx });
        try w.print("    type_idx: {d}\n", .{sym.type_idx});
        if (sym.link_name_string_idx != 0) try w.print("    link_name: '{s}'\n", .{p.stringFromIdx(sym.link_name_string_idx)});
        if (sym.root_scope_idx != 0) try w.print("    root_scope_idx: {d}\n", .{sym.root_scope_idx});
        try writeContainer(w, sym.container_idx, sym.container_flags);
        if (location.kind(sym.location) != .null) try writeLocations(w, p, tli.arch, sym.location);
        try w.writeAll("  }\n");
    }
}

/// A symbol's location, or each location of its set with its range.
fn writeLocations(w: *Writer, p: *const Parsed, arch: format.Arch, loc: location.Location) Writer.Error!void {
    if (location.kind(loc) != .set) return writeLocation(w, p, arch, loc, null);
    const set = p.table(.locations_set_elements);
    const first = location.setFirstIndex(loc);
    // from element 0 when the first is past the end, as the reference; it
    // reads on past the table's end, where this stops
    const base = if (first < set.len) first else 0;
    for (0..@intCast(@min(location.setCount(loc), set.len - base))) |i| {
        const e = set.get(base + i);
        try writeLocation(w, p, arch, e.location, .{ e.voff_first, e.voff_opl });
    }
}

fn writeLocation(w: *Writer, p: *const Parsed, arch: format.Arch, loc: location.Location, range: ?struct { u64, u64 }) Writer.Error!void {
    const k = location.kind(loc);
    try w.print("    location:\n    {{\n      kind: {s}\n", .{k.name() orelse ""});
    const r = range orelse .{ 0, std.math.maxInt(u64) };
    if (r[0] == 0 and r[1] == std.math.maxInt(u64)) {
        try w.writeAll("      range: *always*\n");
    } else {
        try w.print("      range: [0x{x}, 0x{x})\n", .{ r[0], r[1] });
    }
    switch (k) {
        .null => try w.writeAll("      *invalid* // null location kind\n"),
        .set => try w.writeAll("      *invalid* // set inside of set\n"),
        .addr_bytecode_stream, .val_bytecode_stream => {
            const all = p.table(.locations_bytecode_data);
            const off = location.bytecodeDataOff(loc);
            const bc: []const u8 = if (off < all.len) all.data[@intCast(off)..@intCast(all.len)] else "";
            try w.writeAll("      bytecode: { ");
            try local.writeBytecode(w, arch, bc);
            try w.writeAll(" }\n");
        },
        .addr_reg_plus_off, .addr_addr_reg_plus_off => {
            const off = location.regOff(loc);
            try w.writeAll("      reg: ");
            try local.writeRegCode(w, arch, location.regCode(loc));
            try w.print("\n      reg_off: {d} (0x{x})\n", .{ off, @as(u16, @truncate(@as(u64, @bitCast(off)))) });
        },
        .val_reg => {
            try w.writeAll("      reg: ");
            try local.writeRegCode(w, arch, location.regCode(loc));
            try w.writeByte('\n');
        },
        .module_off => try w.print("      voff: 0x{x}\n", .{location.voff(loc)}),
        .tls_off => try w.print("      toff: 0x{x}\n", .{location.toff(loc)}),
        .constant_data_off => try w.print("      constant_data_off: 0x{x}\n", .{location.constantDataOff(loc)}),
        _ => {},
    }
    try w.writeAll("    }\n");
}

pub fn callSites(w: *Writer, p: *const Parsed) Writer.Error!void {
    const t: call_sites.Table = .init(p);
    const arch = p.element(.top_level_info, 0).arch;
    for (0..@intCast(t.sites.len)) |i| {
        try w.print("\n  // call_site[{d}]\n  {{\n    return_voff: 0x{x}\n", .{ i, t.sites.get(i).return_voff });
        const values = t.valuesOf(i);
        for (0..@intCast(values.len)) |k| {
            const v = values.get(k);
            try w.writeAll("    reg: ");
            try local.writeRegCode(w, arch, @truncate(v.reg_code));
            try w.writeByte('\n');
            try writeLocations(w, p, arch, v.location);
        }
        try w.writeAll("  }\n");
    }
}

pub fn frames(w: *Writer, p: *const Parsed) Writer.Error!void {
    const t = frame_table.table(p);
    const wide = p.element(.top_level_info, 0).arch == .x64;
    if (t.rows.len != 0) try w.writeByte('\n');
    for (0..t.rowCount()) |i| {
        const row = t.row(i);
        try w.print("  0x{x:0>8}: ", .{row.voff});
        const r = t.ruleOf(row) orelse {
            try w.writeAll("none\n");
            continue;
        };
        const from = registerName(r.reg, wide);
        switch (r.cfa) {
            .register => try w.print("cfa {s}{f}", .{ from, signed(r.offset) }),
            .memory => try w.print("cfa [{s}{f}]", .{ from, signed(r.offset) }),
            .search => try w.print("cfa searched from {s}{f}", .{ from, signed(r.offset) }),
            .outermost => try w.writeAll("outermost"),
            .none, _ => try w.writeAll("cfa not known"),
        }
        for (r.at, 0..) |at, k| {
            const bit = @as(u8, 1) << @intCast(k);
            if (r.saved & bit == 0) continue;
            const reg = if (wide) @tagName(x86_frames.kept64[k]) else if (k < x86_frames.kept.len) @tagName(x86_frames.kept[k]) else continue;
            try w.print(", {s} [{s}{f}]", .{ reg, if (r.by_register & bit != 0) from else "cfa", signed(at) });
        }
        try w.writeByte('\n');
    }
}

fn registerName(reg: x86_frames.Reg, wide: bool) []const u8 {
    if (wide) return std.enums.tagName(x86_frames.Reg64, @fromBackingInt(@backingInt(reg))) orelse "?";
    return std.enums.tagName(x86_frames.Reg, reg) orelse "?";
}

/// An offset with its sign, nothing for 0.
fn signed(v: i32) std.fmt.Alt(i32, writeSigned) {
    return .{ .data = v };
}

fn writeSigned(v: i32, w: *Writer) Writer.Error!void {
    if (v != 0) try w.print("{c}{d}", .{ @as(u8, if (v < 0) '-' else '+'), @abs(v) });
}

pub fn scopes(w: *Writer, p: *const Parsed) Writer.Error!void {
    try w.writeByte('\n');
    const voffs = p.table(.scope_voff_data);
    const locals = p.table(.local_variables);
    const v = p.table(.scopes);
    const at = struct {
        fn f(len: u64, i: u64) u64 {
            return if (i < len) i else 0;
        }
    }.f;
    for (0..@intCast(v.len)) |root| {
        if (v.get(root).parent_scope_idx != 0) continue;
        var depth: i64 = 1;
        var n: u64 = root;
        // a cycle in a damaged file ends the walk once every scope is seen
        var budget = v.len;
        while (n != 0 and budget > 0) : (budget -= 1) {
            const scope = v.get(n);
            const ind = depth * 2;
            var proc_name = p.stringFromIdx(p.element(.procedures, scope.proc_idx).name_string_idx);
            if (proc_name.len == 0) proc_name = "???";
            var site_name = p.stringFromIdx(p.element(.inline_sites, scope.inline_site_idx).name_string_idx);
            if (site_name.len == 0) site_name = "???";
            try local.writeIndent(w, ind);
            try w.print("// scope[{d}]\n", .{n});
            try local.writeIndent(w, ind);
            try w.writeAll("{\n");
            try local.writeIndent(w, ind);
            try w.print("  proc_idx: {d} // {s}\n", .{ scope.proc_idx, proc_name });
            try local.writeIndent(w, ind);
            try w.print("  first_child_scope_idx: {d}\n", .{scope.first_child_scope_idx});
            try local.writeIndent(w, ind);
            try w.print("  next_sibling_scope_idx: {d}\n", .{scope.next_sibling_scope_idx});
            if (scope.inline_site_idx != 0) {
                try local.writeIndent(w, ind);
                try w.print("  inline_site_idx: {d} ('{s}')\n", .{ scope.inline_site_idx, site_name });
            }
            try local.writeIndent(w, ind);
            try w.writeAll("  voff_ranges: ");
            const lo = @min(scope.voff_range_first, voffs.len);
            const hi = @min(scope.voff_range_opl, voffs.len);
            // the reference's count is `hi - lo` in 32 bits, wrapping
            const range_count: u64 = @as(u32, @truncate(hi -% lo));
            var i: u64 = 0;
            while (i + 2 <= range_count) : (i += 2) {
                if (i > 0) try w.writeAll(", ");
                try w.writeByte('[');
                try local.writeHexAlt(w, voffs.get(lo + i), 0);
                try w.writeAll(", ");
                try local.writeHexAlt(w, voffs.get(lo + i + 1), 0);
                try w.writeByte(')');
            }
            try w.writeByte('\n');
            try local.writeIndent(w, ind);
            try w.writeAll("  locals:\n");
            try local.writeIndent(w, ind);
            try w.writeAll("  {\n");
            const local_lo = @min(scope.local_first, locals.len);
            const local_hi = @min(local_lo + scope.local_count, locals.len);
            for (@intCast(local_lo)..@intCast(local_hi)) |li| {
                const l = locals.get(li);
                try local.writeIndent(w, ind);
                try w.print("    '{s}': {{type_idx: {d}}} // local_variable #{d}\n", .{ p.stringFromIdx(l.name_string_idx), l.type_idx, li });
            }
            try local.writeIndent(w, ind);
            try w.writeAll("  }\n");
            var next: u64 = 0;
            if (scope.first_child_scope_idx != 0) {
                next = at(v.len, scope.first_child_scope_idx);
                depth += 1;
            } else {
                var up = n;
                var up_budget = v.len;
                while (up != 0 and up_budget > 0) : (up_budget -= 1) {
                    try local.writeIndent(w, depth * 2);
                    try w.print("}} // scope[/{d}] \n", .{up});
                    const un = v.get(up);
                    if (un.next_sibling_scope_idx != 0) {
                        next = at(v.len, un.next_sibling_scope_idx);
                        break;
                    }
                    up = at(v.len, un.parent_scope_idx);
                    depth -= 1;
                }
            }
            n = next;
        }
    }
}

pub fn inlineSites(w: *Writer, p: *const Parsed) Writer.Error!void {
    const v = p.table(.inline_sites);
    for (0..@intCast(v.len)) |idx| {
        const site = v.get(idx);
        var buf: [3][32]u8 = undefined;
        const type_idx = std.fmt.bufPrint(&buf[0], "type_idx: {d},", .{site.type_idx}) catch unreachable;
        const owner = std.fmt.bufPrint(&buf[1], "owner_type_idx: {d},", .{site.owner_type_idx}) catch unreachable;
        const line_table = std.fmt.bufPrint(&buf[2], "line_table_idx: {d},", .{site.line_table_idx}) catch unreachable;
        try w.writeAll("\n  { ");
        try local.writePadded(w, &.{type_idx}, 25, .right);
        try w.writeByte(' ');
        try local.writePadded(w, &.{owner}, 25, .right);
        try w.writeByte(' ');
        try local.writePadded(w, &.{line_table}, 25, .right);
        try w.writeAll(" name: ");
        try local.writePadded(w, &.{ "'", p.stringFromIdx(site.name_string_idx), "'" }, 64, .right);
        try w.print(" }} // inline_site[{d}]", .{idx});
    }
    try w.writeByte('\n');
}

pub fn nameMaps(w: *Writer, p: *const Parsed) Writer.Error!void {
    const v = p.table(.name_maps);
    for (0..@intCast(v.len)) |idx| {
        const map = p.nameMap(v.get(idx));
        const kind: format.NameMapKind = @fromBackingInt(@as(u32, @truncate(idx)));
        try w.print("\n  // name_map[{d}] ({s})\n  {{\n", .{ idx, kind.name() orelse "" });
        for (0..@intCast(@min(map.bucket_count, map.buckets.len))) |b| {
            const bucket = map.buckets.get(b);
            if (bucket.node_count == 0) continue;
            try w.print("    {d}:\n    {{\n", .{b});
            // the reference reads past a short node table; this stops at its end
            const nodes_hi = @min(@as(u64, bucket.first_node) + bucket.node_count, map.nodes.len);
            for (@intCast(@min(bucket.first_node, nodes_hi))..@intCast(nodes_hi)) |ni| {
                const node = map.nodes.get(ni);
                try w.print("      \"{s}\": ", .{p.stringFromIdx(node.string_idx)});
                if (node.match_count == 1) {
                    try w.print("{d}", .{node.match_idx_or_idx_run_first});
                } else {
                    const run = p.idxRunFromFirstCount(node.match_idx_or_idx_run_first, node.match_count);
                    for (0..@intCast(run.len)) |i| {
                        if (i > 0) try w.writeAll(", ");
                        try w.print("{d}", .{run.get(i)});
                    }
                    try w.print(" // idx_run[{d}]", .{node.match_idx_or_idx_run_first});
                }
                try w.writeByte('\n');
            }
            try w.writeAll("    }\n");
        }
        try w.writeAll("  }\n");
    }
}

pub fn namespaces(gpa: Allocator, w: *Writer, p: *const Parsed) DumpError!void {
    const v = p.table(.namespaces);
    for (0..@intCast(v.len)) |idx| {
        const ns = v.get(idx);
        const what = switch (ns.container_flags & format.ContainerFlags.kind_mask) {
            format.ContainerKind.type_kind => "container_udt_idx",
            format.ContainerKind.namespace => "container_namespace_idx",
            format.ContainerKind.scope => "container_scope_idx",
            else => "container_idx",
        };
        const name = try local.fullyQualifiedNamespace(gpa, p, ns);
        defer gpa.free(name);
        try w.print("\n  '{s}': {{{s}: {d}}} // namespaces[{d}]", .{ name, what, ns.container_idx, idx });
    }
    try w.writeByte('\n');
}

pub fn strings(w: *Writer, p: *const Parsed) Writer.Error!void {
    const n = p.table(.string_table).len;
    for (0..@intCast(n)) |idx| {
        try w.print("\n  \"{s}\" // string[{d}]", .{ p.stringFromIdx(@truncate(idx)), idx });
    }
    try w.writeByte('\n');
}
