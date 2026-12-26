//! 32-bit PowerPC boot for `mac99` (OpenBIOS) and `pseries` under VOF (64-bit CPUs in 32-bit mode); both pass the Open Firmware client in r5.
//! Under OpenBIOS console and exit are its `write` and `reset-all` (`-no-reboot` exits qemu); on pseries, ppc64.zig's hypercalls.
//! A BookE 440 on `bamboo` has no firmware client: UART0 and DBCR0's system reset (issue #737).
//! Load addresses: `ppc32.ld` (mac99), `ppc64.ld` (pseries), `ppc440.ld` (bamboo).

const std = @import("std");
const sysinfo = @import("builtin");
const ofw = @import("ofw.zig");

// non-zero so it lives in .data, out of the bss `_start` clears after storing it
export var client_interface: usize = 1;

/// The 440 on `bamboo` (`hw/ppc/ppc440_bamboo.c`).
const booke = sysinfo.target.cpu.has(.powerpc, .booke);

/// MSR.VEC, where the CPU has AltiVec, and MSR.VSX, where it has VSX.
const vec = if (sysinfo.target.cpu.has(.powerpc, .vsx))
    "  oris 3, 3, 0x0280\n"
else if (sysinfo.target.cpu.has(.powerpc, .altivec))
    "  oris 3, 3, 0x0200\n"
else
    "";

/// BookE has no fixed vectors: IVPR (SPR 63) takes the 64 KiB-aligned base
/// (`ppc440.ld` starts the image on one), every IVOR (SPRs 400 to 415) the
/// offset of `booke_trap`, so a fault prints and exits rather than hanging.
const booke_vectors = if (booke) blk: {
    var s: []const u8 =
        \\  lis 6, _start@h
        \\  mtspr 63, 6
        \\  li 6, booke_trap - _start
        \\
    ;
    for (400..416) |spr| s = s ++ std.fmt.comptimePrint("  mtspr {d}, 6\n", .{spr});
    break :blk s;
} else "";

const booke_trap = if (booke)
    \\
    \\  .p2align 4
    \\booke_trap:
    \\  bl qemutest_booke_trap
    \\4:
    \\  b 4b
else
    "";

comptime {
    asm (
        \\.section .text.boot, "ax"
        \\.globl _start
        \\_start:
        \\  lis 6, client_interface@ha
        \\  stw 5, client_interface@l(6)
        \\  lis 1, __stack_top@ha
        \\  addi 1, 1, __stack_top@l
        \\  li 0, 0
        \\  stwu 0, -16(1)
        \\  mfmsr 3
        \\  ori 3, 3, 0x2000
        \\
    ++ vec ++
        \\  mtmsr 3
        \\  isync
        \\
    ++ booke_vectors ++
        \\  lis 6, __bss_start@ha
        \\  addi 6, 6, __bss_start@l
        \\  lis 7, __bss_end@ha
        \\  addi 7, 7, __bss_end@l
        \\1:
        \\  cmplw 6, 7
        \\  bge 2f
        \\  stw 0, 0(6)
        \\  addi 6, 6, 4
        \\  b 1b
        \\2:
        \\  bl qemutest_main
        \\3:
        \\  b 3b
    ++ booke_trap);
    if (booke) @export(&trap, .{ .name = "qemutest_booke_trap" });
}

inline fn mfspr(comptime spr: []const u8) u32 {
    return asm volatile ("mfspr %[out], " ++ spr
        : [out] "=r" (-> u32),
    );
}

fn writeHex(x: u32) void {
    var i: u5 = 28;
    while (true) : (i -= 4) {
        writeByte("0123456789abcdef"[(x >> i) & 0xf]);
        if (i == 0) break;
    }
}

/// A BookE interrupt: SRR0, ESR and DEAR (SPRs 26, 62, 61), then a failed exit.
fn trap() callconv(.c) noreturn {
    for ("\nTRAP srr0 0x") |c| writeByte(c);
    writeHex(mfspr("26"));
    for (" esr 0x") |c| writeByte(c);
    writeHex(mfspr("62"));
    for (" dear 0x") |c| writeByte(c);
    writeHex(mfspr("61"));
    writeByte('\n');
    exit(1);
}

