//! The gemm kernels' packing copies: panels of an unroll's width, their remainders, and the side kernels.

const std = @import("std");
const sysinfo = @import("builtin");
const types = @import("../../../types.zig");
const kroot = @import("../kernel.zig");

const BlasLong = types.BlasLong;
const panelWidth = kroot.panelWidth;

/// Rows a panel visit in `pack`'s `across` copy. Apple cores' lines are 128
/// bytes: a row a visit wrote half of one, which the next row refetched after
/// the other panels evicted it (M6, #1456); one elsewhere (Zen 5 lost 2 to 4%).
/// Eight, not four: at depth 256 the panels lie 16 KB apart, one L1 way, and
/// shorter visits left M6 `dsyrk` at 0.90 of OpenBLAS, not 0.97 (#1456).
const visit_rows = if (sysinfo.target.cpu.arch.isAarch64() and sysinfo.target.os.tag.isDarwin()) 8 else 1;

/// Packs `n` lines of depth `m` of elements `E` in panels of `u`. `across`:
/// line `j` is element `j` of each of `m` rows `lda` apart (`tcopy`); else it
/// is column `j`, `lda` apart (`ncopy`).
pub fn pack(comptime E: type, comptime u: usize, comptime across: bool, m: BlasLong, n: BlasLong, a: [*]const E, lda: BlasLong, b: [*]E) void {
    const depth: usize = @intCast(m);
    const lines: usize = @intCast(n);
    const ld: usize = @intCast(lda);
    const whole = lines / u * u;
    if (across and whole > u) {
        // rows into every whole panel: a pass over the depth per panel
        // refetched rows `lda` apart, which share a cache set (#1429)
        var l0: usize = 0;
        while (l0 < depth) : (l0 += visit_rows) {
            const lh = @min(depth, l0 + visit_rows);
            var c0: usize = 0;
            while (c0 < whole) : (c0 += u) {
                for (l0..lh) |l| (b + depth * c0 + l * u)[0..u].* = (a + l * ld)[c0..][0..u].*;
            }
        }
    } else {
        var c0: usize = 0;
        while (c0 < whole) : (c0 += u) panel(E, u, across, depth, a, ld, c0, b + depth * c0);
    }
    if (whole < lines) packRest(E, across, depth, a, ld, whole, lines, b);
}

/// The panels past the whole ones, widths as values in debug builds: they are
/// few, and one function for every width keeps those small. Optimized builds
/// pack the widths up to 16 as `panel` does (#1429).
fn packRest(comptime E: type, comptime across: bool, depth: usize, a: [*]const E, ld: usize, from: usize, lines: usize, b: [*]E) void {
    var c0 = from;
    while (c0 < lines) {
        const w = std.math.floorPowerOfTwo(usize, lines - c0);
        const out = b + depth * c0;
        if (comptime sysinfo.optimize != .debug) switch (w) {
            inline 1, 2, 4, 8, 16 => |cw| {
                panel(E, cw, across, depth, a, ld, c0, out);
                c0 += w;
                continue;
            },
            else => {},
        };
        for (0..depth) |l| for (0..w) |c| {
            out[l * w + c] = if (across) a[l * ld + c0 + c] else a[(c0 + c) * ld + l];
        };
        c0 += w;
    }
}

inline fn panel(comptime E: type, comptime w: usize, comptime across: bool, depth: usize, a: [*]const E, ld: usize, c0: usize, dst: [*]E) void {
    if (across) {
        for (0..depth) |l| dst[l * w ..][0..w].* = a[l * ld + c0 ..][0..w].*;
    } else {
        var cols: [w][*]const E = undefined;
        inline for (0..w) |c| cols[c] = a + (c0 + c) * ld;
        var l: usize = 0;
        if (comptime transposes(E, w)) {
            const k = 32 / @sizeOf(E);
            while (l + k <= depth) : (l += k) {
                comptime var c = 0;
                inline while (c < w) {
                    const g = comptime std.math.floorPowerOfTwo(usize, @min(group, w - c));
                    const t = transposed(E, g, k, cols[c..][0..g].*, l);
                    if (g == w) {
                        dst[l * w ..][0 .. w * k].* = t;
                    } else inline for (0..k) |i| {
                        dst[(l + i) * w + c ..][0..g].* = t[i * g ..][0..g].*;
                    }
                    c += g;
                }
            }
        }
        while (l < depth) : (l += 1) {
            inline for (0..w) |c| dst[l * w + c] = cols[c][l];
        }
    }
}

