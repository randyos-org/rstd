const std = @import("std");
const rstd = @import("rstd");
const compressed_file = rstd.windows.compressed_file;

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;

const text = "debug info, debug info, debug info, debug info";

// `text` as `makecab a.pdb a.pd_` writes it, with MSZIP and with
// `/D CompressionType=LZX`
const mszip =
    "4d534346000000005c000000000000002c0000000000000003010100010000000000000042000000010001002e0000000000" ++
    "00000000985ddab82000612e7064620003fa431912002e00434b4b494d2a4d57c8cc4bcbd75120cc0600";
const lzx =
    "4d534346000000008c000000000000002c0000000000000003010100010000000000000042000000010003122e0000000000" ++
    "00000000985ddab82000612e706462001cb962af42002e005b80808d0030e0020c0000000100000001000000646562756720" ++
    "696e666f2c20646562756720696e666f2c20646562756720696e666f2c20646562756720696e666f";
fn bytes(comptime hex: []const u8) [hex.len / 2]u8 {
    @setEvalBranchQuota(10_000);
    var out: [hex.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, hex) catch unreachable;
    return out;
}

test "compressed file: MSZIP and LZX, what is not compressed, and a file cut short" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [1024]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const target = try std.mem.concat(gpa, u8, &.{ dir, "/a.pdb" });
    defer gpa.free(target);
    const source = try std.mem.concat(gpa, u8, &.{ dir, "/a.pd_" });
    defer gpa.free(source);
    inline for (.{ mszip, lzx }) |hex| {
        try tmp.dir.writeFile(io, .{ .sub_path = "a.pdb", .data = "older" });
        try tmp.dir.writeFile(io, .{ .sub_path = "a.pd_", .data = &bytes(hex) });
        try compressed_file.expand(gpa, source, target);
        const got = try tmp.dir.readFileAlloc(io, "a.pdb", gpa, .limited(1024));
        defer gpa.free(got);
        try testing.expectEqualStrings(text, got);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "a.pd_", .data = text });
    try testing.expectError(error.NotCompressed, compressed_file.expand(gpa, source, target));
    try tmp.dir.writeFile(io, .{ .sub_path = "a.pd_", .data = bytes(mszip)[0..80] });
    try testing.expectError(error.Failed, compressed_file.expand(gpa, source, target));
    try tmp.dir.deleteFile(io, "a.pd_");
    try testing.expectError(error.Failed, compressed_file.expand(gpa, source, target));
}
