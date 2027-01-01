//! The console calls on command histories and `doskey`'s macros. Learned
//! from microsoft/terminal's `src/server/ApiDispatchers.cpp`,
//! `src/host/history.cpp` and `src/host/alias.cpp`.
const std = @import("std");
const bodies = @import("bodies.zig");
const codepage = @import("codepage.zig");
const messages = @import("messages.zig");
const Console = @import("Console.zig");
const Driver = @import("Driver.zig");
const Request = @import("Request.zig");

const Allocator = std.mem.Allocator;
const Status = messages.Status;
const Error = Request.DataError;

/// The text of a client's, in bytes of the input's code page where not
/// `unicode`.
fn textOf(console: *const Console, gpa: Allocator, bytes: []align(1) const u8, unicode: bool) Allocator.Error![]u16 {
    if (unicode) {
        const out = try gpa.alloc(u16, bytes.len / 2);
        @memcpy(std.mem.sliceAsBytes(out), bytes[0 .. out.len * 2]);
        return out;
    }
    const out = try gpa.alloc(u16, bytes.len);
    errdefer gpa.free(out);
    const n = codepage.toWide(console.input.page, bytes, out);
    return gpa.realloc(out, n);
}

/// The name that is all of the input.
fn exeOf(console: *const Console, request: *Request, gpa: Allocator, driver: *const Driver, unicode: bool) Error![]u16 {
    return textOf(console, gpa, try request.input(gpa, driver), unicode);
}

/// How many bytes `text` is for the client.
fn lengthOf(console: *const Console, text: []const u16, unicode: bool) u32 {
    return @intCast(if (unicode) text.len * 2 else codepage.fromWide(console.input.page, text, &.{}));
}

/// Strings one after the other, each with a zero after it.
const Strings = struct {
    text: std.ArrayList(u16) = .empty,

    fn add(self: *Strings, gpa: Allocator, parts: []const []const u16) Allocator.Error!void {
        for (parts) |p| try self.text.appendSlice(gpa, p);
        try self.text.append(gpa, 0);
    }

    /// Into the client's room, and how many bytes it got; none where they
    /// do not all fit.
    fn give(self: *Strings, console: *const Console, request: *Request, gpa: Allocator, unicode: bool, bytes: *u32) Error!Status {
        const out = try request.output(gpa);
        const n = lengthOf(console, self.text.items, unicode);
        bytes.* = 0;
        if (n > out.len) return .buffer_overflow;
        if (unicode) @memcpy(out[0..n], std.mem.sliceAsBytes(self.text.items)) else _ = codepage.fromWide(console.input.page, self.text.items, out);
        bytes.* = n;
        request.answer.information = n;
        return .success;
    }
};

pub fn expungeHistory(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const exe = try exeOf(console, request, gpa, driver, request.body(bodies.ExpungeHistory).unicode != 0);
    defer gpa.free(exe);
    if (console.histories.ofExe(exe)) |h| h.empty(gpa);
    return .success;
}

pub fn setNumberOfCommands(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.CommandCount);
    const exe = try exeOf(console, request, gpa, driver, body.unicode != 0);
    defer gpa.free(exe);
    if (console.histories.ofExe(exe)) |h| {
        h.setMax(gpa, body.count);
        console.histories.toFront(h);
    }
    return .success;
}

fn historyOf(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver, unicode: bool) Error!Strings {
    const exe = try exeOf(console, request, gpa, driver, unicode);
    defer gpa.free(exe);
    var out: Strings = .{};
    errdefer out.text.deinit(gpa);
    if (console.histories.ofExe(exe)) |h| for (h.lines.items) |l| try out.add(gpa, &.{l});
    return out;
}

pub fn getHistoryLength(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.Length);
    var strings = try historyOf(console, request, gpa, driver, body.unicode != 0);
    defer strings.text.deinit(gpa);
    body.bytes = lengthOf(console, strings.text.items, body.unicode != 0);
    return .success;
}

pub fn getHistory(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.Length);
    var strings = try historyOf(console, request, gpa, driver, body.unicode != 0);
    defer strings.text.deinit(gpa);
    // with no room at all it says how much there is
    if (body.unicode != 0 and (try request.output(gpa)).len < 2) {
        body.bytes = lengthOf(console, strings.text.items, true);
        return .success;
    }
    return strings.give(console, request, gpa, body.unicode != 0, &body.bytes);
}

const no_duplicates: u32 = 1;

