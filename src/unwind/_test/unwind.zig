//! Unwinding over made-up memory: functions whose `.pdata`, unwind codes,
//! code and stack the tests write, and a function of a test program
//! (`build/testbins.zig`) with its own codes.

const std = @import("std");
const bins = @import("rstd_test_bins");
const unwind = @import("../__root__.zig");
const arch = @import("../../arch/__root__.zig");
const pe = @import("../../pe/__root__.zig");
const cv_common = @import("../../codeview/_test/common.zig");

const testing = std.testing;
const gpa = testing.allocator;
const MemoryMap = unwind.MemoryMap;
const RegBlock = arch.x64.RegBlock;
const uc = pe.unwind_codes;

const base: u64 = 0x1_4000_0000;
const stack: u64 = 0x7f_0000_0000;
const caller_ip: u64 = 0x1_4000_0777;

/// A module image of 0x3000 bytes, a stack of 0x200, and the map of both.
const World = struct {
    image: [0x3000]u8 = @splat(0x90),
    stack: [0x200]u8 = @splat(0),
    pdata: std.ArrayList(u8) = .empty,
    map: MemoryMap = .{},

    fn deinit(w: *World) void {
        w.pdata.deinit(gpa);
        w.map.deinit(gpa);
    }

    fn mapAll(w: *World) !void {
        w.map.clear();
        try w.map.push(gpa, base, &w.image);
        try w.map.push(gpa, stack, &w.stack);
    }

    fn addPdata(w: *World, first: u32, opl: u32, info: u32) !void {
        const e: pe.format.IntelPdata = .{ .voff_first = first, .voff_one_past_last = opl, .voff_unwind_info = info };
        try w.pdata.appendSlice(gpa, std.mem.asBytes(&e));
    }

    /// An `UNWIND_INFO` at `voff` with `codes`, as (offset, op, info) or a
    /// raw operand slot.
    fn writeInfo(w: *World, voff: u32, flags: u8, prolog_size: u8, frame: u8, codes: []const [2]u8) void {
        w.image[voff] = 1 | (flags << 3);
        w.image[voff + 1] = prolog_size;
        w.image[voff + 2] = @intCast(codes.len);
        w.image[voff + 3] = frame;
        for (codes, 0..) |c, i| {
            w.image[voff + 4 + i * 2] = c[0];
            w.image[voff + 4 + i * 2 + 1] = c[1];
        }
    }

    fn put64(w: *World, vaddr: u64, v: u64) void {
        std.mem.writeInt(u64, w.stack[@intCast(vaddr - stack)..][0..8], v, .little);
    }

    fn module(w: *const World) unwind.ModuleInfo {
        return .{ .base_vaddr = base, .pdata = w.pdata.items };
    }
};

fn op(off: u8, code: u4, info: u4) [2]u8 {
    return .{ off, code | (@as(u8, info) << 4) };
}

fn slot(v: u16) [2]u8 {
    return .{ @truncate(v), @truncate(v >> 8) };
}

/// `push rbp; push rbx; sub rsp, 0x28` at 0x1000, its info at 0x2000.
fn twoPushesAndAlloc(w: *World) !void {
    try w.addPdata(0x1000, 0x1040, 0x2000);
    w.writeInfo(0x2000, 0, 6, 0, &.{ op(6, uc.OpCode.alloc_small, 4), op(2, uc.OpCode.push_nonvol, 3), op(1, uc.OpCode.push_nonvol, 5) });
    // a body instruction, `mov eax, 1`
    @memcpy(w.image[0x1010..][0..5], &[_]u8{ 0xb8, 0x01, 0x00, 0x00, 0x00 });
}

/// Steps once; the result and the new registers.
fn stepFrom(w: *const World, rip: u64, rsp: u64, cfa: *u64) !struct { r: unwind.StepResult, regs: RegBlock } {
    var regs: RegBlock = .{ .rip = rip, .rsp = rsp };
    const r = unwind.step(.pe_x64, .x64, &w.map, w.module(), 0, regs.bytes(), cfa);
    return .{ .r = r, .regs = regs };
}

test "unwind: a frame in a function's body gives its caller's registers" {
    var w: World = .{};
    defer w.deinit();
    try twoPushesAndAlloc(&w);
    const sp = stack + 0x100;
    w.put64(sp + 0x28, 0xb0b0);
    w.put64(sp + 0x30, 0xbbbb);
    w.put64(sp + 0x38, caller_ip);
    try w.mapAll();
    var cfa: u64 = 0;
    const s = try stepFrom(&w, base + 0x1010, sp, &cfa);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(sp + 0x40, s.regs.rsp);
    try testing.expectEqual(@as(u64, 0xb0b0), s.regs.rbx);
    try testing.expectEqual(@as(u64, 0xbbbb), s.regs.rbp);
    try testing.expectEqual(sp + 0x40, cfa);
}

