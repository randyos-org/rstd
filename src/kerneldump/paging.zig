//! Virtual addresses of an x64 machine to physical ones by its page tables
//! (Intel 64 and IA-32 Architectures Software Developer's Manual, volume 3,
//! chapter "Paging"): four levels or five, pages of 4 KiB, 2 MiB and 1 GiB.
//! A page that Windows took from a process and has not given to another yet
//! is not present but in transition, and its entry still names it, as
//! Volatility 3 reads it (`framework/layers/intel.py`).

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const runs = @import("../minidump/runs.zig");

/// The page tables of one address space, in physical memory.
pub const Tables = struct {
    /// Where the top table is: `cr3`, whose low bits are no address.
    root: u64,
    /// 4, or 5 where the machine has 57-bit addresses.
    levels: u3 = 4,
    memory: []const runs.Memory,
    data: []const u8,
};

const present: u64 = 1 << 0;
const large: u64 = 1 << 7;
const prototype: u64 = 1 << 10;
const transition: u64 = 1 << 11;
const address_mask: u64 = 0x000f_ffff_ffff_f000;

/// What the tables say of an address.
pub const Found = struct {
    /// Null where nothing is mapped.
    physical: ?u64,
    /// The first address past the page, or past what the missing entry would
    /// have mapped; null past the end of the address space.
    end: ?u64,
};

pub fn translate(t: *const Tables, vaddr: u64) Found {
    const bits: u6 = @intCast(12 + 9 * @as(u32, t.levels));
    // the addresses in the middle have no translation
    const half = @as(u64, 1) << (bits - 1);
    if (vaddr >= half and vaddr < -%half) return .{ .physical = null, .end = -%half };
    var table = t.root & address_mask;
    var level: u32 = t.levels;
    while (level > 0) : (level -= 1) {
        const shift: u6 = @intCast(12 + 9 * (level - 1));
        const span = @as(u64, 1) << shift;
        const end = std.math.add(u64, vaddr & ~(span - 1), span) catch null;
        const none: Found = .{ .physical = null, .end = end };
        var raw: [8]u8 = undefined;
        if (runs.read(t.memory, t.data, table + ((vaddr >> shift) & 511) * 8, &raw) != raw.len) return none;
        const entry = std.mem.readInt(u64, &raw, .little);
        if (entry & present == 0) {
            if (level != 1 or entry & transition == 0 or entry & prototype != 0) return none;
        }
        const at = entry & address_mask;
        if (level == 1 or (level <= 3 and entry & large != 0)) {
            return .{ .physical = (at & ~(span - 1)) + (vaddr & (span - 1)), .end = end };
        }
        table = at;
    }
    return .{ .physical = null, .end = null };
}

/// Reads `dst.len` bytes at `vaddr`, stopping at the first that is not
/// mapped or not in the dump; the count read.
pub fn read(t: *const Tables, vaddr: u64, dst: []u8) u64 {
    var done: usize = 0;
    while (done < dst.len) {
        const at = std.math.add(u64, vaddr, done) catch break;
        const f = translate(t, at);
        const physical = f.physical orelse break;
        const room = if (f.end) |e| e - at else std.math.maxInt(u64);
        const want: usize = @intCast(@min(dst.len - done, room));
        const got: usize = @intCast(runs.read(t.memory, t.data, physical, dst[done..][0..want]));
        done += got;
        if (got < want) break;
    }
    return done;
}

/// The most of an address space in one answer of `nextRange`.
const max_range = 1 << 24;
/// The most pages passed over that are mapped and not in the dump: tables
/// that a broken file makes go round would never end.
const max_steps = 1 << 24;

/// The first mapped bytes at or past `vaddr` that the dump has, or their
/// part from there on, in one piece; null past the last.
pub fn nextRange(t: *const Tables, vaddr: u64) ?bytes.Range {
    var at = vaddr;
    var min: ?u64 = null;
    for (0..max_steps) |_| {
        const f = translate(t, at);
        const last = f.end orelse std.math.maxInt(u64);
        var got: u64 = at;
        if (f.physical) |p| if (runs.nextRange(t.memory, p)) |r| {
            const size = last - at;
            if (r.min - p < size) {
                if (r.min != p) {
                    if (min) |m| return .{ .min = m, .max = at };
                    return .{ .min = at + (r.min - p), .max = at + @min(size, r.max - p) };
                }
                got = at + @min(size, r.max - p);
            }
        };
        if (min == null and got > at) min = at;
        if (min) |m| if (got < last or got - m >= max_range or f.end == null) return .{ .min = m, .max = got };
        at = f.end orelse return null;
    }
    return if (min) |m| .{ .min = m, .max = at } else null;
}
