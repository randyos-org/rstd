//! The server's numbers for what clients open: what it is and how it may be
//! used, all in the number.
const Buffer = @import("Buffer.zig");
const messages = @import("messages.zig");

pub const Object = packed struct(usize) {
    kind: Kind,
    read: bool,
    write: bool,
    /// The screen buffer, for an output.
    buffer: Buffer.Number = Buffer.main,
    /// Tells one opened apart from another.
    serial: Serial = 0,

    pub const Serial = @Int(.unsigned, @bitSizeOf(usize) - 4 - @bitSizeOf(Buffer.Number));

    pub const Kind = enum(u2) { none, input, output, _ };

    /// Null for the number of no object.
    pub fn of(number: usize) ?Object {
        const self: Object = @bitCast(number);
        return if (self.kind == .input or self.kind == .output) self else null;
    }

    pub fn id(self: Object) usize {
        return @bitCast(self);
    }

    /// The object of `kind` with the access asked for (`GENERIC_READ` and
    /// `GENERIC_WRITE`).
    pub fn with(kind: Kind, access: u32, serial: Serial) Object {
        return .{ .kind = kind, .read = access & generic_read != 0, .write = access & generic_write != 0, .serial = serial };
    }
};

pub const generic_read: u32 = 0x80000000;
pub const generic_write: u32 = 0x40000000;

/// What a call wants of its handle.
pub const Wanted = enum {
    input_read,
    input_write,
    output_read,
    output_write,

    /// `success` where `object` is that.
    pub fn check(self: Wanted, object: ?Object) messages.Status {
        const o = object orelse return .invalid_handle;
        const allowed = switch (self) {
            .input_read, .output_read => o.read,
            .input_write, .output_write => o.write,
        };
        if (!allowed) return .access_denied;
        const kind: Object.Kind = switch (self) {
            .input_read, .input_write => .input,
            .output_read, .output_write => .output,
        };
        return if (o.kind == kind) .success else .invalid_handle;
    }
};
