//! `rstd.math.kernels.fft` (`../../design.md`, #611): PocketFFT's algorithms
//! in Zig, pffft's SIMD (`pffft/`, f32 and f64 at its sizes): `Plan` and `RealPlan`
//! (`plan.zig`, `real_plan.zig`), their comptime forms (`static_plan.zig`),
//! transforms along the axes of N-d views (`axes.zig`) and over a whole
//! array (`multidim.zig`),
//! `TrigTransformPlan` and `ModifiedCosineTransform` (`trig_plan.zig`,
//! `mdct.zig`), and the spectrum helpers (`spectrum.zig`). A plan depends
//! only on `n`, the element type and the core; immutable, it serves every
//! thread. A plan's transforms allocate nothing; the axes' plan and
//! allocate their scratch.

const complex_plan = @import("plan.zig");
const real_plan = @import("real_plan.zig");
const vdsp = @import("vdsp.zig");
const trig_plan = @import("trig_plan.zig");
const mdct = @import("mdct.zig");
const static_plan = @import("static_plan.zig");
const axes = @import("axes.zig");
const spectrum = @import("spectrum.zig");
const multidim = @import("multidim.zig");

/// `forward` is `exp(-2πi jk/n)`, as NumPy and FFTW.
pub const Direction = enum { forward, backward };

/// Which direction divides by `n`; `ortho` divides both by `√n`.
pub const Normalization = enum { backward, ortho, forward };

/// A batch of transforms in a slice: transform `k`'s element `i` is at
/// `k * distance + i * stride`. `distance` null is `len * stride`, `len`
/// being that slice's elements per transform (`n`, or `n / 2 + 1` for a half
/// spectrum). Transforms must not overlap.
pub const BatchLayout = struct { count: usize = 1, stride: usize = 1, distance: ?usize = null };

/// An out-of-place batch: both sides' counts must match.
pub const BatchLayouts = struct { in: BatchLayout = .{}, out: BatchLayout = .{} };

pub const InitError = error{ OutOfMemory, ZeroLength, NotImplemented };
pub const TransformError = error{ SliceTooShort, Canceled, NotImplemented };
pub const TransformIntoError = TransformError || error{CountMismatch};

/// One transform at a time, no `io`: audio frames.
pub const FrameError = error{ SliceTooShort, NotImplemented };

/// `RealPlan`'s unordered forms, pffft's: f32 and f64 only
/// (`UnsupportedType`), at pffft's real sizes, `n = 32 2^a 3^b 5^c` up to
/// `2^26` (`UnsupportedSize`).
pub const UnorderedError = error{ SliceTooShort, UnsupportedSize, UnsupportedType };

/// Complex, any `n`: PocketFFT's mixed radix (2, 3, 4, 5, 7, 8, 11 and a
/// generic pass), Bluestein's for large prime factors; f32 and f64 at
/// pffft's sizes, `16 2^a 3^b 5^c`, pffft's SIMD; a large `n` with a prime
/// factor past 11 a four-step split through `io` (`plan.zig`, `split.zig`).
pub const Plan = complex_plan.Plan;

/// Real input: `n` reals to the `n / 2 + 1` values of the half spectrum
/// (NumPy's `rfft`), and back: PocketFFT's `rfftp`, or Bluestein's; f32 and
/// f64 at pffft's sizes, `32 2^a 3^b 5^c`, pffft's SIMD, with its unordered forms
/// for fast convolution (`real_plan.zig`).
pub const RealPlan = real_plan.RealPlan;

/// Whether plans made from now on hand vDSP's lengths to Apple's vDSP (macOS,
/// `f32` and `f64`, where it ran faster; on by default); true if they will.
/// A plan keeps what it was made with (`vdsp.zig`).
pub const useAccelerate = vdsp.useAccelerate;

/// Whether plans made from now on take vDSP at all its lengths, faster or not
/// (off by default): for comparing them (`vdsp.zig`).
pub const useAccelerateEverywhere = vdsp.useAccelerateEverywhere;

/// `Plan` for a comptime `n`: built at comptime, no allocator, the same calls
/// on a value `.{}`; the mixed radix passes unroll. Never vDSP or the split,
/// so its bits are `Plan`'s wherever `Plan` takes neither (`static_plan.zig`).
pub const StaticPlan = static_plan.StaticPlan;

/// `RealPlan` for a comptime `n`, as `StaticPlan`, the unordered forms too.
pub const StaticRealPlan = static_plan.StaticRealPlan;

/// `transformAxes`'s errors.
pub const AxesError = axes.AxesError;

/// `realForwardAxes`'s errors.
pub const RealAxesError = axes.RealAxesError;

/// The DFT along several axes of an N-d view in place, a `Plan` per axis
/// (NumPy's `fftn`; `axes.zig`).
pub const transformAxes = axes.transformAxes;

/// The real DFT along the last of several axes of an N-d view, then the
/// complex along the others (NumPy's `rfftn`; `axes.zig`).
pub const realForwardAxes = axes.realForwardAxes;

/// The complex DFT over every axis of a column-major array, planned once:
/// a `Plan` per axis, no allocation past `init` (NumPy's `fftn` over all
/// axes; `multidim.zig`).
pub const MultiDimPlan = multidim.MultiDimPlan;

/// DCT and DST types 1 to 4, as SciPy's `dct` and `dst`: `.backward` leaves
/// the forward unscaled, `.ortho` makes the matrix orthogonal. A type 2's
/// inverse is the type 3, and the reverse.
pub const TrigTransformKind = trig_plan.Kind;

/// `TrigTransformPlan.init`'s errors.
pub const TrigInitError = trig_plan.InitError;

/// The DCT and DST, PocketFFT's, on `RealPlan` (`trig_plan.zig`).
pub const TrigTransformPlan = trig_plan.TrigTransformPlan;

/// `ModifiedCosineTransform.init`'s errors.
pub const MdctInitError = mdct.InitError;

/// The MDCT (audio codecs) on a DCT-IV: `2 n` samples to `n` coefficients
/// and back, `n` even. The caller windows; with a Princen-Bradley window
/// (sine, KBD), windowed overlap-add at hop `n` gives back the input (TDAC;
/// `mdct.zig`).
pub const ModifiedCosineTransform = mdct.ModifiedCosineTransform;

/// `binFrequencies` and `realBinFrequencies`'s errors.
pub const LengthError = spectrum.LengthError;

/// The frequencies of a transform's bins (NumPy's `fftfreq`; `spectrum.zig`).
pub const binFrequencies = spectrum.binFrequencies;

/// The frequencies of a real transform's bins (NumPy's `rfftfreq`).
pub const realBinFrequencies = spectrum.realBinFrequencies;

/// The zero frequency moved to the middle (NumPy's `fftshift`).
pub const centerZeroFrequency = spectrum.centerZeroFrequency;

/// The zero frequency moved back to the start (NumPy's `ifftshift`).
pub const uncenterZeroFrequency = spectrum.uncenterZeroFrequency;

test {
    _ = @import("util.zig");
    _ = @import("pffft/__root__.zig");
    _ = @import("_test/pffft.zig");
    _ = @import("_test/pffft_threads.zig");
    _ = @import("_test/cfftp_threads.zig");
    _ = @import("_test/plan.zig");
    _ = @import("_test/static.zig");
    _ = @import("_test/axes.zig");
    _ = @import("_test/trig.zig");
    _ = @import("_test/vdsp.zig");
    _ = @import("_test/split.zig");
    _ = @import("_test/spectrum.zig");
    _ = @import("_test/multidim.zig");
}
