//! The keys the artifact cache's users make: a root (a process, say), and
//! an ID within it (an address range). A port of the RAD Debugger's
//! `C_Root`, `C_ID`, `C_Key` and their helpers (`src/content/content.h`,
//! `content.c`), commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright
//! (c) Epic Games Tools. Its hash store is not ported.

const std = @import("std");

/// `C_Root`.
pub const Root = extern struct {
    u64: [1]u64 = .{0},
};

/// `C_ID`: one 128-bit value as two words.
pub const Id = extern struct {
    u64: [2]u64 = .{ 0, 0 },

    /// `c_id_make`.
    pub fn make(u64_0: u64, u64_1: u64) Id {
        return .{ .u64 = .{ u64_0, u64_1 } };
    }

    /// `c_id_match`.
    pub fn eql(a: Id, b: Id) bool {
        return std.mem.eql(u64, &a.u64, &b.u64);
    }
};

/// `C_Key`; its bytes key the artifact cache.
pub const Key = extern struct {
    root: Root = .{},
    _padding: u64 = 0,
    id: Id = .{},

    /// `c_key_make`.
    pub fn make(root: Root, id: Id) Key {
        return .{ .root = root, .id = id };
    }

    /// `c_key_match`.
    pub fn eql(a: Key, b: Key) bool {
        return a.root.u64[0] == b.root.u64[0] and a.id.eql(b.id);
    }

    /// The bytes to look the key up by.
    pub fn bytes(k: *const Key) []const u8 {
        return std.mem.asBytes(k);
    }
};
