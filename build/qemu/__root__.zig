//! `qemu-test` steps: rstd's tests on `qemu-system-*` machines (`machines/__root__.zig`): a freestanding kernel (`test/qemu/`, root
//! `src/_test_qemu.zig`; on UEFI an application), or Linux with an initramfs (`test/linux/init.zig`).
//! Consoles log live to `.zig-cache/qemu-test-<name>.log`; without semihosting the summary carries the result.

const std = @import("std");
const rstdbuild = @import("../../src/buildutils/__root__.zig");
const Build = rstdbuild.Build;
const Optimize = rstdbuild.Optimize;
const blaskern = @import("../blaskern.zig");
const gnu_ld = @import("gnu_ld.zig");
const buildroot = @import("../__root__.zig");
const tools = @import("../tools.zig");
const machines = @import("machines/__root__.zig");

const Machine = machines.Machine;
const Boot = machines.Boot;
const Part = machines.Part;

/// What the VM benches (`bench.zig`) take from the rigs' options.
pub const Rigs = struct { test_host: ?TestHost, whpx_host: bool, linux_vm: bool };

/// Adds the `qemu-test` step and each machine's `qemu-test-<name>` step.
/// `rstd_filters`: `-Drstd-test-filter`, which the rigs take when
/// `-Dqemu-test-filter` is not given (issue #568).
pub fn addQemuTests(b: *Build, optimize: Optimize, rstd_filters: []const []const u8) !Rigs {
    const all = b.step("qemu-test", "Run rstd's hardware-independent tests under qemu-system-* (all archs)");
    const check = b.step("qemu-check", "Build every kernel rig's test images and check their inline asm, without running qemu");
    const filters = b.option([]const []const u8, "qemu-test-filter", "Only run tests whose name contains this (repeatable)") orelse rstd_filters;
    const only_parts = b.option([]const []const u8, "qemu-test-part", "Only build and run this part of a rig that splits its tests into images, e.g. blas3-kernel-complex (repeatable)") orelse &.{};
    for (only_parts) |o| if (!hasPart(o)) std.debug.panic("-Dqemu-test-part: no rig has a part named {s}", .{o});
    const linux_vm = vmOption(b, "linux-vm", "the Linux rigs", "their kernels from Nix when run");
    // the rigs run on the Mac when rstd is the project being built; a
    // dependent runs them here unless it names a host
    const host_off = b.option(bool, "test-host-off", "Run the rigs' QEMU here rather than on -Dtest-host") orelse false;
    const host_named = b.option([]const u8, "test-host", "SSH alias of a machine to run the rigs' QEMU on, Nix's from tools/nix (default " ++ tools.mac_alias ++ " when rstd is the root project); images still build here, and x86_64-whpx stays local");
    const host_alias: ?[]const u8 = if (host_off) null else host_named orelse if (b.isRoot()) tools.mac_alias else null;
    const host_jobs = b.option(u32, "test-host-jobs", "Rigs running at once on -Dtest-host, across builds (default 8)") orelse 8;
    const host_tcg = b.option(bool, "test-host-tcg", "Run every rig on -Dtest-host under TCG, also those HVF could run") orelse false;
    const host_arch = b.option(TestHost.Arch, "test-host-arch", "-Dtest-host's CPU: HVF runs only the rigs of its architecture (default x86_64 for " ++ tools.intel_mac_alias ++ ", else aarch64)");
    const test_host: ?TestHost = if (host_alias) |alias| .{
        .alias = alias,
        .jobs = host_jobs,
        .tcg = host_tcg,
        .arch = host_arch orelse if (std.mem.eql(u8, alias, tools.intel_mac_alias)) .x86_64 else .aarch64,
    } else null;

    const host = b.graph.host.result;
    const whpx_host = host.os.tag == .windows and host.cpu.arch == .x86_64;
    for (machines.all) |m| {
        if (m.stub != null or (m.whpx and !whpx_host)) continue;
        const target = b.resolveTargetQuery(m.query);
        // one rig's images and asm check, for changes that touch only its arch
        const rig_check = switch (m.boot) {
            .kernel => blk: {
                const s = b.step(b.fmt("qemu-check-{s}", .{m.name}), b.fmt("Build {s}'s test images and check their inline asm, without running qemu", .{m.name}));
                check.dependOn(s);
                break :blk s;
            },
            // not in `qemu-check`, which builds the kernel rigs
            .linux => b.step(b.fmt("qemu-check-{s}", .{m.name}), b.fmt("Build {s}'s initramfs and check its inline asm, without running qemu", .{m.name})),
        };
        // not in `qemu-test`: GNU ld's rigs, which need binutils on `PATH`
        const in_all = m.boot != .kernel or m.boot.kernel.gnu_ld == null;
        const parts: []const Part = if (filters.len != 0) &.{} else switch (m.boot) {
            .kernel => if (m.split.len != 0) try withRest(b, m.split) else m.parts,
            .linux => if (buildroot.tsan and m.tsan_parts.len != 0) try withRest(b, m.tsan_parts) else if (m.split.len != 0) try withRest(b, m.split) else &.{},
        };
        if (parts.len != 0) {
            const step = b.step(b.fmt("qemu-test-{s}", .{m.name}), b.fmt("Run rstd's tests under qemu-system on {s}, in {d} parts (live logs: .zig-cache/qemu-test-{s}-<part>.log){s}", .{ m.name, parts.len, m.name, if (in_all) "" else "; needs GNU ld on PATH, not in qemu-test" }));
            for (parts) |p| {
                const picked = for (only_parts) |o| {
                    if (std.mem.eql(u8, o, p.name)) break true;
                } else only_parts.len == 0;
                if (!picked) continue;
                var part = m;
                part.name = b.fmt("{s}-{s}", .{ m.name, p.name });
                const run = switch (m.boot) {
                    .kernel => |k| try addKernelRun(b, part, k, target, m.optimize orelse optimize, p.filters, test_host, rig_check),
                    .linux => |l| if (linux_vm) try addLinuxRun(b, part, l, target, m.optimize orelse optimize, p.filters, test_host, rig_check) else continue,
                };
                step.dependOn(&run.step);
                if (in_all) all.dependOn(&run.step);
            }
            continue;
        }
        const run = switch (m.boot) {
            .kernel => |k| try addKernelRun(b, m, k, target, m.optimize orelse optimize, filters, test_host, rig_check),
            .linux => |l| if (linux_vm) try addLinuxRun(b, m, l, target, m.optimize orelse optimize, filters, test_host, rig_check) else continue,
        };
        const step = b.step(b.fmt("qemu-test-{s}", .{m.name}), b.fmt("Run rstd's tests under qemu-system on {s} (live log: {s}){s}", .{ m.name, liveLog(b, m), if (in_all) "" else "; needs GNU ld on PATH, not in qemu-test" }));
        step.dependOn(&run.step);
        if (in_all) all.dependOn(&run.step);
    }
    return .{ .test_host = test_host, .whpx_host = whpx_host, .linux_vm = linux_vm };
}

