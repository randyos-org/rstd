//! The debugger's processes, threads and modules as a tree of entities
//! under a root, found by handle or by kind and ID. A port of the RAD
//! Debugger's entity helpers (`W32_DMN_Entity`, `w32_dmn_entity_alloc`,
//! `w32_dmn_entity_release`, `w32_dmn_entity_from_kind_id` and the handle
//! conversions; `src/win32/demon/win32_demon.c` and `.h`), commit d33d0a49
//! of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. Entities
//! keep their addresses: they live in chunks that are never moved.

const std = @import("std");
const win32 = @import("win32");
const demon = @import("../../../demon/__root__.zig");
const arch = @import("../../../arch/__root__.zig");

const kernel32 = win32.kernel32;
const HANDLE = win32.foundation.HANDLE;
const Allocator = std.mem.Allocator;
const Handle = demon.Handle;

pub const Kind = enum { null, root, process, thread, module };

/// `W32_DMN_Entity`; the reference's per-kind union as plain fields.
pub const Entity = struct {
    first: ?*Entity = null,
    last: ?*Entity = null,
    next: ?*Entity = null,
    prev: ?*Entity = null,
    parent: ?*Entity = null,
    kind: Kind = .null,
    gen: u32 = 0,
    /// Its place in the store, the handle's index.
    index: u32 = 0,
    /// A process's or thread's ID, a module's base address.
    id: u64 = 0,
    handle: ?HANDLE = null,
    arch: arch.Arch = .null,
    // processes
    injection_address: u64 = 0,
    did_first_bp: bool = false,
    /// Attached to, not started.
    attached: bool = false,
    // threads
    thread_local_base: u64 = 0,
    last_name_hash: u64 = 0,
    name_gather_time_us: u64 = 0,
    // modules
    vaddr_range: demon.Range = .{},
    address_of_name_pointer: u64 = 0,
    tls_index: u64 = 0,
    is_main: bool = false,
    name_is_unicode: bool = false,

    /// The children, first to last.
    pub fn children(e: *Entity) Children {
        return .{ .next = e.first };
    }
};

pub const Children = struct {
    next: ?*Entity,

    pub fn nextEntity(it: *Children) ?*Entity {
        const e = it.next orelse return null;
        it.next = e.next;
        return e;
    }
};

const chunk_len = 256;

/// Every entity, the root first.
pub const Store = struct {
    chunks: std.ArrayList(*[chunk_len]Entity) = .empty,
    count: u32 = 0,
    first_free: ?*Entity = null,
    /// ID to entity, whatever its kind; the reference's ID hash.
    by_id: std.AutoHashMapUnmanaged(u64, *Entity) = .empty,

    pub fn deinit(s: *Store, gpa: Allocator) void {
        for (s.chunks.items) |c| gpa.destroy(c);
        s.chunks.deinit(gpa);
        s.by_id.deinit(gpa);
        s.* = .{};
    }

    /// The root, made by the first `alloc`.
    pub fn root(s: *Store) *Entity {
        return &s.chunks.items[0][0];
    }

    /// `w32_dmn_handle_from_entity`.
    pub fn handleOf(e: *const Entity) Handle {
        return .{ .index = e.index, .gen = e.gen };
    }

    /// `w32_dmn_entity_from_handle`; null for a handle to something gone.
    pub fn fromHandle(s: *Store, h: Handle) ?*Entity {
        if (h.index >= s.count) return null;
        const e = &s.chunks.items[h.index / chunk_len][h.index % chunk_len];
        if (e.gen != h.gen or e.kind == .null) return null;
        return e;
    }

    /// `w32_dmn_entity_alloc`.
    pub fn alloc(s: *Store, gpa: Allocator, parent: ?*Entity, kind: Kind, id: u64) Allocator.Error!*Entity {
        if (id != 0) try s.by_id.ensureUnusedCapacity(gpa, 1);
        var gen: u32 = 0;
        var index: u32 = undefined;
        const e = if (s.first_free) |f| blk: {
            s.first_free = f.next;
            gen = f.gen;
            index = f.index;
            break :blk f;
        } else blk: {
            if (s.count % chunk_len == 0) {
                const c = try gpa.create([chunk_len]Entity);
                errdefer gpa.destroy(c);
                try s.chunks.append(gpa, c);
            }
            index = s.count;
            s.count += 1;
            break :blk &s.chunks.items[index / chunk_len][index % chunk_len];
        };
        e.* = .{ .kind = kind, .id = id, .parent = parent, .gen = gen + 1, .index = index };
        if (parent) |p| {
            e.prev = p.last;
            if (p.last) |l| l.next = e else p.first = e;
            p.last = e;
        }
        if (id != 0) s.by_id.putAssumeCapacity(id, e);
        return e;
    }

    /// Frees `entity` and everything under it, closing modules' file
    /// handles; `w32_dmn_entity_release`.
    pub fn release(s: *Store, entity: *Entity) void {
        if (entity.parent) |p| {
            if (entity.prev) |pv| pv.next = entity.next else p.first = entity.next;
            if (entity.next) |nx| nx.prev = entity.prev else p.last = entity.prev;
            entity.parent = null;
        }
        s.releaseTree(entity);
    }

    fn releaseTree(s: *Store, e: *Entity) void {
        var child = e.first;
        while (child) |c| {
            child = c.next;
            s.releaseTree(c);
        }
        if (e.kind == .module) {
            if (e.handle) |h| _ = kernel32.CloseHandle(h);
        }
        if (e.id != 0) {
            if (s.by_id.get(e.id)) |m| {
                if (m == e) _ = s.by_id.remove(e.id);
            }
        }
        const gen = e.gen + 1;
        const index = e.index;
        e.* = .{ .gen = gen, .index = index, .next = s.first_free };
        s.first_free = e;
    }

    /// `w32_dmn_entity_from_kind_id`.
    pub fn fromKindId(s: *Store, kind: Kind, id: u64) ?*Entity {
        const e = s.by_id.get(id) orelse return null;
        return if (e.kind == kind) e else null;
    }
};
