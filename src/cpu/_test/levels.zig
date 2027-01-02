//! The level table against Zig's models, so that the copies the build makes
//! and the levels a run detects name the same features.

const std = @import("std");
const rstd = @import("rstd");
const levels = rstd.cpu.levels;
const x86 = rstd.cpu.x86;

const Feature = std.Target.x86.Feature;
const all = std.Target.Cpu.Arch.x86_64.allFeaturesList();

/// The models' features that tune code and are not detected.
const tuning = [_]Feature{
    .false_deps_popcnt,             .fast_15bytenop,      .fast_scalar_fsqrt,      .fast_shld_rotate,
    .slow_unaligned_mem_32,         .allow_light_256_bit, .false_deps_lzcnt_tzcnt, .fast_variable_crosslane_shuffle,
    .fast_variable_perlane_shuffle, .fast_gather,         .fast_vector_fsqrt,      .prefer_256_bit,
};

fn modelFeatures(level: levels.X86) std.Target.Cpu.Feature.Set {
    var set = levels.model(level).features;
    set.populateDependencies(all);
    return set;
}

test "each level adds what its Zig model adds, tuning aside" {
    for ([_]levels.X86{ .v2, .v3, .v4 }) |level| {
        const below: levels.X86 = @fromBackingInt(@backingInt(level) - 1);
        const now = modelFeatures(level);
        const before = modelFeatures(below);
        for (levels.adds(level)) |f| {
            try std.testing.expect(std.Target.x86.featureSetHas(now, f));
            try std.testing.expect(!std.Target.x86.featureSetHas(before, f));
        }
        for (all, 0..) |info, i| {
            const index: std.Target.Cpu.Feature.Set.Index = @intCast(i);
            if (!now.isEnabled(index) or before.isEnabled(index)) continue;
            const f: Feature = @fromBackingInt(@intCast(i));
            if (std.mem.findScalar(Feature, levels.adds(level), f) != null) continue;
            if (std.mem.findScalar(Feature, &tuning, f) != null) continue;
            std.debug.print("{t}'s model adds {s}, which levels.zig neither detects nor calls tuning\n", .{ level, info.name });
            return error.TestUnexpectedResult;
        }
    }
}

test "a model's own level is the level" {
    for ([_]levels.X86{ .v1, .v2, .v3, .v4 }) |level| try std.testing.expectEqual(level, levels.ofFeatures(modelFeatures(level)));
}

test "every feature a level adds has its CPUID bit" {
    const ones: x86.Registers = .{ .leaf1_ecx = ~@as(u32, 0), .leaf7_ebx = ~@as(u32, 0), .ext1_ecx = ~@as(u32, 0) };
    for ([_]levels.X86{ .v2, .v3, .v4 }) |level| {
        for (levels.adds(level)) |f| try std.testing.expect(x86.has(ones, f));
    }
}

test "level names parse" {
    try std.testing.expectEqual(@as(?levels.X86, .v3), levels.parse(levels.X86, "v3"));
    try std.testing.expectEqual(@as(?levels.X86, null), levels.parse(levels.X86, "V3"));
    try std.testing.expectEqual(@as(?levels.X86, null), levels.parse(levels.X86, "avx2"));
    try std.testing.expectEqual(@as(?levels.One, .baseline), levels.parse(levels.One, "baseline"));
}
