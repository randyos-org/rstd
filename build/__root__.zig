pub const zon = @import("../build.zig.zon");

const std = @import("std");
const sysinfo = @import("builtin");
const rstdbuild = @import("../src/buildutils/__root__.zig");
const build_root = @import("../build.zig");
const blaskern = @import("blaskern.zig");
const qemutest = @import("qemu/__root__.zig");
const wasmtest = @import("wasmtest.zig");
const sshtest = @import("sshtest.zig");
const testfonts = @import("testfonts.zig");
const vtbuild = @import("vt.zig");
/// Microsoft's newer console host, which a dependent that uses `rstd.pty`
/// installs beside its program: `conpty.install(b, dep.builder, target)`.
pub const conpty = @import("conpty/__root__.zig");
/// The debug-format tests' programs, for dependents' tests too:
/// `testbins.module(dep.builder)`.
pub const testbins = @import("testbins.zig");
const hintrefs = @import("hintrefs.zig");
const bench = @import("bench.zig");
const shader_probe = @import("../src/rgl/shaders/probe.zig");
const Build = rstdbuild.Build;
const Module = rstdbuild.Module;
const Compile = rstdbuild.CompileStep;
const ResolvedTarget = rstdbuild.ResolvedTarget;
const Optimize = rstdbuild.Optimize;

/// rstd's module for `target`: its options, BLAS kernels and platform imports.
/// `name` registers it for consumers; null keeps it private to this build (a
/// second target, as `qemu/__root__.zig`'s Linux rigs use).
/// What `addRstdModule` builds in beyond the library itself.
pub const ModuleOptions = struct {
    vulkan: bool = false,
    /// libghostty-vt for `rstd.vt` (`vt.zig`), where `-Dvt` is on.
    vt: bool = false,
    /// RenderDoc's in-app API for `rgl.renderdoc`; desktop targets only.
    renderdoc: bool = false,
};

pub fn addRstdModule(
    b: *Build,
    name: ?[]const u8,
    target: ResolvedTarget,
    optimize: Optimize,
    blas_cores: rstdbuild.BlasCores,
    opts: ModuleOptions,
) !*Module {
    const root = b.path("src/__root__.zig");
    const mod = if (name) |n|
        b.addModule(n, .{ .root_source_file = root })
    else
        b.createModule(.{ .root_source_file = root, .target = target, .optimize = optimize });
    const has_renderdoc = opts.renderdoc and switch (target.result.os.tag) {
        .windows, .linux, .macos => true,
        else => false,
    };
    const options = try rstdbuild.addBuildOptionsModule(b, @tagName(zon.name), zon.version, null);
    options.addOption(bool, "has_vulkan", opts.vulkan);
    options.addOption(bool, "has_renderdoc", has_renderdoc);
    mod.addImport("rstd_options", try rstdbuild.optionsModule(options));
    // Stock Zig rejects `@Matrix` even in a file it never analyzes, so the
    // file spelling it is imported only by compilers that have it.
    const matrix = if (@hasField(std.lang.Type, "matrix")) "native" else "fallback";
    mod.addImport("rstd_matrix", b.createModule(.{ .root_source_file = b.path("src/math/linalg/_matrix/" ++ matrix ++ ".zig") }));
    try blaskern.addBlasKernels(b, mod, target, blas_cores, null);
    // libghostty-vt, which rstd.vt calls, or a stand-in that says how to get it
    mod.addImport("rstd_ghostty", vtbuild.module(b, target, optimize, opts.vt));
    rstdbuild.addWin32ToModIfWinTgt(b, target, mod);
    if (has_renderdoc) {
        // null until its lazy dependencies are fetched; the build then reruns
        if (rstdbuild.addRenderDoc(b, build_root, target, optimize)) |rd| rd.addImportToModule(mod);
    }
    return mod;
}

/// `-Dconpty`, which `build` reads before any test is added.
var with_conpty = false;

