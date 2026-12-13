//! 32-bit SPARC boot for `sun4m` (OpenBIOS on `SS-5`), entered at 0x4000 with only the image mapped; `_start` maps all RAM one to
//! one first. OpenBIOS's trap table handles the register windows. Console on the ESCC's first serial port; exit powers off through
//! the AUX2 register (the summary carries the result). Devices are reached by physical address, through the MMU-bypass ASI.

comptime {
    asm (
        \\.section .text.boot, "ax"
        \\.globl _start
        \\_start:
        \\  call qemutest_map_ram
        \\  nop
        \\  call qemutest_patch_traps
        \\  nop
        \\  sethi %hi(__stack_top), %sp
        \\  or %sp, %lo(__stack_top), %sp
        \\  sub %sp, 96, %sp
        \\  rd %psr, %g1
        \\  sethi %hi(0x1000), %g2
        \\  or %g1, %g2, %g1
        \\  wr %g1, %psr
        \\  nop
        \\  nop
        \\  nop
        \\  sethi %hi(__bss_start), %o0
        \\  or %o0, %lo(__bss_start), %o0
        \\  sethi %hi(__bss_end), %o1
        \\  or %o1, %lo(__bss_end), %o1
        \\1:
        \\  cmp %o0, %o1
        \\  bgeu 2f
        \\  nop
        \\  st %g0, [%o0]
        \\  ba 1b
        \\  add %o0, 4, %o0
        \\2:
        \\  call qemutest_main
        \\  nop
        \\3:
        \\  ba 3b
        \\  nop
        \\
        \\.globl qemutest_flush_windows
        \\qemutest_flush_windows:
        \\  rd %psr, %l0
        \\  mov %g1, %l3
        \\  mov %g2, %l4
        \\  mov %g3, %l5
        \\  mov %g4, %l6
        \\  mov %l0, %g1
        \\  rd %wim, %g2
        \\4:
        \\  restore
        \\  std %l0, [%sp]
        \\  std %l2, [%sp + 8]
        \\  std %l4, [%sp + 16]
        \\  std %l6, [%sp + 24]
        \\  std %i0, [%sp + 32]
        \\  std %i2, [%sp + 40]
        \\  std %i4, [%sp + 48]
        \\  std %i6, [%sp + 56]
        \\  rd %psr, %g3
        \\  and %g3, 0x1f, %g3
        \\  add %g3, 1, %g3
        \\  and %g3, 7, %g3
        \\  mov 1, %g4
        \\  sll %g4, %g3, %g4
        \\  andcc %g4, %g2, %g0
        \\  be 4b
        \\  nop
        \\  wr %g1, %psr
        \\  nop
        \\  nop
        \\  nop
        \\  mov %l3, %g1
        \\  mov %l4, %g2
        \\  mov %l5, %g3
        \\  mov %l6, %g4
        \\  jmp %l2
        \\  rett %l2 + 4
    );
}

/// `ta 3`, which flushes the register windows to the stack (Linux's
/// `ST_FLUSH_WINDOWS`) and OpenBIOS does not handle, as
/// `qemutest_flush_windows`: with traps off, `restore` up through the valid
/// windows, the trapped one first, storing each to its `%sp`, until the next
/// is invalid (`%wim`, of the MB86904's 8 windows: QEMU's
/// `target/sparc/cpu.c`), then back to the trap window by writing the trapped
/// `%psr`, as the trap window may be the invalid one, which `save` refuses.
/// The windows stay valid, so the stack's copies are for reading. The trapped
/// code's `%g1` to `%g4` wait in the trap window's locals.
const flush_windows_trap = 0x83;

extern const qemutest_flush_windows: u8;

