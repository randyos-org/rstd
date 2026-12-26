//! zarch's `asum` and `sum`: OpenBLAS `kernel/zarch/{s,d,c,z}{asum,sum}.c`
//! (`v0.3.34-794-gdbf2c24c9`), for Z13 (`d`, `z`) and Z14 (all four).
//!
//! A block of 256 bytes runs in two halves of eight 16-byte vectors, vector
//! `q` of a half into sum `q`; the sums add in order, `s0 + s1`, then `+ s2`
//! and so on, then the lanes: `l0 + l1` for `f64`, `(l0 + l1) + (l2 + l3)` for
//! `f32` (`veslg`, `vrepf`). The rest follows in order, a complex number as
//! `|re| + |im|` (`re + im` for `sum`) added whole. A strided real `x` sums in
//! fours into two sums, `s1 s2 s1 s2`, added before the rest; a strided
//! complex one in order.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");

const BlasLong = types.BlasLong;

/// The kernel over floats `F`, `complex` numbers or not, of `|x|` where `abs`.
pub fn Sum(comptime F: type, comptime complex: bool, comptime abs: bool) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    // floats a block
    const block = 256 / @sizeOf(F);
    const w: usize = if (complex) 2 else 1;
    return struct {
        inline fn f(v: anytype) @TypeOf(v) {
            return if (abs) @abs(v) else v;
        }

        /// The blocks of `n` floats, a multiple of `block`.
        fn blocks(n: usize, x: [*]F) F {
            var s: [8]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < n) : (i += block) {
                inline for (0..16) |q| s[q % 8] += f(util.load(V, x + i + q * W));
            }
            var t = s[0];
            inline for (1..8) |q| t += s[q];
            return if (W == 2) t[0] + t[1] else (t[0] + t[1]) + (t[2] + t[3]);
        }

        inline fn one(p: [*]F) F {
            return if (complex) f(p[0]) + f(p[1]) else f(p[0]);
        }

        pub fn k(n: BlasLong, x: [*]F, inc_x: BlasLong) callconv(types.kernelCc(F)) F {
            if (n <= 0 or inc_x <= 0) return 0;
            const len: usize = @intCast(n);
            var s: F = 0;
            if (inc_x == 1) {
                const n1 = len - len % (block / w);
                if (n1 > 0) s = blocks(n1 * w, x);
                for (n1..len) |i| s += one(x + i * w);
                return s;
            }
            const step: usize = @intCast(inc_x);
            var i: usize = 0;
            if (!complex) {
                var s1: F = 0;
                var s2: F = 0;
                while (i + 4 <= len) : (i += 4) {
                    s1 += f(x[i * step]);
                    s2 += f(x[(i + 1) * step]);
                    s1 += f(x[(i + 2) * step]);
                    s2 += f(x[(i + 3) * step]);
                }
                s = s1 + s2;
            }
            while (i < len) : (i += 1) s += one(x + i * step * w);
            return s;
        }
    };
}
