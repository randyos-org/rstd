//! `selectNth`: the `k`th smallest in O(n), as a sort would place it (#1158);
//! `selectEach`, several at once (#1163).
//! Rust's introselect, ported as an algorithm from Rust 1.100.1 (commit
//! cb66036c61403d002f3e093b9952d660eab7892c, MIT): `library/core/src/slice/
//! select.rs` (quickselect with a fast deterministic fallback, Alexandrescu's
//! median of ninthers, "Fast Deterministic Selection", SEA 2017) and
//! `sort/shared/pivot.rs` (the pivot, a recursive median of three). The
//! partition is a plain Lomuto one in place of Rust's branchless one.

const std = @import("std");
const sysinfo = @import("builtin");
const sort = @import("../../../sort.zig");

pub const SelectError = error{IndexOutOfRange};

/// Sub-slices this short are sorted by insertion (`select.rs`'
/// `INSERTION_SORT_THRESHOLD`).
const insertion_max = 16;
/// Quickselect rounds before the deterministic fallback (`select.rs`).
const rounds = 16;
/// Tests set this to start in the deterministic fallback.
pub var test_rounds: ?u32 = null;
/// Lengths from which the pivot's median of three recurses (`pivot.rs`'
/// `PSEUDO_MEDIAN_REC_THRESHOLD`).
const pseudo_median_min = 64;

/// The `k`th smallest of `x` in `rstd.sort`'s ascending order (NaNs last),
/// `x` reordered so that `x[k]` is what a sort would put there, nothing
/// before it greater and nothing after it less. O(n) at worst.
pub fn selectNth(comptime T: type, x: []T, k: usize) SelectError!T {
    if (k >= x.len) return error.IndexOutOfRange;
    place(T, x, k);
    return x[k];
}

/// `selectNth` at each of the indices `ks`, strictly ascending and each
/// below `x.len` (asserted): `x[k]` is what a sort would put there for
/// every `k` in `ks`. Selects the middle index, then recurses into the
/// parts on either side of it, O(n log ks.len).
pub fn selectEach(comptime T: type, x: []T, ks: []const usize) void {
    for (ks, 0..) |k, i| std.debug.assert(k < x.len and (i == 0 or ks[i - 1] < k));
    placeEach(T, x, 0, ks);
}

/// `selectEach` on `x`, the part of the whole from `base` on.
fn placeEach(comptime T: type, x: []T, base: usize, ks: []const usize) void {
    if (ks.len == 0) return;
    const mid = ks.len / 2;
    const k = ks[mid] - base;
    place(T, x, k);
    placeEach(T, x[0..k], base, ks[0..mid]);
    placeEach(T, x[k + 1 ..], base + k + 1, ks[mid + 1 ..]);
}

/// `selectNth` after its check.
fn place(comptime T: type, x: []T, k: usize) void {
    if (k == x.len - 1) {
        std.mem.swap(T, &x[maxIndex(T, x)], &x[k]);
    } else if (k == 0) {
        std.mem.swap(T, &x[minIndex(T, x)], &x[k]);
    } else introselect(T, x, k, Order(T).less);
}

fn Order(comptime T: type) type {
    return struct {
        const lessThan = sort.order(T, .ascend);

        fn less(a: T, b: T) bool {
            return lessThan({}, a, b);
        }

        fn notGreater(a: T, b: T) bool {
            return !lessThan({}, b, a);
        }
    };
}

/// `select.rs`' `partition_at_index_loop`.
fn introselect(comptime T: type, x: []T, k: usize, comptime less: fn (T, T) bool) void {
    const O = Order(T);
    var v = x;
    var index = k;
    var ancestor: ?T = null;
    var limit: u32 = if (sysinfo.is_test) test_rounds orelse rounds else rounds;
    while (true) {
        if (v.len <= insertion_max) {
            insertionSort(T, v, less);
            return;
        }
        if (limit == 0) {
            medianOfMedians(T, v, index);
            return;
        }
        limit -= 1;
        const pivot = choosePivot(T, v, less);
        // a pivot equal to its ancestor is the least here: split off the
        // elements equal to it, many duplicates' case
        if (ancestor) |a| {
            if (!less(a, v[pivot])) {
                const mid = partition(T, v, pivot, O.notGreater) + 1;
                if (mid > index) return;
                v = v[mid..];
                index -= mid;
                ancestor = null;
                continue;
            }
        }
        const mid = partition(T, v, pivot, less);
        if (mid < index) {
            ancestor = v[mid];
            v = v[mid + 1 ..];
            index -= mid + 1;
        } else if (mid > index) {
            v = v[0..mid];
        } else return;
    }
}

/// `select.rs`' `median_of_medians`: quickselect on the median of ninthers.
fn medianOfMedians(comptime T: type, x: []T, k0: usize) void {
    const less = Order(T).less;
    var v = x;
    var k = k0;
    while (true) {
        if (v.len <= insertion_max) {
            insertionSort(T, v, less);
            return;
        }
        if (k == v.len - 1) {
            std.mem.swap(T, &v[maxIndex(T, v)], &v[k]);
            return;
        }
        if (k == 0) {
            std.mem.swap(T, &v[minIndex(T, v)], &v[k]);
            return;
        }
        const p = medianOfNinthers(T, v);
        if (p == k) return;
        if (p > k) {
            v = v[0..p];
        } else {
            v = v[p + 1 ..];
            k -= p + 1;
        }
    }
}

