//! A PDB's frame data for the converter: the frames of its functions, by
//! address, and the virtual frame that a local is placed from. RSTD's own;
//! the RAD Debugger converts none.

const std = @import("std");
const pdb = @import("../../pdb/__root__.zig");
const x86_frames = @import("../../unwind/x86_frames.zig");

const Allocator = std.mem.Allocator;
const VirtualFrame = pdb.frame_data.VirtualFrame;

pub const Frame = struct {
    first: u32,
    opl: u32,
    frame: ?pdb.frame_data.Frame,
};

pub const Frames = struct {
    /// By `first`.
    list: []const Frame = &.{},

    pub fn read(arena: Allocator, stream: []const u8, strings: *const pdb.Strtbl) Allocator.Error!Frames {
        const records: pdb.frame_data.Records = .{ .data = stream };
        const list = try arena.alloc(Frame, records.count());
        for (list, 0..) |*f, i| {
            const r = records.get(i);
            f.* = .{ .first = r.rva_start, .opl = r.rva_start +| r.code_size, .frame = pdb.frame_data.frameOf(strings, r) };
        }
        std.mem.sort(Frame, list, {}, struct {
            fn f(_: void, a: Frame, b: Frame) bool {
                return a.first < b.first;
            }
        }.f);
        return .{ .list = list };
    }

    pub fn table(f: Frames, arena: Allocator) Allocator.Error!x86_frames.Table {
        const spans = try arena.alloc(x86_frames.Span, f.list.len);
        for (spans, f.list) |*s, x| s.* = .{ .first = x.first, .opl = x.opl, .rule = if (x.frame) |frame| frame.rule else .{} };
        var b: x86_frames.Builder = .{};
        try b.fill(arena, spans);
        return b.table();
    }

    /// The virtual frame of the function at `voff` once its frame is made:
    /// there is a record for each step of making it, and all end with the
    /// function.
    pub fn virtualFrame(f: Frames, voff: u64) ?VirtualFrame {
        var i = std.sort.upperBound(Frame, f.list, voff, struct {
            fn order(v: u64, x: Frame) std.math.Order {
                return std.math.order(v, x.first);
            }
        }.order);
        // the innermost record around it; those before are of one function
        const most_records = 32;
        const low = i -| most_records;
        while (i > low) {
            i -= 1;
            if (voff < f.list[i].opl) break;
        } else return null;
        const opl = f.list[i].opl;
        while (i + 1 < f.list.len and f.list[i + 1].first < opl and f.list[i + 1].opl == opl) i += 1;
        const frame = f.list[i].frame orelse return null;
        return frame.virtual_frame;
    }
};
