//! SPARC64 boot for `sun4u` (OpenBIOS); console and exit through the Open Firmware client from `%o4`, the only one the firmware leaves.
//! Exit is `reset-all`, which `-no-reboot` turns into qemu exiting (the summary carries the result).
//! OpenBIOS maps the image writable only from 0x400000 to 0x800000; `_start` maps the rest first (issue #131).

const ofw = @import("ofw.zig");

// non-zero so it lives in .data, out of the bss `_start` clears after storing it
export var client_interface: usize = 1;

comptime {
    asm (
        \\.section .text.boot, "ax"
        \\.globl _start
        \\_start:
        \\  mov %o4, %o0
        \\  call qemutest_map_image
        \\  nop
        \\  setx client_interface, %g2, %g1
        \\  stx %o0, [%g1]
        \\  setx __stack_top, %g2, %g1
        \\  sub %g1, 2047 + 512, %sp
        \\  rdpr %pstate, %g1
        \\  or %g1, 0x10, %g1
        \\  wrpr %g1, %pstate
        \\  wr %g0, 4, %fprs
        \\  setx __bss_start, %g2, %o0
        \\  setx __bss_end, %g2, %o1
        \\1:
        \\  cmp %o0, %o1
        \\  bgeu,pn %xcc, 2f
        \\  nop
        \\  stx %g0, [%o0]
        \\  ba 1b
        \\  add %o0, 8, %o0
        \\2:
        \\  call qemutest_main
        \\  nop
        \\3:
        \\  ba 3b
        \\  nop
    );
}

extern const __image_end: u8;

/// What OpenBIOS maps writable of the image (issue #131).
const window_end = 0x800000;

/// `PROM_MAP_DEFAULT` (Linux's `arch/sparc/include/asm/oplib_64.h`): read,
/// write, execute, locked, cached.
const map_mode = 0x37;

/// Maps the image past OpenBIOS's window, as Linux's `prom_map`
/// (`arch/sparc/prom/misc_64.c`), at the physical address the window's
/// base translates to plus the offset; on the firmware's stack, before the
/// first store past the window. Returns `ci`, the client interface.
fn mapImage(ci: u64) linksection(".text.boot") callconv(.c) u64 {
    const end = (@intFromPtr(&__image_end) + 0x1fff) & ~@as(u64, 0x1fff);
    if (end <= window_end) return ci;
    const call_ci: *const fn ([*]u64) callconv(.c) u64 = @ptrFromInt(ci);
    var chosen = [_]u64{ serviceName("finddevice"), 1, 1, serviceName("/chosen"), 0 };
    _ = call_ci(&chosen);
    var mmu: [4]u8 align(4) = undefined;
    var prop = [_]u64{ serviceName("getprop"), 4, 1, chosen[4], serviceName("mmu"), @intFromPtr(&mmu), 4, 0 };
    _ = call_ci(&prop);
    const ih = (@as(u64, mmu[0]) << 24) | (@as(u64, mmu[1]) << 16) | (@as(u64, mmu[2]) << 8) | mmu[3];
    // results: catch, found, mode, phys.hi, phys.lo
    var tr = [_]u64{ serviceName("call-method"), 3, 5, serviceName("translate"), ih, 0x400000, 0, 0, 0, 0, 0 };
    _ = call_ci(&tr);
    if (tr[6] != 0 or tr[7] == 0) return ci;
    const phys = ((tr[9] << 32) | (tr[10] & 0xffffffff)) + (window_end - 0x400000);
    var map = [_]u64{ serviceName("call-method"), 7, 1, serviceName("map"), ih, map_mode, end - window_end, window_end, 0, phys, 0 };
    _ = call_ci(&map);
    return ci;
}

comptime {
    @export(&mapImage, .{ .name = "qemutest_map_image" });
}

const of = ofw.Client(u64, u64, &client_interface);
const call = of.call;
const serviceName = of.serviceName;

/// The tests' heap, claimed from the firmware: mapped wherever it chooses, so
/// none of the 4 MB it maps of the image goes to it. Empty if refused.
pub fn heapRegion(comptime len: usize, comptime alignment: usize) []align(alignment) u8 {
    var claim = [_]u64{ serviceName("claim"), 3, 1, 0, len, alignment, 0 };
    call(&claim);
    if (claim[6] == 0 or claim[6] == ~@as(u64, 0)) return &.{};
    const p: [*]align(alignment) u8 = @ptrFromInt(claim[6]);
    return p[0..len];
}

var stdout_handle: u32 = 0;

fn openStdout() void {
    var find = [_]u64{ serviceName("finddevice"), 1, 1, serviceName("/chosen"), 0 };
    call(&find);
    var handle: [4]u8 align(4) = undefined;
    var prop = [_]u64{ serviceName("getprop"), 4, 1, find[4], serviceName("stdout"), @intFromPtr(&handle), 4, 0 };
    call(&prop);
    stdout_handle = (@as(u32, handle[0]) << 24) | (@as(u32, handle[1]) << 16) | (@as(u32, handle[2]) << 8) | handle[3];
}

pub fn writeByte(c: u8) void {
    if (stdout_handle == 0) openStdout();
    of.write(stdout_handle, c);
}

pub fn exit(code: usize) noreturn {
    _ = code;
    of.resetAll();
    while (true) {}
}
