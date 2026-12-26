//! The maker's sorts: the merge of presorted runs that orders line table
//! records, and sorting a slot of a baking map with its duplicates removed.
//! Ported from the RAD Debugger's `lib_rdi_make/rdi_make.c`
//! (`rdim_sort_key_array` and the `*_sorted_from_unsorted` functions) at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");

/// `RDIM_SortKey`: `val` is zero for the reference's null value.
pub const SortKey = struct {
    key: u64 = 0,
    val: u64 = 0,
};

/// `rdim_sort_key_array`: sorts `keys` by merging the runs already in
/// order, which line info and address maps mostly are. Where two runs
/// hold equal keys, the later run's comes first unless the earlier one's
/// `val` is zero and the later one's is not, as in the reference. `swap`
/// holds as many keys and `bounds` one more; the result is `keys` or
/// `swap`.
pub fn sortKeyArray(keys: []SortKey, swap: []SortKey, bounds: []u64) []SortKey {
    const count = keys.len;
    if (count <= 1) return keys;

    // The runs, as boundaries: run i is [bounds[i], bounds[i + 1]).
    var range_count: usize = 0;
    bounds[0] = 0;
    var pos: usize = 0;
    while (pos < count) {
        var opl = pos + 1;
        while (opl < count and keys[opl - 1].key <= keys[opl].key) opl += 1;
        range_count += 1;
        bounds[range_count] = opl;
        pos = opl;
    }
    if (range_count == 1) return keys;

    var src = keys;
    var dst = swap[0..count];
    while (range_count > 1) {
        var i: usize = 0;
        var out: usize = 0;
        while (i < range_count) {
            const first: usize = @intCast(bounds[i]);
            if (i + 1 == range_count) {
                const opl: usize = @intCast(bounds[i + 1]);
                @memcpy(dst[first..opl], src[first..opl]);
                bounds[out + 1] = opl;
                out += 1;
                break;
            }
            const mid: usize = @intCast(bounds[i + 1]);
            const opl: usize = @intCast(bounds[i + 2]);
            merge(src, dst, first, mid, opl);
            bounds[out + 1] = opl;
            out += 1;
            i += 2;
        }
        range_count = out;
        const temp = src;
        src = dst;
        dst = temp;
    }
    return src;
}

fn merge(src: []const SortKey, dst: []SortKey, first: usize, mid: usize, opl: usize) void {
    var jd = first;
    var j1 = first;
    var j2 = mid;
    while (true) {
        const a = src[j1];
        const b = src[j2];
        if (a.key < b.key or (a.key == b.key and a.val == 0 and b.val != 0)) {
            dst[jd] = a;
            j1 += 1;
            jd += 1;
            if (j1 >= mid) break;
        } else {
            dst[jd] = b;
            j2 += 1;
            jd += 1;
            if (j2 >= opl) break;
        }
    }
    if (j1 < mid) {
        @memcpy(dst[jd..][0 .. mid - j1], src[j1..mid]);
    } else {
        @memcpy(dst[jd..][0 .. opl - j2], src[j2..opl]);
    }
}

/// Sorts `items` and drops each element equal to the one kept before it,
/// as the reference's `*_sorted_from_unsorted` functions do; returns the
/// count kept, at the front of `items`.
pub fn sortUnique(
    comptime T: type,
    items: []T,
    comptime lessThan: fn (void, T, T) bool,
    comptime eql: fn (T, T) bool,
) usize {
    if (items.len == 0) return 0;
    std.mem.sort(T, items, {}, lessThan);
    var kept: usize = 1;
    for (items[1..]) |item| {
        if (eql(items[kept - 1], item)) continue;
        items[kept] = item;
        kept += 1;
    }
    return kept;
}
