//! Text on the general pasteboard, as UTF-8. AppKit's `NSPasteboard` is
//! reached through the Objective-C runtime, both loaded at run time, so a
//! program that never touches the clipboard links neither.
const std = @import("std");
const rstd = @import("rstd");
const dll = rstd.dll;

pub const SetError = error{ InvalidUtf8, SetFailed, OutOfMemory, Unsupported };
pub const GetError = error{ OutOfMemory, Unsupported };

const Id = ?*opaque {};
const Sel = ?*opaque {};

/// The Objective-C runtime's calls; `msgSend` is cast to each message's own
/// signature, as the runtime requires.
const Runtime = struct {
    getClass: *const fn ([*:0]const u8) callconv(.c) Id,
    registerName: *const fn ([*:0]const u8) callconv(.c) Sel,
    msgSend: *const anyopaque,
    poolPush: *const fn () callconv(.c) ?*anyopaque,
    poolPop: *const fn (?*anyopaque) callconv(.c) void,

    fn send(rt: Runtime, comptime Fn: type) *const Fn {
        return @ptrCast(@alignCast(rt.msgSend));
    }

    /// `[target name]`, for a message without arguments that returns an object.
    fn get(rt: Runtime, target: Id, name: [*:0]const u8) Id {
        return rt.send(fn (Id, Sel) callconv(.c) Id)(target, rt.registerName(name));
    }

    /// An autoreleased `NSString` of `text`; null if it is not UTF-8.
    fn string(rt: Runtime, text: [*:0]const u8) Id {
        const make = rt.send(fn (Id, Sel, [*:0]const u8) callconv(.c) Id);
        return make(rt.getClass("NSString"), rt.registerName("stringWithUTF8String:"), text);
    }
};

/// The libraries stay loaded for the rest of the process: the pointers in
/// `Runtime` reach into them.
var loaded: ?Runtime = null;

fn runtime() error{Unsupported}!Runtime {
    if (loaded) |rt| return rt;
    var objc = dll.Dll.open("/usr/lib/libobjc.A.dylib") catch return error.Unsupported;
    _ = dll.openDarwinFramework("AppKit") catch return error.Unsupported;
    const rt: Runtime = .{
        .getClass = objc.lookup(@FieldType(Runtime, "getClass"), "objc_getClass") orelse return error.Unsupported,
        .registerName = objc.lookup(@FieldType(Runtime, "registerName"), "sel_registerName") orelse return error.Unsupported,
        .msgSend = objc.lookup(*const anyopaque, "objc_msgSend") orelse return error.Unsupported,
        .poolPush = objc.lookup(@FieldType(Runtime, "poolPush"), "objc_autoreleasePoolPush") orelse return error.Unsupported,
        .poolPop = objc.lookup(@FieldType(Runtime, "poolPop"), "objc_autoreleasePoolPop") orelse return error.Unsupported,
    };
    loaded = rt;
    return rt;
}

/// `NSPasteboardTypeString`'s value.
const text_type = "public.utf8-plain-text";

fn pasteboard(rt: Runtime) error{Unsupported}!Id {
    return rt.get(rt.getClass("NSPasteboard") orelse return error.Unsupported, "generalPasteboard") orelse error.Unsupported;
}

/// Puts `text` on the pasteboard, in place of what it held.
pub fn setText(gpa: std.mem.Allocator, text: []const u8) SetError!void {
    // `stringWithUTF8String:` ends at the first zero byte
    if (!std.unicode.utf8ValidateSlice(text) or std.mem.findScalar(u8, text, 0) != null) return error.InvalidUtf8;
    const text_z = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(text_z);
    const rt = try runtime();
    const pool = rt.poolPush();
    defer rt.poolPop(pool);
    const board = try pasteboard(rt);
    const string = rt.string(text_z) orelse return error.InvalidUtf8;
    _ = rt.send(fn (Id, Sel) callconv(.c) isize)(board, rt.registerName("clearContents"));
    const set = rt.send(fn (Id, Sel, Id, Id) callconv(.c) bool);
    if (!set(board, rt.registerName("setString:forType:"), string, rt.string(text_type))) return error.SetFailed;
}

/// Whether the pasteboard holds text; false where it cannot be reached.
pub fn hasText() bool {
    const rt = runtime() catch return false;
    const pool = rt.poolPush();
    defer rt.poolPop(pool);
    return held(rt) != null;
}

/// The pasteboard's text, allocated with `gpa`; null when it holds none.
pub fn getText(gpa: std.mem.Allocator) GetError!?[]u8 {
    const rt = try runtime();
    const pool = rt.poolPush();
    defer rt.poolPop(pool);
    const string = held(rt) orelse return null;
    const utf8 = rt.send(fn (Id, Sel) callconv(.c) ?[*:0]const u8)(string, rt.registerName("UTF8String")) orelse return null;
    return try gpa.dupe(u8, std.mem.span(utf8));
}

/// The pasteboard's text as an autoreleased `NSString`.
fn held(rt: Runtime) Id {
    const board = pasteboard(rt) catch return null;
    const read = rt.send(fn (Id, Sel, Id) callconv(.c) Id);
    return read(board, rt.registerName("stringForType:"), rt.string(text_type));
}
