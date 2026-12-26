//! Packing a bake's sections: address sections delta-coded and byte
//! shuffled, then each section LZB-encoded where that makes it smaller.
//! Ported from `rdim_compress` of the RAD Debugger's
//! `rdi_make/rdi_make_local.c` at d33d0a49 (MIT; Epic Games Tools).
//! Sections are encoded on several threads. Zstandard has no encoder in
//! Zig's standard library, so asking for it leaves every section unpacked,
//! as the reference does when built without zstd.

const std = @import("std");
const format = @import("../format.zig");
const lzb = @import("../lzb.zig");
const decompress = @import("../decompress.zig");
const sections = @import("sections.zig");
const lanes = @import("lanes.zig");

const Allocator = std.mem.Allocator;
const SerializedSectionBundle = sections.SerializedSectionBundle;

const Job = struct {
    kind: usize,
    /// The bytes to encode, after any address coding.
    raw: []const u8,
    table: []u16,
    out: []u8,
    encoded_size: usize = 0,
};

const Ctx = struct {
    jobs: []Job,

    fn run(c: Ctx, i: usize) void {
        const job = &c.jobs[i];
        job.encoded_size = lzb.encodeVeryFast(job.table, job.raw, job.out);
    }
};

/// `rdim_compress`: `in` with each section `encoding` makes smaller packed
/// that way; the rest as they were. New data comes from `arena`.
pub fn compress(arena: Allocator, in: *const SerializedSectionBundle, encoding: format.SectionEncoding, thread_count: usize) Allocator.Error!SerializedSectionBundle {
    var out = in.*;
    if (encoding != .lzb) return out;

    var jobs: std.ArrayList(Job) = .empty;
    defer jobs.deinit(arena);
    for (in.sections, 0..) |src, k| {
        if (src.unpacked_size == 0) continue;
        const stride = decompress.addressStride(@fromBackingInt(@as(u32, @intCast(k))));
        if (stride != 0 and src.data.len % stride != 0) continue;
        var raw = src.data;
        if (stride != 0) {
            const copy = try arena.dupe(u8, src.data);
            decompress.addressDelta(copy, stride, false);
            decompress.byteShuffle8(copy, false);
            raw = copy;
        }
        try jobs.append(arena, .{
            .kind = k,
            .raw = raw,
            .table = try arena.alloc(u16, 1 << lzb.default_table_size_bits),
            .out = try arena.alloc(u8, src.data.len),
        });
    }
    lanes.forEach(thread_count, jobs.items.len, Ctx{ .jobs = jobs.items }, Ctx.run);
    for (jobs.items) |job| {
        if (job.encoded_size == 0 or job.encoded_size >= job.raw.len) continue;
        out.sections[job.kind] = .{
            .data = job.out[0..job.encoded_size],
            .unpacked_size = in.sections[job.kind].unpacked_size,
            .encoding = .lzb,
        };
    }
    return out;
}
