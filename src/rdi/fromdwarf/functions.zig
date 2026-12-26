//! The functions the image's own symbol table names: a name for one whose
//! entry has none, and a procedure for one without debug information, as
//! those of the C runtime.

const std = @import("std");
const pe = @import("../../pe/__root__.zig");
const model = @import("../make/model.zig");
const building = @import("../make/building.zig");
const context = @import("context.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;
const Range = @import("../../dwarf/__root__.zig").File.Range;

const chunk_cap = 1024;

/// `link_name` is the name as the linker has it.
pub const Function = struct { voff: u64, name: []const u8, link_name: []const u8 };

/// The functions of the image's symbol table, by where they are; of two at
/// one place the first counts.
pub fn read(c: *Context) Allocator.Error![]const Function {
    var out: std.ArrayList(Function) = .empty;
    var it: pe.symbols.Iterator = .init(c.info, c.p.exe_data);
    while (it.next()) |s| {
        if (!s.isFunction() or s.name.len == 0) continue;
        const voff = s.voff(c.info) orelse continue;
        const section = &c.info.sections[pe.coff.sectionFromVoff(c.info.sections, voff) orelse continue];
        if (section.flags.MEM_EXECUTE) try out.append(c.arena, .{ .voff = voff, .name = if (c.arch() == .x86) undecorated(s.name) else s.name, .link_name = s.name });
    }
    std.mem.sort(Function, out.items, {}, struct {
        fn before(_: void, a: Function, b: Function) bool {
            return a.voff < b.voff;
        }
    }.before);
    var n: usize = 0;
    for (out.items) |f| {
        if (n != 0 and out.items[n - 1].voff == f.voff) continue;
        out.items[n] = f;
        n += 1;
    }
    return out.items[0..n];
}

/// The source's name of the 32-bit C function `name`: without the underscore
/// before it and the size of its parameters after it (`_f`, `_f@8`, `@f@8`).
pub fn undecorated(name: []const u8) []const u8 {
    if (name.len < 2 or (name[0] != '_' and name[0] != '@')) return name;
    const at = std.mem.findScalarLast(u8, name[1..], '@') orelse return if (name[0] == '_') name[1..] else name;
    const digits = name[1..][at + 1 ..];
    if (at == 0 or digits.len == 0) return name;
    for (digits) |d| if (!std.ascii.isDigit(d)) return name;
    return name[1..][0..at];
}

/// The name of the function that starts at `voff`, empty for none.
pub fn nameAt(functions: []const Function, voff: u64) []const u8 {
    const i = std.sort.binarySearch(Function, functions, voff, struct {
        fn order(at: u64, f: Function) std.math.Order {
            return std.math.order(at, f.voff);
        }
    }.order) orelse return "";
    return functions[i].name;
}

/// A procedure for each function no entry is of, in a unit of their own.
pub fn build(c: *Context) Allocator.Error!void {
    if (!c.has(.procedures) and !c.has(.scopes)) return;
    const covered = try coveredCode(c);
    const raw_pdata = pe.BinInfo.directory(c.info, c.p.exe_data, .exceptions) catch "";
    var dst: ?*model.Unit = null;
    var i: usize = 0;
    for (c.functions, 0..) |f, n| {
        while (i < covered.len and covered[i].max <= f.voff) i += 1;
        if (i < covered.len and covered[i].min <= f.voff) continue;
        const after = @min(
            if (n + 1 < c.functions.len) c.functions[n + 1].voff else std.math.maxInt(u64),
            if (i < covered.len) covered[i].min else std.math.maxInt(u64),
        );
        const unit = dst orelse try c.units.push(c.arena, 1);
        dst = unit;
        const symbol = try unit.procedures.push(c.arena, chunk_cap);
        symbol.name = f.name;
        symbol.link_name = if (c.p.single_symbol_name) "" else f.link_name;
        const scope = try unit.scopes.push(c.arena, chunk_cap);
        scope.symbol = symbol;
        symbol.root_scope = scope;
        try building.scopePushVoffRange(c.arena, &unit.scopes, scope, .{ .min = f.voff, .max = @min(after, end(c, raw_pdata, f.voff)) });
    }
}

/// Where the function at `voff` ends as the function table has it, or else
/// its section.
fn end(c: *const Context, raw_pdata: []const u8, voff: u64) u64 {
    if (pe.pdata.offFromVoff(raw_pdata, voff)) |off| {
        if (pe.pdata.entry(raw_pdata, off / @sizeOf(pe.format.IntelPdata))) |e| {
            if (e.voff_first == voff) return e.voff_one_past_last;
        }
    }
    const section = &c.info.sections[pe.coff.sectionFromVoff(c.info.sections, voff) orelse return voff + 1];
    return @as(u64, section.virtual_address) + section.virtual_size;
}

/// The code of the procedures made so far, in the order of offsets.
fn coveredCode(c: *Context) Allocator.Error![]const Range {
    var out: std.ArrayList(Range) = .empty;
    var units = c.units.first;
    while (units) |un| : (units = un.next) for (un.items()) |*u| {
        var scopes = u.scopes.first;
        while (scopes) |sn| : (scopes = sn.next) for (sn.items()) |*s| {
            if (s.parent_scope != null) continue;
            var r = s.voff_ranges.first;
            while (r) |x| : (r = x.next) try out.append(c.arena, .{ .min = x.v.min, .max = x.v.max });
        };
    };
    std.mem.sort(Range, out.items, {}, struct {
        fn before(_: void, a: Range, b: Range) bool {
            return a.min < b.min;
        }
    }.before);
    return out.items;
}
