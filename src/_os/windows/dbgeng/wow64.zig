//! The 32-bit registers of a thread that is in Windows's 64-bit code, as one
//! that waits or was made to break in is: System32's engine comes without
//! `wow64exts`, which reads them for WinDbg, and cuts the 64-bit registers
//! to 32 bits instead. Part of `Engine`: each function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const Engine = @import("Engine.zig");
const memory = @import("memory.zig");

const Error = Engine.Error;
const ok = Engine.ok;
const dbg = win32.system.diagnostics.debug;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

pub const Context = dbg.WOW64_CONTEXT;

/// The segment of 32-bit code.
const cs_32 = 0x23;

/// Where the current thread left its 32-bit code; null where it is in it.
pub fn context(e: *Engine) ?Context {
    if (!e.wow64 or codeSegment(e) == cs_32) return null;
    var teb: u64 = 0;
    if (!ok(e.system.GetCurrentThreadTeb(&teb))) return null;
    // the 64-bit TEB's `TlsSlots[WOW64_TLS_CPURESERVED]`: a `WOW64_CPURESERVED`,
    // two 16-bit fields before the context
    const slot = teb + 0x1480 + 1 * 8;
    var at: u64 = 0;
    if (memory.read(e, slot, std.mem.asBytes(&at)) != 8) return null;
    var out: Context = undefined;
    if (memory.read(e, at + 4, std.mem.asBytes(&out)) != @sizeOf(Context)) return null;
    return if (out.SegCs & 0xffff == cs_32) out else null;
}

/// Whether `thread` is in Windows's 64-bit code: its registers are not the
/// engine's to set, and it steps only by leaving.
pub fn isOutside(e: *Engine, thread: u32) Error!bool {
    if (!e.wow64) return false;
    _ = try e.stack(thread);
    return e.wow64_context != null;
}

fn codeSegment(e: *Engine) u64 {
    var index: u32 = 0;
    if (!ok(e.registers.GetIndexByNameWide(L("cs"), &index))) return cs_32;
    var v: dbg.DEBUG_VALUE = undefined;
    if (!ok(e.registers.GetValue(index, &v))) return cs_32;
    return v.Anonymous.I16;
}
