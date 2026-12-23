//! The module `rstd_unicode`, `rstd.vt`'s table of character widths
//! (`src/vt/unicode/width.zig`), made at build time by `tools/ucdwidth.zig`
//! from Unicode's character data, `build.zig.zon`'s lazy `ucd`. It is
//! fetched only with `-Dunicode-data`, on by default for rstd's own builds
//! and asked for by a dependent that uses `rstd.vt`; without it the module
//! is `src/vt/unicode/missing.zig`, and `rstd.vt` does not compile.

const std = @import("std");
const rstdbuild = @import("../src/buildutils/__root__.zig");
const Build = rstdbuild.Build;
const Module = rstdbuild.Module;

/// `-Dunicode-data`, which `build` reads before any module is made.
pub var enabled = false;

var made: ?*Module = null;

/// The module for `b`, made once.
pub fn module(b: *Build) *Module {
    if (made) |m| if (m.owner == b) return m;
    const m = (if (enabled) table(b) else null) orelse b.createModule(.{ .root_source_file = b.path("src/vt/unicode/missing.zig") });
    made = m;
    return m;
}

/// The generated table; null until `ucd` is fetched, when the build reruns.
fn table(b: *Build) ?*Module {
    const ucd = b.lazyDependency("ucd", .{}) orelse return null;
    const tool_mod = b.createModule(.{ .root_source_file = b.path("tools/ucdwidth.zig"), .target = b.graph.host, .optimize = .safe });
    tool_mod.addImport("vt_class", b.createModule(.{ .root_source_file = b.path("src/vt/unicode/class.zig") }));
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "ucdwidth", .root_module = tool_mod }));
    run.addFileArg(ucd.path("ucd.nounihan.grouped.xml"));
    return b.createModule(.{ .root_source_file = run.addOutputFileArg2("unicode_width.zig", .{}) });
}
