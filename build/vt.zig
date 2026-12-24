//! The module `rstd_ghostty` that `rstd.vt` calls: libghostty-vt's C
//! interface (`include/ghostty/vt.h`) translated, with its static library
//! linked, built from the release's source tarball (`build.zig.zon`'s lazy
//! `libghostty_vt`) for the target by this Zig. It is fetched only with
//! `-Dvt`, on by default for rstd's own builds and asked for by a dependent
//! that uses `rstd.vt`; without it, or for a target libghostty-vt does not
//! build for, the module is `src/vt/c/missing.zig` and `rstd.vt` does not
//! compile.

const std = @import("std");
const rstdbuild = @import("../src/buildutils/__root__.zig");
const Build = rstdbuild.Build;
const Module = rstdbuild.Module;
const ResolvedTarget = rstdbuild.ResolvedTarget;
const Optimize = rstdbuild.Optimize;

/// `-Dvt`, which `build` reads before any module is made.
pub var enabled = false;

/// The module for `target`: the translated interface with the library
/// linked if `wanted`, or the stand-in that says how to get it.
pub fn module(b: *Build, target: ResolvedTarget, optimize: Optimize, wanted: bool) *Module {
    if (wanted and supported(target)) {
        if (library(b, target, optimize)) |m| return m;
    }
    return b.createModule(.{ .root_source_file = b.path("src/vt/c/missing.zig") });
}

/// The systems libghostty-vt's build serves (`PACKAGING-LIBGHOSTTY.md`,
/// "Platform Support"), on 64-bit cores.
fn supported(target: ResolvedTarget) bool {
    const t = target.result;
    const os = switch (t.os.tag) {
        .windows, .linux, .macos => true,
        else => false,
    };
    return os and switch (t.cpu.arch) {
        .x86_64, .aarch64 => true,
        else => false,
    };
}

/// A debug build's library is optimized with its safety checks: Ghostty's own
/// debug mode checks its pages after each change, which took 5 MB of output
/// from 5 seconds to over two minutes (riptide#664).
fn libraryOptimize(optimize: Optimize) Optimize {
    return if (optimize == .debug) .safe else optimize;
}

/// Null until `libghostty_vt` is fetched, when the build reruns.
fn library(b: *Build, target: ResolvedTarget, optimize: Optimize) ?*Module {
    // Ghostty's build takes a Windows target without an ABI as MSVC's, for
    // which its C++ does not compile; give it the one this build resolved.
    var query = target.query;
    if (query.abi == null) query.abi = target.result.abi;
    const dep = b.lazyDependency("libghostty_vt", .{
        .target = b.resolveTargetQuery(query),
        .optimize = libraryOptimize(optimize),
    }) orelse return null;
    const tc = b.addTranslateC(.{
        .root_source_file = dep.path("include/ghostty/vt.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    tc.addIncludePath(dep.path("include"));
    tc.defineCMacro("GHOSTTY_STATIC", "1");
    const m = tc.createModule();
    m.linkLibrary(dep.artifact("ghostty-vt-static"));
    return m;
}
