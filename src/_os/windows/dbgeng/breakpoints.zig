//! The engine's breakpoints: at an address, a source line, a function, and
//! on data. Part of `Engine`: each function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const Engine = @import("Engine.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const dbg = win32.system.diagnostics.debug;

pub const Breakpoint = struct {
    /// The engine's, given in a stop.
    id: u32,
    address: u64,
    /// The line it is at, where asked for by one.
    line: u32 = 0,
};

pub const Kind = enum { stays, once };

fn add(e: *Engine, kind: u32) Error!*dbg.IDebugBreakpoint2 {
    var bp: ?*dbg.IDebugBreakpoint2 = null;
    try e.check(e.control.AddBreakpoint2(kind, dbg.DEBUG_ANY_ID, &bp));
    return bp orelse error.EngineFailed;
}

pub fn atAddress(e: *Engine, at: u64, kind: Kind) Error!Breakpoint {
    const bp = try add(e, dbg.DEBUG_BREAKPOINT_CODE);
    errdefer _ = e.control.RemoveBreakpoint2(bp);
    var id: u32 = 0;
    try e.check(bp.GetId(&id));
    try e.check(bp.SetOffset(at));
    try e.check(bp.AddFlags(dbg.DEBUG_BREAKPOINT_ENABLED | if (kind == .once) dbg.DEBUG_BREAKPOINT_ONE_SHOT else 0));
    return .{ .id = id, .address = at };
}

/// At the first line of `file` with code at or after `line`; null where the
/// modules loaded have none.
pub fn atLine(e: *Engine, a: Allocator, file: []const u8, line: u32) Error!?Breakpoint {
    const at = try e.lineAddress(a, file, line) orelse return null;
    var bp = try atAddress(e, at.address, .stays);
    bp.line = at.line;
    return bp;
}

/// In the function `name`, once its frame is set up; null where the modules loaded have none.
pub fn atSymbol(e: *Engine, a: Allocator, name: []const u8, kind: Kind) Error!?Breakpoint {
    const at = try e.global(a, name) orelse return null;
    return switch (at.place) {
        .memory => |start| try atAddress(e, try e.afterPrologue(a, start), kind),
        .register, .constant, .nowhere => null,
    };
}

pub const Access = enum { write, read_write };

/// On `size` bytes at `at`: 1, 2, 4 or 8, at a multiple of itself. The
/// processor has four, and the engine tells of too many only as the program
/// goes on.
pub fn onData(e: *Engine, at: u64, size: u32, access: Access) Error!Breakpoint {
    const bp = try add(e, dbg.DEBUG_BREAKPOINT_DATA);
    errdefer _ = e.control.RemoveBreakpoint2(bp);
    var id: u32 = 0;
    try e.check(bp.GetId(&id));
    try e.check(bp.SetDataParameters(size, switch (access) {
        .write => dbg.DEBUG_BREAK_WRITE,
        .read_write => dbg.DEBUG_BREAK_READ | dbg.DEBUG_BREAK_WRITE,
    }));
    try e.check(bp.SetOffset(at));
    try e.check(bp.AddFlags(dbg.DEBUG_BREAKPOINT_ENABLED));
    return .{ .id = id, .address = at };
}

pub fn remove(e: *Engine, id: u32) void {
    var bp: ?*dbg.IDebugBreakpoint2 = null;
    if (Engine.ok(e.control.GetBreakpointById2(id, &bp))) _ = e.control.RemoveBreakpoint2(bp);
}
