//! The programs of the debug-format tests (`rstd.pe`, `rstd.pdb` and the
//! formats after them): `test/bins`, compiled for x86_64-windows, some also for x86
//! or as ELF images, and not run, so any host can build them; only `rstd.debug.reload`'s test
//! loads the DLL. LLD writes a PDB beside each.

const std = @import("std");
const rstdbuild = @import("../src/buildutils/__root__.zig");
const Build = rstdbuild.Build;
const Module = Build.Module;

const Bin = struct {
    /// Its fields' prefix in `rstd_test_bins`.
    name: []const u8,
    /// Its source in `test/bins`.
    src: []const u8,
    kind: enum { exe, dll },
    /// The image's extension.
    ext: []const u8,
    /// The DWARF version of a C or C++ program that has DWARF and no CodeView.
    dwarf: ?u8 = null,
    optimize: std.lang.Optimize = .debug,
    arch: std.Target.Cpu.Arch = .x86_64,
    /// An ELF image of no operating system, optimized without frame pointers.
    elf: bool = false,
};

const bins = [_]Bin{
    .{ .name = "prog_c", .src = "prog.c", .kind = .exe, .ext = "exe" },
    .{ .name = "prog_c_x86", .src = "prog.c", .kind = .exe, .ext = "exe", .arch = .x86 },
    .{ .name = "lib_c", .src = "lib.c", .kind = .dll, .ext = "dll" },
    .{ .name = "prog_zig", .src = "prog.zig", .kind = .exe, .ext = "exe" },
    .{ .name = "dwarf4_c", .src = "dwarf.c", .kind = .exe, .ext = "exe", .dwarf = 4 },
    .{ .name = "dwarf5_c", .src = "dwarf.c", .kind = .exe, .ext = "exe", .dwarf = 5 },
    .{ .name = "dwarf5_opt_c", .src = "dwarf.c", .kind = .exe, .ext = "exe", .dwarf = 5, .optimize = .fast },
    .{ .name = "dwarf4_c_x86", .src = "dwarf.c", .kind = .exe, .ext = "exe", .dwarf = 4, .arch = .x86 },
    .{ .name = "dwarf5_opt_c_x86", .src = "dwarf.c", .kind = .exe, .ext = "exe", .dwarf = 5, .optimize = .fast, .arch = .x86 },
    .{ .name = "elf_c", .src = "elf.c", .kind = .exe, .ext = "elf", .dwarf = 5, .elf = true },
    .{ .name = "elf_opt_c", .src = "elf.c", .kind = .exe, .ext = "elf", .dwarf = 4, .optimize = .fast, .elf = true },
    .{ .name = "dwarf5_cpp", .src = "dwarf.cpp", .kind = .exe, .ext = "exe", .dwarf = 5 },
};

/// `test/bins/dwarf.c`, optimized, twice for each DWARF version: `split<v>`
/// with what `-gsplit-dwarf` leaves in the image and `split<v>_dwo` with the
/// rest, and `whole<v>`, the same code with all of it in the image. Through
/// `zig clang`, since a compile step keeps no `.dwo` file, and `zig cc` finds
/// the object alone in its cache where another build folder made it.
const split_versions = [_]u8{ 4, 5 };

fn addSplit(b: *Build, target: Build.ResolvedTarget, wf: *Build.Step.WriteFile, src: *std.ArrayList(u8), version: u8, split: bool) !void {
    const name = b.fmt("{s}{d}", .{ if (split) "split" else "whole", version });
    const cc = b.addSystemCommand(&.{ b.graph.zig_exe, "clang", "-target", "x86_64-windows-gnu", "-std=c11", "-O2", b.fmt("-gdwarf-{d}", .{version}), "-nostdinc", "-D_UCRT" });
    for ([_][]const u8{ "include", "libc/include/any-windows-any" }) |dir| {
        cc.addArg("-isystem");
        cc.addDirectoryArg(.{ .relative = .{ .base = .zig_lib, .sub_path = dir } });
    }
    if (split) {
        cc.addArgs(&.{ "-gsplit-dwarf", "-Xclang", "-split-dwarf-output", "-Xclang" });
        _ = wf.addCopyFile(cc.addOutputFileArg(b.fmt("{s}.dwo", .{name})), b.fmt("{s}.dwo", .{name}));
        try src.print(b.allocator, "pub const {s}_dwo = @embedFile(\"{s}.dwo\");\n", .{ name, name });
    }
    cc.addArg("-c");
    cc.addFileArg(b.path("test/bins/dwarf.c"));
    cc.addArg("-o");
    const mod = b.createModule(.{ .root_source_file = null, .target = target, .optimize = .debug, .link_libc = true });
    mod.addObjectFile(cc.addOutputFileArg(b.fmt("{s}.o", .{name})));
    const exe = b.addExecutable(.{ .name = name, .root_module = mod, .use_llvm = true, .use_lld = true });
    _ = wf.addCopyFile(exe.getEmittedBin(), b.fmt("{s}.exe", .{name}));
    try src.print(b.allocator, "pub const {s}_image = @embedFile(\"{s}.exe\");\n", .{ name, name });
}

