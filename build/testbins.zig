//! The programs of the tests of `rstd.pe`, `rstd.elf` and hot reload:
//! `test/bins`, compiled for x86_64-windows or as ELF images, and not run,
//! so any host can build them; only `rstd.debug.reload`'s test loads the DLL.
//! LLD writes a PDB beside each. `addBins` is public so that a dependent
//! makes its own the same way, from sources of its own or from these.

const std = @import("std");
const rstdbuild = @import("../src/buildutils/__root__.zig");
const Build = rstdbuild.Build;
const Module = Build.Module;

pub const Bin = struct {
    /// Its fields' prefix in the module.
    name: []const u8,
    /// Its source in the folder `addBins` is given.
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

/// rstd's own, in `test/bins`.
pub const bins = [_]Bin{
    .{ .name = "prog_c", .src = "prog.c", .kind = .exe, .ext = "exe" },
    .{ .name = "lib_c", .src = "lib.c", .kind = .dll, .ext = "dll" },
    .{ .name = "prog_zig", .src = "prog.zig", .kind = .exe, .ext = "exe" },
    .{ .name = "elf_c", .src = "elf.c", .kind = .exe, .ext = "elf", .dwarf = 5, .elf = true },
    .{ .name = "elf_opt_c", .src = "elf.c", .kind = .exe, .ext = "elf", .dwarf = 4, .optimize = .fast, .elf = true },
};

/// Compiles each of `list`, its source in `dir`, with `b`, copies its image,
/// its PDB (but for one with DWARF) and its source into `wf`, and writes to
/// `src` the fields `<name>_image`, `<name>_pdb` and `<name>_src` that embed
/// them.
pub fn addBins(b: *Build, wf: *Build.Step.WriteFile, src: *std.ArrayList(u8), dir: Build.LazyPath, list: []const Bin) !void {
    const target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    for (list) |bin| {
        const is_zig = std.mem.endsWith(u8, bin.src, ".zig");
        const file = dir.path(b, bin.src);
        const mod = b.createModule(.{
            .root_source_file = if (is_zig) file else null,
            .target = if (bin.elf) b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .freestanding, .abi = .none }) else if (bin.arch == .x86_64) target else b.resolveTargetQuery(.{ .cpu_arch = bin.arch, .os_tag = .windows, .abi = .gnu }),
            .optimize = bin.optimize,
            .link_libc = if (is_zig or bin.elf) null else true,
            .unwind_tables = if (bin.elf) .none else null,
            .omit_frame_pointer = if (bin.elf) bin.optimize != .debug else null,
        });
        if (!is_zig) mod.addCSourceFile(.{ .file = file, .flags = try cFlags(b, bin) });
        const c = switch (bin.kind) {
            .exe => b.addExecutable(.{ .name = bin.name, .root_module = mod, .use_llvm = true, .use_lld = true }),
            .dll => b.addLibrary(.{ .name = bin.name, .root_module = mod, .linkage = .dynamic, .use_llvm = true, .use_lld = true }),
        };
        const image = b.fmt("{s}.{s}", .{ bin.name, bin.ext });
        const pdb = b.fmt("{s}.pdb", .{bin.name});
        _ = wf.addCopyFile(c.getEmittedBin(), image);
        // the DWARF programs' PDBs hold only the C runtime
        if (bin.dwarf == null) _ = wf.addCopyFile(c.getEmittedPdb(), pdb);
        _ = wf.addCopyFile(file, bin.src);
        try src.print(b.allocator, "pub const {s}_image = @embedFile(\"{s}\");\n", .{ bin.name, image });
        if (bin.dwarf == null) try src.print(b.allocator, "pub const {s}_pdb = @embedFile(\"{s}\");\n", .{ bin.name, pdb });
        try src.print(b.allocator, "pub const {s}_src = @embedFile(\"{s}\");\n", .{ bin.name, bin.src });
    }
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
/// dependent): the fields of `bins`, from `addBins`.
pub fn module(b: *Build) !*Module {
    if (cached) |m| if (m.owner == b) return m;
    const wf = b.addWriteFiles();
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(b.allocator, "//! The tests' programs (build/testbins.zig).\n\n");
    try addBins(b, wf, &src, b.path("test/bins"), &bins);
    const m = b.createModule(.{ .root_source_file = wf.add("test_bins.zig", src.items) });
    cached = m;
    return m;
}
