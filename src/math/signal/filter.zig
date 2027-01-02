//! IIR filtering by second-order sections, allocating (#1196): SciPy's
//! `sosfilt` over `kernels.dsp.biquad`.

const std = @import("std");
const rstd = @import("rstd");
const dsp = rstd.math.kernels.dsp;

const Allocator = std.mem.Allocator;

pub const BiquadSection = dsp.BiquadSection;
pub const FilterError = Allocator.Error || error{LengthMismatch};

/// `filterWith`'s options; the default is `filter`'s.
pub fn FilterOptions(comptime T: type) type {
    return struct {
        /// Two values per section, SciPy's `zi`: read as the start, left
        /// holding the end (`zf`), so a stream goes on in pieces; null
        /// starts from rest.
        state: ?[]T = null,
    };
}

/// `x` through the cascade `sections` from rest, a new slice the caller
/// owns (SciPy's `sosfilt(sos, x)`).
pub fn filter(allocator: Allocator, comptime T: type, sections: []const BiquadSection(T), x: []const T) FilterError![]T {
    return filterWith(allocator, T, sections, x, .{});
}

/// `filter`, starting from and updating `options.state`.
pub fn filterWith(allocator: Allocator, comptime T: type, sections: []const BiquadSection(T), x: []const T, options: FilterOptions(T)) FilterError![]T {
    if (options.state) |s| if (s.len != 2 * sections.len) return error.LengthMismatch;
    const y = try allocator.alloc(T, x.len);
    errdefer allocator.free(y);
    const state = options.state orelse blk: {
        const z = try allocator.alloc(T, 2 * sections.len);
        @memset(z, 0);
        break :blk z;
    };
    defer if (options.state == null) allocator.free(state);
    // the lengths are checked above
    dsp.biquad(T, sections, state, x, y) catch unreachable;
    return y;
}
