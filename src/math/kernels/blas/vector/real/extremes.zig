//! The real `@Vector` extremes: the largest and smallest values and magnitudes, and their indices.

const std = @import("std");
const sysinfo = @import("builtin");
const types = @import("../../types.zig");
const extremum = @import("../../blas1/extremum.zig");
const shared = @import("../util.zig");
const real = @import("__root__.zig");

const BlasLong = types.BlasLong;
const Find = extremum.Find;
const abs = shared.abs;
const hasMinMax = shared.hasMinMax;

pub fn Extremes(comptime F: type, comptime U: comptime_int) type {
    const Base = real.Real(F, U);
    return struct {
        const V = Base.V;
        const W = Base.W;
        const ld = Base.ld;

        /// The extremes by `find`, value and 1-based index, as the portable
        /// kernels (`extremum.zig`), to which they fall back for a NaN.
        fn Extreme(comptime find: Find) type {
            return struct {
                const P = extremum.Extremum(F, 1, find);
                const Key = struct {
                    pub inline fn key(p: [*]const F, s: usize, i: usize) F {
                        return if (find.abs) abs(p[i * s]) else p[i * s];
                    }
                    pub inline fn keys(p: [*]const F, s: usize, i: usize, chk: *[4]V) [4]V {
                        // `4 * W` inlined strided loads: past the default quota on AVX-512
                        @setEvalBranchQuota(100_000);
                        var m: [4]V = undefined;
                        inline for (0..4) |q| {
                            if (s == 1) {
                                m[q] = ld(p + i + q * W);
                            } else {
                                var r: [W]F = undefined;
                                inline for (0..W) |k| r[k] = p[(i + q * W + k) * s];
                                m[q] = r;
                            }
                            if (find.abs) m[q] = abs(m[q]);
                            chk[q] += if (find.abs) m[q] else abs(m[q]);
                        }
                        return m;
                    }
                    pub inline fn extreme(m: [4]V) F {
                        return pick(find, m);
                    }
                };

                pub fn value(n: BlasLong, x: [*]F, incx: BlasLong) callconv(.c) F {
                    if (n <= 0 or incx <= 0) return 0;
                    const r = search(@intCast(n), x, @intCast(incx), find, Key) orelse return P.value(n, x, incx);
                    return r[1];
                }

                pub fn index(n: BlasLong, x: [*]F, incx: BlasLong) callconv(.c) BlasLong {
                    if (n <= 0 or incx <= 0) return 0;
                    const r = search(@intCast(n), x, @intCast(incx), find, Key) orelse return P.index(n, x, incx);
                    return @intCast(r[0] + 1);
                }
            };
        }

        pub const amax = Extreme(.{ .abs = true, .max = true }).value;
        pub const iamax = Extreme(.{ .abs = true, .max = true }).index;
        pub const amin = Extreme(.{ .abs = true, .max = false }).value;
        pub const iamin = Extreme(.{ .abs = true, .max = false }).index;
        pub const max = Extreme(.{ .abs = false, .max = true }).value;
        pub const imax = Extreme(.{ .abs = false, .max = true }).index;
        pub const min = Extreme(.{ .abs = false, .max = false }).value;
        pub const imin = Extreme(.{ .abs = false, .max = false }).index;

        /// Whether `keep` and `pick` give NaN for a NaN key: NEON's `fmax`
        /// and `fmin` do, where `@max` is `fmaxnm`, which drops it, so
        /// `searchAt` tests each group's extreme instead of summing every
        /// key (issue #1122). On other keys the two agree to the bit.
        const propagates = sysinfo.cpu.arch.isAarch64() and sysinfo.target.cpu.has(.aarch64, .neon) and (F == f32 or F == f64);

        /// Lanes of one NEON register; `Q`, the register.
        const qn = 16 / @sizeOf(F);
        const Q = @Vector(qn, F);
        const arrangement = if (F == f32) ".4s" else ".2d";

        /// `find`'s better of `a` and `b` lane by lane, NaN where either is.
        inline fn keepQ(comptime find: Find, a: Q, b: Q) Q {
            const op = if (find.max) "fmax" else "fmin";
            return asm (op ++ " %[r]" ++ arrangement ++ ", %[a]" ++ arrangement ++ ", %[b]" ++ arrangement
                : [r] "=w" (-> Q),
                : [a] "w" (a),
                  [b] "w" (b),
            );
        }

        /// `keepQ` over each register of `a` and `b`.
        inline fn keepNan(comptime find: Find, a: V, b: V) V {
            const x: [W]F = a;
            const y: [W]F = b;
            var r: [W]F = undefined;
            inline for (0..W / qn) |k| r[k * qn ..][0..qn].* = keepQ(find, x[k * qn ..][0..qn].*, y[k * qn ..][0..qn].*);
            return r;
        }

        /// `find`'s extreme of `v`'s lanes, NaN where any is: its registers
        /// by `keepQ` in pairs, then `fmaxv` (`fmaxp` for two lanes) or the
        /// `fmin`s.
        inline fn reduceNan(comptime find: Find, v: V) F {
            const x: [W]F = v;
            var r: [W / qn]Q = undefined;
            inline for (0..W / qn) |k| r[k] = x[k * qn ..][0..qn].*;
            comptime var len = W / qn;
            inline while (len > 1) : (len = (len + 1) / 2) {
                inline for (0..len / 2) |k| r[k] = keepQ(find, r[2 * k], r[2 * k + 1]);
                if (len % 2 == 1) r[len / 2] = r[len - 1];
            }
            const op = (if (find.max) "fmax" else "fmin") ++ (if (F == f32) "v %[r:s]" else "p %[r:d]");
            return asm (op ++ ", %[a]" ++ arrangement
                : [r] "=w" (-> F),
                : [a] "w" (r[0]),
            );
        }

        /// Whether `keep` and `pick` compare and select: x86's `maxps` and
        /// `minps` are that, where `@max` adds a NaN fix to each and
        /// `@reduce` runs lane by lane (issue #1411).
        const selects = sysinfo.cpu.arch.isX86();

        /// Whether the second pass finds the lane by its compare mask: a
        /// gain on 512-bit vectors (Zen 5), a loss of up to 7% on 256-bit
        /// ones (Haswell; issue #1412).
        const masks = selects and shared.lanes(F) * @sizeOf(F) >= 64;

        /// The extreme of four vectors of keys: by `@max` or `@min` where
        /// they are instructions (`hasMinMax`), else by compare and select,
        /// which agrees on any keys but NaN, for which `search` gives up.
        pub inline fn pick(comptime find: Find, m: [4]V) F {
            if (comptime selects) return halve(find, sel(find, sel(find, m[0], m[1]), sel(find, m[2], m[3])));
            if (comptime !hasMinMax(F)) {
                const a: [W]F = sel(find, sel(find, m[0], m[1]), sel(find, m[2], m[3]));
                var r = a[0];
                inline for (a[1..]) |k| r = sel(find, k, r);
                return r;
            }
            if (comptime propagates) return reduceNan(find, keepNan(find, keepNan(find, m[0], m[1]), keepNan(find, m[2], m[3])));
            if (find.max) return @reduce(.Max, @max(@max(m[0], m[1]), @max(m[2], m[3])));
            return @reduce(.Min, @min(@min(m[0], m[1]), @min(m[2], m[3])));
        }

        /// `find`'s extreme of `v`'s lanes by `sel`, halving the vector.
        inline fn halve(comptime find: Find, v: V) F {
            var x = v;
            comptime var len = W;
            inline while (len > 1) : (len /= 2) {
                const upper = comptime blk: {
                    var m: [W]i32 = undefined;
                    for (0..W) |k| m[k] = if (k < len / 2) @intCast(k + len / 2) else @intCast(k);
                    break :blk m;
                };
                x = sel(find, @shuffle(F, x, undefined, upper), x);
            }
            return x[0];
        }

        /// `a` where it is `find`'s better than `b`, else `b`.
        inline fn sel(comptime find: Find, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
            const T = @TypeOf(a);
            const take = if (find.max) a > b else a < b;
            return if (@typeInfo(T) == .vector) @select(F, take, a, b) else if (take) a else b;
        }

        inline fn better(comptime find: Find, k: F, best: F) bool {
            return if (find.max) k > best else k < best;
        }

        /// The keys of `a` or `b` that are `find`'s better, lane by lane.
        inline fn keep(comptime find: Find, a: V, b: V) V {
            if (comptime !hasMinMax(F) or selects) return sel(find, a, b);
            if (comptime propagates) return keepNan(find, a, b);
            return if (find.max) @max(a, b) else @min(a, b);
        }

        /// `find`'s first extreme of `len` keys at a stride of `s` floats:
        /// `Key.key` gives one, `Key.keys` the `4 * W` from `i` as vectors,
        /// adding each vector's magnitudes to its own of `chk`, which only a
        /// NaN key makes NaN, and `Key.extreme` the extreme of such vectors
        /// (NaN for a NaN key where `propagates`, which `chk` then leaves).
        /// One pass, as `kernel/arm64/iamax_thunderx2t99.c`: each group of
        /// `group` blocks keeps its extremes lane by lane, reduced once, and
        /// the first group to better the extreme so far is remembered; its
        /// keys are scanned again for the first that equals it (issues #846,
        /// #1102). Its index from 0 and its key, or null for a NaN key.
        pub fn search(len: usize, x: [*]const F, s: usize, comptime find: Find, comptime Key: type) ?struct { usize, F } {
            // unit strides apart (2 floats for complex), so their loop holds no
            // gather, and complex stride 2 (4 floats; issue #1408)
            return switch (s) {
                1 => searchAt(len, x, 1, find, Key),
                2 => searchAt(len, x, 2, find, Key),
                4 => searchAt(len, x, 4, find, Key),
                else => searchAt(len, x, s, find, Key),
            };
        }

        /// Blocks per group: 256 bytes of keys, as `iamax_thunderx2t99.c`
        /// reduces them, on aarch64, where the second pass cost half the rate
        /// in L1 and L2 (issue #1102); 4 KB on x86, whose second pass reread
        /// a long vector from memory (issue #1101); elsewhere every block is
        /// one group, and the extremes reduce once at the end, as before.
        const group: usize = if (sysinfo.cpu.arch.isAarch64()) @max(1, 256 / (4 * W * @sizeOf(F))) else if (sysinfo.cpu.arch.isX86()) @max(1, 4096 / (4 * W * @sizeOf(F))) else 0;

        inline fn searchAt(len: usize, x: [*]const F, s: usize, comptime find: Find, comptime Key: type) ?struct { usize, F } {
            if (comptime group == 0) return searchTwice(len, x, s, find, Key);
            const B = 4 * W;
            const G = group * B;
            var best = Key.key(x, s, 0);
            if (best != best) return null;
            const blocks = len / B * B;
            // where the group holding the first extreme starts; key 0 when none betters it
            var at: usize = 0;
            if (blocks > 0) {
                var chk: [4]V = @splat(@splat(0));
                var g: usize = 0;
                while (g < blocks) : (g += G) {
                    var acc = Key.keys(x, s, g, &chk);
                    var i = g + B;
                    const end = @min(g + G, blocks);
                    while (i < end) : (i += B) {
                        const m = Key.keys(x, s, i, &chk);
                        inline for (0..4) |q| acc[q] = keep(find, m[q], acc[q]);
                    }
                    const e = Key.extreme(acc);
                    if (propagates and e != e) return null;
                    if (better(find, e, best)) {
                        best = e;
                        at = g;
                    }
                }
                // unread where `propagates`, so the sums go
                if (!propagates and std.math.isNan(@reduce(.Add, (chk[0] + chk[1]) + (chk[2] + chk[3])))) return null;
            }
            for (blocks..len) |i| {
                const k = Key.key(x, s, i);
                if (k != k) return null;
                if (better(find, k, best)) {
                    best = k;
                    at = i;
                }
            }
            // its first block from `at`, then its first key; from 0 where the
            // vectors' keys round otherwise than `Key.key`'s
            var p = at;
            if (group > 1 and p < blocks) {
                const want: V = @splat(best);
                var chk: [4]V = @splat(@splat(0));
                scan: while (p < blocks) : (p += B) {
                    const m = Key.keys(x, s, p, &chk);
                    if (comptime masks) {
                        inline for (0..4) |q| {
                            const hit: @Int(.unsigned, W) = @bitCast(m[q] == want);
                            if (hit != 0) {
                                const i = p + q * W + @ctz(hit);
                                if (Key.key(x, s, i) == best) return .{ i, best };
                                break :scan;
                            }
                        }
                    } else if (@reduce(.Or, keep(find, keep(find, m[0], m[1]), keep(find, m[2], m[3])) == want)) break;
                }
            }
            while (p < len and Key.key(x, s, p) != best) p += 1;
            if (p == len) {
                p = 0;
                while (p < len and Key.key(x, s, p) != best) p += 1;
            }
            if (p == len) return null;
            return .{ p, best };
        }

        /// `searchAt` in two passes: the blocks keep the extremes lane by
        /// lane, reduced once at the end, as `kernel/x86_64/iamax_sse.S`
        /// keeps them in registers; a second pass finds the first block
        /// holding the extreme, and the key in it (issue #846).
        inline fn searchTwice(len: usize, x: [*]const F, s: usize, comptime find: Find, comptime Key: type) ?struct { usize, F } {
            const B = 4 * W;
            var best = Key.key(x, s, 0);
            if (best != best) return null;
            const blocks = len / B * B;
            if (blocks > 0) {
                var chk: [4]V = @splat(@splat(0));
                var acc = Key.keys(x, s, 0, &chk);
                var i: usize = B;
                while (i < blocks) : (i += B) {
                    const m = Key.keys(x, s, i, &chk);
                    inline for (0..4) |q| acc[q] = keep(find, m[q], acc[q]);
                }
                if (std.math.isNan(@reduce(.Add, (chk[0] + chk[1]) + (chk[2] + chk[3])))) return null;
                best = Key.extreme(acc);
            }
            var pos: ?usize = if (blocks == 0) 0 else null;
            for (blocks..len) |i| {
                const k = Key.key(x, s, i);
                if (k != k) return null;
                if (better(find, k, best)) {
                    best = k;
                    pos = i;
                }
            }
            if (pos) |p| return .{ p, best };
            // the first block with the extreme, then its first key
            const want: V = @splat(best);
            var chk: [4]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < blocks) : (i += B) {
                const m = Key.keys(x, s, i, &chk);
                // the lanes' extremes hold `best` where any key does
                const e = keep(find, keep(find, m[0], m[1]), keep(find, m[2], m[3]));
                if (@reduce(.Or, e == want)) break;
            }
            // from 0 where the vectors' keys round otherwise than `Key.key`'s
            var p: usize = if (i < blocks) i else 0;
            while (p < len and Key.key(x, s, p) != best) p += 1;
            if (p == len) return null;
            return .{ p, best };
        }
    };
}