fn cFlags(b: *Build, bin: Bin) ![]const []const u8 {
    var flags: std.ArrayList([]const u8) = .empty;
    if (std.mem.endsWith(u8, bin.src, ".cpp")) {
        try flags.appendSlice(b.allocator, &.{ "-std=c++17", "-fno-exceptions", "-fno-rtti", "-fno-sanitize=all" });
    } else try flags.append(b.allocator, "-std=c11");
    if (bin.dwarf) |v| try flags.append(b.allocator, b.fmt("-gdwarf-{d}", .{v}));
    return flags.items;
}

var cached: ?*Module = null;

/// `rstd_test_bins`, of `b` (rstd's builder, or its dependency's in a
/// dependent): for each program, `<name>_image`, `<name>_pdb` (but
/// for one with DWARF) and `<name>_src`, its bytes; then `addSplit`'s.
pub fn module(b: *Build) !*Module {
    if (cached) |m| if (m.owner == b) return m;
    const target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    const wf = b.addWriteFiles();
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(b.allocator, "//! The debug-format tests' programs (build/testbins.zig).\n\n");
    for (bins) |bin| {
        const is_zig = std.mem.endsWith(u8, bin.src, ".zig");
        const mod = b.createModule(.{
            .root_source_file = if (is_zig) b.path(b.fmt("test/bins/{s}", .{bin.src})) else null,
            .target = if (bin.elf) b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .freestanding, .abi = .none }) else if (bin.arch == .x86_64) target else b.resolveTargetQuery(.{ .cpu_arch = bin.arch, .os_tag = .windows, .abi = .gnu }),
            .optimize = bin.optimize,
            .link_libc = if (is_zig or bin.elf) null else true,
            .unwind_tables = if (bin.elf) .none else null,
            .omit_frame_pointer = if (bin.elf) bin.optimize != .debug else null,
        });
        const flags = try cFlags(b, bin);
        if (!is_zig) mod.addCSourceFile(.{ .file = b.path(b.fmt("test/bins/{s}", .{bin.src})), .flags = flags });
        const c = switch (bin.kind) {
            .exe => b.addExecutable(.{ .name = bin.name, .root_module = mod, .use_llvm = true, .use_lld = true }),
            .dll => b.addLibrary(.{ .name = bin.name, .root_module = mod, .linkage = .dynamic, .use_llvm = true, .use_lld = true }),
        };
        const image = b.fmt("{s}.{s}", .{ bin.name, bin.ext });
        const pdb = b.fmt("{s}.pdb", .{bin.name});
        _ = wf.addCopyFile(c.getEmittedBin(), image);
        // the DWARF programs' PDBs hold only the C runtime
        if (bin.dwarf == null) _ = wf.addCopyFile(c.getEmittedPdb(), pdb);
        _ = wf.addCopyFile(b.path(b.fmt("test/bins/{s}", .{bin.src})), bin.src);
        try src.print(b.allocator, "pub const {s}_image = @embedFile(\"{s}\");\n", .{ bin.name, image });
        if (bin.dwarf == null) try src.print(b.allocator, "pub const {s}_pdb = @embedFile(\"{s}\");\n", .{ bin.name, pdb });
        try src.print(b.allocator, "pub const {s}_src = @embedFile(\"{s}\");\n", .{ bin.name, bin.src });
    }
    for (split_versions) |v| {
        for ([_]bool{ true, false }) |split| try addSplit(b, target, wf, &src, v, split);
    }
    const m = b.createModule(.{ .root_source_file = wf.add("test_bins.zig", src.items) });
    cached = m;
    return m;
}
