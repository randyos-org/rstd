//! The correctly rounded sum of `f64` values:
//! Shewchuk's non-overlapping partials ("Adaptive Precision Floating-Point
//! Arithmetic and Fast Robust Geometric Predicates", 1997), with a last
//! correction that rounds the partials half to even.

const std = @import("std");

/// A running exact sum; `add` each value, then `result`.
pub const Fsum = struct {
    // non-overlapping partials span at most 2098 bits, 53 or more apart
    partials: [48]f64 = undefined,
    n: usize = 0,
    special: f64 = 0,
    has_special: bool = false,

    pub fn add(self: *Fsum, value: f64) void {
        if (!std.math.isFinite(value)) {
            // inf, -inf, and nan sum as plain floats
            self.special += value;
            self.has_special = true;
            return;
        }
        var x = value;
        var i: usize = 0;
        for (self.partials[0..self.n]) |partial| {
            var y = partial;
            if (@abs(x) < @abs(y)) std.mem.swap(f64, &x, &y);
            const hi = x + y;
            const lo = y - (hi - x);
            if (lo != 0) {
                self.partials[i] = lo;
                i += 1;
            }
            x = hi;
        }
        self.partials[i] = x;
        self.n = i + 1;
    }

    pub fn result(self: *const Fsum) f64 {
        if (self.has_special) return self.special;
        var n = self.n;
        if (n == 0) return 0;
        n -= 1;
        var hi = self.partials[n];
        var lo: f64 = 0;
        while (n > 0) {
            const x = hi;
            n -= 1;
            const y = self.partials[n];
            hi = x + y;
            const yr = hi - x;
            lo = y - yr;
            if (lo != 0) break;
        }
        // half-way cases: the next partial down says which way to round
        if (n > 0 and ((lo < 0 and self.partials[n - 1] < 0) or (lo > 0 and self.partials[n - 1] > 0))) {
            const y = lo * 2;
            const x = hi + y;
            const yr = x - hi;
            if (y == yr) hi = x;
        }
        return hi;
    }
};

/// The correctly rounded sum of `values`.
pub fn fsum(values: []const f64) f64 {
    var s: Fsum = .{};
    for (values) |x| s.add(x);
    return s.result();
}

test {
    _ = @import("_test/fsum.zig");
}
