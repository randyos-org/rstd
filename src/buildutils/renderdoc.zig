const sysinfo = @import("builtin");
const rstdbuild = @import("__root__.zig");
const Build = rstdbuild.Build;
const ResolvedTarget = rstdbuild.ResolvedTarget;
const Optimize = rstdbuild.Optimize;
const DepModule = rstdbuild.DepModule;

/// Whether to translate with the translate-c package, whose pin needs 0.18;
/// 0.17 keeps the built-in step, deprecated there (issue #147).
const package = sysinfo.zig_version.minor >= 18;

/// RenderDoc's in-app API header translated to a module, or null while its
/// lazy dependencies (renderdoc, translate_c) are still being fetched; the
/// build reruns once they are. `b` and `build_zig` must be rstd's own
/// builder and build.zig, since those dependencies are rstd's.
pub fn addRenderDoc(b: *Build, comptime build_zig: type, target: ResolvedTarget, optimize: Optimize) ?DepModule {
    // Ask for everything before bailing, so one fetch round gets it all.
    const renderdoc_dep = b.dependencyLazy("renderdoc", .{}) catch return null;
    const header = renderdoc_dep.path("renderdoc/api/app/renderdoc_app.h");
    if (package) {
        const translate_c_dep = b.lazyDependency("translate_c", .{});
        const translate_c = b.lazyImport(build_zig, "translate_c") orelse return null;
        const tc: translate_c.Translator = .init(translate_c_dep orelse return null, .{
            .c_source_file = header,
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        defineBool(tc);
        return .{ .mod = tc.mod, .name = "renderdoc" };
    } else {
        const tc = b.addTranslateC(.{
            .root_source_file = header,
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        defineBool(tc);
        return .{ .mod = tc.createModule(), .name = "renderdoc" };
    }
}

/// renderdoc_app.h assumes `bool` is already defined
/// (true under C++, but not plain C); supply what stdbool.h would.
fn defineBool(tc: anytype) void {
    tc.defineCMacro("bool", "_Bool");
    tc.defineCMacro("true", "1");
    tc.defineCMacro("false", "0");
}
