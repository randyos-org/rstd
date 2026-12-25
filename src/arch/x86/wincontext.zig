//! The register block of a 32-bit thread from and to Windows's x86
//! `CONTEXT` (`WOW64_CONTEXT`), as `Wow64GetThreadContext` gives it or a
//! minidump keeps it, on any host. RSTD's own, after
//! `x64/wincontext.zig`.

const std = @import("std");
const bytes = @import("../../bytes.zig");
const x64 = @import("../x64/__root__.zig");

/// The layout of the classic part, up to the FXSAVE area behind it.
pub const Layout = extern struct {
    flags: u32,
    /// DR0 to DR3, DR6 and DR7.
    dr: [6]u32,
    /// The x87 state again, as FSAVE has it.
    float_save: [112]u8,
    gs: u32,
    fs: u32,
    es: u32,
    ds: u32,
    edi: u32,
    esi: u32,
    ebx: u32,
    edx: u32,
    ecx: u32,
    eax: u32,
    ebp: u32,
    eip: u32,
    cs: u32,
    eflags: u32,
    esp: u32,
    ss: u32,
};

/// The 32-bit FXSAVE area: the x64 one, whose instruction and data
/// pointers are an offset and a selector each.
const FXSave = x64.FXSave;

pub const fxsave_offset = 204;
pub const size = 716;

comptime {
    if (@offsetOf(Layout, "eip") != 184 or @sizeOf(Layout) != fxsave_offset or fxsave_offset + @sizeOf(FXSave) != size) @compileError("WOW64_CONTEXT layout");
}

/// Fills `dst` from the x86 `CONTEXT` in `context`; what x86 has not, and
/// the upper halves of the vector registers, are left as they are. False
/// where `context` is too short.
pub fn read(dst: *x64.RegBlock, context: []const u8) bool {
    if (context.len < size) return false;
    const c = bytes.readAt(Layout, context, 0) orelse return false;
    dst.rax = c.eax;
    dst.rcx = c.ecx;
    dst.rdx = c.edx;
    dst.rbx = c.ebx;
    dst.rsp = c.esp;
    dst.rbp = c.ebp;
    dst.rsi = c.esi;
    dst.rdi = c.edi;
    dst.rip = c.eip;
    // bit 1 is always set
    dst.rflags = c.eflags | 0x2;
    inline for (.{ "cs", "ds", "es", "fs", "gs", "ss" }) |s| @field(dst, s) = @truncate(@field(c, s));
    inline for (.{ "dr0", "dr1", "dr2", "dr3", "dr6", "dr7" }, 0..) |d, i| @field(dst, d) = c.dr[i];
    const x = bytes.readAt(FXSave, context, fxsave_offset) orelse return false;
    dst.fcw = x.fcw;
    dst.fsw = x.fsw;
    dst.ftw = x.ftw;
    dst.fop = x.fop;
    dst.fip = @as(u32, @truncate(x.fip));
    dst.fcs = @truncate(x.fip >> 32);
    dst.fdp = @as(u32, @truncate(x.fdp));
    dst.fds = @truncate(x.fdp >> 32);
    dst.mxcsr = x.mxcsr;
    dst.mxcsr_mask = x.mxcsr_mask;
    for (&dst.st, &x.st_space) |*d, *s| @memcpy(std.mem.asBytes(d), s[0..10]);
    for (dst.zmm[0..8], x.xmm_space[0..8]) |*d, *s| @memcpy(d.u8[0..16], s);
    return true;
}

/// Puts `src`'s registers into the x86 `CONTEXT` in `context`, but for its
/// flags and the FSAVE state; false where it is too short.
pub fn write(context: []u8, src: *const x64.RegBlock) bool {
    if (context.len < size) return false;
    var c = bytes.readAt(Layout, context, 0) orelse return false;
    c.eax = @truncate(src.rax);
    c.ecx = @truncate(src.rcx);
    c.edx = @truncate(src.rdx);
    c.ebx = @truncate(src.rbx);
    c.esp = @truncate(src.rsp);
    c.ebp = @truncate(src.rbp);
    c.esi = @truncate(src.rsi);
    c.edi = @truncate(src.rdi);
    c.eip = @truncate(src.rip);
    c.eflags = @truncate(src.rflags);
    inline for (.{ "cs", "ds", "es", "fs", "gs", "ss" }) |s| @field(c, s) = @field(src, s);
    inline for (.{ "dr0", "dr1", "dr2", "dr3", "dr6", "dr7" }, 0..) |d, i| c.dr[i] = @truncate(@field(src, d));
    @memcpy(context[0..@sizeOf(Layout)], std.mem.asBytes(&c));
    var x = bytes.readAt(FXSave, context, fxsave_offset) orelse return false;
    x.fcw = src.fcw;
    x.fsw = src.fsw;
    x.ftw = src.ftw;
    x.fop = src.fop;
    x.fip = @as(u32, @truncate(src.fip)) | @as(u64, src.fcs) << 32;
    x.fdp = @as(u32, @truncate(src.fdp)) | @as(u64, src.fds) << 32;
    x.mxcsr = src.mxcsr & src.mxcsr_mask;
    for (&x.st_space, &src.st) |*d, *s| @memcpy(d[0..10], std.mem.asBytes(s));
    for (x.xmm_space[0..8], src.zmm[0..8]) |*d, *s| @memcpy(d, s.u8[0..16]);
    @memcpy(context[fxsave_offset..][0..@sizeOf(FXSave)], std.mem.asBytes(&x));
    return true;
}
