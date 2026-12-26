//! A cache of what is costly to compute (process memory, call stacks,
//! disassembly), computed on worker threads once per key and generation,
//! read without waiting (a stale value while the new one is computed), and
//! evicted when no longer touched. A port of the RAD Debugger's
//! `src/artifact_cache` (`artifact_cache.h`, `artifact_cache.c`), commit
//! d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.
//! The reference's async lanes are a group of `std.Thread` workers here,
//! and its globals a value of `Cache`; the keys its users make are
//! `content`'s.

const std = @import("std");

pub const Cache = @import("Cache.zig");
pub const content = @import("content.zig");
const access_mod = @import("access.zig");

pub const Access = access_mod.Access;
pub const AccessPt = access_mod.AccessPt;

/// What a computation makes: four words, a pointer or handle and its
/// sizes, the computation's to choose; `AC_Artifact`.
pub const Artifact = extern struct {
    u64: [4]u64 = @splat(0),

    pub fn eql(a: Artifact, b: Artifact) bool {
        return std.mem.eql(u64, &a.u64, &b.u64);
    }
};

/// `AC_Status`.
pub const Status = enum {
    good,
    /// Requested again, unless canceled.
    need_retry,
    failed,
};

/// Computes the artifact of `key`: `cancel` turns true when nobody wants it
/// any more; `status` and `gen` come set to `good` and the requested
/// generation; `AC_CreateFunctionType`, with a context.
pub const CreateFn = *const fn (ctx: ?*anyopaque, key: []const u8, cancel: *const std.atomic.Value(bool), status: *Status, gen: *u64) Artifact;

/// Frees an artifact `CreateFn` made; `AC_DestroyFunctionType`.
pub const DestroyFn = *const fn (ctx: ?*anyopaque, artifact: Artifact) void;

/// `AC_Flags`.
pub const Flags = struct {
    /// Waits, until the deadline, for the requested generation.
    wait_for_fresh: bool = false,
    /// Computed before any other.
    high_priority: bool = false,
    /// A long computation, one at a time; the reference runs it on all its
    /// lanes together.
    wide: bool = false,
};

/// How an artifact is looked up and made; `AC_ArtifactParams`. Artifacts
/// of one `create` share a table, with the `destroy` and `ctx` of the
/// first lookup.
pub const Params = struct {
    create: CreateFn,
    destroy: ?DestroyFn = null,
    ctx: ?*anyopaque = null,
    slots_count: usize = 256,
    gen: u64 = 0,
    /// How long an artifact lives untouched.
    evict_threshold_us: u64 = 2_000_000,
    flags: Flags = .{},
};

/// What a lookup found.
pub const Lookup = struct {
    artifact: Artifact = .{},
    /// Whether there was a value; the reference's zero artifact otherwise.
    got: bool = false,
    /// Whether it is of a generation other than the one asked for.
    stale: bool = true,
};

test {
    _ = @import("_test/cache.zig");
    _ = @import("_test/content.zig");
}
