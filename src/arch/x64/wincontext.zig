//! The x64 register block from Windows's `CONTEXT`, as `GetThreadContext`
//! gives it or a minidump keeps it, on any host. The common half of the RAD
//! Debugger's `w32_dmn_thread_read_reg_block` (`src/win32/demon/win32_demon.c`)
//! and `x64_reg_block_from_context` (`src/win32/x64/win32_x64.c`), commit
//! d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const bytes = @import("../../bytes.zig");
const regs = @import("regs.zig");
const xsave = @import("xsave.zig");

/// `CONTEXT`'s layout up to its floating-point save area.
pub const Layout = extern struct {
    home: [6]u64,
    flags: u32,
    mxcsr: u32,
    cs: u16,
    ds: u16,
    es: u16,
    fs: u16,
    gs: u16,
    ss: u16,
    eflags: u32,
    dr: [6]u64,
    /// rax, rcx, rdx, rbx, rsp, rbp, rsi, rdi, then r8 to r15.
    gpr: [16]u64,
    rip: u64,
};

/// Where the FXSAVE area starts, and the size a `CONTEXT` has at least.
pub const fxsave_offset = 256;
pub const size = 1232;

comptime {
    if (@offsetOf(Layout, "gpr") != 120 or @sizeOf(Layout) != fxsave_offset) @compileError("CONTEXT layout");
}

/// Fills `dst` from the `CONTEXT` in `context`; the upper halves of the
/// vector registers and the rest of the extended state, which come after it
/// (`readExtended`), are left as they are. False where `context` is too short.
pub fn read(dst: *regs.RegBlock, context: []const u8) bool {
    if (context.len < size) return false;
    const c = bytes.readAt(Layout, context, 0) orelse return false;
    const x = bytes.readAt(xsave.FXSave, context, fxsave_offset) orelse return false;
    dst.rax = c.gpr[0];
    dst.rcx = c.gpr[1];
    dst.rdx = c.gpr[2];
    dst.rbx = c.gpr[3];
    dst.rsp = c.gpr[4];
    dst.rbp = c.gpr[5];
    dst.rsi = c.gpr[6];
    dst.rdi = c.gpr[7];
    dst.r8 = c.gpr[8];
    dst.r9 = c.gpr[9];
    dst.r10 = c.gpr[10];
    dst.r11 = c.gpr[11];
    dst.r12 = c.gpr[12];
    dst.r13 = c.gpr[13];
    dst.r14 = c.gpr[14];
    dst.r15 = c.gpr[15];
    dst.rip = c.rip;
    dst.cs = c.cs;
    dst.ds = c.ds;
    dst.es = c.es;
    dst.fs = c.fs;
    dst.gs = c.gs;
    dst.ss = c.ss;
    dst.dr0 = c.dr[0];
    dst.dr1 = c.dr[1];
    dst.dr2 = c.dr[2];
    dst.dr3 = c.dr[3];
    dst.dr6 = c.dr[4];
    dst.dr7 = c.dr[5];
    // as the reference: bit 1 is always set
    dst.rflags = c.eflags | 0x2;
    dst.fcw = x.fcw;
    dst.fsw = x.fsw;
    dst.ftw = x.ftw;
    dst.fop = x.fop;
    // the 64-bit FXSAVE's FIP and FDP span the offset, selector and pad
    dst.fip = x.fip;
    dst.fdp = x.fdp;
    dst.mxcsr = x.mxcsr;
    dst.mxcsr_mask = x.mxcsr_mask;
    for (&dst.st, &x.st_space) |*d, *s| @memcpy(std.mem.asBytes(d), s[0..10]);
    for (dst.zmm[0..16], &x.xmm_space) |*d, *s| @memcpy(d.u8[0..16], s);
    return true;
}

/// Where the processor's standard XSAVE area has the components whose place
/// is its own, from the area's start; Intel's unless told otherwise.
pub const Offsets = struct {
    opmask: u32 = 1088,
    zmm_h: u32 = 1152,
    zmm: u32 = 1664,
};

/// `CONTEXT_CHUNK`: a part of a context, from its `CONTEXT_EX` on.
const Chunk = extern struct { offset: i32, len: u32 };
/// `CONTEXT_EX`: all of it, the `CONTEXT` and the extended state.
const ContextEx = extern struct { all: Chunk, legacy: Chunk, xstate: Chunk };

const area_start = @sizeOf(xsave.FXSave);
const header_size = @sizeOf(xsave.XSaveHeader);
const compacted = @as(u64, 1) << 63;

/// Fills the vector and mask registers' parts that a `CONTEXT` leaves out from
/// the extended state behind the one in `context`, which begins at the XSAVE
/// area's header; a part in its initial state is zero. Without one, nothing
/// changes, and false.
pub fn readExtended(dst: *regs.RegBlock, context: []const u8, standard: Offsets) bool {
    const ex = bytes.readAt(ContextEx, context, size) orelse return false;
    const start = std.math.cast(usize, @as(i64, size) + ex.xstate.offset) orelse return false;
    const area = bytes.clampedSlice(context, start, start + ex.xstate.len);
    if (start < size + @sizeOf(ContextEx) or area.len < header_size) return false;
    const header = bytes.readAt(xsave.XSaveHeader, area, 0) orelse return false;
    const x: Extended = .{ .area = area, .header = header };
    for (dst.zmm[0..16], 0..) |*d, n| x.part(.avx, 576, n, d.u8[16..32]);
    for (&dst.k, 0..) |*d, n| {
        var k: [8]u8 = undefined;
        x.part(.opmask, standard.opmask, n, &k);
        d.* = std.mem.readInt(u64, &k, .little);
    }
    for (dst.zmm[0..16], 0..) |*d, n| x.part(.zmm_h, standard.zmm_h, n, d.u8[32..64]);
    for (dst.zmm[16..32], 0..) |*d, n| x.part(.zmm, standard.zmm, n, &d.u8);
    return true;
}