test "unwind: in a prolog, only what already ran is undone" {
    var w: World = .{};
    defer w.deinit();
    try twoPushesAndAlloc(&w);
    // after both pushes, before the `sub`
    @memcpy(w.image[0x1002..][0..4], &[_]u8{ 0x48, 0x83, 0xec, 0x28 });
    const sp = stack + 0x100;
    w.put64(sp, 0xb0b0);
    w.put64(sp + 8, 0xbbbb);
    w.put64(sp + 16, caller_ip);
    try w.mapAll();
    var cfa: u64 = 0;
    const s = try stepFrom(&w, base + 0x1002, sp, &cfa);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(sp + 24, s.regs.rsp);
    try testing.expectEqual(@as(u64, 0xb0b0), s.regs.rbx);
}

test "unwind: a frame stopped in an epilog runs the rest of it" {
    var w: World = .{};
    defer w.deinit();
    try twoPushesAndAlloc(&w);
    // add rsp, 0x28; pop rbx; pop rbp; ret
    const code = [_]u8{ 0x48, 0x83, 0xc4, 0x28, 0x5b, 0x5d, 0xc3 };
    @memcpy(w.image[0x1030..][0..code.len], &code);
    const sp = stack + 0x100;
    w.put64(sp + 0x28, 0xb0b0);
    w.put64(sp + 0x30, 0xbbbb);
    w.put64(sp + 0x38, caller_ip);
    try w.mapAll();
    var cfa: u64 = 0;
    var s = try stepFrom(&w, base + 0x1030, sp, &cfa);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(sp + 0x40, s.regs.rsp);
    try testing.expectEqual(@as(u64, 0xb0b0), s.regs.rbx);
    try testing.expectEqual(@as(u64, 0xbbbb), s.regs.rbp);
    // at the pops, past the `add`
    s = try stepFrom(&w, base + 0x1034, sp + 0x28, &cfa);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(sp + 0x40, s.regs.rsp);
    try testing.expectEqual(@as(u64, 0xbbbb), s.regs.rbp);
}

test "unwind: a leaf function with no .pdata returns to the address at rsp" {
    var w: World = .{};
    defer w.deinit();
    try twoPushesAndAlloc(&w);
    const sp = stack + 0x80;
    w.put64(sp, caller_ip);
    try w.mapAll();
    var cfa: u64 = 0;
    const s = try stepFrom(&w, base + 0x1800, sp, &cfa);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(sp + 8, s.regs.rsp);
    // the unwinder of no module does the same
    var regs: RegBlock = .{ .rip = base + 0x1800, .rsp = sp };
    try testing.expectEqual(unwind.StepStatus.good, unwind.step(.null, .x64, &w.map, .{}, 0, regs.bytes(), &cfa).status);
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(sp + 8, cfa);
}

test "unwind: a frame register's frame, an alloca's rsp put back" {
    var w: World = .{};
    defer w.deinit();
    // push rbp; sub rsp, 0x20; lea rbp, [rsp+0x10]: rbp is the frame, 1 x 16 above
    try w.addPdata(0x1000, 0x1040, 0x2000);
    w.writeInfo(0x2000, 0, 10, 5 | (1 << 4), &.{ op(10, uc.OpCode.set_fpreg, 0), op(5, uc.OpCode.alloc_small, 3), op(1, uc.OpCode.push_nonvol, 5) });
    const s_rsp = stack + 0x100;
    w.put64(s_rsp + 0x20, 0xbbbb);
    w.put64(s_rsp + 0x28, caller_ip);
    try w.mapAll();
    var regs: RegBlock = .{ .rip = base + 0x1020, .rsp = s_rsp - 0x40, .rbp = s_rsp + 0x10 };
    var cfa: u64 = 0;
    const r = unwind.step(.pe_x64, .x64, &w.map, w.module(), 0, regs.bytes(), &cfa);
    try testing.expectEqual(unwind.StepStatus.good, r.status);
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(s_rsp + 0x30, regs.rsp);
    try testing.expectEqual(s_rsp + 0x30, cfa);
    try testing.expectEqual(@as(u64, 0xbbbb), regs.rbp);
}

