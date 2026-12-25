//! The registers of a WOW64 thread, a 32-bit program's, between Windows's
//! x86 `CONTEXT` and the register block (`arch.x86`). RSTD's own, after
//! `context.zig`; the RAD Debugger debugs no 32-bit program.

const std = @import("std");
const win32 = @import("win32");
const arch = @import("../../../arch/__root__.zig");
const context = @import("context.zig");

const kernel32 = win32.kernel32;
const HANDLE = win32.foundation.HANDLE;
const CONTEXT = win32.system.diagnostics.debug.WOW64_CONTEXT;
const x64 = arch.x64;
const wincontext = arch.x86.wincontext;
const Allocator = std.mem.Allocator;

comptime {
    if (@sizeOf(CONTEXT) != wincontext.size or @offsetOf(CONTEXT, "ExtendedRegisters") != wincontext.fxsave_offset) @compileError("WOW64_CONTEXT layout");
}

// winnt.h's WOW64_CONTEXT_* flags
const wow64_i386: u32 = 0x00010000;
const control: u32 = wow64_i386 | 0x01;
/// All but the FSAVE state, which the extended registers have too.
const all: u32 = wow64_i386 | 0x01 | 0x02 | 0x04 | 0x10 | 0x20;

/// Reads `thread`'s registers into `dst`, zeros where x86 has none; false
/// where Windows refuses.
pub fn readRegBlock(gpa: Allocator, thread: HANDLE, dst: *x64.RegBlock) Allocator.Error!bool {
    var ctx = std.mem.zeroes(CONTEXT);
    ctx.ContextFlags = all;
    if (kernel32.Wow64GetThreadContext(thread, &ctx) == 0) return false;
    dst.* = .{};
    // the x86 context has no upper halves; they are the processor's all the same
    var native: x64.RegBlock = .{};
    if (try context.readRegBlock(gpa, thread, .x64, &native)) {
        for (dst.zmm[0..8], native.zmm[0..8]) |*d, *s| d.* = s.*;
        dst.k = native.k;
    }
    return wincontext.read(dst, std.mem.asBytes(&ctx));
}

/// Writes `src` to `thread`'s registers; false where Windows refuses.
pub fn writeRegBlock(gpa: Allocator, thread: HANDLE, src: *const x64.RegBlock) Allocator.Error!bool {
    var ctx = std.mem.zeroes(CONTEXT);
    ctx.ContextFlags = all;
    if (kernel32.Wow64GetThreadContext(thread, &ctx) == 0) return false;
    var native: x64.RegBlock = .{};
    if (try context.readRegBlock(gpa, thread, .x64, &native)) {
        var changed = !std.mem.eql(u64, &native.k, &src.k);
        native.k = src.k;
        for (native.zmm[0..8], src.zmm[0..8]) |*d, *s| {
            changed = changed or !std.mem.eql(u8, d.u8[16..], s.u8[16..]);
            @memcpy(d.u8[16..], s.u8[16..]);
        }
        if (changed and !try context.writeRegBlock(gpa, thread, .x64, &native)) return false;
    }
    _ = wincontext.write(std.mem.asBytes(&ctx), src);
    ctx.ContextFlags = all;
    return kernel32.Wow64SetThreadContext(thread, &ctx) != 0;
}

/// `context.setTrapFlag`.
pub fn setTrapFlag(thread: HANDLE, on: bool) void {
    var ctx = std.mem.zeroes(CONTEXT);
    ctx.ContextFlags = control;
    if (kernel32.Wow64GetThreadContext(thread, &ctx) == 0) return;
    const trap: u32 = @intCast(x64.RFlag.trap);
    ctx.EFlags = if (on) ctx.EFlags | trap else ctx.EFlags & ~trap;
    _ = kernel32.Wow64SetThreadContext(thread, &ctx);
}

/// `context.setIp`.
pub fn setIp(thread: HANDLE, ip: u64) void {
    var ctx = std.mem.zeroes(CONTEXT);
    ctx.ContextFlags = control;
    if (kernel32.Wow64GetThreadContext(thread, &ctx) == 0) return;
    ctx.Eip = @truncate(ip);
    _ = kernel32.Wow64SetThreadContext(thread, &ctx);
}
