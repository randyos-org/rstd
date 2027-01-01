//! Text on the clipboard of the target's OS, as UTF-8 with `\n` line ends.
//! Windows (`_os/windows/clipboard.zig`) and macOS (`_os/macos/clipboard.zig`)
//! have one. Elsewhere every call reports `Unsupported`: a Wayland clipboard
//! belongs to a seat of the program's own connection, which rstd does not
//! have yet.

const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");

const os_tag = sysinfo.target.os.tag;

const impl = switch (os_tag) {
    .windows => @import("_os/windows/clipboard.zig"),
    .macos => @import("_os/macos/clipboard.zig"),
    else => void,
};

/// Whether this target has a clipboard these calls reach.
pub const supported = impl != void;

/// The window that takes or reads the clipboard: on Windows an `HWND`, or
/// null for the program's task. Other systems do not ask for one.
pub const Owner = switch (os_tag) {
    .windows => ?win32.foundation.HWND,
    else => ?*anyopaque,
};

pub const Options = struct {
    owner: Owner = null,
};

pub const SetError = error{ InvalidUtf8, ClipboardBusy, SetFailed, OutOfMemory, Unsupported };
pub const GetError = error{ InvalidUtf16, ClipboardBusy, OutOfMemory, Unsupported };

/// Puts `text` on the clipboard, in place of what it held.
pub fn setText(gpa: std.mem.Allocator, text: []const u8, options: Options) SetError!void {
    return switch (os_tag) {
        .windows => impl.setText(gpa, options.owner, text),
        .macos => impl.setText(gpa, text),
        else => error.Unsupported,
    };
}

/// Whether the clipboard holds text; false where there is no clipboard.
pub fn hasText() bool {
    return switch (os_tag) {
        .windows, .macos => impl.hasText(),
        else => false,
    };
}

/// The clipboard's text, allocated with `gpa`; null when it holds none.
pub fn getText(gpa: std.mem.Allocator, options: Options) GetError!?[]u8 {
    return switch (os_tag) {
        .windows => impl.getText(gpa, options.owner),
        .macos => impl.getText(gpa),
        else => error.Unsupported,
    };
}
