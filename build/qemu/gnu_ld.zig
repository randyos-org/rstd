//! Rig images that GNU ld links, where lld cannot (32-bit SPARC, issue #189): `<prefix>-ld` and `<prefix>-objcopy` from `PATH`
//! (nixpkgs' cross binutils, `support.md`) link the test object, the BLAS kernel objects and Zig's compiler_rt, into a flat binary.

const rstdbuild = @import("../../src/buildutils/__root__.zig");
const Build = rstdbuild.Build;
const Compile = Build.Step.Compile;

/// `obj`, a test object, linked by `prefix`'s ld with `script`, as a flat binary.
pub fn image(b: *Build, prefix: []const u8, script: []const u8, obj: *Compile) Build.LazyPath {
    // a section per function and datum, for `--gc-sections`, which drops what
    // no test reaches as Zig's lld links do (0.17 names them `link_*`)
    if (@hasField(Compile, "function_sections")) {
        obj.function_sections = true;
        obj.data_sections = true;
    } else {
        obj.link_function_sections = true;
        obj.link_data_sections = true;
    }
    // compiler_rt, beside an empty root, in an archive Zig writes itself (an
    // object would go through lld)
    const rt = b.addLibrary(.{
        .name = b.fmt("{s}-rt", .{obj.name}),
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.addWriteFiles().add("rt.zig", ""),
            .target = obj.root_module.resolved_target,
            .optimize = .fast,
            .pic = false,
        }),
    });
    rt.bundle_compiler_rt = true;

    const ld = b.addSystemCommand(&.{ b.fmt("{s}-ld", .{prefix}), "--gc-sections", "-T" });
    ld.addFileArg(b.path(script));
    ld.addArg("-o");
    const elf = ld.addOutputFileArg(b.fmt("{s}.elf", .{obj.name}));
    ld.addFileArg(obj.getEmittedBin());
    for (obj.root_module.link_objects.items) |lo| switch (lo) {
        .other_step => |cs| ld.addFileArg(cs.getEmittedBin()),
        else => {},
    };
    ld.addFileArg(rt.getEmittedBin());

    const flat = b.addSystemCommand(&.{ b.fmt("{s}-objcopy", .{prefix}), "-O", "binary" });
    flat.addFileArg(elf);
    return flat.addOutputFileArg(b.fmt("{s}.bin", .{obj.name}));
}
