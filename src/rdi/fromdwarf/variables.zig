//! Variables, parameters and constants, with where they are.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const model = @import("../make/model.zig");
const building = @import("../make/building.zig");
const context = @import("context.zig");
const expressions = @import("expressions.zig");
const names = @import("names.zig");
const type_table = @import("types/table.zig");

const AT = std.dwarf.AT;
const TAG = std.dwarf.TAG;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Env = expressions.Env;
const Ref = dwarf.File.Ref;

const chunk_cap = 1024;

/// Namespaces in namespaces are followed no further than this.
const max_depth = 64;

/// Every unit's variables outside functions, and the enums' values.
pub fn buildGlobals(c: *Context) Allocator.Error!void {
    if (!c.hasAny(&.{ .global_variables, .thread_variables, .constants, .global_variable_name_map, .thread_variable_name_map, .constant_name_map })) return;
    for (0..c.f.units.len) |ui| try globalsIn(c, .{ .unit = @intCast(ui), .die = 0 }, 0);
    for (c.types.pending.items) |p| {
        if (p.type.kind == .@"enum") try enumerators(c, p.type, p.ref);
    }
}

fn globalsIn(c: *Context, r: Ref, depth: u32) Allocator.Error!void {
    if (depth == max_depth) return;
    var it = c.f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        const child: Ref = .{ .unit = r.unit, .die = die };
        const tag = c.f.tag(child);
        if (names.isNamespace(tag)) {
            try globalsIn(c, child, depth + 1);
        } else if (tag == TAG.variable or tag == TAG.constant) {
            const cases = try locate(.{ .c = c, .unit = r.unit }, child);
            if (cases.count != 0) try global(c, child, cases, null);
        }
    }
}

/// A variable with one place in the image or in every thread, or none but
/// a value.
fn global(c: *Context, r: Ref, cases: model.LocationCaseList, scope: ?*model.Scope) Allocator.Error!void {
    const f = c.f;
    const name = f.name(r);
    const first = cases.first orelse return;
    if (name.len == 0) return;
    const loc = first.location;
    const dst = c.unit_states[r.unit].dst;
    const list = switch (loc.kind) {
        .tls_off => &dst.thread_variables,
        .constant_data_off => &dst.constants,
        else => &dst.global_variables,
    };
    if (loc.kind == .tls_off or loc.kind == .module_off) {
        // an inline function's or variable's is in every unit that has it
        const gop = try c.placed.getOrPut(c.arena, .{ .kind = loc.kind, .off = loc.offset, .name = type_table.hashName(name) });
        if (gop.found_existing) return;
    }
    const s = try list.push(c.arena, chunk_cap);
    s.name = name;
    s.type = try type_table.typeOf(c, r);
    s.is_extern = if (f.find(r, AT.external)) |e| (e.value.toUnsigned() orelse 0) != 0 else false;
    s.location_cases = cases;
    if (scope) |x| {
        s.container_scope = x;
        return;
    }
    const in = names.declaredIn(f, r) orelse return;
    if (names.isNamespace(f.tag(in))) {
        s.container_namespace = try names.namespaceOf(c, in);
    } else if (names.isRecord(f.tag(in))) s.container_type = try type_table.fromRef(c, in);
}

/// The values of an enum by name: of its own container, or of the enum
/// itself where the language says so.
fn enumerators(c: *Context, ty: *model.Type, r: Ref) Allocator.Error!void {
    const udt = ty.udt orelse return;
    const scoped = c.f.units[r.unit].hasFlag(r.die, AT.enum_class);
    const dst = c.unit_states[r.unit].dst;
    var val = udt.first_enum_val;
    while (val) |v| : (val = v.next) {
        if (v.name.len == 0) continue;
        const s = try dst.constants.push(c.arena, chunk_cap);
        s.name = v.name;
        s.type = ty;
        s.location_cases = try onlyCase(c, try number(c, v.val));
        if (scoped) {
            s.container_type = ty;
        } else {
            s.container_type = udt.container_type;
            s.container_namespace = udt.container_namespace;
            s.container_scope = udt.container_scope;
        }
    }
}

