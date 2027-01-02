//! The console calls on the input: how many records wait, the records, text,
//! and records a program puts there. A read that finds nothing gives
//! `pending` and is asked again once there is something, so it changes
//! nothing until then. Learned from microsoft/terminal's
//! `src/server/ApiDispatchers.cpp` and `src/host/directio.cpp`.
const std = @import("std");
const rstd = @import("rstd");
const bodies = @import("bodies.zig");
const messages = @import("messages.zig");
const host = rstd.vt.host;
const Console = @import("Console.zig");
const Driver = @import("Driver.zig");
const Input = @import("Input.zig");
const Line = @import("Line.zig");
const Request = @import("Request.zig");
const Record = @import("record.zig").Record;
const Wanted = @import("object.zig").Wanted;

const Allocator = std.mem.Allocator;
const Status = messages.Status;
const Error = Request.DataError;

pub fn getEventCount(console: *Console, request: *Request) Status {
    const status = Wanted.input_read.check(request.object());
    if (status != .success) return status;
    request.body(bodies.GetEventCount).ready = @intCast(console.input.waiting().len);
    return .success;
}

pub fn flush(console: *Console, request: *Request) Status {
    const status = Wanted.input_write.check(request.object());
    if (status == .success) console.input.flush();
    return status;
}

/// `CONSOLE_READ_NOREMOVE` and `CONSOLE_READ_NOWAIT`.
const Flags = packed struct(u16) { peek: bool, no_wait: bool, unused: u14 };

pub fn getInput(console: *Console, request: *Request, gpa: Allocator) Error!Status {
    const body = request.body(bodies.GetInput);
    const flags: Flags = @bitCast(body.flags);
    body.records = 0;
    if (flags.unused != 0) return .invalid_parameter;
    const status = Wanted.input_read.check(request.object());
    if (status != .success) return status;
    const out = try request.output(gpa);
    const records: []Record = @ptrCast(out[0 .. out.len - out.len % @sizeOf(Record)]);
    const n = try console.input.read(records, .{ .peek = flags.peek, .unicode = body.unicode != 0 });
    if (n == 0 and records.len != 0 and !flags.no_wait) return .pending;
    body.records = @intCast(n);
    request.answer.information = n * @sizeOf(Record);
    return .success;
}

pub fn writeInput(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.WriteInput);
    body.records = 0;
    const in = try request.input(gpa, driver);
    const status = Wanted.input_write.check(request.object());
    if (status != .success) return status;
    const records: []const Record = @ptrCast(in[0 .. in.len - in.len % @sizeOf(Record)]);
    const input = &console.input;
    body.records = @intCast(if (body.unicode == 0)
        try input.writeBytes(records, body.append == 0)
    else if (body.append != 0) try input.write(records) else try input.prepend(records));
    return .success;
}

/// `ReadConsole` and `ReadFile`: characters as they are typed, or a line,
/// which is edited in `request.line` while the read waits.
pub fn readText(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.Read);
    body.bytes = 0;
    const status = Wanted.input_read.check(request.object());
    if (status != .success) return status;
    const out = try request.output(gpa);
    const unicode = body.unicode != 0;
    if (body.initial_bytes > out.len or (body.initial_bytes != 0 and !unicode)) return .invalid_parameter;
    if (out.len < @as(usize, if (unicode) 2 else 1)) return .buffer_too_small;
    const object = request.message.descriptor.object;
    if (console.rests.of(object)) |rest| {
        finish(console, request, out[0..rest.take(&console.input, out, unicode)]);
        if (rest.units.items.len == 0) console.rests.remove(gpa, object);
        return .success;
    }
    if (!console.input.modes.line and request.line == null) {
        const n = console.input.readText(out, unicode) orelse return .pending;
        finish(console, request, out[0..n]);
        return .success;
    }
    const line = request.line orelse try startLine(console, request, gpa, driver);
    const screen = console.buffers.of(line.buffer).screen;
    const suffix: []const u16 = if (console.input.modes.processed) &.{ '\r', '\n' } else &.{'\r'};
    switch (try line.take(gpa, &console.input, screen)) {
        .editing => return .pending,
        .entered => {
            host.send(screen, if (suffix.len == 2) "\r\n" else "\r");
            const meant = if (console.input.modes.echo) try entered(console, request, gpa, driver, line.text.items) else null;
            if (meant) |text| {
                defer gpa.free(text);
                try line.text.replaceRange(gpa, 0, line.text.items.len, text);
            } else try line.text.appendSlice(gpa, suffix);
        },
        .woken => |state| body.control_keys = state,
    }
    // what the program has no room for is what it reads next
    const rest = try console.rests.add(gpa, object, request.message.descriptor.process, line.text.items);
    finish(console, request, out[0..rest.take(&console.input, out, unicode)]);
    if (rest.units.items.len == 0) console.rests.remove(gpa, object);
    return .success;
}

