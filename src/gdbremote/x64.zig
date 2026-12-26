//! An x64 target's registers, as gdb's features name them
//! (`org.gnu.gdb.i386.core` and those beside it), in a `RegBlock`.

const std = @import("std");
const x64 = @import("../arch/x64/__root__.zig");
const target = @import("target.zig");

const RegBlock = x64.RegBlock;
const Description = target.Description;

/// Where a register is in a block, and how much there is room for.
const Place = struct {
    off: usize,
    size: usize,
    /// The x87 tag word: two bits a register in gdb's, one in the block's.
    tags: bool = false,
};

const named = std.StaticStringMap(Place).initComptime(.{
    .{ "rax", at("rax") },        .{ "rbx", at("rbx") },        .{ "rcx", at("rcx") },   .{ "rdx", at("rdx") },
    .{ "rsi", at("rsi") },        .{ "rdi", at("rdi") },        .{ "rbp", at("rbp") },   .{ "rsp", at("rsp") },
    .{ "r8", at("r8") },          .{ "r9", at("r9") },          .{ "r10", at("r10") },   .{ "r11", at("r11") },
    .{ "r12", at("r12") },        .{ "r13", at("r13") },        .{ "r14", at("r14") },   .{ "r15", at("r15") },
    .{ "rip", at("rip") },        .{ "eflags", at("rflags") },  .{ "cs", at("cs") },     .{ "ss", at("ss") },
    .{ "ds", at("ds") },          .{ "es", at("es") },          .{ "fs", at("fs") },     .{ "gs", at("gs") },
    .{ "fs_base", at("fsbase") }, .{ "gs_base", at("gsbase") }, .{ "fctrl", at("fcw") }, .{ "fstat", at("fsw") },
    .{ "fiseg", at("fcs") },      .{ "fioff", at("fip") },      .{ "foseg", at("fds") }, .{ "fooff", at("fdp") },
    .{ "fop", at("fop") },        .{ "mxcsr", at("mxcsr") },    .{ "ftag", tagWord() },
});

fn at(comptime field: []const u8) Place {
    return .{ .off = @offsetOf(RegBlock, field), .size = @sizeOf(@FieldType(RegBlock, field)) };
}

fn tagWord() Place {
    var p = at("ftw");
    p.tags = true;
    return p;
}

fn placeOf(name: []const u8) ?Place {
    if (named.get(name)) |p| return p;
    if (row(name, "st", "", 8)) |i| return .{ .off = @offsetOf(RegBlock, "st") + i * 10, .size = 10 };
    if (row(name, "k", "", 8)) |i| return .{ .off = @offsetOf(RegBlock, "k") + i * 8, .size = 8 };
    if (row(name, "xmm", "", 32)) |i| return .{ .off = vector(i), .size = 16 };
    if (row(name, "ymm", "h", 32)) |i| return .{ .off = vector(i) + 16, .size = 16 };
    if (row(name, "zmm", "h", 32)) |i| return .{ .off = vector(i) + 32, .size = 32 };
    return null;
}

fn vector(i: usize) usize {
    return @offsetOf(RegBlock, "zmm") + i * 64;
}

/// The number between `before` and `after`, below `count`.
fn row(name: []const u8, before: []const u8, after: []const u8, count: usize) ?usize {
    const rest = std.mem.cutPrefix(u8, name, before) orelse return null;
    const digits = std.mem.cutSuffix(u8, rest, after) orelse return null;
    const i = std.fmt.parseInt(usize, digits, 10) catch return null;
    return if (i < count) i else null;
}

/// Whether the description is of an x64 processor.
pub fn describes(d: Description) bool {
    return d.byName("rip") != null and d.byName("rsp") != null;
}

/// The block's register from `value`, its bytes as the target has them;
/// one the block has no place for is left.
pub fn put(block: *RegBlock, reg: target.Register, value: []const u8) void {
    const p = placeOf(reg.name) orelse return;
    const dst = block.bytes()[p.off..][0..p.size];
    if (p.tags) {
        if (value.len >= 2) dst[0] = shortTags(std.mem.readInt(u16, value[0..2], .little));
        return;
    }
    const n = @min(dst.len, value.len);
    @memcpy(dst[0..n], value[0..n]);
    @memset(dst[n..], 0);
}

/// The block's registers written over `all`, the bytes `g` gave; those the
/// block has no place for stay as they are, and so does a register's part
/// past the block's.
pub fn write(all: []u8, d: Description, block: *const RegBlock) void {
    for (d.registers) |r| {
        const p = placeOf(r.name) orelse continue;
        if (r.offset + r.size() > all.len) continue;
        const dst = all[r.offset..][0..r.size()];
        const src = block.constBytes()[p.off..][0..p.size];
        if (p.tags) {
            if (dst.len < 2) continue;
            const old = std.mem.readInt(u16, dst[0..2], .little);
            if (shortTags(old) != src[0]) std.mem.writeInt(u16, dst[0..2], longTags(src[0]), .little);
            continue;
        }
        const n = @min(dst.len, src.len);
        @memcpy(dst[0..n], src[0..n]);
    }
}

/// A bit for each register that holds something: its tag is not 3.
fn shortTags(long: u16) u8 {
    var out: u8 = 0;
    for (0..8) |i| {
        if (long >> @intCast(i * 2) & 3 != 3) out |= @as(u8, 1) << @intCast(i);
    }
    return out;
}

fn longTags(short: u8) u16 {
    var out: u16 = 0;
    for (0..8) |i| {
        if (short >> @intCast(i) & 1 == 0) out |= @as(u16, 3) << @intCast(i * 2);
    }
    return out;
}