/// Whether `panel` packs columns by vector transposes (issue #1416): `f32`
/// and `f64`, a 32-byte vector deep per column, in power-of-two groups of up
/// to `group` columns.
fn transposes(comptime E: type, comptime w: usize) bool {
    return (E == f32 or E == f64) and w > 1;
}

const group = 8;

/// Elements `l..l + k` of each of the `w` columns (a power of two),
/// interleaved as the panel holds them: `out[i * w + c]` is column `c`'s
/// element `l + i`. Rounds of pairwise zips, which LLVM lowers to two-source
/// permutes; one shuffle of every lane went through 128-bit inserts (#1429).
inline fn transposed(comptime E: type, comptime w: usize, comptime k: usize, cols: [w][*]const E, l: usize) [w * k]E {
    var v: [w]@Vector(k, E) = undefined;
    inline for (0..w) |c| v[c] = cols[c][l..][0..k].*;
    return zipRounds(E, w, k, 1, v);
}

/// Zips neighbors `2p` and `2p + 1` of `n` vectors of `len`, `chunk` elements
/// from each in turn, until one vector is left.
fn zipRounds(comptime E: type, comptime n: usize, comptime len: usize, comptime chunk: usize, v: [n]@Vector(len, E)) [n * len]E {
    if (n == 1) return v[0];
    const mask = comptime blk: {
        var m: [2 * len]i32 = undefined;
        for (&m, 0..) |*x, o| {
            const at = o / (2 * chunk) * chunk + o % chunk;
            x.* = if (o % (2 * chunk) < chunk) @intCast(at) else ~@as(i32, @intCast(at));
        }
        break :blk m;
    };
    var z: [n / 2]@Vector(2 * len, E) = undefined;
    inline for (0..n / 2) |p| z[p] = @shuffle(E, v[2 * p], v[2 * p + 1], mask);
    return zipRounds(E, n / 2, 2 * len, 2 * chunk, z);
}

/// Packs `lines` lines of `depth` as `pack` does, in panels of `u`, element
/// `(j, l)` being `src.at(j, l)`; where that is an optional, null leaves it
/// unwritten. For the other routines' copies, which transform what they pack;
/// the widths are run-time values, so each copy is one small function.
pub fn packWith(comptime E: type, u: usize, depth: usize, lines: usize, dst: [*]E, src: anytype) void {
    var c0: usize = 0;
    while (c0 < lines) {
        const w = panelWidth(lines - c0, u);
        const out = dst + depth * c0;
        for (0..depth) |l| for (0..w) |c| {
            const v = src.at(c0 + c, l);
            if (@TypeOf(v) == ?E) {
                if (v) |x| out[l * w + c] = x;
            } else out[l * w + c] = v;
        };
        c0 += w;
    }
}

