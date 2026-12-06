//! POWER rot kernels: the converted `.S` ones (`asm/`) and the `@Vector`
//! ports of `kernel/power/srot.c`, `drot.c`, `crot.c` and `zrot.c`
//! (`v0.3.34-794-gdbf2c24c9`) with their `?rot_microk_power8.c` and
//! `_power10.c` blocks, for POWER8 to 10. The blocks round each product
//! (`xvmul`, then `xvadd`/`xvsub`); the C tail and strided loops contract by
//! the core's flags (`../driver.zig`'s `rotate`). POWER10's real drivers peel
//! to a 32-byte aligned `y`; here they do not, so no result depends on an
//! address (`readme.md`). Tests live in `rot/__root__.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const fma = @import("../../../fma.zig");
const registry = @import("../../../registry.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const kernel = @import("../driver.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

pub const Core = coretypes.PowerCoreType;

/// The blocks: `x := c*x + s*y`, `y := c*y - s*x` over `n` floats (a multiple
/// of four vectors), every product rounded.
pub fn block(comptime F: type, n: usize, x: [*]F, y: [*]F, c: F, s: F) void {
    const l = 16 / @sizeOf(F);
    const V = @Vector(l, F);
    const cv: V = @splat(c);
    const sv: V = @splat(s);
    var i: usize = 0;
    while (i < n) : (i += 4 * l) {
        inline for (0..4) |q| {
            const xv = util.load(V, x + i + q * l);
            const yv = util.load(V, y + i + q * l);
            util.store(V, x + i + q * l, cv * xv + sv * yv);
            util.store(V, y + i + q * l, cv * yv - sv * xv);
        }
    }
}

/// The driver of an element of `w` floats, the block taking whole groups of
/// `mask` elements (`n & -mask`).
pub fn Rot(comptime F: type, comptime w: comptime_int, comptime mask: comptime_int) type {
    return struct {
        pub fn k(n: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, c: F, s: F) callconv(types.kernelCc(F)) i32 {
            if (n <= 0) return 0;
            if (inc_x == 1 and inc_y == 1) {
                const len: usize = @intCast(n * w);
                const n1: usize = @intCast((n & -mask) * w);
                if (n1 > 0) block(F, n1, x, y, c, s);
                for (n1..len) |i| kernel.rotate(F, fma.fuse, &x[i], &y[i], c, s);
                return 0;
            }
            var i: BlasLong = 0;
            while (i < n) : (i += 1) {
                inline for (0..w) |j| kernel.rotate(F, fma.fuse, util.at(F, x, i * inc_x * w + j), util.at(F, y, i * inc_y * w + j), c, s);
            }
            return 0;
        }
    };
}

/// The kernels, the same on POWER8 to 10 but for the peel.
pub const Ported = struct {
    pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
        return switch (slot) {
            .srot_k => &Rot(f32, 1, 16).k,
            .drot_k => &Rot(f64, 1, 16).k,
            .csrot_k => &Rot(f32, 2, 8).k,
            .zdrot_k => &Rot(f64, 2, 4).k,
            else => @compileError(@tagName(slot) ++ " is not a ported rot slot"),
        };
    }
};

/// The ports and where they serve (`KERNEL.POWER8`, `.POWER9`, `.POWER10`).
pub const ports = [_]registry.Port(Core){
    .{ .module = Ported, .cores = &.{ .power8, .power9, .power10 }, .slots = &kernel.slots, .written = .vector },
};

const P = registry.Ports(Core, "power", &ports);
const A = registry.Kernels(Core, @import("asm/__root__.zig"));

const U = registry.Union(Core, .{ A, P });
pub const hasSlot = U.hasSlot;
pub const has = U.has;
pub const skips = U.skips;
pub const exportCore = U.exportCore;
pub const install = U.install;
