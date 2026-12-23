//! Microsoft's own newer console host for `rstd.pty`: `conpty.dll` and
//! `OpenConsole.exe` of the NuGet package `Microsoft.Windows.Console.ConPTY`
//! (MIT, built from github.com/microsoft/terminal, signed by Microsoft),
//! which honor the width flags Windows' own host drops
//! (chasingdaylight/riptide#522). They are fetched when a step wants them,
//! by `fetch.zig`, as Zig's own fetch refuses a `.nupkg`.
//!
//! A program that uses `rstd.pty` ships them in a folder `conpty` beside it:
//! `install(b, dep.builder, target)`. Without them it runs on Windows' host.

const std = @import("std");
const rstdbuild = @import("../../src/buildutils/__root__.zig");
const Build = rstdbuild.Build;
const LazyPath = rstdbuild.LazyPath;
const ResolvedTarget = rstdbuild.ResolvedTarget;

/// Taken from Microsoft's release on GitHub, not nuget.org, whose newest
/// (1.25.261218001) stops on a processor without AVX (microsoft/terminal#21082)
/// and has no successor there yet. To update: a stable release's package and
/// its SHA-256, and `license.txt` and `notice.txt` (`LICENSE` and `NOTICE.md`)
/// at the release's tag.
pub const version = "1.25.261221001";
const release = "v1.25.3551.0";
const sha256 = "96fed34fb8bc8b48eca8b092ca5a11ea39235938ad92827490a108877dcff237";
const url = "https://github.com/microsoft/terminal/releases/download/" ++ release ++ "/Microsoft.Windows.Console.ConPTY." ++ version ++ ".nupkg";

/// The folder's name beside the program, where `rstd.pty` looks.
pub const folder_name = "conpty";

/// The folder to ship for `target`: the two files with Microsoft's license
/// and notices; null where the package has none. `b` is rstd's builder
/// (`dep.builder` in a dependent).
pub fn folder(b: *Build, target: ResolvedTarget) ?LazyPath {
    if (target.result.os.tag != .windows) return null;
    const arch = switch (target.result.cpu.arch) {
        .x86_64 => "x64",
        .aarch64 => "arm64",
        .x86 => "x86",
        else => return null,
    };
    const fetch = b.addExecutable(.{ .name = "fetch-conpty", .root_module = b.createModule(.{
        .root_source_file = b.path("build/conpty/fetch.zig"),
        .target = b.graph.host,
        .optimize = .debug,
    }) });
    const run = b.addRunArtifact(fetch);
    run.addArgs(&.{ url, sha256 });
    const package = run.addOutputDirectoryArg2("package", .{});
    const files = b.addWriteFiles();
    _ = files.addCopyFile(package.path(b, b.fmt("runtimes/win-{s}/native/conpty.dll", .{arch})), "conpty.dll");
    _ = files.addCopyFile(package.path(b, b.fmt("build/native/runtimes/{s}/OpenConsole.exe", .{arch})), "OpenConsole.exe");
    _ = files.addCopyFile(b.path("build/conpty/license.txt"), "license.txt");
    _ = files.addCopyFile(b.path("build/conpty/notice.txt"), "notice.txt");
    return files.getDirectory();
}

/// Installs `folder` beside the programs of `b`; `rstd` is rstd's builder.
pub fn install(b: *Build, rstd: *Build, target: ResolvedTarget) void {
    const source = folder(rstd, target) orelse return;
    b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = source, .install_dir = .bin, .install_subdir = folder_name }).step);
}
