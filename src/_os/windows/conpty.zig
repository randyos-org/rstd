//! Where a pseudo console's calls and its host come from: Windows' own
//! (`kernel32.dll` and System32's `conhost.exe`), or Microsoft's newer pair
//! shipped with the program, `conpty.dll` and the `OpenConsole.exe` it
//! starts from its own folder (`build/conpty`). The newer host honors
//! `pseudoconsole.Widths`; its calls take what `kernel32`'s take
//! (microsoft/terminal's `src/winconpty/winconpty.cpp`).

const std = @import("std");
const win32 = @import("win32");
const dll = @import("../../dll.zig");
const L = @import("../../bytes.zig").L;

const kernel32 = win32.kernel32;

/// `packaged` is the pair shipped with the program, `system` Windows' own.
pub const Host = @import("../../pty/__root__.zig").Host;

pub const Api = struct {
    host: Host,
    create: *const @TypeOf(kernel32.CreatePseudoConsole),
    resize: *const @TypeOf(kernel32.ResizePseudoConsole),
    close: *const @TypeOf(kernel32.ClosePseudoConsole),

    pub const system: Api = .{
        .host = .system,
        .create = &kernel32.CreatePseudoConsole,
        .resize = &kernel32.ResizePseudoConsole,
        .close = &kernel32.ClosePseudoConsole,
    };

    /// The calls of the `conpty.dll` at `path`, which stays loaded; a bare
    /// name is searched for as Windows does. Null where it does not load or
    /// lacks one. It runs Windows' own host if no `OpenConsole.exe` is
    /// beside it, which `packaged` checks and this does not.
    pub fn open(path: [:0]const u16) ?Api {
        var lib: dll.WinDll = .{ .handle = kernel32.LoadLibraryExW(path, null, .{}) orelse return null };
        return .{
            .host = .packaged,
            .create = lib.lookup(@FieldType(Api, "create"), "ConptyCreatePseudoConsole") orelse return null,
            .resize = lib.lookup(@FieldType(Api, "resize"), "ConptyResizePseudoConsole") orelse return null,
            .close = lib.lookup(@FieldType(Api, "close"), "ConptyClosePseudoConsole") orelse return null,
        };
    }

    /// The pair in `folder`, or in the folder `conpty` beside the program if
    /// null; null where either file is missing.
    pub fn packaged(folder: ?[]const u8) ?Api {
        var buf: [std.os.windows.PATH_MAX_WIDE:0]u16 = undefined;
        var n: usize = 0;
        if (folder) |f| {
            if (f.len > buf.len) return null;
            n = std.unicode.utf8ToUtf16Le(&buf, f) catch return null;
            std.mem.replaceScalar(u16, buf[0..n], '/', '\\');
        } else {
            const len = kernel32.GetModuleFileNameW(null, &buf, buf.len);
            if (len == 0 or len >= buf.len) return null;
            n = std.mem.findScalarLast(u16, buf[0..len], '\\') orelse return null;
            n = (join(&buf, n, L("\\conpty")) orelse return null).len;
        }
        const exe = join(&buf, n, L("\\OpenConsole.exe")) orelse return null;
        if (kernel32.GetFileAttributesW(exe) == win32.storage.file_system.INVALID_FILE_ATTRIBUTES) return null;
        return open(join(&buf, n, L("\\conpty.dll")) orelse return null);
    }
};

/// `buf[0..n]` with `tail` after it, or null where it does not fit.
fn join(buf: *[std.os.windows.PATH_MAX_WIDE:0]u16, n: usize, tail: []const u16) ?[:0]u16 {
    const end = n + tail.len;
    if (end > buf.len) return null;
    @memcpy(buf[n..end], tail);
    buf[end] = 0;
    return buf[0..end :0];
}
