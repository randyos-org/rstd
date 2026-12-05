//! POWER dot kernels: the converted `.S` ones (`asm/`) and the `@Vector`
//! ports of `kernel/power/cdot.c` (`v0.3.34-794-gdbf2c24c9`), for POWER8 to
//! 10: its AltiVec block, which contracts by the core's flags, and POWER10's
//! `cdot_microk_power10.c`, fused by name. The driver is `../driver.zig`'s,
//! the block's four sums in its first and fifth pairs (`dot[0] += dot[2]`
//! adds zero there). Tests live in `dot/__root__.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const fma = @import("../../../fma.zig");
const registry = @import("../../../registry.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const kernel = @import("../driver.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

pub const Core = coretypes.PowerCoreType;

const V = @Vector(4, f32);

/// `y` with each element's parts swapped (`vec_perm`, `xxperm` by the mask).
inline fn swapped(v: V) V {
    return @shuffle(f32, v, undefined, [4]i32{ 1, 0, 3, 2 });
}

/// The four sums from `d` (`re*re`, `im*im` lanes) and `dd` (`re*im`,
/// `im*re`): lanes `l0 + l2` and `l1 + l3` (`xxpermdi`, `xxswapd`).
inline fn sums(d: V, dd: V) [8]f32 {
    return .{ d[0] + d[2], d[1] + d[3], 0, 0, dd[0] + dd[2], dd[1] + dd[3], 0, 0 };
}

/// `cdot_kernel_8` of `cdot.c`: four vectors a step into four sums of `x*y`
/// and four of `x*swapped(y)`, added in order.
pub fn AltivecBlock(comptime fuse: bool) type {
    return struct {
        pub fn run(n1: BlasLong, x: [*]f32, y: [*]f32) [8]f32 {
            var d: [4]V = @splat(@splat(0));
            var dd: [4]V = @splat(@splat(0));
            const n: usize = @intCast(2 * n1);
            var i: usize = 0;
            while (i < n) : (i += 16) {
                inline for (0..4) |q| {
                    const vx = util.load(V, x + i + 4 * q);
                    const vy = util.load(V, y + i + 4 * q);
                    d[q] = fma.madd(fuse, V, vx, vy, d[q]);
                    dd[q] = fma.madd(fuse, V, vx, swapped(vy), dd[q]);
                }
            }
            return sums(((d[0] + d[1]) + d[2]) + d[3], ((dd[0] + dd[1]) + dd[2]) + dd[3]);
        }
    };
}

/// `cdot_kernel_8` of `cdot_microk_power10.c`: eight vectors a step, vector
/// `q` and `q + 4` into sums `q`, fused; added pairwise.
pub const Power10Block = struct {
    pub fn run(n1: BlasLong, x: [*]f32, y: [*]f32) [8]f32 {
        var d: [4]V = @splat(@splat(0));
        var dd: [4]V = @splat(@splat(0));
        const n: usize = @intCast(2 * n1);
        var i: usize = 0;
        while (i < n) : (i += 32) {
            inline for (0..8) |q| {
                const vx = util.load(V, x + i + 4 * q);
                const vy = util.load(V, y + i + 4 * q);
                d[q % 4] = @mulAdd(V, vx, vy, d[q % 4]);
                dd[q % 4] = @mulAdd(V, vx, swapped(vy), dd[q % 4]);
            }
        }
        return sums((d[0] + d[1]) + (d[2] + d[3]), (dd[0] + dd[1]) + (dd[2] + dd[3]));
    }
};

/// POWER8 and 9's kernels (blocks of 8), or POWER10's (16).
pub fn Ported(comptime power10: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) kernel.Kernel(slot) {
            if (power10) return kernel.entry(slot, 16, Power10Block);
            return kernel.entry(slot, 8, AltivecBlock(fma.fuse));
        }
    };
}

/// The ports and where they serve (`KERNEL.POWER8`, `.POWER9`, `.POWER10`).
pub const ports = [_]registry.Port(Core){
    .{ .module = Ported(false), .cores = &.{ .power8, .power9 }, .slots = &.{ .cdotu_k, .cdotc_k }, .written = .vector },
    .{ .module = Ported(true), .cores = &.{.power10}, .slots = &.{ .cdotu_k, .cdotc_k }, .written = .vector },
};

const P = registry.Ports(Core, "power", &ports);
const A = registry.Kernels(Core, @import("asm/__root__.zig"));

const U = registry.Union(Core, .{ A, P });
pub const hasSlot = U.hasSlot;
pub const has = U.has;
pub const skips = U.skips;
pub const exportCore = U.exportCore;
pub const install = U.install;
