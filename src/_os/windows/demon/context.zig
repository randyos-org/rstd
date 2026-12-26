//! A thread's registers between Windows's `CONTEXT` (with its extended
//! state) and the x64 register block. A port of the RAD Debugger's
//! `w32_dmn_thread_read_reg_block` and `w32_dmn_thread_write_reg_block`
//! (`src/win32/demon/win32_demon.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const win32 = @import("win32");
const arch = @import("../../../arch/__root__.zig");

const kernel32 = win32.kernel32;
const services = win32.system.system_services;
const HANDLE = win32.foundation.HANDLE;
const wow64 = @import("wow64.zig");
const CONTEXT = win32.system.diagnostics.debug.CONTEXT;
const x64 = arch.x64;
const Allocator = std.mem.Allocator;

comptime {
    if (@sizeOf(CONTEXT) != x64.wincontext.size or @offsetOf(CONTEXT, "Anonymous") != x64.wincontext.fxsave_offset)
        @compileError("CONTEXT layout");
}

/// `W32_DMN_CTX_*`: winnt.h's `CONTEXT_*` flags for x64.
pub const ctx_x64: u32 = 0x00100000;
pub const ctx_control: u32 = 0x0001;
pub const ctx_integer: u32 = 0x0002;
pub const ctx_segments: u32 = 0x0004;
pub const ctx_floats: u32 = 0x0008;
pub const ctx_debug: u32 = 0x0010;
pub const ctx_xstate: u32 = 0x0040;
pub const ctx_x64_all: u32 = ctx_x64 | ctx_control | ctx_integer | ctx_segments | ctx_floats | ctx_debug;

// winnt.h's XSTATE_MASK_* macros, which zigwin32 does not generate
const xstate_mask_avx: u64 = @as(u64, 1) << services.XSTATE_AVX;
const xstate_mask_avx512: u64 = (@as(u64, 1) << services.XSTATE_AVX512_KMASK) |
    (@as(u64, 1) << services.XSTATE_AVX512_ZMM_H) | (@as(u64, 1) << services.XSTATE_AVX512_ZMM);
const xstate_mask_cet_u: u64 = @as(u64, 1) << services.XSTATE_CET_U;

/// A `CONTEXT` with `flags`, in memory from `gpa` that the caller frees
/// with `buf`; null where Windows refuses.
pub const Ctx = struct {
    buf: []u8,
    ctx: *CONTEXT,

    pub fn init(gpa: Allocator, flags: u32) Allocator.Error!?Ctx {
        var size: u32 = 0;
        _ = kernel32.InitializeContext(null, flags, null, &size);
        if (kernel32.GetLastError() != .ERROR_INSUFFICIENT_BUFFER or size == 0) return null;
        const buf = try gpa.alloc(u8, size);
        var ctx: ?*CONTEXT = null;
        if (kernel32.InitializeContext(buf.ptr, flags, &ctx, &size) == 0) {
            gpa.free(buf);
            return null;
        }
        // zwanzig-disable-next-line optional-unwrap -- InitializeContext sets it on success
        return .{ .buf = buf, .ctx = ctx.? };
    }

    pub fn deinit(c: Ctx, gpa: Allocator) void {
        gpa.free(c.buf);
    }

    fn feature(c: Ctx, id: u32, want_len: usize) ?[*]u8 {
        var len: u32 = 0;
        const p = kernel32.LocateXStateFeature(c.ctx, id, &len) orelse return null;
        if (len != want_len) return null;
        return @ptrCast(p);
    }
};

fn asBytes(v: anytype) []u8 {
    return std.mem.asBytes(v);
}

/// Whether the registers of a thread of `a` are read and written: x64, and
/// x86 as WOW64 runs it.
pub fn supports(a: arch.Arch) bool {
    return a == .x64 or a == .x86;
}