/// Packs as `packWith` the triangle the trmm and trsm copies take: line `j`,
/// depth `i` is `a[j + i ld]` (`across`) or `a[i + j ld]`, the diagonal where
/// `i == j + off`, kept on `upper`'s side of it and 1 there for `unit`; the
/// other side is left unwritten. Each depth's kept lines are one run, copied
/// without a test per element; with `vec` the panel width, a whole f32 or f64 panel
/// `across` as one vector per depth (trmm's, #1429); 0 for none.
pub fn packTriangle(comptime E: type, comptime upper: bool, comptime across: bool, comptime unit: bool, comptime vec: usize, u: usize, depth: usize, lines: usize, dst: [*]E, a: [*]const E, ld: usize, off: isize) void {
    const one: E = if (@typeInfo(E) == .array) .{ 1, 0 } else 1;
    // the kept lines are `j <= i - off`, else `j >= i - off`
    const below = across == upper;
    // wider floats get no lanes; `@select` on their vectors breaks LLVM (issue #1444)
    const rows = vec > 1 and across and (E == f32 or E == f64);
    var c0: usize = 0;
    while (c0 < lines) {
        const w = panelWidth(lines - c0, u);
        const wi: isize = @intCast(w);
        const out = dst + depth * c0;
        for (0..depth) |i| {
            // the panel's diagonal line
            const t = @as(isize, @intCast(i)) - off - @as(isize, @intCast(c0));
            const lo: usize = if (below) 0 else @intCast(std.math.clamp(t, 0, wi));
            const hi: usize = if (below) @intCast(std.math.clamp(t + 1, 0, wi)) else w;
            const row = out + i * w;
            if (rows and w == vec) {
                // the source row lies inside `A`; unkept lanes keep what `row` held,
                // and a depth with none kept is not read (#1484)
                const src = a[c0 + i * ld ..][0..vec];
                if (hi - lo == w) {
                    row[0..vec].* = src.*;
                } else if (hi > lo) {
                    const lane = std.simd.iota(u32, vec) -% @as(@Vector(vec, u32), @splat(@intCast(lo)));
                    const keep = lane < @as(@Vector(vec, u32), @splat(@intCast(hi - lo)));
                    row[0..vec].* = @select(E, keep, @as(@Vector(vec, E), src.*), @as(@Vector(vec, E), row[0..vec].*));
                }
            } else for (lo..hi) |c| {
                row[c] = if (across) a[c0 + c + i * ld] else a[i + (c0 + c) * ld];
            }
            if (unit and t >= 0 and t < wi) row[@intCast(t)] = one;
        }
        c0 += w;
    }
}

/// Packs as `packWith` the whole matrix whose `upper` (or lower) triangle `a`
/// stores, line `j`, depth `l` being element `(x + j, y + l)`, conjugated for
/// `herm` where mirrored, with a real diagonal (`symm.Source`'s values). Each
/// depth's lines are a stored run and a mirrored one, copied without a test
/// per element.
pub fn packSymmetric(comptime E: type, upper: bool, herm: bool, u: usize, depth: usize, lines: usize, dst: [*]E, a: [*]const E, ld: usize, x: usize, y: usize) void {
    const complex = @typeInfo(E) == .array;
    var c0: usize = 0;
    while (c0 < lines) {
        const w = panelWidth(lines - c0, u);
        const wi: isize = @intCast(w);
        const out = dst + depth * c0;
        const x0 = x + c0;
        // depths `ml..mh` read only the mirrored triangle
        const ml: usize, const mh: usize = if (upper) .{ 0, @min(depth, x0 -| y) } else .{ @min(depth, (x0 + w) -| y), depth };
        const md = mirrorBlocks(E, complex and herm, w, out, a, ld, x0, y, ml, mh);
        for (0..depth) |l| {
            if (l >= ml and l < md) continue;
            const yl = y + l;
            // the panel's diagonal line, where `x0 + c == yl`
            const t = @as(isize, @intCast(yl)) - @as(isize, @intCast(x0));
            const split: usize = @intCast(std.math.clamp(if (upper) t + 1 else t, 0, wi));
            const stored_lo, const stored_hi = if (upper) .{ 0, split } else .{ split, w };
            const mirror_lo, const mirror_hi = if (upper) .{ split, w } else .{ 0, split };
            const row = out + l * w;
            for (stored_lo..stored_hi) |c| row[c] = a[x0 + c + yl * ld];
            if (complex and herm) {
                for (mirror_lo..mirror_hi) |c| {
                    const v = a[yl + (x0 + c) * ld];
                    row[c] = .{ v[0], -v[1] };
                }
                if (t >= 0 and t < wi) row[@intCast(t)][1] = 0;
            } else {
                for (mirror_lo..mirror_hi) |c| row[c] = a[yl + (x0 + c) * ld];
            }
        }
        c0 += w;
    }
}

