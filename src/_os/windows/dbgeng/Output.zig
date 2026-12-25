//! What the engine says that the program itself wrote with
//! `OutputDebugString`: an `IDebugOutputCallbacksWide` that keeps it as
//! UTF-8 until it is taken. The engine calls it on its own thread, while it
//! waits for the program.

const std = @import("std");
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const dbg = win32.system.diagnostics.debug;
const Callbacks = dbg.IDebugOutputCallbacksWide;
const HRESULT = win32.zig.HRESULT;
const IUnknown = win32.system.com.IUnknown;
const Guid = win32.zig.Guid;

const Output = @This();

/// The object itself, first, as the engine is given its address.
object: Callbacks = .{ .vtable = &vtable },
gpa: Allocator,
text: std.ArrayList(u8) = .empty,

const vtable: Callbacks.VTable = .{
    .base = .{ .QueryInterface = &queryInterface, .AddRef = &addRef, .Release = &release },
    .Output = &write,
};

pub fn deinit(o: *Output) void {
    o.text.deinit(o.gpa);
}

pub fn callbacks(o: *Output) *Callbacks {
    return &o.object;
}

/// What was written since the last call, in `a`.
pub fn take(o: *Output, a: Allocator) Allocator.Error![]const u8 {
    defer o.text.clearRetainingCapacity();
    return a.dupe(u8, o.text.items);
}

fn queryInterface(self: *const IUnknown, iid: *const Guid, out: **anyopaque) callconv(.winapi) HRESULT {
    for ([_]*const Guid{ win32.system.com.IID_IUnknown, dbg.IID_IDebugOutputCallbacksWide }) |id| {
        if (!std.mem.eql(u8, &id.Bytes, &iid.Bytes)) continue;
        out.* = @ptrCast(@constCast(self));
        return @bitCast(@as(u32, 0));
    }
    const e_no_interface: u32 = 0x80004002;
    return @bitCast(e_no_interface);
}

/// The engine's references do not keep it: the `Engine` does.
fn addRef(_: *const IUnknown) callconv(.winapi) u32 {
    return 1;
}

fn release(_: *const IUnknown) callconv(.winapi) u32 {
    return 1;
}

fn write(self: *const Callbacks, _: u32, text: ?[*:0]const u16) callconv(.winapi) HRESULT {
    const o: *Output = @alignCast(@constCast(@fieldParentPtr("object", self)));
    const t = text orelse return @bitCast(@as(u32, 0));
    // text there is no memory for is lost, as the engine cannot be told
    o.text.print(o.gpa, "{f}", .{std.unicode.fmtUtf16Le(std.mem.span(t))}) catch {};
    return @bitCast(@as(u32, 0));
}
