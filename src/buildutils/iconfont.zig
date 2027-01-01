//! `addIconFont`: a build step that makes a project's icon fonts from its
//! list (rstd N325), running `tools/iconfont.zig` built for the host. The
//! step reruns when the list or any file it read changes.

const rstdbuild = @import("__root__.zig");
const Build = rstdbuild.Build;
const LazyPath = rstdbuild.LazyPath;
const Optimize = rstdbuild.Optimize;
const addRstd = rstdbuild.addRstd;

pub const IconFontOptions = struct {
    /// The ZON list (`rgl.font.iconfont.List`).
    list: LazyPath,
    /// The folder its sets' files are under, as a fonts package's root.
    sources: LazyPath,
    optimize: Optimize = .debug,
};

/// The fonts made, in one generated folder.
pub const IconFont = struct {
    dir: LazyPath,

    /// The font the list names by `file`.
    pub fn font(self: IconFont, b: *Build, file: []const u8) LazyPath {
        return self.dir.path(b, b.fmt("{s}.ttf", .{file}));
    }

    /// Its license list.
    pub fn license(self: IconFont, b: *Build, file: []const u8) LazyPath {
        return self.dir.path(b, b.fmt("{s}.license.txt", .{file}));
    }
};

pub fn addIconFont(b: *Build, options: IconFontOptions) !IconFont {
    const target = b.graph.host;
    // the tool reads fonts and writes one; it never touches BLAS
    const rstd = try addRstd(b, target, null, false, .{ .blas_cores = .none });
    const mod = b.createModule(.{
        // zwanzig-disable-next-line optional-unwrap -- addRstd from a dependent build always has the dependency
        .root_source_file = rstd.dep.?.path("tools/iconfont.zig"),
        .target = target,
        .optimize = options.optimize,
    });
    rstd.addImportToModule(mod);
    const exe = b.addExecutable(.{ .name = "iconfont", .root_module = mod });
    const run = b.addRunArtifact(exe);
    run.addFileArg(options.list);
    run.addDirectoryArg(options.sources);
    const dir = run.addOutputDirectoryArg("iconfont");
    _ = run.addDepFileOutputArg("iconfont.d");
    return .{ .dir = dir };
}
