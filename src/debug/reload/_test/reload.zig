//! A library written, found, copied and, on Windows, loaded twice from its
//! copies: `lib_c` of `build/testbins.zig` and its PDB.

const std = @import("std");
const sysinfo = @import("builtin");
const reload = @import("../__root__.zig");
const dll = @import("../../../dll.zig");
const zigstd = @import("../../../zigstd.zig");
const bins = @import("rstd_test_bins");

const gpa = std.testing.allocator;
const io = std.testing.io;

/// A folder of the test's, by its path.
const Place = struct {
    tmp: std.testing.TmpDir,
    path: []u8,

    fn init() !Place {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const path = try tmp.dir.realPathFileAlloc(io, ".", gpa);
        defer gpa.free(path);
        return .{ .tmp = tmp, .path = try gpa.dupe(u8, path) };
    }

    fn deinit(p: *Place) void {
        gpa.free(p.path);
        p.tmp.cleanup();
    }

    fn write(p: *Place, name: []const u8, data: []const u8) !void {
        try p.tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
    }

    fn has(p: *Place, name: []const u8) bool {
        _ = p.tmp.dir.statFile(io, name, .{}) catch return false;
        return true;
    }

    fn join(p: *Place, name: []const u8) ![]u8 {
        return gpa.print("{s}/{s}", .{ p.path, name });
    }
};

test "a file is given once it is another and stays as it is" {
    var place: Place = try .init();
    defer place.deinit();
    const path = try place.join("a.dll");
    defer gpa.free(path);
    var w: reload.Watch = .init(io, path);
    try zigstd.testExpectTrue(w.look(io) == null);
    try place.write("a.dll", "one");
    try zigstd.testExpectTrue(w.look(io) == null);
    try place.write("a.dll", "longer");
    try zigstd.testExpectTrue(w.look(io) == null);
    const stamp = w.look(io).?;
    try zigstd.testExpectEqual(@as(u64, 6), stamp.size);
    try zigstd.testExpectTrue(w.look(io) != null);
    w.take(stamp);
    try zigstd.testExpectTrue(w.look(io) == null);
    // what is there at the start is not new
    w = .init(io, path);
    try zigstd.testExpectTrue(w.look(io) == null and w.look(io) == null);
}

test "copies get folders of their own with the PDB beside, and old ones go" {
    var place: Place = try .init();
    defer place.deinit();
    const source = try place.join("lib_c.dll");
    defer gpa.free(source);
    const live = try place.join("live");
    defer gpa.free(live);
    try place.write("lib_c.dll", bins.lib_c_image);
    try place.write("lib_c.pdb", bins.lib_c_pdb);
    for (1..4) |i| {
        const path = try reload.copy(gpa, io, source, live);
        defer gpa.free(path);
        var buf: [32]u8 = undefined;
        try zigstd.testExpectTrue(std.mem.endsWith(u8, path, try std.mem.print(&buf, "live/{d}/lib_c.dll", .{i})));
        try zigstd.testExpectTrue(place.has(try std.mem.print(&buf, "live/{d}/lib_c.pdb", .{i})));
    }
    try reload.prune(gpa, io, live, 2);
    try zigstd.testExpectTrue(!place.has("live/1") and place.has("live/2") and place.has("live/3"));
}

test "a build not finished is not taken" {
    var place: Place = try .init();
    defer place.deinit();
    const source = try place.join("lib_c.dll");
    defer gpa.free(source);
    const live = try place.join("live");
    defer gpa.free(live);
    const image = bins.lib_c_image;
    for ([_][]const u8{ "", "MZ", image[0 .. image.len / 2] }) |part| {
        try place.write("lib_c.dll", part);
        try zigstd.testExpectError(error.NotWhole, reload.copy(gpa, io, source, live));
    }
    try place.write("lib_c.dll", image);
    // the PDB of another build
    try place.write("lib_c.pdb", bins.prog_c_pdb);
    try zigstd.testExpectError(error.NotWhole, reload.copy(gpa, io, source, live));
    try place.write("lib_c.pdb", bins.lib_c_pdb[0 .. bins.lib_c_pdb.len / 2]);
    try zigstd.testExpectError(error.NotWhole, reload.copy(gpa, io, source, live));
    try zigstd.testExpectTrue(!place.has("live/1"));
    try place.tmp.dir.deleteFile(io, "lib_c.pdb");
    gpa.free(try reload.copy(gpa, io, source, live));
    try zigstd.testExpectError(error.FileNotFound, reload.copy(gpa, io, "no-such-library.dll", live));
}

test "each copy is loaded beside the last, and the source stays free" {
    if (sysinfo.target.os.tag != .windows or sysinfo.target.cpu.arch != .x86_64) return error.SkipZigTest;
    var place: Place = try .init();
    defer place.deinit();
    const source = try place.join("lib_c.dll");
    defer gpa.free(source);
    // a name outside the code page
    const live = try place.join("l\u{ef}ve \u{4e2d}");
    defer gpa.free(live);
    const Add = *const fn (c_int, c_int) callconv(.c) c_int;
    var libs: [2]dll.WinDll = undefined;
    for (&libs) |*lib| {
        try place.write("lib_c.dll", bins.lib_c_image);
        const path = try reload.copy(gpa, io, source, live);
        defer gpa.free(path);
        lib.* = try .open(path);
        try zigstd.testExpectEqual(@as(c_int, 5), lib.lookup(Add, "lib_add").?(2, 3));
    }
    defer for (&libs) |*lib| lib.close();
    try zigstd.testExpectTrue(libs[0].handle != libs[1].handle);
    const value = [2]*c_int{ libs[0].lookup(*c_int, "lib_value").?, libs[1].lookup(*c_int, "lib_value").? };
    value[0].* = 7;
    try zigstd.testExpectEqual(@as(c_int, 42), value[1].*);
    // a loaded library's folder is left as it is
    try reload.prune(gpa, io, live, 0);
    try zigstd.testExpectTrue(place.has("l\u{ef}ve \u{4e2d}/1/lib_c.dll") and place.has("l\u{ef}ve \u{4e2d}/2/lib_c.dll"));
}