/// A line was: it goes into the program's history, and what a macro makes
/// of it is the program's.
fn entered(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver, text: []const u16) Error!?[]u16 {
    const histories = &console.histories;
    if (histories.of(request.message.descriptor.process)) |h| try h.add(gpa, text, histories.once);
    return console.aliases.expand(gpa, try exeOf(request, gpa, driver), text);
}

/// The program's name, which comes with a read.
fn exeOf(request: *Request, gpa: Allocator, driver: *const Driver) Error![]const u16 {
    const in = try request.input(gpa, driver);
    const units: []const u16 = @ptrCast(in[0 .. in.len - in.len % 2]);
    return units[0..@min(units.len, request.body(bodies.Read).exe_name_length)];
}

fn startLine(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!*Line {
    const body = request.body(bodies.Read);
    const in = try request.input(gpa, driver);
    const from = @min(in.len, @as(usize, body.exe_name_length) * 2);
    const to = @min(in.len, from + body.initial_bytes);
    const line = try gpa.create(Line);
    line.* = .{ .buffer = console.buffers.active, .insert = console.input.modes.insert, .history = console.histories.of(request.message.descriptor.process), .aliases = &console.aliases, .wakeup = body.ctrl_wakeup_mask };
    request.line = line;
    try line.begin(gpa, console.screen, @ptrCast(@alignCast(in[from .. to - (to - from) % 2])));
    return line;
}

/// The answer with `out` read. A Ctrl+Z that comes first is the end of the
/// input to who asked for that.
fn finish(console: *Console, request: *Request, out: []const u8) void {
    const body = request.body(bodies.Read);
    const ended = body.ctrl_z != 0 and console.input.modes.processed and out.len != 0 and out[0] == 0x1A;
    body.bytes = if (ended) 0 else @intCast(out.len);
    request.answer.information = body.bytes;
}

/// The input's modes as `GetConsoleMode` gives them.
pub fn mode(console: *const Console) u32 {
    var m = console.input.modes;
    if (!m.extended) {
        m.insert = false;
        m.quick_edit = false;
        m.auto_position = false;
    }
    return @bitCast(m);
}

const known: u32 = @bitCast(Input.Modes{ .window = true, .insert = true, .quick_edit = true, .extended = true, .auto_position = true, .vt = true });

/// The modes are set even where the call fails.
pub fn setMode(console: *Console, value: u32) Status {
    const input = &console.input;
    const old = input.modes;
    var new: Input.Modes = @bitCast(value);
    // `ENABLE_EXTENDED_FLAGS` and the modes it says are meant
    if (new.insert or new.quick_edit or new.extended or new.auto_position) {
        new.extended = true;
    } else {
        new.insert = old.insert;
        new.quick_edit = old.quick_edit;
        new.auto_position = old.auto_position;
    }
    input.modes = new;
    if (new.wantsMouse() != old.wantsMouse()) host.send(console.screen, if (new.wantsMouse()) "\x1b[?1003;1006h" else "\x1b[?1003;1006l");
    if (value & ~known != 0 or (new.echo and !new.line)) return .invalid_parameter;
    return .success;
}
