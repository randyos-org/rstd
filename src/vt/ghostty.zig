//! libghostty-vt's C interface as `rstd.vt` calls it: the declarations of
//! `include/ghostty/vt.h`, translated by the build (`build/vt.zig`, the
//! module `rstd_ghostty`), its results as errors, and a Zig allocator as the
//! library's.

const std = @import("std");

pub const c = @import("rstd_ghostty");

/// Whether this build has libghostty-vt (`-Dvt`).
pub const available = @hasDecl(c, "ghostty_terminal_new");

/// What a call that cannot fail on good arguments may still answer.
pub const Error = error{ OutOfMemory, Unexpected };

/// Compiles only in a build with libghostty-vt, and says why not otherwise.
pub fn require() void {
    if (!available) @compileError(c.missing);
}

/// `r` as an error; `GHOSTTY_SUCCESS` as none.
pub fn check(r: c.GhosttyResult) Error!void {
    if (r == c.GHOSTTY_SUCCESS) return;
    if (r == c.GHOSTTY_OUT_OF_MEMORY) return error.OutOfMemory;
    return error.Unexpected;
}

/// `gpa` as the library's allocator; `gpa` must stay where it is while
/// the library holds memory from it. Its interface is the same as
/// `std.mem.Allocator`'s (`allocator.h`).
pub fn allocator(gpa: *const std.mem.Allocator) c.GhosttyAllocator {
    return .{ .ctx = @constCast(gpa), .vtable = &vtable };
}

const vtable: c.GhosttyAllocatorVtable = .{
    .alloc = alloc,
    .resize = resize,
    .remap = remap,
    .free = free,
    .reserved = .{ null, null, null, null },
};

fn of(ctx: ?*anyopaque) *const std.mem.Allocator {
    // zwanzig-disable-next-line optional-unwrap -- `allocator` always sets the context
    return @ptrCast(@alignCast(ctx.?));
}

fn alloc(ctx: ?*anyopaque, len: usize, alignment: u8, ret_addr: usize) callconv(.c) ?*anyopaque {
    const a = of(ctx);
    return a.vtable.alloc(a.ptr, len, @fromBackingInt(@intCast(alignment)), ret_addr);
}

fn resize(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, new_len: usize, ret_addr: usize) callconv(.c) bool {
    const a = of(ctx);
    const p: [*]u8 = @ptrCast(memory orelse return false);
    return a.vtable.resize(a.ptr, p[0..len], @fromBackingInt(@intCast(alignment)), new_len, ret_addr);
}

fn remap(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, new_len: usize, ret_addr: usize) callconv(.c) ?*anyopaque {
    const a = of(ctx);
    const p: [*]u8 = @ptrCast(memory orelse return null);
    return a.vtable.remap(a.ptr, p[0..len], @fromBackingInt(@intCast(alignment)), new_len, ret_addr);
}

fn free(ctx: ?*anyopaque, memory: ?*anyopaque, len: usize, alignment: u8, ret_addr: usize) callconv(.c) void {
    const a = of(ctx);
    const p: [*]u8 = @ptrCast(memory orelse return);
    a.vtable.free(a.ptr, p[0..len], @fromBackingInt(@intCast(alignment)), ret_addr);
}