pub fn getHistoryInfo(console: *Console, request: *Request) Status {
    const h = &console.histories;
    request.body(bodies.History).* = .{ .buffer_size = h.size, .buffers = h.count, .flags = if (h.once) no_duplicates else 0 };
    return .success;
}

pub fn setHistoryInfo(console: *Console, request: *Request, gpa: Allocator) Status {
    const body = request.body(bodies.History);
    const max = std.math.maxInt(i16);
    if (body.buffer_size > max or body.buffers > max or body.flags & ~no_duplicates != 0) return .invalid_parameter;
    console.histories.resize(gpa, body.buffer_size, body.buffers);
    console.histories.once = body.flags != 0;
    return .success;
}

/// The strings that follow each other in an alias call's input.
fn split(console: *const Console, request: *Request, gpa: Allocator, driver: *const Driver, comptime n: usize, lengths: [n]u16, unicode: bool) Error!?[n][]u16 {
    var in: []const u8 = try request.input(gpa, driver);
    var out: [n][]u16 = @splat(&.{});
    errdefer for (out) |o| gpa.free(o);
    var sum: usize = 0;
    for (lengths) |l| {
        if (unicode and l % 2 != 0) return null;
        sum += l;
    }
    if (sum > in.len) return null;
    for (lengths, &out) |l, *o| {
        o.* = try textOf(console, gpa, in[0..l], unicode);
        in = in[l..];
    }
    return out;
}

pub fn addAlias(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.AddAlias);
    const parts = try split(console, request, gpa, driver, 3, .{ body.exe_length, body.source_length, body.target_length }, body.unicode != 0) orelse return .invalid_parameter;
    defer for (parts) |p| gpa.free(p);
    if (parts[1].len == 0) return .invalid_parameter;
    try console.aliases.set(gpa, parts[0], parts[1], parts[2]);
    return .success;
}

pub fn getAlias(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.GetAlias);
    const unicode = body.unicode != 0;
    const parts = try split(console, request, gpa, driver, 2, .{ body.exe_length, body.source_length }, unicode) orelse return .invalid_parameter;
    defer for (parts) |p| gpa.free(p);
    const room = std.math.lossyCast(u16, (try request.output(gpa)).len);
    // the client's own room is what one that does not fit or is not there has
    body.target_length = if (unicode) room else 0;
    const text = console.aliases.get(parts[0], parts[1]) orelse return .general_failure;
    var strings: Strings = .{};
    defer strings.text.deinit(gpa);
    try strings.add(gpa, &.{text});
    var bytes: u32 = 0;
    const status = try strings.give(console, request, gpa, unicode, &bytes);
    if (status != .success or bytes > room) return .buffer_too_small;
    body.target_length = @intCast(bytes);
    return .success;
}

fn aliasesOf(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver, unicode: bool) Error!Strings {
    const exe = try exeOf(console, request, gpa, driver, unicode);
    defer gpa.free(exe);
    var out: Strings = .{};
    errdefer out.text.deinit(gpa);
    if (console.aliases.of(exe)) |p| for (p.macros.items) |m| try out.add(gpa, &.{ m.name, &.{'='}, m.text });
    return out;
}

pub fn getAliasesLength(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.Length);
    var strings = try aliasesOf(console, request, gpa, driver, body.unicode != 0);
    defer strings.text.deinit(gpa);
    body.bytes = lengthOf(console, strings.text.items, body.unicode != 0);
    return .success;
}

pub fn getAliases(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.GetAliases);
    var strings = try aliasesOf(console, request, gpa, driver, body.unicode != 0);
    defer strings.text.deinit(gpa);
    return strings.give(console, request, gpa, body.unicode != 0, &body.bytes);
}

fn aliasExes(console: *const Console, gpa: Allocator) Allocator.Error!Strings {
    var out: Strings = .{};
    errdefer out.text.deinit(gpa);
    for (console.aliases.programs.items) |p| try out.add(gpa, &.{p.exe});
    return out;
}

pub fn getAliasExesLength(console: *Console, request: *Request, gpa: Allocator) Error!Status {
    const body = request.body(bodies.Length);
    var strings = try aliasExes(console, gpa);
    defer strings.text.deinit(gpa);
    body.bytes = lengthOf(console, strings.text.items, body.unicode != 0);
    return .success;
}

pub fn getAliasExes(console: *Console, request: *Request, gpa: Allocator) Error!Status {
    const body = request.body(bodies.Length);
    var strings = try aliasExes(console, gpa);
    defer strings.text.deinit(gpa);
    return strings.give(console, request, gpa, body.unicode != 0, &body.bytes);
}