/// `select.rs`' `median_of_ninthers`: a pivot near the median, placed by a
/// partition; its index.
fn medianOfNinthers(comptime T: type, v: []T) usize {
    const less = Order(T).less;
    const frac = if (v.len <= 1024) v.len / 12 else if (v.len <= 128 * 1024) v.len / 64 else v.len / 1024;
    const pivot = frac / 2;
    const lo = v.len / 2 - pivot;
    const hi = frac + lo;
    const gap = (v.len - 9 * frac) / 4;
    var a = lo - 4 * frac - gap;
    var b = hi + gap;
    for (lo..hi) |i| {
        ninther(T, v, .{ a, i - frac, b, a + 1, i, b + 1, a + 2, i + frac, b + 2 });
        a += 3;
        b += 3;
    }
    medianOfMedians(T, v[lo .. lo + frac], pivot);
    return partition(T, v, lo + pivot, less);
}

/// `select.rs`' `ninther`: the median of the nine elements at `at` moved to
/// `at[4]`, the others partitioned around it.
fn ninther(comptime T: type, v: []T, at: [9]usize) void {
    const less = Order(T).less;
    var b = medianIndex(T, v, at[0], at[1], at[2]);
    var h = medianIndex(T, v, at[6], at[7], at[8]);
    var d = at[3];
    var f = at[5];
    const e = at[4];
    if (less(v[h], v[b])) std.mem.swap(usize, &b, &h);
    if (less(v[f], v[d])) std.mem.swap(usize, &d, &f);
    if (less(v[e], v[d])) {
        // d stays
    } else if (less(v[f], v[e])) {
        d = f;
    } else {
        if (less(v[e], v[b])) {
            std.mem.swap(T, &v[e], &v[b]);
        } else if (less(v[h], v[e])) {
            std.mem.swap(T, &v[e], &v[h]);
        }
        return;
    }
    if (less(v[d], v[b])) {
        d = b;
    } else if (less(v[h], v[d])) {
        d = h;
    }
    std.mem.swap(T, &v[d], &v[e]);
}

/// The index of the median of `v[a]`, `v[b]` and `v[c]` (`select.rs`'
/// `median_idx`).
fn medianIndex(comptime T: type, v: []const T, a0: usize, b: usize, c0: usize) usize {
    const less = Order(T).less;
    var a = a0;
    var c = c0;
    if (less(v[c], v[a])) std.mem.swap(usize, &a, &c);
    if (less(v[c], v[b])) return c;
    if (less(v[b], v[a])) return a;
    return b;
}

/// `pivot.rs`' `choose_pivot`: the median of three from the first, fifth
/// and eighth eighths, recursing into each eighth from `pseudo_median_min`
/// on. `v` holds at least 8.
fn choosePivot(comptime T: type, v: []const T, comptime less: fn (T, T) bool) usize {
    const n8 = v.len / 8;
    if (v.len < pseudo_median_min) return median3(T, v, 0, n8 * 4, n8 * 7, less);
    return median3Rec(T, v, 0, n8 * 4, n8 * 7, n8, less);
}

fn median3Rec(comptime T: type, v: []const T, a0: usize, b0: usize, c0: usize, n: usize, comptime less: fn (T, T) bool) usize {
    var a = a0;
    var b = b0;
    var c = c0;
    if (n * 8 >= pseudo_median_min) {
        const n8 = n / 8;
        a = median3Rec(T, v, a, a + n8 * 4, a + n8 * 7, n8, less);
        b = median3Rec(T, v, b, b + n8 * 4, b + n8 * 7, n8, less);
        c = median3Rec(T, v, c, c + n8 * 4, c + n8 * 7, n8, less);
    }
    return median3(T, v, a, b, c, less);
}

fn median3(comptime T: type, v: []const T, a: usize, b: usize, c: usize, comptime less: fn (T, T) bool) usize {
    const x = less(v[a], v[b]);
    const y = less(v[a], v[c]);
    if (x != y) return a;
    return if (less(v[b], v[c]) != x) c else b;
}

/// `v` split around `v[pivot]`: the elements `pred(e, pivot)` before it,
/// the rest after; the pivot's new index, the count of the first.
fn partition(comptime T: type, v: []T, pivot: usize, comptime pred: fn (T, T) bool) usize {
    std.mem.swap(T, &v[0], &v[pivot]);
    const p = v[0];
    var store: usize = 1;
    for (1..v.len) |i| {
        if (pred(v[i], p)) {
            std.mem.swap(T, &v[i], &v[store]);
            store += 1;
        }
    }
    std.mem.swap(T, &v[0], &v[store - 1]);
    return store - 1;
}

fn insertionSort(comptime T: type, v: []T, comptime less: fn (T, T) bool) void {
    for (1..v.len) |i| {
        const t = v[i];
        var j = i;
        while (j > 0 and less(t, v[j - 1])) : (j -= 1) v[j] = v[j - 1];
        v[j] = t;
    }
}

/// The first least element's index (`select.rs`' `min_index`).
fn minIndex(comptime T: type, v: []const T) usize {
    const less = Order(T).less;
    var m: usize = 0;
    for (v[1..], 1..) |e, i| {
        if (less(e, v[m])) m = i;
    }
    return m;
}

/// The first greatest element's index (`select.rs`' `max_index`).
fn maxIndex(comptime T: type, v: []const T) usize {
    const less = Order(T).less;
    var m: usize = 0;
    for (v[1..], 1..) |e, i| {
        if (less(v[m], e)) m = i;
    }
    return m;
}
