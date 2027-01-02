//! Random numbers (MKL's VS RNG, #1154): `RandomStream` over Zig's
//! `std.Random.Xoshiro256` (MIT), and `uniform` and `normal` samples into a
//! strided vector. A call cuts `y` into chunks by its length alone; chunk
//! `i` draws from the stream jumped `i` times (2^128 draws apart), so the
//! bits depend on the seed and the lengths only, not on the worker count or
//! the core.

const std = @import("std");
const rstd = @import("rstd");
const threading = @import("../blas/threading/__root__.zig");
const strided = rstd.math.kernels.blas.strided;

const Io = std.Io;
const Xoshiro256 = std.Random.Xoshiro256;
const Strided = strided.Strided;

/// One stream of random numbers: Xoshiro256** seeded through SplitMix64
/// (`std.Random.Xoshiro256.init`).
pub const RandomStream = struct {
    state: Xoshiro256,

    pub fn init(seed: u64) RandomStream {
        return .{ .state = .init(seed) };
    }

    /// Skips `chunks` chunks' streams, a jump of 2^128 draws each.
    pub fn jump(self: *RandomStream, chunks: u64) void {
        var k: u64 = 0;
        while (k < chunks) : (k += 1) self.state.jump();
    }

    /// The stream as a `std.Random`, for single draws.
    pub fn random(self: *RandomStream) std.Random {
        return self.state.random();
    }
};

/// Elements a chunk takes at least, so a short call is one chunk.
pub const chunk_min = 1 << 14;

/// Samples uniform on `[lo, hi)`, `lo + (hi − lo) · u` for `u` from
/// `std.Random.float` (NumPy's `Generator.uniform`); `hi` itself can come
/// out of the rounding, as in NumPy. `rng` moves past the call's chunks.
pub fn uniform(io: Io, comptime T: type, rng: *RandomStream, lo: T, hi: T, y: Strided(T)) Io.Cancelable!void {
    try fill(io, T, rng, Uniform(T){ .lo = lo, .span = hi - lo }, y);
}

/// Samples normal with mean `mean` and standard deviation `sd`,
/// `mean + sd · z` for `z` from `std.Random.floatNorm` (Marsaglia and Tsang's
/// ziggurat). `rng` moves past the call's chunks.
pub fn normal(io: Io, comptime T: type, rng: *RandomStream, mean: T, sd: T, y: Strided(T)) Io.Cancelable!void {
    try fill(io, T, rng, Normal(T){ .mean = mean, .sd = sd }, y);
}

fn Uniform(comptime T: type) type {
    return struct {
        lo: T,
        span: T,

        fn draw(d: @This(), r: std.Random) T {
            return d.lo + d.span * r.float(T);
        }
    };
}

fn Normal(comptime T: type) type {
    return struct {
        mean: T,
        sd: T,

        fn draw(d: @This(), r: std.Random) T {
            return d.mean + d.sd * r.floatNorm(T);
        }
    };
}

/// `y`'s chunks for `n` elements, as `fill` cuts them.
pub fn chunksOf(n: usize) threading.Chunks {
    return .init(n, (n + chunk_min - 1) / chunk_min, .even, 1);
}

fn fill(io: Io, comptime T: type, rng: *RandomStream, dist: anytype, y: Strided(T)) Io.Cancelable!void {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.stats: random " ++ @typeName(T) ++ " is not f32 or f64");
    const n = y.n;
    if (n == 0) return;
    const chunks = chunksOf(n);
    var states: [threading.chunks_max]Xoshiro256 = undefined;
    states[0] = rng.state;
    for (1..chunks.count) |i| {
        states[i] = states[i - 1];
        states[i].jump();
    }
    rng.state = states[chunks.count - 1];
    rng.state.jump();
    const workers = threading.plan(.dot, T, n, n, .even, 1).workers;
    const p: threading.Plan = .{ .chunks = chunks, .workers = @min(workers, @as(u32, @intCast(chunks.count))) };
    const Ctx = struct {
        y: Strided(T),
        dist: @TypeOf(dist),
        states: *const [threading.chunks_max]Xoshiro256,

        fn run(c: @This(), ch: threading.Chunk) void {
            var s = c.states[ch.index];
            const r = s.random();
            for (ch.start..ch.end) |i| c.y.data[c.y.index(i)] = c.dist.draw(r);
        }
    };
    try threading.forEach(io, &p, Ctx{ .y = y, .dist = dist, .states = &states }, Ctx.run);
}