/// Points `flush_windows_trap`'s entry of the firmware's trap table at its
/// handler: `sethi %hi(h), %l4; jmp %l4 + %lo(h); nop; nop`, through the
/// table's physical address.
fn patchTraps() callconv(.c) void {
    const tbr = asm volatile ("rd %%tbr, %[v]"
        : [v] "=r" (-> u32),
    );
    const entry = (tbr & ~@as(u32, 0xfff)) + 16 * flush_windows_trap;
    // the PTE's physical page number, bits 35 to 12, from bit 8
    const pte = load32(asi_flush, (entry & ~@as(u32, 0xfff)) | flush_all);
    const phys = ((pte >> 8) << 12) | (entry & 0xfff);
    const h: u32 = @intCast(@intFromPtr(&qemutest_flush_windows));
    const l4 = 20;
    const words = [4]u32{
        (l4 << 25) | (4 << 22) | (h >> 10),
        (2 << 30) | (0x38 << 19) | (l4 << 14) | (1 << 13) | (h & 0x3ff),
        nop,
        nop,
    };
    for (words, 0..) |w, i| store32(asi_bypass, phys + 4 * @as(u32, @intCast(i)), w);
    for (0..2) |i| asm volatile ("flush %[a]"
        :
        : [a] "r" (entry + 8 * @as(u32, @intCast(i))),
        : .{ .memory = true });
}

const nop = 0x01000000;

comptime {
    @export(&patchTraps, .{ .name = "qemutest_patch_traps" });
}

/// The ASIs (Linux's `arch/sparc/include/asm/asi.h`): `ASI_M_FLUSH_PROBE`,
/// `ASI_M_MMUREGS` and `ASI_M_BYPASS` (physical addresses).
const asi_flush = "0x3";
const asi_mmu = "0x4";
const asi_bypass = "0x20";

fn load32(comptime asi: []const u8, addr: u32) u32 {
    return asm volatile ("lda [%[a]] " ++ asi ++ ", %[v]"
        : [v] "=r" (-> u32),
        : [a] "r" (addr),
        : .{ .memory = true });
}

fn store32(comptime asi: []const u8, addr: u32, v: u32) void {
    asm volatile ("sta %[v], [%[a]] " ++ asi
        :
        : [v] "r" (v),
          [a] "r" (addr),
        : .{ .memory = true });
}

/// The SRMMU's context table pointer and context registers, and the TLB
/// flush of everything (SPARC V8 manual, appendix H).
const mmu_ctx_table = 0x100;
const mmu_ctx = 0x200;
const flush_all = 0x400;
/// The rig's 256 MiB of RAM, in level-1 entries of 16 MiB.
const ram_sections = 16;
/// A level-1 PTE's bits: cacheable, read, write and execute for all, a PTE.
const pte_rwx_cached = 0x80 | (3 << 2) | 2;

/// Maps RAM one to one in the firmware's level-1 table, on its stack, before
/// the first access past the image.
fn mapRam() callconv(.c) void {
    // table pointers hold a physical address's bits 35 to 6 from bit 2
    const ctx_table = (load32(asi_mmu, mmu_ctx_table) & ~@as(u32, 3)) << 4;
    const root = (load32(asi_bypass, ctx_table + 4 * load32(asi_mmu, mmu_ctx)) & ~@as(u32, 3)) << 4;
    for (0..ram_sections) |i| {
        const section: u32 = @intCast(i);
        // the PTE's physical page number, bits 35 to 12, from bit 8: the
        // section's address, 16 MiB times it, shifted right by 4
        store32(asi_bypass, root + 4 * section, (section << 20) | pte_rwx_cached);
    }
    store32(asi_flush, flush_all, 0);
}

comptime {
    @export(&mapRam, .{ .name = "qemutest_map_ram" });
}

fn store8(addr: u32, v: u8) void {
    asm volatile ("stba %[v], [%[a]] " ++ asi_bypass
        :
        : [v] "r" (v),
          [a] "r" (addr),
        : .{ .memory = true });
}

fn load8(addr: u32) u8 {
    return asm volatile ("lduba [%[a]] " ++ asi_bypass ++ ", %[v]"
        : [v] "=r" (-> u8),
        : [a] "r" (addr),
        : .{ .memory = true });
}

/// The ESCC's first port, QEMU's serial console: control and data registers
/// (QEMU's `hw/sparc/sun4m.c`, `serial_base`; `hw/char/escc.c`).
const escc_control = 0x71100004;
const escc_data = 0x71100006;
/// The AUX2 register and its power-off bit (`hw/misc/slavio_misc.c`).
const aux2 = 0x71910000;
const aux2_power_off = 1;

pub fn writeByte(c: u8) void {
    // RR0's transmit buffer empty bit
    while (load8(escc_control) & 4 == 0) {}
    store8(escc_data, c);
}

pub fn exit(code: usize) noreturn {
    _ = code;
    store8(aux2, aux2_power_off);
    while (true) {}
}
