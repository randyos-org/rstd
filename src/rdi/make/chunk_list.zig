//! The maker's indexed chunk lists: elements pushed into fixed-capacity
//! chunks so that their addresses never move, each chunk knowing the index
//! of its first element. Ported from the `RDIM_IdxedChunkList*` macros of
//! the RAD Debugger's `lib_rdi_make/rdi_make.c` at d33d0a49 (MIT; Epic
//! Games Tools).

const std = @import("std");

const Allocator = std.mem.Allocator;

/// A chunk list of `T`, with the per-list counters `Extra` (a struct of
/// `u64` fields, summed when two lists are joined). An element type with a
/// `chunk` field gets it pointed at its chunk when pushed, which is how
/// `idxOf` finds its index.
pub fn ChunkList(comptime T: type, comptime Extra: type) type {
    return struct {
        const List = @This();

        pub const Element = T;

        pub const Node = struct {
            next: ?*Node = null,
            /// The chunk's storage; `count` of it is used.
            v: []T,
            count: u64 = 0,
            /// The list index of `v[0]`, counting from zero.
            base_idx: u64 = 0,

            pub fn items(n: *Node) []T {
                return n.v[0..@intCast(n.count)];
            }
        };

        first: ?*Node = null,
        last: ?*Node = null,
        chunk_count: u64 = 0,
        total_count: u64 = 0,
        extra: Extra = .{},

        /// `RDIM_IdxedChunkListPush`: a zeroed element at the end, in a new
        /// chunk of `cap` elements when the last is full.
        pub fn push(list: *List, arena: Allocator, cap: u64) Allocator.Error!*T {
            const node = blk: {
                if (list.last) |l| if (l.count < l.v.len) break :blk l;
                const fresh = try arena.create(Node);
                fresh.* = .{ .v = try arena.alloc(T, @intCast(@max(cap, 1))), .base_idx = list.total_count };
                if (list.last) |l| l.next = fresh else list.first = fresh;
                list.last = fresh;
                list.chunk_count += 1;
                break :blk fresh;
            };
            const result = &node.v[@intCast(node.count)];
            result.* = .{};
            if (@hasField(T, "chunk")) result.chunk = node;
            node.count += 1;
            list.total_count += 1;
            return result;
        }

        /// `RDIM_IdxedChunkListConcatInPlace`: moves `src`'s chunks to the
        /// end of `dst`, shifting their indices, and empties `src`.
        pub fn concatInPlace(dst: *List, src: *List) void {
            var it = src.first;
            while (it) |n| : (it = n.next) n.base_idx += dst.total_count;
            const dst_last = dst.last orelse {
                if (dst.first == null) dst.* = src.*;
                src.* = .{};
                return;
            };
            if (src.first) |src_first| {
                dst_last.next = src_first;
                dst.last = src.last;
                dst.chunk_count += src.chunk_count;
                dst.total_count += src.total_count;
                inline for (@typeInfo(Extra).@"struct".field_names) |f| {
                    @field(dst.extra, f) += @field(src.extra, f);
                }
            }
            src.* = .{};
        }
    };
}

/// `RDIM_IdxedChunkListElementGetIdx`: an element's index, counting from
/// one; zero for null or an element not in a list. Takes a pointer or an
/// optional one.
pub fn idxOf(element: anytype) u64 {
    const E = @TypeOf(element);
    const maybe: if (@typeInfo(E) == .optional) E else ?E = element;
    const e = maybe orelse return 0;
    const chunk = e.chunk orelse return 0;
    const first: [*]const @TypeOf(e.*) = chunk.v.ptr;
    return chunk.base_idx + (@intFromPtr(e) - @intFromPtr(first)) / @sizeOf(@TypeOf(e.*)) + 1;
}

/// A plain singly linked queue, the reference's `SLLQueuePush` on a
/// `first`/`last` pair; `T` has a `next` field.
pub fn queuePush(comptime T: type, first: *?*T, last: *?*T, node: *T) void {
    node.next = null;
    if (last.*) |l| l.next = node else first.* = node;
    last.* = node;
}