const Extended = struct {
    area: []const u8,
    header: xsave.XSaveHeader,

    /// Component `c`'s register `n` into `dst`; zeros where it has none.
    fn part(x: *const Extended, c: xsave.XStateComponent, standard: u32, n: usize, dst: []u8) void {
        @memset(dst, 0);
        if (x.header.xstate_bv & c.flag() == 0) return;
        const at = (x.offset(c, standard) orelse return) + n * dst.len;
        if (at + dst.len <= x.area.len) @memcpy(dst, x.area[at..][0..dst.len]);
    }

    fn offset(x: *const Extended, c: xsave.XStateComponent, standard: u32) ?usize {
        if (x.header.xcomp_bv & compacted == 0) return if (standard < area_start + header_size) null else standard - area_start;
        if (x.header.xcomp_bv & c.flag() == 0) return null;
        // one after another, those from the third component on
        const sizes = [_]u16{ 256, 64, 64, 64, 512, 1024 };
        var at: usize = header_size;
        for (sizes[0 .. @backingInt(c) - 2], 2..) |len, i| {
            if (x.header.xcomp_bv & (@as(u64, 1) << @intCast(i)) != 0) at += len;
        }
        return at;
    }
};

/// `CONTEXT_AMD64` and all its parts, the extended state's too.
const all_flags = 0x10005f;
/// Where `write` puts the extended state, 64-aligned, and its components in
/// the compacted form: the AVX halves, the masks, then the rest of the ZMMs.
const xstate_offset = std.mem.alignForward(usize, size + @sizeOf(ContextEx), 64);
const written = [_]struct { component: xsave.XStateComponent, len: usize }{
    .{ .component = .avx, .len = 256 },
    .{ .component = .opmask, .len = 64 },
    .{ .component = .zmm_h, .len = 512 },
    .{ .component = .zmm, .len = 1024 },
};
/// The size of a `CONTEXT` with its extended state, as `write` makes it.
pub const extended_size = blk: {
    var n = xstate_offset + header_size;
    for (written) |w| n += w.len;
    break :blk n;
};

/// The `CONTEXT` of `src` and the extended state behind it, as `read` and
/// `readExtended` take them.
pub fn write(dst: *[extended_size]u8, src: *const regs.RegBlock) void {
    @memset(dst, 0);
    const c: Layout = .{
        .home = @splat(0),
        .flags = all_flags,
        .mxcsr = src.mxcsr,
        .cs = src.cs,
        .ds = src.ds,
        .es = src.es,
        .fs = src.fs,
        .gs = src.gs,
        .ss = src.ss,
        .eflags = @truncate(src.rflags),
        .dr = .{ src.dr0, src.dr1, src.dr2, src.dr3, src.dr6, src.dr7 },
        .gpr = .{ src.rax, src.rcx, src.rdx, src.rbx, src.rsp, src.rbp, src.rsi, src.rdi, src.r8, src.r9, src.r10, src.r11, src.r12, src.r13, src.r14, src.r15 },
        .rip = src.rip,
    };
    @memcpy(dst[0..@sizeOf(Layout)], std.mem.asBytes(&c));
    var x = std.mem.zeroes(xsave.FXSave);
    x.fcw = src.fcw;
    x.fsw = src.fsw;
    x.ftw = @truncate(src.ftw);
    x.fop = src.fop;
    x.fip = src.fip;
    x.fdp = src.fdp;
    x.mxcsr = src.mxcsr;
    x.mxcsr_mask = src.mxcsr_mask;
    for (&x.st_space, &src.st) |*d, *s| @memcpy(d[0..10], std.mem.asBytes(s)[0..10]);
    for (&x.xmm_space, src.zmm[0..16]) |*d, *s| @memcpy(d, s.u8[0..16]);
    @memcpy(dst[fxsave_offset..][0..@sizeOf(xsave.FXSave)], std.mem.asBytes(&x));

    const ex: ContextEx = .{
        .all = .{ .offset = -size, .len = extended_size },
        .legacy = .{ .offset = -size, .len = size },
        .xstate = .{ .offset = xstate_offset - size, .len = extended_size - xstate_offset },
    };
    @memcpy(dst[size..][0..@sizeOf(ContextEx)], std.mem.asBytes(&ex));
    var header = std.mem.zeroes(xsave.XSaveHeader);
    header.xcomp_bv = compacted;
    var at = xstate_offset + header_size;
    for (written) |w| {
        header.xcomp_bv |= w.component.flag();
        const part = dst[at..][0..w.len];
        switch (w.component) {
            .avx => for (src.zmm[0..16], 0..) |*s, n| @memcpy(part[n * 16 ..][0..16], s.u8[16..32]),
            .opmask => for (&src.k, 0..) |k, n| std.mem.writeInt(u64, part[n * 8 ..][0..8], k, .little),
            .zmm_h => for (src.zmm[0..16], 0..) |*s, n| @memcpy(part[n * 32 ..][0..32], s.u8[32..64]),
            .zmm => for (src.zmm[16..32], 0..) |*s, n| @memcpy(part[n * 64 ..][0..64], &s.u8),
            else => unreachable,
        }
        // one in its initial state is left out, as the processor does
        if (!std.mem.allEqual(u8, part, 0)) header.xstate_bv |= w.component.flag();
        at += w.len;
    }
    @memcpy(dst[xstate_offset..][0..header_size], std.mem.asBytes(&header));
}