fn hasPart(name: []const u8) bool {
    for (machines.all) |m| {
        for (m.parts) |p| if (std.mem.eql(u8, p.name, name)) return true;
        for (m.tsan_parts) |p| if (std.mem.eql(u8, p.name, name)) return true;
        for (m.split) |p| if (std.mem.eql(u8, p.name, name)) return true;
        if ((m.tsan_parts.len != 0 or m.split.len != 0) and std.mem.eql(u8, name, "rest")) return true;
    }
    return false;
}

/// `parts` and a `rest` part: every file and folder of `src/` as a test
/// name's prefix (`math.kernels.blas.blas1.`), descending where a part's filter
/// lies within. Filters match by substring, so parts may overlap, never miss.
/// The filters of the SVE rigs' part `name`, `rest` too: `-Drstd-test-part`, CI's
/// qemu-user SVE legs (issue #653).
pub fn svePartFilters(b: *Build, name: []const u8) ![]const []const u8 {
    for (try withRest(b, &machines.sve_parts)) |p| if (std.mem.eql(u8, p.name, name)) return p.filters;
    std.debug.panic("-Drstd-test-part: no SVE part named {s}", .{name});
}

fn withRest(b: *Build, parts: []const Part) ![]const Part {
    var rest: std.ArrayList([]const u8) = .empty;
    try addRest(b, &rest, "src", "", parts);
    // rstd's other module (`build/__root__.zig`)
    try rest.append(b.allocator, "rstd_matrix.");
    return std.mem.concat(b.allocator, Part, &.{ parts, &.{.{ .name = "rest", .filters = rest.items }} });
}