/// Reads the registers of `thread`, one of `a`, into `dst`; false where
/// Windows refuses; `w32_dmn_thread_read_reg_block`.
pub fn readRegBlock(gpa: Allocator, thread: HANDLE, a: arch.Arch, dst: *x64.RegBlock) Allocator.Error!bool {
    if (a == .x86) return wow64.readRegBlock(gpa, thread, dst);
    const features = kernel32.GetEnabledXStateFeatures();
    const xstate_enabled = features & (xstate_mask_avx | xstate_mask_avx512 | xstate_mask_cet_u) != 0;
    const flags = ctx_x64_all | (if (xstate_enabled) ctx_xstate else 0);
    const c = try Ctx.init(gpa, flags) orelse return false;
    defer c.deinit(gpa);
    if (xstate_enabled) _ = kernel32.SetXStateFeaturesMask(c.ctx, xstate_mask_avx | xstate_mask_avx512 | xstate_mask_cet_u);
    if (kernel32.GetThreadContext(thread, c.ctx) == 0) return false;
    var mask: u64 = 0;
    _ = kernel32.GetXStateFeaturesMask(c.ctx, &mask);

    _ = x64.wincontext.read(dst, asBytes(c.ctx));

    if (mask & xstate_mask_avx != 0) {
        if (c.feature(services.XSTATE_AVX, 16 * 16)) |avx| {
            for (dst.zmm[0..16], 0..) |*d, n| @memcpy(d.u8[16..32], avx[n * 16 ..][0..16]);
        }
    } else {
        for (dst.zmm[0..16]) |*d| @memset(d.u8[16..32], 0);
    }

    if (mask & xstate_mask_avx512 != 0) {
        if (c.feature(services.XSTATE_AVX512_KMASK, 8 * 8)) |k| {
            for (&dst.k, 0..) |*d, n| @memcpy(asBytes(d), k[n * 8 ..][0..8]);
        }
        if (c.feature(services.XSTATE_AVX512_ZMM_H, 16 * 32)) |h| {
            for (dst.zmm[0..16], 0..) |*d, n| @memcpy(d.u8[32..64], h[n * 32 ..][0..32]);
        }
        if (c.feature(services.XSTATE_AVX512_ZMM, 16 * 64)) |z| {
            for (dst.zmm[16..32], 0..) |*d, n| @memcpy(&d.u8, z[n * 64 ..][0..64]);
        }
    } else {
        @memset(&dst.k, 0);
        for (dst.zmm[0..16]) |*d| @memset(d.u8[32..64], 0);
        for (dst.zmm[16..32]) |*d| @memset(&d.u8, 0);
    }

    if (mask & xstate_mask_cet_u != 0) {
        if (c.feature(services.XSTATE_CET_U, @sizeOf(services.XSAVE_CET_U_FORMAT))) |p| {
            const cet: *align(1) const services.XSAVE_CET_U_FORMAT = @ptrCast(p);
            dst.cetmsr = cet.Ia32CetUMsr;
            dst.cetssp = cet.Ia32Pl3SspMsr;
        }
    }
    return true;
}

/// Writes `src` to the registers of `thread`, one of `a`; false where
/// Windows refuses; `w32_dmn_thread_write_reg_block`.
pub fn writeRegBlock(gpa: Allocator, thread: HANDLE, a: arch.Arch, src: *const x64.RegBlock) Allocator.Error!bool {
    if (a == .x86) return wow64.writeRegBlock(gpa, thread, src);
    const features = kernel32.GetEnabledXStateFeatures();
    const xstate_enabled = features & (xstate_mask_avx | xstate_mask_avx512) != 0;
    const flags = ctx_x64_all | (if (xstate_enabled) ctx_xstate else 0);
    const c = try Ctx.init(gpa, flags) orelse return false;
    defer c.deinit(gpa);
    if (xstate_enabled) _ = kernel32.SetXStateFeaturesMask(c.ctx, xstate_mask_avx | xstate_mask_avx512);

    const ctx = c.ctx;
    const fxsave = &ctx.Anonymous.FltSave;
    ctx.ContextFlags = flags;
    ctx.MxCsr = src.mxcsr & src.mxcsr_mask;
    ctx.Rax = src.rax;
    ctx.Rcx = src.rcx;
    ctx.Rdx = src.rdx;
    ctx.Rbx = src.rbx;
    ctx.Rsp = src.rsp;
    ctx.Rbp = src.rbp;
    ctx.Rsi = src.rsi;
    ctx.Rdi = src.rdi;
    ctx.R8 = src.r8;
    ctx.R9 = src.r9;
    ctx.R10 = src.r10;
    ctx.R11 = src.r11;
    ctx.R12 = src.r12;
    ctx.R13 = src.r13;
    ctx.R14 = src.r14;
    ctx.R15 = src.r15;
    ctx.Rip = src.rip;
    ctx.SegCs = src.cs;
    ctx.SegDs = src.ds;
    ctx.SegEs = src.es;
    ctx.SegFs = src.fs;
    ctx.SegGs = src.gs;
    ctx.SegSs = src.ss;
    ctx.Dr0 = src.dr0;
    ctx.Dr1 = src.dr1;
    ctx.Dr2 = src.dr2;
    ctx.Dr3 = src.dr3;
    ctx.Dr6 = src.dr6;
    ctx.Dr7 = src.dr7;
    ctx.EFlags = @truncate(src.rflags);
    fxsave.ControlWord = src.fcw;
    fxsave.StatusWord = src.fsw;
    fxsave.TagWord = src.ftw;
    fxsave.ErrorOpcode = src.fop;
    @memcpy(asBytes(fxsave)[@offsetOf(@TypeOf(fxsave.*), "ErrorOffset")..][0..8], std.mem.asBytes(&src.fip));
    @memcpy(asBytes(fxsave)[@offsetOf(@TypeOf(fxsave.*), "DataOffset")..][0..8], std.mem.asBytes(&src.fdp));
    for (&fxsave.FloatRegisters, &src.st) |*d, *s| @memcpy(asBytes(d)[0..10], std.mem.asBytes(s));
    for (&fxsave.XmmRegisters, src.zmm[0..16]) |*d, *s| @memcpy(asBytes(d), s.u8[0..16]);

    if (features & xstate_mask_avx != 0) {
        if (c.feature(services.XSTATE_AVX, 16 * 16)) |avx| {
            for (src.zmm[0..16], 0..) |*s, n| @memcpy(avx[n * 16 ..][0..16], s.u8[16..32]);
        }
    }
    if (features & xstate_mask_avx512 != 0) {
        if (c.feature(services.XSTATE_AVX512_KMASK, 8 * 8)) |k| {
            for (&src.k, 0..) |*s, n| @memcpy(k[n * 8 ..][0..8], std.mem.asBytes(s));
        }
        if (c.feature(services.XSTATE_AVX512_ZMM_H, 16 * 32)) |h| {
            for (src.zmm[0..16], 0..) |*s, n| @memcpy(h[n * 32 ..][0..32], s.u8[32..64]);
        }
        if (c.feature(services.XSTATE_AVX512_ZMM, 16 * 64)) |z| {
            for (src.zmm[16..32], 0..) |*s, n| @memcpy(z[n * 64 ..][0..64], &s.u8);
        }
    }
    return kernel32.SetThreadContext(thread, c.ctx) != 0;
}