test "unwind: a chained entry takes its parent's codes" {
    var w: World = .{};
    defer w.deinit();
    try twoPushesAndAlloc(&w);
    // a part of the function at 0x1100, with no codes of its own
    try w.addPdata(0x1100, 0x1140, 0x2100);
    w.writeInfo(0x2100, uc.UnwindInfoFlag.chained, 0, 0, &.{});
    const parent: pe.format.IntelPdata = .{ .voff_first = 0x1000, .voff_one_past_last = 0x1040, .voff_unwind_info = 0x2000 };
    @memcpy(w.image[0x2104..][0..@sizeOf(pe.format.IntelPdata)], std.mem.asBytes(&parent));
    const sp = stack + 0x100;
    w.put64(sp + 0x28, 0xb0b0);
    w.put64(sp + 0x30, 0xbbbb);
    w.put64(sp + 0x38, caller_ip);
    try w.mapAll();
    var cfa: u64 = 0;
    const s = try stepFrom(&w, base + 0x1110, sp, &cfa);
    try testing.expectEqual(unwind.StepStatus.good, s.r.status);
    try testing.expectEqual(caller_ip, s.regs.rip);
    try testing.expectEqual(sp + 0x40, s.regs.rsp);
    try testing.expectEqual(@as(u64, 0xb0b0), s.regs.rbx);
}

test "unwind: a large allocation and a saved register and xmm register" {
    var w: World = .{};
    defer w.deinit();
    // sub rsp, 0x1000 (alloc_large, 8-byte units); rsi saved at rsp+0x10; xmm6 at rsp+0x20
    try w.addPdata(0x1000, 0x1040, 0x2000);
    w.writeInfo(0x2000, 0, 20, 0, &.{ op(20, uc.OpCode.save_xmm128, 6), slot(0x20 / 16), op(15, uc.OpCode.save_nonvol, 6), slot(0x10 / 8), op(7, uc.OpCode.alloc_large, 0), slot(0x1000 / 8) });
    // the stack is small, so this frame's is a map chunk of its own
    var big: [0x1010]u8 = @splat(0);
    std.mem.writeInt(u64, big[0x10..][0..8], 0x5151, .little);
    big[0x20] = 0x66;
    std.mem.writeInt(u64, big[0x1000..][0..8], caller_ip, .little);
    try w.mapAll();
    const sp = 0x7e_0000_0000;
    try w.map.push(gpa, sp, &big);
    var regs: RegBlock = .{ .rip = base + 0x1020, .rsp = sp };
    var cfa: u64 = 0;
    const r = unwind.step(.pe_x64, .x64, &w.map, w.module(), 0, regs.bytes(), &cfa);
    try testing.expectEqual(unwind.StepStatus.good, r.status);
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(sp + 0x1008, regs.rsp);
    try testing.expectEqual(@as(u64, 0x5151), regs.rsi);
    try testing.expectEqual(@as(u8, 0x66), regs.zmm[6].u8[0]);
}

test "unwind: a step without the memory it needs says which, and works once given it" {
    var w: World = .{};
    defer w.deinit();
    try twoPushesAndAlloc(&w);
    const sp = stack + 0x100;
    w.put64(sp + 0x28, 0xb0b0);
    w.put64(sp + 0x30, 0xbbbb);
    w.put64(sp + 0x38, caller_ip);
    var map: MemoryMap = .{};
    defer map.deinit(gpa);
    var reads: usize = 0;
    var cfa: u64 = 0;
    const regs = while (reads < 8) : (reads += 1) {
        var regs: RegBlock = .{ .rip = base + 0x1010, .rsp = sp };
        const r = unwind.step(.pe_x64, .x64, &map, w.module(), 0, regs.bytes(), &cfa);
        if (r.status == .good) break regs;
        try testing.expectEqual(unwind.StepStatus.failed_memory_read, r.status);
        // as the engine does: the 4 KiB pages holding what was missed
        const lo = r.missed_read.min & ~@as(u64, 0xfff);
        const src: []const u8 = if (lo >= stack) &w.stack else &w.image;
        const src_base = if (lo >= stack) stack else base;
        try testing.expect(r.missed_read.min >= src_base and r.missed_read.max <= src_base + src.len);
        try map.push(gpa, src_base, src);
    } else return error.NeverDone;
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(@as(usize, 2), reads);
}

test "unwind: memory map reads across chunks and stops at a gap" {
    var map: MemoryMap = .{};
    defer map.deinit(gpa);
    try map.push(gpa, 0x1000, "abcd");
    try map.push(gpa, 0x1004, "efgh");
    try map.push(gpa, 0x2000, "z");
    var buf: [8]u8 = undefined;
    try testing.expectEqual(@as(u64, 8), map.read(0x1000, &buf));
    try testing.expectEqualStrings("abcdefgh", &buf);
    try testing.expectEqual(@as(u64, 6), map.read(0x1002, &buf));
    try testing.expectEqual(@as(u64, 0), map.read(0x1fff, buf[0..1]));
    try testing.expectEqual(@as(?u16, 0x6665), map.readInt(u16, 0x1004));
    try testing.expectEqual(@as(?u64, null), map.readInt(u64, 0x1002));
}

