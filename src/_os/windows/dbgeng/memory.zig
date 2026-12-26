//! The program's memory and registers, and the engine's own evaluator.
//! Part of `Engine`: each function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const Engine = @import("Engine.zig");
const run = @import("run.zig");
const wide = @import("wide.zig");
const wow64 = @import("wow64.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const ok = Engine.ok;
const dbg = win32.system.diagnostics.debug;

/// Reads the program's memory at `address`: how many bytes there were, up
/// to the first that cannot be read.
pub fn read(e: *Engine, address: u64, buf: []u8) usize {
    var done: usize = 0;
    while (done < buf.len) {
        // the engine reads a range of which a page is missing not at all
        const from = address +% done;
        const page_left: usize = 4096 - @as(usize, @intCast(from % 4096));
        const n: u32 = @intCast(@min(buf.len - done, page_left));
        var got: u32 = 0;
        if (!ok(e.data.ReadVirtual(from, buf[done..].ptr, n, &got)) or got == 0) break;
        done += got;
        if (got < n) break;
    }
    return done;
}

/// Writes `bytes` at `address`: how many it could.
pub fn write(e: *Engine, address: u64, bytes: []const u8) usize {
    if (bytes.len == 0) return 0;
    var put: u32 = 0;
    if (!ok(e.data.WriteVirtual(address, @constCast(bytes.ptr), @intCast(bytes.len), &put))) return 0;
    return put;
}

pub const Register = struct {
    name: []const u8,
    /// Its bytes, little-endian; `kind` says what they are.
    bytes: [16]u8,
    size: u8,
    kind: enum { int, float, vector },
};

/// The register `name` of the selected frame; null where there is none.
pub fn registerValue(e: *Engine, name: []const u8) ?Register {
    var name16: [16:0]u16 = undefined;
    if (name.len > name16.len) return null;
    for (name, name16[0..name.len]) |c, *d| d.* = c;
    name16[name.len] = 0;
    var index: u32 = 0;
    if (!ok(e.registers.GetIndexByNameWide(&name16, &index))) return null;
    return registerAt(e, index, name);
}

fn registerAt(e: *Engine, index: u32, name: []const u8) ?Register {
    var i = index;
    var v: [1]dbg.DEBUG_VALUE = undefined;
    if (!ok(e.registers.GetValues2(dbg.DEBUG_REGSRC_FRAME, 1, @ptrCast(&i), 0, &v))) return null;
    var out: Register = .{ .name = name, .bytes = @splat(0), .size = 0, .kind = .int };
    out.size, out.kind = switch (v[0].Type) {
        dbg.DEBUG_VALUE_INT8 => .{ 1, .int },
        dbg.DEBUG_VALUE_INT16 => .{ 2, .int },
        dbg.DEBUG_VALUE_INT32 => .{ 4, .int },
        dbg.DEBUG_VALUE_INT64 => .{ 8, .int },
        dbg.DEBUG_VALUE_FLOAT32 => .{ 4, .float },
        dbg.DEBUG_VALUE_FLOAT64 => .{ 8, .float },
        dbg.DEBUG_VALUE_FLOAT80, dbg.DEBUG_VALUE_FLOAT82 => .{ 10, .float },
        dbg.DEBUG_VALUE_FLOAT128 => .{ 16, .float },
        dbg.DEBUG_VALUE_VECTOR64 => .{ 8, .vector },
        dbg.DEBUG_VALUE_VECTOR128 => .{ 16, .vector },
        else => return null,
    };
    @memcpy(out.bytes[0..out.size], v[0].Anonymous.RawBytes[0..out.size]);
    return out;
}

/// The selected frame's whole registers, in `a`.
pub fn allRegisters(e: *Engine, a: Allocator) Error![]const Register {
    var n: u32 = 0;
    try e.check(e.registers.GetNumberRegisters(&n));
    var out: std.ArrayList(Register) = .empty;
    for (0..n) |i| {
        var name: [64:0]u16 = undefined;
        var size: u32 = 0;
        var d: dbg.DEBUG_REGISTER_DESCRIPTION = undefined;
        if (!ok(e.registers.GetDescriptionWide(@intCast(i), &name, name.len, &size, &d))) continue;
        const sub_register: u32 = 1;
        if (d.Flags & sub_register != 0) continue;
        const r = registerAt(e, @intCast(i), "") orelse continue;
        var named = r;
        named.name = try wide.written(a, &name, size);
        try out.append(a, named);
    }
    return out.items;
}

pub const Number = union(enum) { int: struct { value: u64, size: u32 }, float: f64 };

/// `expression` by the engine's own C++ evaluator in the selected frame;
/// null where it gives no number. It carries out what the expression does,
/// an assignment too.
pub fn evaluate(e: *Engine, a: Allocator, expression: []const u8) Error!?Number {
    var v: dbg.DEBUG_VALUE = undefined;
    var rest: u32 = 0;
    const text = try wide.from(a, expression);
    if (!ok(e.control.EvaluateWide(text, dbg.DEBUG_VALUE_INVALID, &v, &rest))) return null;
    if (rest < text.len) return null;
    return switch (v.Type) {
        dbg.DEBUG_VALUE_INT8 => .{ .int = .{ .value = v.Anonymous.I8, .size = 1 } },
        dbg.DEBUG_VALUE_INT16 => .{ .int = .{ .value = v.Anonymous.I16, .size = 2 } },
        dbg.DEBUG_VALUE_INT32 => .{ .int = .{ .value = v.Anonymous.I32, .size = 4 } },
        dbg.DEBUG_VALUE_INT64 => .{ .int = .{ .value = v.Anonymous.Anonymous.I64, .size = 8 } },
        dbg.DEBUG_VALUE_FLOAT32 => .{ .float = v.Anonymous.F32 },
        dbg.DEBUG_VALUE_FLOAT64 => .{ .float = v.Anonymous.F64 },
        else => null,
    };
}

/// Gives the register `name` of `thread` itself `bytes`, 8 at most.
pub fn setRegister(e: *Engine, thread: u32, name: []const u8, bytes: []const u8) Error!void {
    if (try wow64.isOutside(e, thread)) return error.EngineFailed;
    try run.useThread(e, thread);
    var arena: std.heap.ArenaAllocator = .init(e.gpa);
    defer arena.deinit();
    var index: u32 = 0;
    try e.check(e.registers.GetIndexByNameWide(try wide.from(arena.allocator(), name), &index));
    var v: dbg.DEBUG_VALUE = undefined;
    try e.check(e.registers.GetValue(index, &v));
    const n = @min(bytes.len, 8);
    @memcpy(v.Anonymous.RawBytes[0..n], bytes[0..n]);
    try e.check(e.registers.SetValue(index, &v));
    e.forgetStop();
}
