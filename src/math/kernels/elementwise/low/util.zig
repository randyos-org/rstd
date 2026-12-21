//! What the `.low` forms share: where they run, the fused multiply-add, and
//! the function value `map.each` takes.

const fma = @import("../../blas/fma.zig");
const shared = @import("../../blas/vector/util.zig");
const map = @import("../map.zig");

/// Whether `T` takes the vector polynomials: `f32` or `f64` in `@Vector`
/// blocks where an instruction fuses multiply-adds (not x86_64's baseline);
/// elsewhere the `.high` path.
pub fn available(comptime T: type) bool {
    return (T == f32 or T == f64) and map.vectorized(T) and fma.fusible(T);
}

/// `a*b + c`, rounded once.
pub inline fn madd(a: anytype, b: @TypeOf(a), c: @TypeOf(a)) @TypeOf(a) {
    return fma.fusedMadd(@TypeOf(a), a, b, c);
}

/// `c` in every lane of `V`.
pub inline fn splat(comptime V: type, c: anytype) V {
    return @splat(c);
}

/// Whether any lane of `m` is set.
pub inline fn any(m: anytype) bool {
    return @reduce(.Or, m);
}

/// `f(L, T, v)`, a lane-wise vector function, as `map.each`'s function
/// value: whole vectors in `@Vector` blocks, a lone element (a tail, a
/// strided view) in a splat vector, so its bits are the same wherever it
/// falls.
pub fn Unary(comptime T: type, comptime f: anytype) type {
    return struct {
        pub fn vector(_: @This(), comptime L: comptime_int, v: @Vector(L, T)) @Vector(L, T) {
            return f(L, T, v);
        }

        pub fn one(_: @This(), x: T) T {
            const L = shared.lanes(T);
            return f(L, T, splat(@Vector(L, T), x))[0];
        }
    };
}