const of = ofw.Client(u32, i32, &client_interface);
const call = of.call;
const serviceName = of.serviceName;

/// Whether this is pseries, where the console and exit are PAPR hypercalls,
/// as in ppc64.zig: its VOF has no `interpret`, and its `write` shows nothing.
var papr: ?bool = null;

fn isPapr() bool {
    if (papr == null) {
        var find = [_]u32{ serviceName("finddevice"), 1, 1, serviceName("/vdevice"), 0 };
        call(&find);
        papr = find[4] != 0xffffffff;
    }
    return papr.?;
}

var stdout_handle: u32 = 0;

fn openStdout() void {
    var find = [_]u32{ serviceName("finddevice"), 1, 1, serviceName("/chosen"), 0 };
    call(&find);
    var handle: u32 = 0;
    var prop = [_]u32{ serviceName("getprop"), 4, 1, find[4], serviceName("stdout"), @intFromPtr(&handle), 4, 0 };
    call(&prop);
    stdout_handle = handle;
}

/// A PAPR hypercall, as ppc64.zig's; the 64-bit CPU takes 64-bit registers.
inline fn hcall(token: usize, a1: usize, a2: usize, a3: usize) void {
    _ = asm volatile ("sc 1"
        : [ret] "={r3}" (-> usize),
        : [tok] "{r3}" (token),
          [a1] "{r4}" (a1),
          [a2] "{r5}" (a2),
          [a3] "{r6}" (a3),
        : .{ .memory = true, .r0 = true, .r7 = true, .r8 = true, .r9 = true, .r10 = true, .r11 = true, .r12 = true, .cr0 = true });
}

// PAPR's numbers, as ppc64.zig names them
const H_PUT_TERM_CHAR = 0x58;
const vty_reg = 0x71000000;
const H_RTAS = 0xf000;
const RTAS_POWER_OFF = 0x2003;

/// `bamboo`'s UART0, a 16550: the transmit register and the line status.
const uart0: [*]volatile u8 = @ptrFromInt(0xef600300);
const LSR = 5;
const LSR_THRE = 0x20;

pub fn writeByte(c: u8) void {
    if (comptime booke) {
        while (uart0[LSR] & LSR_THRE == 0) {}
        uart0[0] = c;
        return;
    }
    if (isPapr()) {
        // `H_PUT_TERM_CHAR` to the default vty, the character in the top
        // byte of r6's 64 bits, which only a 64-bit shift reaches
        _ = asm volatile (
            \\sldi 6, %[c], 56
            \\sc 1
            : [ret] "={r3}" (-> usize),
            : [tok] "{r3}" (H_PUT_TERM_CHAR),
              [reg] "{r4}" (vty_reg),
              [len] "{r5}" (1),
              [c] "r" (c),
            : .{ .memory = true, .r0 = true, .r6 = true, .r7 = true, .r8 = true, .r9 = true, .r10 = true, .r11 = true, .r12 = true, .cr0 = true });
        return;
    }
    if (stdout_handle == 0) openStdout();
    of.write(stdout_handle, c);
}

pub fn exit(code: usize) noreturn {
    _ = code;
    if (comptime booke) {
        // DBCR0 (SPR 0x134) RST = 0b11, a system reset: `-no-reboot` exits
        asm volatile ("mtspr 0x134, %[v]"
            :
            : [v] "r" (@as(u32, 0x30000000)),
        );
        while (true) {}
    }
    if (isPapr()) {
        // RTAS `power-off` through `H_RTAS`
        var args = [6]u32{ RTAS_POWER_OFF, 2, 1, 0, 0, 0 };
        hcall(H_RTAS, @intFromPtr(&args), 0, 0);
    } else {
        of.resetAll();
    }
    while (true) {}
}
