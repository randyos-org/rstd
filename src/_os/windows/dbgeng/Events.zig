//! What the engine tells of as the program runs, which is only the modules
//! it loads: an `IDebugEventCallbacksWide` whose answers never stop the
//! program. The engine calls it on its own thread, in a wait.

const win32 = @import("win32");
const std = @import("std");

const dbg = win32.system.diagnostics.debug;
const Callbacks = dbg.IDebugEventCallbacksWide;
const HRESULT = win32.zig.HRESULT;
const IUnknown = win32.system.com.IUnknown;
const Guid = win32.zig.Guid;

const Events = @This();

/// Called as a module comes, with its symbols to be had and none of its
/// code run yet.
pub const Hook = struct { ctx: *anyopaque, call: *const fn (*anyopaque) void };

/// The object itself, first, as the engine is given its address.
object: Callbacks = .{ .vtable = &vtable },
module_loaded: ?Hook = null,

pub fn callbacks(o: *Events) *Callbacks {
    return &o.object;
}

const s_ok: HRESULT = @bitCast(@as(u32, 0));
/// `DEBUG_STATUS_NO_CHANGE`.
const no_change: HRESULT = @bitCast(dbg.DEBUG_STATUS_NO_CHANGE);

const vtable: Callbacks.VTable = .{
    .base = .{ .QueryInterface = &queryInterface, .AddRef = &addRef, .Release = &release },
    .GetInterestMask = &interestMask,
    .Breakpoint = &breakpoint,
    .Exception = &exception,
    .CreateThread = &createThread,
    .ExitThread = &exitThread,
    .CreateProcessA = &createProcess,
    .ExitProcess = &exitProcess,
    .LoadModule = &loadModule,
    .UnloadModule = &unloadModule,
    .SystemError = &systemError,
    .SessionStatus = &sessionStatus,
    .ChangeDebuggeeState = &changed,
    .ChangeEngineState = &changed,
    .ChangeSymbolState = &changed,
};

fn queryInterface(self: *const IUnknown, iid: *const Guid, out: **anyopaque) callconv(.winapi) HRESULT {
    for ([_]*const Guid{ win32.system.com.IID_IUnknown, dbg.IID_IDebugEventCallbacksWide }) |id| {
        if (!std.mem.eql(u8, &id.Bytes, &iid.Bytes)) continue;
        out.* = @ptrCast(@constCast(self));
        return s_ok;
    }
    const e_no_interface: u32 = 0x80004002;
    return @bitCast(e_no_interface);
}

fn addRef(_: *const IUnknown) callconv(.winapi) u32 {
    return 1;
}

fn release(_: *const IUnknown) callconv(.winapi) u32 {
    return 1;
}

fn interestMask(_: *const Callbacks, mask: ?*u32) callconv(.winapi) HRESULT {
    if (mask) |m| m.* = dbg.DEBUG_EVENT_LOAD_MODULE;
    return s_ok;
}

fn loadModule(self: *const Callbacks, _: u64, _: u64, _: u32, _: ?[*:0]const u16, _: ?[*:0]const u16, _: u32, _: u32) callconv(.winapi) HRESULT {
    const o: *const Events = @alignCast(@fieldParentPtr("object", self));
    if (o.module_loaded) |h| h.call(h.ctx);
    return no_change;
}

// not asked for by the mask

fn breakpoint(_: *const Callbacks, _: ?*dbg.IDebugBreakpoint2) callconv(.winapi) HRESULT {
    return no_change;
}

fn exception(_: *const Callbacks, _: ?*dbg.EXCEPTION_RECORD64, _: u32) callconv(.winapi) HRESULT {
    return no_change;
}

fn createThread(_: *const Callbacks, _: u64, _: u64, _: u64) callconv(.winapi) HRESULT {
    return no_change;
}

fn exitThread(_: *const Callbacks, _: u32) callconv(.winapi) HRESULT {
    return no_change;
}

fn createProcess(_: *const Callbacks, _: u64, _: u64, _: u64, _: u32, _: ?[*:0]const u16, _: ?[*:0]const u16, _: u32, _: u32, _: u64, _: u64, _: u64) callconv(.winapi) HRESULT {
    return no_change;
}

fn exitProcess(_: *const Callbacks, _: u32) callconv(.winapi) HRESULT {
    return no_change;
}

fn unloadModule(_: *const Callbacks, _: ?[*:0]const u16, _: u64) callconv(.winapi) HRESULT {
    return no_change;
}

fn systemError(_: *const Callbacks, _: u32, _: u32) callconv(.winapi) HRESULT {
    return no_change;
}

fn sessionStatus(_: *const Callbacks, _: u32) callconv(.winapi) HRESULT {
    return s_ok;
}

fn changed(_: *const Callbacks, _: u32, _: u64) callconv(.winapi) HRESULT {
    return s_ok;
}
