//! POWER asum kernels: the converted `.S` ones (`asm/`) and the `@Vector`
//! ports of `kernel/power/sasum.c` and `dasum.c` (`v0.3.34-794-gdbf2c24c9`)
//! with their `?asum_microk_power8.c` and `_power10.c` blocks, for POWER8 to
//! 10. POWER10's driver peels to a 32-byte aligned `x`; here it does not, so
//! no sum depends on an address (`readme.md`). Tests live in `asum/__root__.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

pub const Core = coretypes.PowerCoreType;

/// The blocks: `acc` sums of 16-byte vectors, vector `q` of a step into sum
/// `q`; the sums added pairwise, then the lanes as `(l0 + l2) + (l1 + l3)`
/// (`xxsldwi` by 2, then by 1), `l0 + l1` for `f64` (`xxswapd`). `n` is a
/// multiple of a step.
pub fn Block(comptime F: type, comptime acc: comptime_int) type {
    const l = 16 / @sizeOf(F);
    const V = @Vector(l, F);
    return struct {
        pub const step = acc * l;

        pub fn sum(n: usize, x: [*]const F) F {
            var a: [acc]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < n) : (i += step) {
                inline for (0..acc) |q| a[q] += @abs(util.load(V, x + i + q * l));
            }
            comptime var w = acc;
            inline while (w > 1) : (w /= 2) {
                inline for (0..w / 2) |q| a[q] = a[2 * q] + a[2 * q + 1];
            }
            const v = a[0];
            if (l == 2) return v[0] + v[1];
            return (v[0] + v[2]) + (v[1] + v[3]);
        }
    };
}

/// The driver: whole steps to `B`, then the rest in order; a strided `x`
/// sums in order.
fn Asum(comptime F: type, comptime B: type) type {
    return struct {
        pub fn k(n: BlasLong, x: [*]F, inc_x: BlasLong) callconv(types.kernelCc(F)) F {
            if (n <= 0 or inc_x <= 0) return 0;
            var s: F = 0;
            if (inc_x == 1) {
                const len: usize = @intCast(n);
                const n1 = len - len % B.step;
                if (n1 > 0) s = B.sum(n1, x);
                for (n1..len) |i| s += @abs(x[i]);
                return s;
            }
            var i: BlasLong = 0;
            while (i < n) : (i += 1) s += @abs(util.at(F, x, i * inc_x).*);
            return s;
        }
    };
}

/// POWER8 and 9's kernels (eight sums each), or POWER10's (`dasum` has
/// sixteen sums there).
pub fn Ported(comptime power10: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
            return switch (slot) {
                .sasum_k => &Asum(f32, Block(f32, 8)).k,
                .dasum_k => &Asum(f64, Block(f64, if (power10) 16 else 8)).k,
                else => @compileError(@tagName(slot) ++ " is not a ported asum slot"),
            };
        }
    };
}

/// The ports and where they serve (`KERNEL.POWER8`, `.POWER9`, `.POWER10`).
pub const ports = [_]registry.Port(Core){
    .{ .module = Ported(false), .cores = &.{ .power8, .power9 }, .slots = &.{ .sasum_k, .dasum_k }, .written = .vector },
    .{ .module = Ported(true), .cores = &.{.power10}, .slots = &.{ .sasum_k, .dasum_k }, .written = .vector },
};

const P = registry.Ports(Core, "power", &ports);
const A = registry.Kernels(Core, @import("asm/__root__.zig"));

const U = registry.Union(Core, .{ A, P });
pub const hasSlot = U.hasSlot;
pub const has = U.has;
pub const skips = U.skips;
pub const exportCore = U.exportCore;
pub const install = U.install;
