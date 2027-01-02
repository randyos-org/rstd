//! The console calls that ask for or set one thing of the console: modes,
//! code pages, the cursor, attributes, sizes, the title. Each has its
//! answer in the call's own body, but for the title.
//! Learned from microsoft/terminal's `src/host/getset.cpp` and
//! `src/server/ApiDispatchers.cpp`.
const std = @import("std");
const rstd = @import("rstd");
const attributes = @import("attributes.zig");
const bodies = @import("bodies.zig");
const codepage = @import("codepage.zig");
const host = rstd.vt.host;
const messages = @import("messages.zig");
const reads = @import("reads.zig");
const Console = @import("Console.zig");
const Driver = @import("Driver.zig");
const Request = @import("Request.zig");
const Wanted = @import("object.zig").Wanted;

const Allocator = std.mem.Allocator;
const Status = messages.Status;

pub fn getMode(console: *Console, request: *Request) Status {
    const object = request.object() orelse return .invalid_handle;
    if (!object.read) return .access_denied;
    request.body(bodies.Mode).mode = if (object.kind == .input) reads.mode(console) else console.bufferOf(object).outputMode();
    return .success;
}

pub fn setMode(console: *Console, request: *Request) Status {
    const object = request.object() orelse return .invalid_handle;
    if (!object.write) return .access_denied;
    if (object.kind == .input) return reads.setMode(console, request.body(bodies.Mode).mode);
    return if (console.bufferOf(object).setOutputMode(request.body(bodies.Mode).mode)) .success else .invalid_parameter;
}

pub fn getCodePage(console: *Console, request: *Request) Status {
    const body = request.body(bodies.GetCodePage);
    body.code_page = if (body.output != 0) console.output_page else console.input.page;
    return .success;
}

pub fn setCodePage(console: *Console, request: *Request) Status {
    const body = request.body(bodies.SetCodePage);
    if (!codepage.isValid(body.code_page)) return .invalid_parameter;
    if (body.output != 0) console.output_page = body.code_page else console.input.page = body.code_page;
    return .success;
}

/// The languages of the East Asian code pages; none for the others.
pub fn getLangId(console: *Console, request: *Request) Status {
    request.body(bodies.LangId).id = switch (console.output_page) {
        932 => 0x0411,
        936 => 0x0804,
        949 => 0x0412,
        950 => 0x0404,
        else => return .not_supported,
    };
    return .success;
}

pub fn getCursor(console: *Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const body = request.body(bodies.Cursor);
    const buffer = console.bufferOf(request.object());
    body.size = buffer.cursor_size;
    body.visible = @intFromBool(buffer.screen.modes.cursor_visible);
    return .success;
}

pub fn setCursor(console: *Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const body = request.body(bodies.Cursor);
    if (body.size < 1 or body.size > 100) return .invalid_parameter;
    const buffer = console.bufferOf(request.object());
    buffer.cursor_size = body.size;
    buffer.setCursorVisible(body.visible != 0);
    return .success;
}

pub fn setCursorPosition(console: *Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const at = request.body(bodies.Size).size;
    const size = console.size();
    if (at.X < 0 or at.Y < 0 or at.X >= size.X or at.Y >= size.Y) return .invalid_parameter;
    host.setCursor(console.bufferOf(request.object()).screen, @intCast(at.X), @intCast(at.Y));
    return .success;
}

pub fn setTextAttribute(console: *Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const value = request.body(bodies.TextAttribute).attributes;
    if (value & ~attributes.valid != 0) return .invalid_parameter;
    console.bufferOf(request.object()).setAttributes(value);
    return .success;
}

/// The buffer is the window: there is nothing to scroll back to for a
/// program, as in the pseudo consoles of Windows' newer hosts.
pub fn getScreenBufferInfo(console: *Console, request: *Request) Status {
    const status = Wanted.output_read.check(request.object());
    if (status != .success) return status;
    const body = request.body(bodies.ScreenBufferInfo);
    const buffer = console.bufferOf(request.object());
    const size = console.size();
    body.* = .{
        .size = size,
        .cursor = .{ .X = Console.coordinate(buffer.screen.cursor.column), .Y = Console.coordinate(buffer.screen.cursor.row) },
        .scroll = .{ .X = 0, .Y = 0 },
        .attributes = attributes.fromStyle(host.pen(buffer.screen)),
        .window = size,
        .max_window = size,
        .popup_attributes = buffer.popup_attributes,
        .fullscreen = 0,
        .colors = console.colors,
    };
    return .success;
}

pub fn getLargestWindowSize(console: *Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    request.body(bodies.Size).size = console.size();
    return .success;
}

pub fn getTitle(console: *Console, request: *Request, gpa: Allocator) Request.DataError!Status {
    const body = request.body(bodies.GetTitle);
    const out = try request.output(gpa);
    const title = try console.titleNow(gpa, body.original != 0);
    if (body.unicode != 0) {
        const units: []u16 = @ptrCast(out[0 .. out.len & ~@as(usize, 1)]);
        body.length = @intCast(title.len);
        const n = @min(units.len, title.len);
        // the last unit is the end's, where there is one
        @memcpy(units[0..@min(n, units.len -| 1)], title[0..@min(n, units.len -| 1)]);
        request.answer.information = n * 2;
        return .success;
    }
    const need = codepage.fromWide(console.input.page, title, &.{});
    // no length is given where it does not fit
    body.length = 0;
    if (need != 0 and need <= out.len) {
        _ = codepage.fromWide(console.input.page, title, out);
        body.length = @intCast(need);
        request.answer.information = @min(out.len, need + 1);
    } else if (out.len != 0) {
        request.answer.information = 1;
    }
    return .success;
}

pub fn setTitle(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Request.DataError!Status {
    const in = try request.input(gpa, driver);
    if (request.body(bodies.SetTitle).unicode != 0) {
        try console.setTitle(gpa, @ptrCast(in[0 .. in.len & ~@as(usize, 1)]));
    } else {
        const units = try gpa.alloc(u16, in.len);
        defer gpa.free(units);
        try console.setTitle(gpa, units[0..codepage.toWide(console.input.page, in, units)]);
    }
    return .success;
}