/// `-Drstd-tsan`, which `build` reads before any test is added.
pub var tsan = false;

/// rstd's unit tests for `target` and `optimize`, from a module of
/// `addRstdModule` (the registered one has no mode; its consumers set theirs).
pub fn addRstdTest(b: *Build, mod: *Module, target: ResolvedTarget, optimize: Optimize, filters: []const []const u8) !*Compile {
    const test_mod = try rstdbuild.cloneModuleWithTarget(b, mod, target);
    test_mod.optimize = optimize;
    if (tsan and target.result.os.tag == .linux and target.result.abi.isGnu()) test_mod.sanitize_thread = true;
    test_mod.addImport("rstd_test_fonts", try testfonts.module(b));
    test_mod.addImport("rstd_test_bins", try testbins.module(b));
    // the program `rstd.demon`'s tests debug, also of 32 bits (src/_os/windows/demon/_test)
    if (target.result.os.tag == .windows and target.result.cpu.arch == .x86_64) {
        const x86 = b.resolveTargetQuery(.{ .cpu_arch = .x86, .os_tag = .windows, .abi = target.result.abi });
        const opts = b.addOptions();
        for ([_]ResolvedTarget{ target, x86 }, [_][]const u8{ "path", "path_x86" }) |t, name| {
            const debuggee = b.addExecutable(.{ .name = "demon-debuggee", .root_module = b.createModule(.{
                .root_source_file = b.path("src/_os/windows/demon/_test/debuggee.zig"),
                .target = t,
                .optimize = optimize,
            }) });
            rstdbuild.addWin32ToModIfWinTgt(b, t, debuggee.root_module);
            opts.addOptionPath(name, debuggee.getEmittedBin());
        }
        test_mod.addImport("rstd_demon_debuggee", opts.createModule());
        // the program the pseudo console's width test runs (src/vt/_test/conpty.zig)
        const conpty_child = b.addExecutable(.{ .name = "conpty-child", .root_module = b.createModule(.{
            .root_source_file = b.path("src/vt/_test/conpty_child.zig"),
            .target = target,
            .optimize = optimize,
        }) });
        rstdbuild.addWin32ToModIfWinTgt(b, target, conpty_child.root_module);
        const child_opts = b.addOptions();
        child_opts.addOptionPath("path", conpty_child.getEmittedBin());
        // the packaged console host, which that test and `rstd.pty`'s run on too
        if (with_conpty) if (conpty.folder(b, target)) |f| child_opts.addOptionPathDirectory("host_folder", f);
        child_opts.addOption(bool, "has_host", with_conpty);
        test_mod.addImport("rstd_conpty_child", child_opts.createModule());
        // the program in the console server's consoles, also of 32 bits (src/_os/windows/conserver/_test)
        const conserver_opts = b.addOptions();
        for ([_]ResolvedTarget{ target, x86 }, [_][]const u8{ "path", "path_x86" }) |t, name| {
            const child = b.addExecutable(.{ .name = "conserver-child", .root_module = b.createModule(.{
                .root_source_file = b.path("src/_os/windows/conserver/_test/child.zig"),
                .target = t,
                .optimize = optimize,
            }) });
            rstdbuild.addWin32ToModIfWinTgt(b, t, child.root_module);
            conserver_opts.addOptionPath(name, child.getEmittedBin());
        }
        test_mod.addImport("rstd_conserver_child", conserver_opts.createModule());
        // the program the Debugger Engine's tests debug, with a PDB beside it, also of 32 bits (src/_os/windows/dbgeng/_test)
        const dbgeng_opts = b.addOptions();
        for ([_]std.Target.Cpu.Arch{ .x86_64, .x86 }, [_][]const u8{ "path", "path_x86" }) |arch, name| {
            const mod_c = b.createModule(.{
                .root_source_file = null,
                .target = b.resolveTargetQuery(.{ .cpu_arch = arch, .os_tag = .windows, .abi = .gnu }),
                .optimize = .debug,
                .link_libc = true,
            });
            mod_c.addCSourceFile(.{ .file = b.path("src/_os/windows/dbgeng/_test/debuggee.c"), .flags = &.{ "-std=c11", "-gcodeview", "-fno-sanitize=all" } });
            const debuggee = b.addExecutable(.{ .name = "dbgeng-debuggee", .root_module = mod_c, .use_llvm = true, .use_lld = true });
            _ = debuggee.getEmittedPdb();
            dbgeng_opts.addOptionPath(name, debuggee.getEmittedBin());
        }
        dbgeng_opts.addOptionPath("source", b.path("src/_os/windows/dbgeng/_test/debuggee.c"));
        const plugin_mod = b.createModule(.{ .root_source_file = null, .target = target, .optimize = .debug, .link_libc = true });
        plugin_mod.addCSourceFile(.{ .file = b.path("src/_os/windows/dbgeng/_test/plugin.c"), .flags = &.{ "-std=c11", "-gcodeview", "-fno-sanitize=all" } });
        const plugin = b.addLibrary(.{ .name = "dbgeng-plugin", .root_module = plugin_mod, .linkage = .dynamic, .use_llvm = true, .use_lld = true });
        _ = plugin.getEmittedPdb();
        dbgeng_opts.addOptionPath("plugin", plugin.getEmittedBin());
        dbgeng_opts.addOptionPath("plugin_source", b.path("src/_os/windows/dbgeng/_test/plugin.c"));
        test_mod.addImport("rstd_dbgeng_debuggee", dbgeng_opts.createModule());
    }
    const t = b.addTest(.{ .root_module = test_mod, .filters = filters });
    // x86_64 ELF defaults to the self-hosted backend, which fails the MRRR
    // tests (issue #1391)
    if (target.result.cpu.arch == .x86_64) t.use_llvm = true;
    // POWER: the Debug test object passes a branch's 32 MiB reach; with function
    // sections the linker adds long-branch stubs (issue #265)
    if (target.result.cpu.arch == .powerpc64 or target.result.cpu.arch == .powerpc64le) {
        if (@hasField(Compile, "function_sections")) t.function_sections = true else t.link_function_sections = true;
    }
    return t;
}