/// A parameter or a variable of a function, in `scope`. One that is the
/// same for every call is a global of that scope.
pub fn local(env: Env, scope: *model.Scope, r: Ref) Allocator.Error!void {
    const c = env.c;
    const f = c.f;
    const name = f.name(r);
    // a declaration is of a variable elsewhere
    if (name.len == 0 or f.units[r.unit].hasFlag(r.die, AT.declaration)) return;
    const cases = try locate(env, r);
    if (cases.first) |first| switch (first.location.kind) {
        .module_off, .tls_off => return global(c, r, cases, scope),
        else => {},
    };
    if (!c.has(.locals)) return;
    const dst = c.unit_states[r.unit].dst;
    const s = try scope.locals.push(c.arena, 16);
    dst.scopes.extra.local_count += 1;
    s.name = name;
    s.type = try type_table.typeOf(c, r);
    s.is_param = f.tag(r) == TAG.formal_parameter;
    s.location_cases = cases;
}

/// What the variables of the function `r` are placed from. One that is
/// not a register is computed by the procedure's own location.
pub fn frameOf(c: *Context, r: Ref, procedure: *model.Symbol) Allocator.Error!expressions.Frame {
    const env: Env = .{ .c = c, .unit = r.unit };
    const v = c.f.attr(r, AT.frame_base) orelse return .none;
    if (expressionOf(v)) |x| {
        const frame = try expressions.frameOf(env, x);
        if (frame != .procedure) return frame;
    }
    procedure.location_cases = try fromValue(env, v);
    return if (procedure.location_cases.count != 0) .procedure else .none;
}

fn expressionOf(v: dwarf.Value) ?[]const u8 {
    return switch (v) {
        // before DWARF 4 an expression is a block
        .expression, .block => |x| x,
        else => null,
    };
}

/// Where the variable `r` is, or its value; no case where nothing says.
fn locate(env: Env, r: Ref) Allocator.Error!model.LocationCaseList {
    const c = env.c;
    if (c.f.find(r, AT.location)) |found| {
        const ty = try type_table.typeOf(c, r);
        return fromValue(.{ .c = c, .unit = found.ref.unit, .frame = env.frame, .size = if (ty) |t| t.byte_size else 0, .type = ty }, found.value);
    }
    const found = c.f.find(r, AT.const_value) orelse return .{};
    const data: []const u8 = switch (found.value) {
        .block, .expression => |x| x,
        .data16 => |x| try c.arena.dupe(u8, &x),
        else => if (found.value.toUnsigned()) |x|
            (try number(c, x)).value_data
        else if (c.f.string(found.ref.unit, found.value)) |x|
            try c.arena.dupeSentinel(u8, x, 0)
        else
            return .{},
    };
    return onlyCase(c, .{ .kind = .constant_data_off, .value_data = data });
}

fn number(c: *Context, x: u64) Allocator.Error!model.Location {
    return .{ .kind = .constant_data_off, .value_data = try c.arena.dupe(u8, std.mem.asBytes(&std.mem.nativeToLittle(u64, x))) };
}

fn onlyCase(c: *Context, loc: model.Location) Allocator.Error!model.LocationCaseList {
    var cases: model.LocationCaseList = .{};
    try building.locationCaseListPush(c.arena, &cases, loc, .{ .min = 0, .max = std.math.maxInt(u64) });
    return cases;
}

/// The cases of a location's value: an expression, or a list of them each
/// for a range of code.
fn fromValue(env: Env, v: dwarf.Value) Allocator.Error!model.LocationCaseList {
    const c = env.c;
    if (expressionOf(v)) |x| return onlyCase(c, try expressions.toLocation(env, x) orelse return .{});
    const entries = dwarf.loclist.read(c.arena, c.f, env.unit, v) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{},
    };
    var cases: model.LocationCaseList = .{};
    for (entries) |e| {
        const loc = try expressions.toLocation(env, e.expression) orelse continue;
        var range: model.Rng1U64 = .{ .min = 0, .max = std.math.maxInt(u64) };
        if (e.range) |x| {
            const min = c.voffFromAddress(x.min) orelse continue;
            range = .{ .min = min, .max = min + x.len() };
        }
        try building.locationCaseListPush(c.arena, &cases, loc, range);
    }
    // RDI keeps the ranges of a set only: a lone case would hold everywhere
    if (cases.count == 1) {
        const only = cases.first orelse return cases;
        if (only.voff_range.min != 0) try building.locationCaseListPush(c.arena, &cases, .{}, .{});
    }
    return cases;
}
