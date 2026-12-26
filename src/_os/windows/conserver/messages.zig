//! What the console driver (ConDrv) and a console's server send each other,
//! in the layout of microsoft/terminal's `dep/Console/condrv.h` (the commit
//! in `upstream.txt`), and what a call's arguments start with
//! (`dep/Console/conmsgl1.h`, `CONSOLE_MSG_HEADER`).
const win32 = @import("win32");

const HANDLE = win32.foundation.HANDLE;
const LUID = win32.foundation.LUID;
const COORD = win32.system.console.COORD;

/// What a message is.
pub const Kind = enum(u32) {
    /// A process joins the console.
    connect = 1,
    /// A process has left it.
    disconnect = 2,
    /// An input or an output is opened (`CreateObject` follows).
    create_object = 3,
    close_object = 4,
    /// `WriteFile` on an output.
    raw_write = 5,
    /// `ReadFile` on the input.
    raw_read = 6,
    /// A console function (`calls.Call`), whose `CallHeader` follows.
    call = 7,
    /// `FlushFileBuffers`.
    raw_flush = 8,
    _,
};

/// The head of every message (`CD_IO_DESCRIPTOR`).
pub const Descriptor = extern struct {
    /// Names the message in its answer.
    id: LUID,
    /// The server's number for the client; its process ID in `connect`.
    process: usize,
    /// The server's number for the object; the thread ID in `connect`.
    object: usize,
    kind: Kind,
    /// Bytes the client sends and takes, a call's header and body included.
    input_size: u32,
    output_size: u32,
    reserved: u32,
};

/// The head of a call.
pub const CallHeader = extern struct {
    number: u32,
    /// Bytes of the call's body (`bodies`), which follows.
    body_size: u32,
};

/// The kinds of object a client opens.
pub const ObjectType = enum(u32) {
    /// `CONIN$`.
    input = 1,
    /// `CONOUT$`: the output shown.
    output = 2,
    /// `CreateConsoleScreenBuffer`.
    new_output = 3,
    /// `\Device\ConDrv\Console`: by the access asked for.
    generic = 4,
    _,
};

/// What follows the head of `create_object` (`CD_CREATE_OBJECT_INFORMATION`).
pub const CreateObject = extern struct {
    type: ObjectType,
    share: u32,
    access: u32,
    /// For a `new_output`.
    buffer: CreateBuffer,
};

/// `CONSOLE_CREATESCREENBUFFER_MSG`.
pub const CreateBuffer = extern struct { flags: u32, bitmap_length: u32, usage: u32 };

/// The longest body kept with a message; the longest there is, that of
/// `get_screen_buffer_info`, has 92 bytes.
pub const max_body = 256;

/// A message as the server's loop takes it.
pub const Message = extern struct {
    descriptor: Descriptor,
    u: extern union {
        call: extern struct {
            header: CallHeader,
            body: [max_body]u8 align(8),
        },
        create: CreateObject,
    },
};

/// What a program that connects says of itself, its call's whole input
/// (`CONSOLE_SERVER_MSG`). Lengths are in bytes, without the 0 after each text.
pub const ConnectInfo = extern struct {
    icon_id: u32,
    hot_key: u32,
    startup_flags: u32,
    fill_attribute: u16,
    show_window: u16,
    buffer_size: COORD,
    window_size: COORD,
    window_origin: COORD,
    process_group: u32,
    console_app: u8,
    window_visible: u8,
    title_length: u16,
    title: [261]u16,
    exe_length: u16,
    exe: [128]u16,
    folder_length: u16,
    folder: [261]u16,
};

/// The answer to `connect`: the server's numbers for the client and for the
/// input and output it starts with (`CD_CONNECTION_INFORMATION`).
pub const Connection = extern struct {
    process: usize,
    input: usize,
    output: usize,
};

/// Bytes of this process, for or from a place in the client's
/// (`CD_IO_BUFFER_DESCRIPTOR`).
pub const Buffer = extern struct {
    data: ?*anyopaque = null,
    size: u32 = 0,
    offset: u32 = 0,
};

/// An answer (`CD_IO_COMPLETE`).
pub const Complete = extern struct {
    id: LUID,
    status: Status = .success,
    status_padding: u32 = 0,
    /// The call's count, or a new object's number.
    information: usize = 0,
    write: Buffer = .{},
};

/// The NT status of an answer, which the client's functions turn into their
/// last error.
pub const Status = enum(u32) {
    success = 0,
    /// Its thread was alerted: a wait given up as its handle is closed.
    alerted = 0x101,
    /// No answer yet (kept here, never sent).
    pending = 0x103,
    unsuccessful = 0xC0000001,
    not_implemented = 0xC0000002,
    invalid_handle = 0xC0000008,
    invalid_parameter = 0xC000000D,
    no_memory = 0xC0000017,
    access_denied = 0xC0000022,
    buffer_too_small = 0xC0000023,
    /// `ERROR_GEN_FAILURE` and `ERROR_BUFFER_OVERFLOW` as statuses.
    general_failure = 0xC007001F,
    buffer_overflow = 0xC007006F,
    thread_is_terminating = 0xC000004B,
    illegal_function = 0xC00000AF,
    not_supported = 0xC00000BB,
    _,
};

/// A piece of a message's input or output (`CD_IO_OPERATION`).
pub const Operation = extern struct {
    id: LUID,
    buffer: Buffer,
};

/// What a server registers with (`CD_IO_SERVER_INFORMATION`).
pub const ServerInformation = extern struct {
    /// Set while there is input: what a client waits on that waits on the
    /// console's input handle.
    input_event: ?HANDLE,
};

/// The value of `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE`, which `HPCON` points
/// to (`src/winconpty/winconpty.h`, `PseudoConsole`; "part of an ABI shared
/// with the rest of the operating system").
pub const PseudoConsole = extern struct {
    /// The host's pipe for sizes; not used by Windows itself.
    signal: ?HANDLE = null,
    /// The console's reference, which the process started takes.
    reference: ?HANDLE,
    /// The host's process.
    process: ?HANDLE = null,
};

/// The driver's control codes a server uses: `FILE_DEVICE_CONSOLE` (0x50),
/// any access, a function and a method.
pub const Control = enum(u32) {
    /// Gives the last answer, if any, and waits for the next message.
    read_io = code(1, .out_direct),
    /// Answers a message outside `read_io`.
    complete_io = code(2, .neither),
    /// Reads a message's input.
    read_input = code(3, .neither),
    /// Writes a message's output before its answer.
    write_output = code(4, .neither),
    set_server_information = code(7, .neither),
    get_server_pid = code(8, .neither),
};

const Method = enum(u2) { out_direct = 2, neither = 3 };

fn code(function: u32, method: Method) u32 {
    return 0x50 << 16 | function << 2 | @as(u32, @backingInt(method));
}

test {
    _ = @import("_test/messages.zig");
}
