//! OpenBLAS's x86_64 assembly with its `.L` labels made Mach-O-local (#1221):
//! on Mach-O the assembler-local prefix is `L`, so `.L05` stays a symbol, and
//! Zig's Mach-O linker splits the code at each one, padding with `int3`,
//! which traps where code falls through into a label (#1222).

const std = @import("std");
const rstdbuild = @import("../src/buildutils/__root__.zig");

const Build = rstdbuild.Build;

/// `src` with each `.L` before a digit, not inside a name, as `L`.
pub fn localLabels(b: *Build, src: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(b.allocator, src.len);
    for (src, 0..) |c, i| {
        const label = c == '.' and i + 2 < src.len and src[i + 1] == 'L' and std.ascii.isDigit(src[i + 2]);
        const in_name = i > 0 and (std.ascii.isAlphanumeric(src[i - 1]) or src[i - 1] == '_');
        if (label and !in_name) continue;
        out.appendAssumeCapacity(c);
    }
    return out.items;
}

/// The `kernel_dir` assembly `file` with `localLabels`, written into `dir`
/// as `<prefix>_<file>`.
pub fn rewritten(b: *Build, dir: *std.Build.Step.WriteFile, kernel_dir: []const u8, file: []const u8, prefix: []const u8) !std.Build.LazyPath {
    const text = try std.Io.Dir.cwd().readFileAlloc(b.graph.io, b.pathJoin(&.{ kernel_dir, file }), b.allocator, .limited(1 << 20));
    return dir.add(b.fmt("{s}_{s}", .{ prefix, file }), try localLabels(b, text));
}