/// The test program's image laid out as it is loaded at `base`.
fn loadImage(data: []const u8, info: *const pe.BinInfo) ![]u8 {
    const image = try gpa.alloc(u8, info.image_size);
    @memset(image, 0);
    for (info.sections) |s| {
        const n = @min(s.size_of_raw_data, s.virtual_size, data.len -| s.pointer_to_raw_data);
        @memcpy(image[s.virtual_address..][0..n], data[s.pointer_to_raw_data..][0..n]);
    }
    return image;
}

test "unwind: a function of the C test program, at its entry and in its body" {
    const data = bins.prog_c_image;
    var info: pe.BinInfo = try .init(gpa, data);
    defer info.deinit(gpa);
    const image = try loadImage(data, &info);
    defer gpa.free(image);
    const pdata = try info.directory(data, .exceptions);
    var o: cv_common.Opened = try .init(bins.prog_c_pdb, "prog");
    defer o.deinit();
    const proc = cv_common.findProc(o.symbols(), "prog_add") orelse return error.NoProc;
    const voff = o.sectionVoff(proc.header.sec) + proc.header.off;
    const entry = unwind.pe_x64.pdataFromVoff(pdata, voff) orelse return error.NoPdata;
    try testing.expectEqual(voff, entry.voff_first);

    // the frame's size, from its codes: what its prolog pushes and allocates
    const head = std.mem.bytesToValue(uc.UnwindInfo, image[entry.voff_unwind_info..][0..4]);
    try testing.expectEqual(@as(u8, 0), head.flags() & uc.UnwindInfoFlag.chained);
    var size: u64 = 0;
    var i: usize = 0;
    const codes = image[entry.voff_unwind_info + 4 ..][0 .. @as(usize, head.codes_num) * 2];
    while (i < head.codes_num) {
        const c: uc.UnwindCode = .{ .off_in_prolog = codes[i * 2], .flags = codes[i * 2 + 1] };
        switch (c.opCode()) {
            uc.OpCode.push_nonvol => size += 8,
            uc.OpCode.alloc_small => size += @as(u64, c.opInfo()) * 8 + 8,
            uc.OpCode.alloc_large => size += if (c.opInfo() == 0) @as(u64, std.mem.readInt(u16, codes[(i + 1) * 2 ..][0..2], .little)) * 8 else std.mem.readInt(u32, codes[(i + 1) * 2 ..][0..4], .little),
            uc.OpCode.set_fpreg => {},
            else => return error.UnexpectedCode,
        }
        i += if (c.opCode() == uc.OpCode.alloc_large) @as(usize, 2) + c.opInfo() else 1;
    }
    try testing.expect(size != 0);

    var frame: [0x400]u8 = @splat(0);
    var map: MemoryMap = .{};
    defer map.deinit(gpa);
    try map.push(gpa, base, image);
    const sp = stack + 0x100;
    try map.push(gpa, stack, &frame);
    var cfa: u64 = 0;

    // at its entry, the return address is at rsp
    std.mem.writeInt(u64, frame[0x100..][0..8], caller_ip, .little);
    var regs: RegBlock = .{ .rip = base + voff, .rsp = sp };
    const mod: unwind.ModuleInfo = .{ .base_vaddr = base, .pdata = pdata };
    try testing.expectEqual(unwind.StepStatus.good, unwind.step(.pe_x64, .x64, &map, mod, 0, regs.bytes(), &cfa).status);
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(sp + 8, regs.rsp);

    // after its prolog, past the frame
    @memset(&frame, 0);
    std.mem.writeInt(u64, frame[@intCast(0x100 + size)..][0..8], caller_ip, .little);
    const frame_reg = head.frameReg();
    regs = .{ .rip = base + voff + head.prolog_size, .rsp = sp };
    if (frame_reg != 0) {
        try testing.expectEqual(@as(u4, 5), frame_reg);
        regs.rbp = sp + @as(u64, head.frameOff()) * 16;
    }
    try testing.expectEqual(unwind.StepStatus.good, unwind.step(.pe_x64, .x64, &map, mod, 0, regs.bytes(), &cfa).status);
    try testing.expectEqual(caller_ip, regs.rip);
    try testing.expectEqual(sp + size + 8, regs.rsp);
}
