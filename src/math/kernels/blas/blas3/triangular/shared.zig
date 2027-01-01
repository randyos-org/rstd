//! The packed `A` of a threaded `trmm` or `trsm`, shared by its parts
//! (#1435): blocks in the order the drivers take them. The left drivers'
//! blocks are packed by every part that reaches them, a row panel each; a
//! right driver's block by the first part to reach it, while the others
//! follow its steps.

const std = @import("std");
const threading = @import("../../threading/__root__.zig");
const driver = @import("../driver/__root__.zig");

const Progress = threading.Progress;

/// One call's packed blocks of `A`.
pub fn Shared(comptime T: type) type {
    return struct {
        buf: []T,
        blocks: []Progress,
        /// Rows a part packs of a left block at a time: the copies' panel.
        rows: usize,
    };
}

/// A block of `A`: `fill` when this part packs it.
pub fn Block(comptime T: type) type {
    return struct {
        ptr: [*]T,
        fill: bool,
        progress: ?*Progress = null,

        /// Step `i` of the block packed: published when this part fills it,
        /// else waited for.
        pub fn step(b: @This(), i: u32) void {
            const p = b.progress orelse return;
            if (b.fill) p.publish(i + 1) else p.waitFor(i + 1);
        }
    };
}

/// Where a driver packs `A`: its `own` space, else `shared`'s next block.
pub fn Source(comptime T: type) type {
    return struct {
        const Self = @This();

        own: [*]T,
        shared: ?*const Shared(T),
        index: usize = 0,
        offset: usize = 0,

        /// Back to the first block: each column block of the left drivers
        /// packs the same blocks.
        pub fn restart(s: *Self) void {
            s.index = 0;
            s.offset = 0;
        }

        fn advance(s: *Self, sh: *const Shared(T), len: usize) struct { [*]T, *Progress } {
            const at = .{ sh.buf[s.offset..][0..len].ptr, &sh.blocks[s.index] };
            s.index += 1;
            s.offset += driver.Work(T).up(len);
            return at;
        }

        /// The next block of `len` elements, packed in steps by the first
        /// part to reach it.
        pub fn next(s: *Self, len: usize) Block(T) {
            const sh = s.shared orelse return .{ .ptr = s.own, .fill = true };
            const at = s.advance(sh, len);
            return .{ .ptr = at[0], .fill = at[1].claim() == 0, .progress = at[1] };
        }

        /// The next block, `rows` of `op(A)` `depth` deep, packed by
        /// `rows.pack(r, k, dst)` for `k` rows from `r`: a panel at a time by
        /// each part that reaches it. Ready on return.
        pub fn take(s: *Self, depth: usize, rows: usize, by: anytype) [*]T {
            const sh = s.shared orelse {
                by.pack(0, rows, s.own);
                return s.own;
            };
            const at = s.advance(sh, depth * rows);
            const panels: u32 = @intCast(std.math.divCeil(usize, rows, sh.rows) catch unreachable);
            while (true) {
                const j = at[1].claim();
                if (j >= panels) break;
                const r = j * sh.rows;
                by.pack(r, @min(sh.rows, rows - r), at[0] + depth * r);
                at[1].finish();
            }
            at[1].waitFor(panels);
            return at[0];
        }
    };
}

/// Elements and blocks of `Shared` for a triangle of order `k`: blocks cover
/// disjoint parts of it, each padded to a cache line; at most three runs of
/// `P`-row blocks (plus two remainders) per `Q`-deep slice, or one block per
/// slice of each `R`-column block on the right.
pub fn bounds(comptime T: type, blk: driver.Blocking, k: usize) [2]usize {
    const slices = std.math.divCeil(usize, k, blk.q) catch unreachable;
    const per = 3 * ((std.math.divCeil(usize, k, blk.p) catch unreachable) + 2);
    const right = (std.math.divCeil(usize, k, blk.r) catch unreachable) * (slices + 2);
    const blocks = @max(slices * per, right);
    return .{ k * k + blocks * (driver.Work(T).up(1)), blocks };
}
