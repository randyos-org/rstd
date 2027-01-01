//! What `rstd.pty` on Windows has for the console server where
//! libghostty-vt is missing (no `-Dvt`, or 32-bit x86, which it does not
//! build for): the server keeps its screen in libghostty-vt, so none is
//! made (`Pty.openWith` gives `error.CannotOpen` for the host `server`),
//! and nothing here is ever called.

const std = @import("std");
const conpty = @import("../conpty.zig");
const Job = @import("../job.zig").Job;
const Reading = @import("../../../pty/__root__.zig").Reading;

const Allocator = std.mem.Allocator;
const Missing = @This();

pub fn spawn(_: *Missing, _: Allocator, _: []const u8, _: ?[]const u8, _: ?Job, _: ?[:0]const u16) conpty.SpawnError!conpty.Process {
    unreachable;
}

pub fn release(_: *Missing) void {
    unreachable;
}

pub fn destroy(_: *Missing) void {
    unreachable;
}

pub fn input(_: *Missing, _: []const u8) Allocator.Error!void {
    unreachable;
}

pub fn reading(_: *Missing) Reading {
    unreachable;
}

pub fn resize(_: *Missing, _: u16, _: u16) Allocator.Error!void {
    unreachable;
}

pub fn hangUp(_: *Missing) void {
    unreachable;
}
