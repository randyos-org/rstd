//! What the DWARF tests share: the test programs and their sections.

const std = @import("std");
const bins = @import("rstd_test_bins");
const dwarf = @import("../__root__.zig");
const pe = @import("../../pe/__root__.zig");

const gpa = std.testing.allocator;

/// A build of `test/bins/dwarf.c`.
pub const Program = struct { image: []const u8, version: u16, optimized: bool = false };

pub const programs = [_]Program{
    .{ .image = bins.dwarf4_c_image, .version = 4 },
    .{ .image = bins.dwarf5_c_image, .version = 5 },
    .{ .image = bins.dwarf5_opt_c_image, .version = 5, .optimized = true },
};

/// `test/bins/dwarf.cpp`.
pub const cpp: Program = .{ .image = bins.dwarf5_cpp_image, .version = 5 };

pub const source = bins.dwarf5_c_src;

pub fn sectionsOf(image: []const u8) !dwarf.Sections {
    var info: pe.BinInfo = try .init(gpa, image);
    defer info.deinit(gpa);
    return .fromPe(&info, image);
}

/// A program's DWARF, opened.
pub const Opened = struct {
    arena_state: std.heap.ArenaAllocator,
    file: dwarf.File,

    pub fn init(o: *Opened, image: []const u8) !void {
        o.arena_state = .init(gpa);
        errdefer o.arena_state.deinit();
        o.file = try .open(o.arena_state.allocator(), try sectionsOf(image));
    }

    pub fn deinit(o: *Opened) void {
        o.arena_state.deinit();
    }

    pub fn arena(o: *Opened) std.mem.Allocator {
        return o.arena_state.allocator();
    }
};

/// The first entry with this tag and name of its own.
pub fn entry(f: *const dwarf.File, tag: u64, name: []const u8) ?dwarf.File.Ref {
    for (f.units, 0..) |*u, ui| {
        for (u.dies, 0..) |*d, di| {
            if (d.tag() != tag) continue;
            const v = u.attr(@intCast(di), std.dwarf.AT.name) orelse continue;
            const n = f.string(@intCast(ui), v) orelse continue;
            if (std.mem.eql(u8, n, name)) return .{ .unit = @intCast(ui), .die = @intCast(di) };
        }
    }
    return null;
}

/// The number of the line marked `mark: name` in `source`, counted from 1.
pub fn markLine(name: []const u8) u32 {
    var it = std.mem.splitScalar(u8, source, '\n');
    var n: u32 = 1;
    while (it.next()) |l| : (n += 1) {
        const at = std.mem.find(u8, l, "mark: ") orelse continue;
        if (std.mem.eql(u8, std.mem.trimEnd(u8, l[at + 6 ..], " \r"), name)) return n;
    }
    return 0;
}

/// A made unit whose root has a low address of 0x1000 and a range list at
/// offset 0, and, in version 5, whose child has the range list of index 0.
pub const Lists = struct {
    arena_state: std.heap.ArenaAllocator,
    file: dwarf.File,

    pub fn init(l: *Lists, comptime version: u8, sections: dwarf.Sections) !void {
        l.arena_state = .init(gpa);
        errdefer l.arena_state.deinit();
        var s = sections;
        s.abbrev = "\x01\x11\x01" ++ "\x11\x01" ++ "\x55\x17" ++ (if (version == 5) "\x74\x17" else "") ++ "\x00\x00" ++ "\x02\x0b\x00\x55\x23\x00\x00" ++ "\x00";
        const head = if (version == 5) "\x05\x00\x01\x08\x00\x00\x00\x00" else "\x04\x00\x00\x00\x00\x00\x08";
        const body = comptime head ++ "\x01" ++ word(0x1000) ++ "\x00\x00\x00\x00" ++ (if (version == 5) "\x0c\x00\x00\x00" ++ "\x02\x00" else "") ++ "\x00";
        s.info = comptime &[_]u8{ body.len, 0, 0, 0 } ++ body;
        l.file = try .open(l.arena_state.allocator(), s);
        try std.testing.expectEqual(@as(usize, 0), l.file.bad_unit_count);
    }

    pub fn deinit(l: *Lists) void {
        l.arena_state.deinit();
    }

    pub fn arena(l: *Lists) std.mem.Allocator {
        return l.arena_state.allocator();
    }
};

/// The bytes of a 64-bit number.
pub fn word(comptime v: u64) *const [8]u8 {
    return comptime &std.mem.toBytes(std.mem.nativeToLittle(u64, v));
}