fn addRest(b: *Build, rest: *std.ArrayList([]const u8), path: []const u8, prefix: []const u8, parts: []const Part) !void {
    const io = b.graph.io;
    var dir = try b.root.openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        const name = switch (e.kind) {
            .directory => e.name,
            .file => if (std.mem.endsWith(u8, e.name, ".zig")) e.name[0 .. e.name.len - ".zig".len] else continue,
            else => continue,
        };
        // the roots: rstd's, whose test only references, and the kernel rigs'
        if (prefix.len == 0 and (std.mem.eql(u8, name, "__root__") or std.mem.eql(u8, name, "_test_qemu"))) continue;
        const p = b.fmt("{s}{s}.", .{ prefix, name });
        var within = false;
        const covered = covered: for (parts) |part| {
            for (part.filters) |f| {
                if (std.mem.startsWith(u8, p, f)) break :covered true;
                if (std.mem.startsWith(u8, f, p)) within = true;
            }
        } else false;
        if (covered) continue;
        if (within and e.kind == .directory)
            try addRest(b, rest, b.pathJoin(&.{ path, e.name }), p, parts)
        else
            try rest.append(b.allocator, p);
    }
}

/// Whether to add a family of VM rigs: on when rstd is the root project, so a
/// dependent never fetches what they need; `-D<name>-off` turns them off, and
/// `-D<name>` on in a dependent. `-off` wins.
fn vmOption(b: *Build, comptime name: []const u8, comptime rigs: []const u8, comptime needs: []const u8) bool {
    const on = b.option(bool, name, "Add " ++ rigs ++ ", fetching " ++ needs ++ " (default: when rstd is the root project)");
    const off = b.option(bool, name ++ "-off", "Leave out " ++ rigs ++ " and do not fetch " ++ needs) orelse false;
    return !off and (on orelse b.isRoot());
}

/// `-Dtest-host`: the machine the rigs' QEMU runs on (`tools/rig/test_host.zig`).
pub const TestHost = struct {
    alias: []const u8,
    jobs: u32,
    tcg: bool,
    arch: Arch,

    /// The Macs' architectures, whose guests HVF runs.
    pub const Arch = enum { aarch64, x86_64 };
};

/// Where `m` runs: the test host, or here (null).
fn testHostFor(m: Machine, host: ?TestHost) ?TestHost {
    return if (m.whpx) null else host;
}

/// Whether `m` runs under HVF: on a test host of the architecture its qemu
/// emulates (`linux-i386` boots an x86_64 kernel), unless `-Dtest-host-tcg`.
fn underHvf(m: Machine, host: ?TestHost) bool {
    const h = testHostFor(m, host) orelse return false;
    return m.hvf != null and !h.tcg and std.mem.endsWith(u8, m.qemu, @tagName(h.arch));
}

