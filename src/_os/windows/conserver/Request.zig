//! One message of a client's with its data: the bytes that follow a call's
//! body are read as asked for, and those the client gets are written as it
//! is answered. It stays while its call waits.
const std = @import("std");
const Driver = @import("Driver.zig");
const Line = @import("Line.zig");
const Object = @import("object.zig").Object;
const Call = @import("calls.zig").Call;
const messages = @import("messages.zig");

const Request = @This();
const Allocator = std.mem.Allocator;
const Status = messages.Status;

/// Bytes kept for the next message; larger buffers are freed.
const keep = 128 * 1024;

message: messages.Message = undefined,
answer: messages.Complete = undefined,
/// Bytes of the call's header and body, and of the body alone; 0 for a read
/// or write by a file function.
input_offset: u32 = 0,
output_offset: u32 = 0,
/// What is asked, for a read, write or flush by a file function too.
call: Call = undefined,
/// Bytes of the input a write has written.
done: usize = 0,
/// The line a read in line mode edits.
line: ?*Line = null,
in: std.ArrayListAligned(u8, .@"8") = .empty,
has_input: bool = false,
out: std.ArrayListAligned(u8, .@"8") = .empty,
has_output: bool = false,

pub fn deinit(self: *Request, gpa: Allocator) void {
    self.dropLine(gpa);
    self.in.deinit(gpa);
    self.out.deinit(gpa);
}

fn dropLine(self: *Request, gpa: Allocator) void {
    const line = self.line orelse return;
    line.deinit(gpa);
    gpa.destroy(line);
    self.line = null;
}

/// Ready for the message just taken.
pub fn begin(self: *Request, gpa: Allocator) void {
    self.answer = .{ .id = self.message.descriptor.id };
    self.input_offset = 0;
    self.output_offset = 0;
    self.done = 0;
    self.dropLine(gpa);
    self.has_input = false;
    self.has_output = false;
    if (self.in.capacity > keep) self.in.clearAndFree(gpa) else self.in.clearRetainingCapacity();
    if (self.out.capacity > keep) self.out.clearAndFree(gpa) else self.out.clearRetainingCapacity();
}

/// The call's body, which the client gets back; `calls.Call.bodySize` of it
/// is there.
pub fn body(self: *Request, comptime T: type) *T {
    return @ptrCast(&self.message.u.call.body);
}

/// What the client's handle stands for; null for a call without one.
pub fn object(self: *const Request) ?Object {
    return Object.of(self.message.descriptor.object);
}

pub const DataError = error{Failed} || Allocator.Error;

/// The bytes that follow the body.
pub fn input(self: *Request, gpa: Allocator, driver: *const Driver) DataError![]align(8) u8 {
    if (!self.has_input) {
        try self.in.resize(gpa, self.message.descriptor.input_size - self.input_offset);
        try driver.readInput(&self.message, self.input_offset, self.in.items);
        self.has_input = true;
    }
    return self.in.items;
}

/// The room the client has for bytes after the body, zeros at first. Of
/// them it gets `answer.information`.
pub fn output(self: *Request, gpa: Allocator) DataError![]align(8) u8 {
    if (!self.has_output) {
        if (self.message.descriptor.output_size < self.output_offset) return error.Failed;
        try self.out.resize(gpa, self.message.descriptor.output_size - self.output_offset);
        @memset(self.out.items, 0);
        self.has_output = true;
    }
    return self.out.items;
}

/// Writes what the client gets after the body, before the answer.
pub fn sendOutput(self: *Request, driver: *const Driver, from: Driver.From) void {
    if (!self.has_output or self.answer.status != .success) return;
    const n = @min(self.answer.information, self.out.items.len);
    if (n != 0) driver.writeOutput(from, &self.message, self.output_offset, self.out.items[0..n]) catch {};
}