/// A thread's debug registers.
pub const DebugRegs = struct {
    /// DR0 to DR3.
    addrs: [4]u64 = @splat(0),
    dr6: u64 = 0,
    dr7: u64 = 0,
};

/// Reads `thread`'s debug registers; null where Windows refuses.
pub fn readDebugRegs(gpa: Allocator, thread: HANDLE) Allocator.Error!?DebugRegs {
    const c = try Ctx.init(gpa, ctx_x64 | ctx_debug) orelse return null;
    defer c.deinit(gpa);
    if (kernel32.GetThreadContext(thread, c.ctx) == 0) return null;
    return .{ .addrs = .{ c.ctx.Dr0, c.ctx.Dr1, c.ctx.Dr2, c.ctx.Dr3 }, .dr6 = c.ctx.Dr6, .dr7 = c.ctx.Dr7 };
}

/// Writes `thread`'s debug registers and no others.
pub fn writeDebugRegs(gpa: Allocator, thread: HANDLE, regs: DebugRegs) Allocator.Error!void {
    const c = try Ctx.init(gpa, ctx_x64 | ctx_debug) orelse return;
    defer c.deinit(gpa);
    c.ctx.ContextFlags = @bitCast(ctx_x64 | ctx_debug);
    c.ctx.Dr0 = regs.addrs[0];
    c.ctx.Dr1 = regs.addrs[1];
    c.ctx.Dr2 = regs.addrs[2];
    c.ctx.Dr3 = regs.addrs[3];
    c.ctx.Dr6 = regs.dr6;
    c.ctx.Dr7 = regs.dr7;
    _ = kernel32.SetThreadContext(thread, c.ctx);
}

/// Sets or clears RFLAGS's trap bit of `thread`, through a context of its
/// control registers only; the reference's single-step fast path.
pub fn setTrapFlag(gpa: Allocator, thread: HANDLE, a: arch.Arch, on: bool) Allocator.Error!void {
    if (a == .x86) return wow64.setTrapFlag(thread, on);
    const c = try Ctx.init(gpa, ctx_x64 | ctx_control) orelse return;
    defer c.deinit(gpa);
    if (kernel32.GetThreadContext(thread, c.ctx) == 0) return;
    const rflags: u64 = c.ctx.EFlags | 0x2;
    const new = if (on) rflags | x64.RFlag.trap else rflags & ~x64.RFlag.trap;
    c.ctx.EFlags = @truncate(new);
    _ = kernel32.SetThreadContext(thread, c.ctx);
}

/// Moves `thread`'s instruction pointer to `ip`, through a context of its control
/// registers only; the reference's rollback fast path.
pub fn setIp(gpa: Allocator, thread: HANDLE, a: arch.Arch, ip: u64) Allocator.Error!void {
    if (a == .x86) return wow64.setIp(thread, ip);
    const c = try Ctx.init(gpa, ctx_x64 | ctx_control) orelse return;
    defer c.deinit(gpa);
    if (kernel32.GetThreadContext(thread, c.ctx) == 0) return;
    c.ctx.Rip = ip;
    _ = kernel32.SetThreadContext(thread, c.ctx);
}