/// `m`'s qemu and `args`, under `tools/rig/qemu_watch.zig`: a firmware halt or
/// an hour with no output ends it and fails the step, where it would
/// otherwise never end. The slowest test prints nothing for about 20 minutes
/// on the x86 rigs. On a test host, through `tools/rig/test_host.zig`, which
/// copies over the files `fileArg` adds.
pub fn qemuCommand(b: *Build, m: Machine, host: ?TestHost) *Build.Step.Run {
    const run = watchCommand(b);
    // OpenBIOS's halt, and OVMF's and AAVMF's CPU exceptions
    run.addArgs(&.{ "Stopping execution", "!!!! X64 Exception", "Synchronous Exception at", "--" });
    const h = testHostFor(m, host) orelse {
        run.addArg(m.qemu);
        run.addArgs(if (kvm(b)) m.kvm orelse m.args else m.args);
        return run;
    };
    run.addArtifactArg2(tools.hostTool(b, .test_host), .{});
    run.addArgs(&.{ h.alias, liveLog(b, m), b.fmt("{d}", .{h.jobs}) });
    run.addDirectoryArg2(b.path("tools/nix"), .{});
    run.addArgs(&.{ m.qemu, "--tcg" });
    run.addArgs(m.args);
    if (underHvf(m, host)) {
        run.addArg("--hvf");
        run.addArgs(m.hvf.?);
    }
    run.addArg("--");
    return run;
}

/// A file `m`'s qemu reads, copied over first on a test host.
pub fn fileArg(run: *Build.Step.Run, m: Machine, host: ?TestHost, file: Build.LazyPath) void {
    if (testHostFor(m, host) != null) run.addPrefixedFileArg("local:", file) else run.addFileArg(file);
}

/// `tools/rig/qemu_watch.zig` with its idle limit (an hour) and `-Dfail-fast`;
/// the caller adds halt texts, `--` and the command.
pub fn watchCommand(b: *Build) *Build.Step.Run {
    const run = b.addRunArtifact(tools.hostTool(b, .qemu_watch));
    run.addArg("60");
    if (failFast(b)) run.addArg("--fail-fast");
    return run;
}

var kvm_on: ?struct { owner: *Build, on: bool } = null;

/// `-Dqemu-kvm`: rigs with KVM arguments (`Machine.kvm`) run under KVM, on a
/// Linux host of their architecture, as CI's runners are; the rest under TCG.
fn kvm(b: *Build) bool {
    if (kvm_on) |k| if (k.owner == b) return k.on;
    const on = b.option(bool, "qemu-kvm", "Run the rigs that can under KVM, here on a Linux host of their architecture (CI)") orelse false;
    kvm_on = .{ .owner = b, .on = on };
    return on;
}

var fail_fast: ?struct { owner: *Build, on: bool } = null;

/// `-Dfail-fast`: end a rig at its first failing test rather than run the rest.
fn failFast(b: *Build) bool {
    if (fail_fast) |f| if (f.owner == b) return f.on;
    const on = b.option(bool, "fail-fast", "End a qemu or SSH rig at its first failing test") orelse false;
    fail_fast = .{ .owner = b, .on = on };
    return on;
}

/// Where `m`'s console is logged live, relative to the build root.
pub fn liveLog(b: *Build, m: Machine) []const u8 {
    return b.fmt(".zig-cache/qemu-test-{s}.log", .{m.name});
}

/// qemu's console on stdout and, as it is written, in `liveLog`: a run step
/// checking stdout shows it only once qemu exits (issue #215). Naming the serial port and
/// monitor keeps `-nographic`'s firmware console. On a test host
/// `tools/rig/test_host.zig` writes the log.
pub fn addConsole(b: *Build, run: *Build.Step.Run, m: Machine, host: ?TestHost) void {
    const memory = if (buildroot.tsan) m.tsan_memory orelse m.memory else m.memory;
    run.addArgs(&.{ "-m", memory, "-nographic", "-no-reboot" });
    const log = if (testHostFor(m, host) != null) "" else b.fmt(",logfile={s}", .{liveLog(b, m)});
    // not `-mon`, deprecated (a warning) from QEMU 11.1
    run.addArgs(&.{ "-chardev", b.fmt("stdio,id=con,mux=on,signal=off{s}", .{log}), "-serial", "chardev:con", "-monitor", "chardev:con" });
}

