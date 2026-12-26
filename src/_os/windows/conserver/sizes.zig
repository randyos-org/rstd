//! The console calls that set the size of the screen. The terminal has the
//! say over it: a program that asks for another that could be is told yes,
//! as by a terminal that does not resize itself, and finds the size as it
//! was. Learned from microsoft/terminal's `src/host/getset.cpp`.
const std = @import("std");
const win32 = @import("win32");
const attributes = @import("attributes.zig");
const bodies = @import("bodies.zig");
const messages = @import("messages.zig");
const Console = @import("Console.zig");
const Request = @import("Request.zig");
const Wanted = @import("object.zig").Wanted;

const Status = messages.Status;
const max = std.math.maxInt(i16);

pub fn setScreenBufferSize(console: *Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const wanted = request.body(bodies.Size).size;
    const now = console.size();
    if (wanted.X < now.X or wanted.Y < now.Y or wanted.X == max or wanted.Y == max) return .invalid_parameter;
    return .success;
}

pub fn setWindowInfo(console: *Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const body = request.body(bodies.WindowInfo);
    const by = body.window;
    // else it says how far each edge moves
    const now: win32.system.console.COORD = if (body.absolute != 0) .{ .X = 1, .Y = 1 } else console.size();
    const right = @as(i32, by.Right) + now.X - 1;
    const bottom = @as(i32, by.Bottom) + now.Y - 1;
    return if (right < by.Left or bottom < by.Top) .invalid_parameter else .success;
}

/// All that there is to set at once: the attributes and the colors.
pub fn setScreenBufferInfo(console: *Console, request: *Request) Status {
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const body = request.body(bodies.ScreenBufferInfo);
    for ([_]i16{ body.size.X, body.size.Y }) |v| if (v == 0 or v == max) return .invalid_parameter;
    console.colors = body.colors;
    const buffer = console.bufferOf(request.object());
    buffer.popup_attributes = body.popup_attributes;
    buffer.setAttributes(body.attributes & attributes.valid);
    return .success;
}