/// zfls's release targets: the `Cross-compile and package` step of zfls's
/// `.github/workflows/ci.yml` (macOS 11 and later, as there).
const zfls_targets = blk: {
    const macos11: std.Target.Query.OsVersion = .{ .semver = .{ .major = 11, .minor = 0, .patch = 0 } };
    break :blk [_]std.Target.Query{
        .{ .cpu_arch = .x86_64, .os_tag = .linux },
        .{ .cpu_arch = .aarch64, .os_tag = .linux },
        .{ .cpu_arch = .x86_64, .os_tag = .macos, .os_version_min = macos11 },
        .{ .cpu_arch = .aarch64, .os_tag = .macos, .os_version_min = macos11 },
        .{ .cpu_arch = .x86_64, .os_tag = .windows },
        .{ .cpu_arch = .aarch64, .os_tag = .windows },
    };
};

pub fn build(b: *Build) !void {
    // standard build setup
    const optimize = rstdbuild.getOptimize(b);
    const target = rstdbuild.getTarget(b);
    const docs = rstdbuild.addDocs(b);
    // glibc only: static on musl it faults at start; macOS needs SDK headers
    // the toolchain lacks (issue #178). Read before any module, as the BLAS
    // kernel objects follow it (issue #652).
    tsan = b.option(bool, "rstd-tsan", "Build rstd's linux-gnu tests with ThreadSanitizer; the x86_64 and aarch64 Linux rigs then take glibc from Nix on -Dtest-host") orelse false;
    // the font-backed tests' fonts (about 300 MB of releases to fetch)
    testfonts.enabled = b.option(bool, "test-fonts", "Fetch rgui's fonts and embed them in rstd's tests, for the font-backed tests and hint-refs") orelse false;
    // libghostty-vt for rstd.vt (fetched and built from source), on for rstd's own builds
    vtbuild.enabled = b.option(bool, "vt", "Fetch libghostty-vt and build rstd.vt on it (default: on unless rstd is a dependency)") orelse b.isRoot();

    with_conpty = b.option(bool, "conpty", "Fetch Microsoft's newer console host for the tests of rstd.pty on it (default: on unless rstd is a dependency)") orelse b.isRoot();

    // Debug builds link only the target's BLAS kernels, which is far faster
    // to compile; `-Dblas-cores=all` builds every core to test dispatch.
    const blas_cores = b.option(rstdbuild.BlasCores, "blas-cores", "BLAS kernel objects to build: the target's core only (debug default), all, or none") orelse
        blaskern.defaultCores(target, optimize);
    // rgl's Vulkan/SPIR-V shaders pull in no extra dependency (the
    // spirv32-vulkan target ships in the compiler), but rstd is a
    // general std lib supplement used by headless/CLI code too, so
    // compiling them only happens when asked for.
    const vulkan_opt = b.option(bool, "vulkan", "Compile rgl's Vulkan/SPIR-V shaders") orelse false;
    const renderdoc_opt = b.option(bool, "renderdoc", "Link RenderDoc's in-app capture API (fetches renderdoc and translate-c)") orelse false;
    const rstd_mod = try addRstdModule(b, "rstd", target, optimize, blas_cores, .{ .vulkan = vulkan_opt, .renderdoc = renderdoc_opt, .vt = vtbuild.enabled });
    // the BLAS core the target detects and runs, which CI's legs print (issue #619)
    const blas_core = b.addExecutable(.{ .name = "blas-core", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/blas_core.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "rstd", .module = rstd_mod }},
    }) });
    b.step("blas-core", "Print the CPU and the BLAS core rstd detects and runs here (tools/blas_core.zig)").dependOn(&b.addRunArtifact(blas_core).step);
    if (vulkan_opt) {
        try rstdbuild.wireRglShaders(b, optimize, rstd_mod);
        const vulkan_mod = rstdbuild.addVulkan(b);
        vulkan_mod.addImportToModule(rstd_mod);
        // shaderlib's probes and rgl's pipelines on a headless device, their
        // SPIR-V embedded (tools/shader_run, issue #380); libc for `dlopen`, as
        // std's libc-free ELF loader misses the Vulkan loader on Linux
        const shader_run = b.addExecutable(.{ .name = "shader-run", .root_module = b.createModule(.{
            .root_source_file = b.path("tools/shader_run/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = if (target.result.os.tag == .windows) null else true,
            .imports = &.{
                .{ .name = "rstd", .module = rstd_mod },
                .{ .name = vulkan_mod.name, .module = vulkan_mod.mod },
                .{ .name = "probe", .module = b.createModule(.{
                    .root_source_file = b.path("src/rgl/shaders/probe.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "rstd", .module = rstd_mod }},
                }) },
            },
        }) });
        b.step("shader-run", "Run shaderlib's probes and rgl's pipelines on the first Vulkan device and check them (tools/shader_run)").dependOn(&b.addRunArtifact(shader_run).step);
        // one shader per shaderlib operation, and rgl's own, to disassemble
        // (src/rgl/shaders/lib/readme.md)
        const probes = b.step("shader-probes", "Build each shaderlib probe and rgl's shaders to SPIR-V in zig-out/spv");
        const only = b.option([]const u8, "shader-probe", "shader-probes builds only this probe");
        // each probe's disassembly must show its native instruction
        // (`probe.expect`); spirv-dis is the Vulkan SDK's
        const spirv_dis = b.findProgramLazy(.{ .names = &.{"spirv-dis"} });
        // every stage of every shader through the Vulkan SDK's validator, for
        // the shaders' Vulkan version (issue #353)
        const shader_check = b.step("shader-check", "Validate every shaderlib probe and rgl shader with spirv-val (Vulkan 1.2)");
        const spirv_val = b.findProgramLazy(.{ .names = &.{"spirv-val"} });
        inline for (@typeInfo(shader_probe.Op).@"enum".field_names) |op| {
            const opts = b.addOptions();
            opts.addOption([]const u8, "op", op);
            const s = try rstdbuild.addShaderWith(b, optimize, b.path("src/rgl/shaders/probe.zig"), op, .{ ._rstd_mod = rstd_mod }, &.{.{ .name = "probe_op", .module = opts.createModule() }});
            shader_run.root_module.addAnonymousImport(op ++ ".vert.spv", .{ .root_source_file = s.spv_vert_path });
            shader_run.root_module.addAnonymousImport(op ++ ".frag.spv", .{ .root_source_file = s.spv_frag_path });
            if (only == null or std.mem.eql(u8, only.?, op)) {
                validate(b, shader_check, spirv_val, s, op);
                probes.dependOn(&b.addInstallFile(s.spv_frag_path, "spv/" ++ op ++ ".frag.spv").step);
                if (comptime shader_probe.expect(@field(shader_probe.Op, op))) |text| {
                    const dis = std.Build.Step.Run.create(b, "spirv-dis " ++ op);
                    dis.addFileArg(spirv_dis);
                    dis.addFileArg(s.spv_frag_path);
                    dis.addCheck(.{ .expect_stdout_match = text });
                    probes.dependOn(&dis.step);
                }
            }
        }
        for ([_][]const u8{ "shapes", "glyph", "image", "triangles", "rect", "blur" }) |n| {
            const s = try rstdbuild.addShader(b, optimize, b.path(b.fmt("src/rgl/shaders/{s}.zig", .{n})), n, .{ ._rstd_mod = rstd_mod });
            validate(b, shader_check, spirv_val, s, n);
            probes.dependOn(&b.addInstallFile(s.spv_frag_path, b.fmt("spv/{s}.frag.spv", .{n})).step);
            probes.dependOn(&b.addInstallFile(s.spv_vert_path, b.fmt("spv/{s}.vert.spv", .{n})).step);
        }
    }

    // docs
    // ----
    // We want the rstd docs to be built separately from the other packages,
    // so we will make a separate compile step for them and attach the docs.
    try docs.addModuleDocs(b, rstd_mod, target, "rstd");

    // tests
    // -----
    const test_filter = b.option([]const []const u8, "rstd-test-filter", "Only run rstd tests whose name contains this (repeatable)") orelse &.{};
    // a part of the SVE rigs' split, for CI's qemu-user SVE legs (issue #653)
    const test_part = b.option([]const u8, "rstd-test-part", "Only run this part of the SVE rigs' split (build/qemu/machines.zig's sve_parts, or rest)");
    const rstd_test_exe = try addRstdTest(b, rstd_mod, target, optimize, if (test_part) |p| try qemutest.svePartFilters(b, p) else test_filter);
    const run_rstd_test = b.addRunArtifact(rstd_test_exe);
    const test_step = b.step("rstd-test", "Run rstd's unit tests");
    test_step.dependOn(&run_rstd_test.step);
    // compiles exactly what `rstd-test` runs, without running it, so a build
    // queue can hold its slot for compiling only and run the tests after
    b.step("rstd-test-build", "Build rstd's unit tests as `rstd-test` would, without running them").dependOn(&rstd_test_exe.step);
    // the same executable and its debug info in <prefix>/rstd-test, so one
    // cross-built elsewhere can be fetched and run here
    const install_test = b.addInstallArtifact(rstd_test_exe, .{ .dest_dir = .{ .override = .{ .custom = "rstd-test" } } });
    b.step("rstd-test-install", "Install the executable `rstd-test` runs, with its debug info, to <prefix>/rstd-test").dependOn(&install_test.step);
    // as 32-bit x87 code, in Debug and ReleaseSafe: Debug's stores hide x87
    // width bugs (T87); Windows and Linux on x86 hosts
    const x87_step = b.step("rstd-test-x87", "Run rstd's unit tests as pentium3 code on this x86 host, in Debug and ReleaseSafe");
    const x87_build = b.step("rstd-test-x87-build", "Build what rstd-test-x87 runs, without running it");
    const host = b.graph.host.result;
    if (host.cpu.arch.isX86() and (host.os.tag == .windows or host.os.tag == .linux)) {
        const x87 = b.resolveTargetQuery(.{ .cpu_arch = .x86, .os_tag = host.os.tag, .abi = if (host.os.tag == .windows) .gnu else .musl, .cpu_model = .{ .explicit = &std.Target.x86.cpu.pentium3 } });
        for ([_]Optimize{ .debug, .safe }) |mode| {
            const x87_mod = try addRstdModule(b, null, x87, mode, blas_cores, .{});
            const x87_exe = try addRstdTest(b, x87_mod, x87, mode, test_filter);
            x87_step.dependOn(&b.addRunArtifact(x87_exe).step);
            x87_build.dependOn(&x87_exe.step);
        }
    } else x87_step.dependOn(&b.addFail("rstd-test-x87 runs on x86 Windows and Linux hosts").step);
    // the same tests on real machines over SSH, for targets no emulator covers
    const macs = try sshtest.addSshTests(b, optimize, test_filter);
    try hintrefs.add(b, macs.intel);

    // Mach-O, which no machine here runs: building is what catches assembly
    // that other object formats accept (`.align`), so build every core's
    // kernels for both architectures. The `ssh-test-*-macos` steps run them.
    const macho_step = b.step("rstd-check-macho", "Build rstd's unit tests for macOS (x86_64, aarch64) without running them");
    for ([_]std.Target.Cpu.Arch{ .x86_64, .aarch64 }) |arch| {
        const macho = b.resolveTargetQuery(.{ .cpu_arch = arch, .os_tag = .macos });
        const macho_mod = try addRstdModule(b, null, macho, optimize, .all, .{});
        macho_step.dependOn(&(try addRstdTest(b, macho_mod, macho, optimize, &.{})).step);
    }

    // UEFI: every OS-free test (the qemu rigs' root: BLAS, every
    // interface at every element type, and LAPACK), also those the UEFI rigs
    // (`qemu-test-<arch>-uefi`) filter out, built with their runner, not run
    const uefi_step = b.step("rstd-check-uefi", "Build rstd's OS-free tests (BLAS, LAPACK) for UEFI (x86_64, aarch64) without running them");
    for ([_]std.Target.Cpu.Arch{ .x86_64, .aarch64 }) |arch| {
        const uefi = b.resolveTargetQuery(.{ .cpu_arch = arch, .os_tag = .uefi });
        const uefi_mod = b.createModule(.{ .root_source_file = b.path("src/_test_qemu.zig"), .target = uefi, .optimize = optimize });
        try blaskern.addBlasKernels(b, uefi_mod, uefi, .all, null);
        try qemutest.addUefiImports(b, uefi_mod);
        uefi_step.dependOn(&b.addTest(.{
            .name = b.fmt("rstd-check-uefi-{t}", .{arch}),
            .root_module = uefi_mod,
            .test_runner = .{ .path = b.path("test/qemu/runner.zig"), .mode = .simple },
        }).step);
    }

    // zfls vendors rstd and builds it with Zig 0.17.1 for these targets
    // (design.md, Requirements); every core's kernels, built, not run
    const zig017_step = b.step("rstd-check-zig017", "Build rstd's unit tests for zfls's targets without running them; run with Zig 0.17.1 or a later 0.17");
    const not017 = sysinfo.zig_version.major != 0 or sysinfo.zig_version.minor != 17 or sysinfo.zig_version.patch < 1;
    for (zfls_targets) |query| {
        // a step per target, so CI can build them on separate runners (issue #1432)
        const one = b.step(b.fmt("rstd-check-zig017-{t}-{t}", .{ query.cpu_arch.?, query.os_tag.? }), "One target of rstd-check-zig017");
        zig017_step.dependOn(one);
        if (not017) {
            one.dependOn(&b.addFail("rstd-check-zig017 checks Zig 0.17.1 or a later 0.17; run it with that zig").step);
            continue;
        }
        const t = b.resolveTargetQuery(query);
        const t_mod = try addRstdModule(b, null, t, optimize, .all, .{});
        const t_test = try addRstdTest(b, t_mod, t, optimize, test_filter);
        // CodeView took each Windows compile from 6 to 18 GB, past the CI
        // runner's 16, which lost the runner (issue #1461)
        if (query.os_tag == .windows) {
            t_mod.strip = true;
            t_test.root_module.strip = true;
        }
        // emitted, so codegen and the link run too, as in zfls's builds
        _ = t_test.getEmittedBin();
        one.dependOn(&t_test.step);
    }

    // a console command (`zig build --watch`) in a pseudoconsole, its output
    // also logged for another reader
    const pty_tee_install = if (host.os.tag == .windows) install: {
        // rstd's root for the host; `addRstd` keeps only its options imports, so win32 is added back
        const pty_tee_rstd = try rstdbuild.addRstd(b, b.graph.host, null, false, .{ ._rstd_mod = rstd_mod });
        rstdbuild.addWin32ToModIfWinTgt(b, b.graph.host, pty_tee_rstd.mod);

        const pty_tee_mod = b.createModule(.{
            .root_source_file = b.path("tools/pty-tee.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        });
        pty_tee_rstd.addImportToModule(pty_tee_mod);

        const pty_tee_exe = b.addExecutable(.{
            .name = "pty-tee",
            .root_module = pty_tee_mod,
        });
        break :install &b.addInstallArtifact(pty_tee_exe, .{}).step;
    } else &b.addFail("pty-tee is Windows only; use script elsewhere").step;

    const pty_tee_step = b.step("pty-tee", "Install tools/pty-tee.zig, which runs a console command with its output logged, to <prefix>/bin");
    pty_tee_step.dependOn(pty_tee_install);

    const pty_run_install = if (target.result.os.tag == .windows) &b.addInstallArtifact(b.addExecutable(.{ .name = "pty-run", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/pty-run.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "rstd", .module = rstd_mod }},
    }) }), .{}).step else &b.addFail("pty-run compares Windows' console hosts").step;
    b.step("pty-run", "Install tools/pty-run.zig, which types a script into a program on one of rstd.pty's hosts and writes what the screen shows, to <prefix>/bin").dependOn(pty_run_install);

    // the same tests that need no OS, on emulated machines
    const rigs = try qemutest.addQemuTests(b, optimize, test_filter);
    if (rigs.linux_vm) try bench.addLinuxBenches(b, rigs.test_host, rigs.whpx_host);
    try wasmtest.addWasmTests(b, optimize);
}

/// `spirv-val` on both of `s`'s stages, as a dependency of `step`.
fn validate(b: *Build, step: *Build.Step, spirv_val: rstdbuild.LazyPath, s: rstdbuild.spirv.CompiledShader, name: []const u8) void {
    for ([_]struct { []const u8, rstdbuild.LazyPath }{ .{ "vert", s.spv_vert_path }, .{ "frag", s.spv_frag_path } }) |stage| {
        const run = Build.Step.Run.create(b, b.fmt("spirv-val {s}.{s}", .{ name, stage[0] }));
        run.addFileArg(spirv_val);
        run.addArgs(&.{ "--target-env", "vulkan1.2" });
        run.addFileArg(stage[1]);
        run.expectExitCode(0);
        step.dependOn(&run.step);
    }
}