/// Packs `packSymmetric`'s depths `lo..hi` of a panel `w` wide, all mirrored,
/// a vector deep at a time by transposes of 4 columns, as integers of the
/// element's size (4 or 8 bytes); a mirrored row read one element a line
/// apart per column made the copy 16% of M6 `ssymm` at n = 64 (#1456).
/// `conj` flips the imaginary sign. Returns the first depth it left.
fn mirrorBlocks(comptime E: type, conj: bool, w: usize, out: [*]E, a: [*]const E, ld: usize, x0: usize, y: usize, lo: usize, hi: usize) usize {
    if (comptime @sizeOf(E) != 4 and @sizeOf(E) != 8) return lo;
    // Zen 5 `dsymm` at n = 64 to 128 lost 3 to 5% by them (#1456)
    if (comptime E == f64 and sysinfo.target.cpu.arch == .x86_64) return lo;
    const B = if (@sizeOf(E) == 4) u32 else u64;
    const bits = @bitSizeOf(B);
    const k = 32 / @sizeOf(E);
    const g = 4;
    const src: [*]align(@alignOf(E)) const B = @ptrCast(a);
    const dst: [*]align(@alignOf(E)) B = @ptrCast(out);
    // the imaginary part's sign bit, where `E` is complex
    const sign: B = if (@typeInfo(E) != .array) 0 else @as(B, 1) << if (sysinfo.target.cpu.arch.endian() == .little) bits - 1 else bits / 2 - 1;
    const flip: B = if (conj) sign else 0;
    var l = lo;
    while (l + k <= hi) : (l += k) {
        const col = src + y + l;
        var c: usize = 0;
        while (c + g <= w) : (c += g) {
            var v: [g]@Vector(k, B) = undefined;
            inline for (0..g) |j| v[j] = col[(x0 + c + j) * ld ..][0..k].*;
            const t: [g * k]B = @as(@Vector(g * k, B), zipRounds(B, g, k, 1, v)) ^ @as(@Vector(g * k, B), @splat(flip));
            inline for (0..k) |i| dst[(l + i) * w + c ..][0..g].* = t[i * g ..][0..g].*;
        }
        for (c..w) |j| for (0..k) |i| {
            dst[(l + i) * w + j] = col[(x0 + j) * ld + i] ^ flip;
        };
    }
    return l;
}

/// A copy in the reference's ABI on `packWith`: `m` deep, `n` lines into
/// `b`, from `src`; the trmm, trsm, symm and 3M copies.
pub fn copyFrom(comptime E: type, u: usize, m: BlasLong, n: BlasLong, b: anytype, src: anytype) i32 {
    packWith(E, u, @intCast(m), @intCast(n), @ptrCast(b), src);
    return 0;
}

/// `C += alpha * A * B` on packed panels through `G`'s gemm kernel
/// (`Kernels(T, geo)`), conjugating the triangle's side, `left` or right,
/// for `conj`: trmm's and trsm's kernels. `alpha` is `[re, im]`, or `[re]`.
pub fn sideKernel(comptime G: type, comptime F: type, comptime complex: bool, left: bool, conj: bool, m: usize, n: usize, k: usize, alpha: [*]const F, a: anytype, b: anytype, c: anytype, ldc: usize) void {
    const bm: BlasLong = @intCast(m);
    const bn: BlasLong = @intCast(n);
    const bk: BlasLong = @intCast(k);
    if (comptime complex) {
        const f = if (!conj) &G.gemm_kernel_n else if (left) &G.gemm_kernel_l else &G.gemm_kernel_r;
        _ = f(bm, bn, bk, alpha[0], alpha[1], @ptrCast(a), @ptrCast(b), @ptrCast(c), @intCast(ldc));
    } else {
        _ = G.gemm_kernel(bm, bn, bk, alpha[0], @ptrCast(a), @ptrCast(b), @ptrCast(c), @intCast(ldc));
    }
}