/// QEMU booting nixpkgs' kernel with an initramfs of `test/linux/init.zig`
/// and rstd's hosted tests, which see real auxv, sysfs, procfs and threads.
/// The kernel, and glibc under ThreadSanitizer, come from `-Dtest-host`'s
/// Nix, or without one this machine's (issue #656).
fn addLinuxRun(b: *Build, m: Machine, l: Boot.Linux, target: rstdbuild.ResolvedTarget, optimize: Optimize, filters: []const []const u8, host: ?TestHost, rig_check: *Build.Step) !*Build.Step.Run {
    const nix_host: ?[]const u8 = if (host) |h| h.alias else null;
    // ThreadSanitizer wants glibc, and its loader, from Nix (`tools/nix/blas.sh`)
    const nix: ?[]const u8 = if (!buildroot.tsan) null else switch (target.result.cpu.arch) {
        .x86_64 => "x86_64-linux",
        .aarch64 => "aarch64-linux",
        else => null,
    };
    var query = target.query;
    if (nix != null) query.abi = .gnu;
    const t = if (nix != null) b.resolveTargetQuery(query) else target;
    const core = if (underHvf(m, host)) m.hvf_core else m.core;
    // a filtered run still prints the core
    const core_test = "math.kernels.blas._test.select.test.the core in use";
    const run_filters = if (core != null and filters.len != 0) try std.mem.concat(b.allocator, []const u8, &.{ filters, &.{core_test} }) else filters;
    const mod = try buildroot.addRstdModule(b, null, t, optimize, .all, .{});
    const test_exe = try buildroot.addRstdTest(b, mod, t, optimize, run_filters);
    const init_exe = b.addExecutable(.{ .name = b.fmt("init-{s}", .{m.name}), .root_module = b.createModule(.{
        .root_source_file = b.path("test/linux/init.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    const pack: Initramfs = .init(b, "initramfs.cpio", init_exe, test_exe);
    if (nix) |system| pack.run.addPrefixedFileArg("+", (try tools.nixBlas(b, nix_host, system, false)).captureStdOut(.{}));
    rig_check.dependOn(&pack.run.step);

    const run = qemuCommand(b, m, host);
    addConsole(b, run, m, host);
    run.addArg("-kernel");
    fileArg(run, m, host, try tools.nixKernel(b, nix_host, l.nix));
    run.addArg("-initrd");
    fileArg(run, m, host, pack.cpio);
    run.addArgs(&.{ "-append", l.commandLine(b) });
    run.has_side_effects = true;
    // `passed` in test/linux/init.zig
    run.expectStdOutMatch("linuxtest: /test exited 0");
    // no newline: the serial console sends `\r\n`
    if (core) |c| run.expectStdOutMatch(b.fmt("blas core: {s}", .{c}));
    return run;
}

/// An initramfs (`tools/rig/initramfs.zig`) of `init` as `/init` and `test` as
/// `/test`; `run` takes more files.
pub const Initramfs = struct {
    run: *Build.Step.Run,
    cpio: Build.LazyPath,

    pub fn init(b: *Build, name: []const u8, init_exe: *Build.Step.Compile, test_exe: *Build.Step.Compile) Initramfs {
        const run = b.addRunArtifact(tools.hostTool(b, .initramfs));
        const cpio = run.addOutputFileArg2(name, .{});
        run.addArtifactArg2(init_exe, .{ .prefix = "init=" });
        run.addArtifactArg2(test_exe, .{ .prefix = "test=" });
        return .{ .run = run, .cpio = cpio };
    }
};

/// `m`'s RAM where its kernel's addresses are physical and the machine's RAM
/// start is fixed (`pc` at 0; `virt` at 0x40000000 on Arm, 0x80000000 on
/// RISC-V); null elsewhere. The kernel and its stack must fit (issue #575).
fn ramWindow(m: Machine, arch: std.Target.Cpu.Arch) ?struct { base: u64, size: u64 } {
    const model = m.args[1];
    const base: u64 = if (std.mem.eql(u8, model, "pc")) 0 else if (std.mem.eql(u8, model, "virt")) switch (arch) {
        .aarch64, .arm => 0x40000000,
        .riscv64 => 0x80000000,
        else => return null,
    } else return null;
    const unit: u64 = switch (m.memory[m.memory.len - 1]) {
        'M' => 1 << 20,
        'G' => 1 << 30,
        else => return null,
    };
    const count = std.fmt.parseInt(u64, m.memory[0 .. m.memory.len - 1], 10) catch return null;
    return .{ .base = base, .size = count * unit };
}

/// QEMU booting `m`'s freestanding test kernel, once its inline asm is checked
/// (`blaskern.asmCheck`), which `check` also does.
fn addKernelRun(b: *Build, m: Machine, k: Boot.Kernel, target: rstdbuild.ResolvedTarget, optimize: Optimize, filters: []const []const u8, host: ?TestHost, check: *Build.Step) !*Build.Step.Run {
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/_test_qemu.zig"),
        .target = target,
        .optimize = optimize,
        .code_model = k.code_model,
        // threads only where the kernel starts more cores
        .single_threaded = m.cpus == 1,
        // GNU ld's images load where they are linked
        .pic = if (k.gnu_ld != null) false else null,
    });
    // its files reach each other as `rstd.<path>` (`src/_test_qemu.zig`)
    test_mod.addImport("rstd", test_mod);
    if (k.firmware != null) try addUefiImports(b, test_mod);
    // the kernels of the architectures that have any
    try blaskern.addBlasKernels(b, test_mod, target, m.blas_cores, if (m.quad_precision) true else null);
    const test_exe = b.addTest(.{
        .name = b.fmt("rstd-qemu-{s}", .{m.name}),
        .root_module = test_mod,
        .test_runner = .{ .path = b.path("test/qemu/runner.zig"), .mode = .simple },
        .filters = if (filters.len != 0) filters else if (m.cpus > 1) machines.smp_filters else machines.default_filters,
        .use_llvm = if (k.llvm) true else null,
        // every rig needs its linker script, which only lld honors; or GNU ld
        // links an object
        .use_lld = if (k.gnu_ld == null) true else null,
        .emit_object = k.gnu_ld != null,
    });
    if (k.firmware == null and k.gnu_ld == null) test_exe.setLinkerScript(b.path(k.linker_script));
    const image = if (k.gnu_ld) |prefix| gnu_ld.image(b, prefix, k.linker_script, test_exe) else test_exe.getEmittedBin();
    check.dependOn(&test_exe.step);

    const run = qemuCommand(b, m, host);
    if (k.load_window) |w| {
        const fit = b.addRunArtifact(tools.hostTool(b, .load_window));
        fit.setName(b.fmt("check load window of {s}", .{test_exe.name}));
        fit.addArgs(&.{ m.name, b.fmt("0x{x}", .{w.base}), b.fmt("0x{x}", .{w.size}) });
        fit.addFileArg(test_exe.getEmittedBin());
        _ = fit.addOutputFileArg2("span", .{});
        check.dependOn(&fit.step);
        run.step.dependOn(&fit.step);
    }
    if (k.firmware == null and k.gnu_ld == null) if (ramWindow(m, target.result.cpu.arch)) |w| {
        const fit = b.addRunArtifact(tools.hostTool(b, .load_window));
        fit.setName(b.fmt("check memory of {s}", .{test_exe.name}));
        fit.addArgs(&.{ m.name, b.fmt("0x{x}", .{w.base}), b.fmt("0x{x}", .{w.size}) });
        fit.addFileArg(test_exe.getEmittedBin());
        _ = fit.addOutputFileArg2("ram", .{});
        fit.addArg("memory");
        check.dependOn(&fit.step);
        run.step.dependOn(&fit.step);
    };
    // only x86_64 defaults to the self-hosted backend; `zig cc` ignores `ofmt`
    const llvm = k.llvm or target.result.cpu.arch != .x86_64;
    if (llvm and m.query.ofmt == null) {
        const asm_check = try blaskern.asmCheck(b, test_exe, m.query);
        check.dependOn(asm_check);
        run.step.dependOn(asm_check);
    }
    addConsole(b, run, m, host);
    if (m.cpus > 1) run.addArgs(&.{ "-smp", b.fmt("{d}", .{m.cpus}) });
    const semihosting = m.semihosting();
    if (semihosting) run.addArgs(&.{ "-semihosting-config", "enable=on,target=native,chardev=con" });
    if (k.firmware) |fw| {
        // the app at the removable-media boot path of a read-only FAT drive
        // (vvfat), booted first; virtio NICs, without option ROMs, for the
        // firmware's own network stack (#818, `nics`)
        const esp = b.addWriteFiles();
        const boot = switch (target.result.cpu.arch) {
            .x86_64 => "BOOTX64.EFI",
            .aarch64 => "BOOTAA64.EFI",
            else => unreachable,
        };
        _ = esp.addCopyFile(test_exe.getEmittedBin(), b.fmt("EFI/BOOT/{s}", .{boot}));
        run.addArgs(&nics);
        // read-only pflash, without a variable store: OVMF's code is no
        // multiple of 64 KiB, which `-bios` wants
        // `@qemu-data@`: QEMU's firmware directory, which `tools/nix/run.sh` fills
        // in on a test host and `tools/rig/qemu_watch.zig` here
        run.addArgs(&.{ "-drive", b.fmt("if=pflash,unit=0,format=raw,readonly=on,file=@qemu-data@/{s}", .{fw}), "-drive" });
        const drive = "if=none,id=esp,format=raw,readonly=on,file=fat:";
        run.addDirectoryArg2(esp.getDirectory(), .{ .prefix = if (testHostFor(m, host) != null) drive ++ "local:" else drive });
        run.addArgs(&.{ "-device", "virtio-blk-pci,drive=esp,bootindex=0" });
    } else {
        run.addArg("-kernel");
        fileArg(run, m, host, image);
    }
    run.has_side_effects = true;
    // HVF has no semihosting, so no exit status
    if (!semihosting or underHvf(m, host)) run.expectStdOutMatch(", 0 failed");
    if (k.stderr_note) |note| run.expectStdErrMatch(note);
    return run;
}

/// What the UEFI boot code (`test/qemu/uefi.zig`) needs of the test module:
/// the module itself as `qemutest_root`, for rstd's UEFI `std.Io`, and the
/// `build_options` that Io's logger reads, with no scope levels.
pub fn addUefiImports(b: *Build, mod: *Build.Module) !void {
    mod.addImport("qemutest_root", mod);
    const options = b.addOptions();
    options.addOption([]const []const u8, "logger_scope_names", &.{});
    options.addOption([]const @typeInfo(std.log.Level).@"enum".tag_type, "logger_scope_name_levels", &.{});
    mod.addImport("build_options", try rstdbuild.optionsModule(options));
}

/// The UEFI rigs' network: a NIC on QEMU's user network and two peers on a
/// hub of their own, as `src/_os/uefi/net/_test/rig.zig` expects; the user
/// network would answer the peers' TCP itself.
const nics = [_][]const u8{
    "-netdev", "user,id=net0",
    "-device", "virtio-net-pci,netdev=net0,mac=52:54:00:12:34:56,romfile=",
    "-netdev", "hubport,id=peer1,hubid=0",
    "-netdev", "hubport,id=peer2,hubid=0",
    "-device", "virtio-net-pci,netdev=peer1,mac=52:54:00:72:00:01,romfile=",
    "-device", "virtio-net-pci,netdev=peer2,mac=52:54:00:72:00:02,romfile=",
};
