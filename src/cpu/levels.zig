//! The processor levels a program's copies are built for and a run detects:
//! x86-64's levels as the System V x86-64 psABI defines them
//! ("Micro-architecture levels") and Zig's models `x86_64`, `x86_64_v2`,
//! `x86_64_v3` and `x86_64_v4` name them. Shared by the run (`rstd.cpu`) and
//! the build (`rstdbuild.cpu`), so both name the same features.

const std = @import("std");

const Feature = std.Target.x86.Feature;

/// x86-64's levels, lowest first.
pub const X86 = enum(u8) { v1, v2, v3, v4 };

/// The one level of an architecture with no ladder yet (N524).
pub const One = enum(u8) { baseline };

/// The levels of `arch`.
pub fn Of(comptime arch: std.Target.Cpu.Arch) type {
    return if (arch == .x86_64) X86 else One;
}

/// The instruction-set features `level` adds to the level below, by Zig's
/// names. v1's are every x86-64 processor's.
pub fn adds(level: X86) []const Feature {
    return switch (level) {
        .v1 => &.{},
        .v2 => &.{ .cx16, .sahf, .popcnt, .sse3, .sse4_1, .sse4_2, .crc32, .ssse3 },
        .v3 => &.{ .avx, .avx2, .bmi, .bmi2, .f16c, .fma, .lzcnt, .movbe, .xsave },
        .v4 => &.{ .avx512f, .avx512bw, .avx512cd, .avx512dq, .avx512vl },
    };
}

/// Zig's model of `level`, which a copy for it is built for.
pub fn model(level: X86) *const std.Target.Cpu.Model {
    return switch (level) {
        .v1 => &std.Target.x86.cpu.x86_64,
        .v2 => &std.Target.x86.cpu.x86_64_v2,
        .v3 => &std.Target.x86.cpu.x86_64_v3,
        .v4 => &std.Target.x86.cpu.x86_64_v4,
    };
}

/// The highest level whose features, and those of every level below, are all
/// in `features`: the level of a target's CPU.
pub fn ofFeatures(features: std.Target.Cpu.Feature.Set) X86 {
    var best: X86 = .v1;
    for ([_]X86{ .v2, .v3, .v4 }) |level| {
        for (adds(level)) |f| {
            if (!std.Target.x86.featureSetHas(features, f)) return best;
        }
        best = level;
    }
    return best;
}

/// The level of `cpu`, for any architecture's levels.
pub fn ofCpu(comptime Level: type, cpu: std.Target.Cpu) Level {
    return if (comptime Level == X86) ofFeatures(cpu.features) else .baseline;
}

/// The level `name` names (`v3`), as `RSTD_CPU_LEVEL` takes it; null for a
/// name that is no level.
pub fn parse(comptime Level: type, name: []const u8) ?Level {
    return std.meta.stringToEnum(Level, name);
}
