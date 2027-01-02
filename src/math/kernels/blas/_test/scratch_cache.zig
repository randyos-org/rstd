//! Tests: `ScratchCache` grows, reuses and frees as its doc says.

const std = @import("std");
const rstd = @import("rstd");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;
const test_io = @import("io.zig");

const testing = std.testing;
const slots = ScratchCache.slots;

test "a freed block serves the next request it holds; deinit frees what is kept" {
    var k: ScratchCache = .init(testing.allocator);
    defer k.deinit();
    const al = k.allocator();
    const a = try al.alignedAlloc(u8, .@"64", 4096);
    const first = a.ptr;
    al.free(a);
    try testing.expectEqual(@as(usize, 4096), k.kept());
    // smaller, and a weaker alignment: the same block
    const b = try al.alloc(u8, 100);
    try testing.expectEqual(@as([*]u8, first), b.ptr);
    // a second live block is new
    const c = try al.alloc(u8, 100);
    try testing.expect(c.ptr != b.ptr);
    al.free(b);
    al.free(c);
    // larger than anything kept: new, and both kept blocks stay
    const d = try al.alloc(u8, 1 << 16);
    try testing.expect(d.ptr != first);
    al.free(d);
    // the smallest that holds it
    const e = try al.alloc(u8, 50);
    defer al.free(e);
    try testing.expectEqual(@as(usize, 100), k.out[0].len);
}

test "past its slots it passes requests through and drops the smallest kept block" {
    var k: ScratchCache = .init(testing.allocator);
    defer k.deinit();
    const al = k.allocator();
    var held: [slots + 2][]u8 = undefined;
    for (&held, 0..) |*h, i| h.* = try al.alloc(u8, @as(usize, 64) << @intCast(i));
    for (k.out) |o| try testing.expect(o.ptr != null);
    for (held) |h| al.free(h);
    try testing.expectEqual(@as(usize, 64 + 128 + 256 + 512), k.kept());
    // six more, each larger than every kept block: the kept ones go
    for (&held, 0..) |*h, i| h.* = try al.alloc(u8, @as(usize, 4096) << @intCast(i));
    for (held) |h| al.free(h);
    for (k.free) |b| try testing.expect(b.len >= 4096);
}

test "threads drawing on one cache at once each get a block of their own" {
    if (comptime !test_io.hosted) return error.SkipZigTest;
    var k: ScratchCache = .init(std.heap.page_allocator);
    defer k.deinit();
    const Draw = struct {
        fn run(cache: *ScratchCache, id: u8, bad: *std.atomic.Value(u32)) void {
            const al = cache.allocator();
            for (0..2000) |i| {
                const len = 64 + (i * 37 + id) % 4096;
                const m = al.alloc(u8, len) catch return;
                @memset(m, id);
                std.atomic.spinLoopHint();
                for (m) |x| if (x != id) {
                    _ = bad.fetchAdd(1, .monotonic);
                    break;
                };
                al.free(m);
            }
        }
    };
    var bad: std.atomic.Value(u32) = .init(0);
    var threads: [6]std.Thread = undefined;
    for (&threads, 0..) |*t, i| t.* = try std.Thread.spawn(.{}, Draw.run, .{ &k, @as(u8, @intCast(i + 1)), &bad });
    for (threads) |t| t.join();
    try testing.expectEqual(@as(u32, 0), bad.load(.monotonic));
    try testing.expect(k.kept() > 0);
}
