//! A pseudo terminal: a program run on a terminal of ours, whose output is
//! read from it as the bytes a terminal draws and whose keys are written to
//! it. `Pty` is the system's: on Windows its pseudo console in a job
//! (`src/_os/windows/pty.zig`, on `rstd.windows.conpty`), on Linux
//! and macOS its pseudo terminal (`src/_os/posix/pty.zig`, compile-checked
//! only so far), and `void` elsewhere.
//!
//! The calls block; a terminal reads on a thread of its own, writes on
//! another, and waits for the program on a third. Each back end has:
//!
//! - `open(size) OpenError!Pty`, or `openWith(size, options)`; `spawn(self, gpa, command_line, cwd, env)`
//!   starts the program, once: a command line as Windows takes it, run by
//!   `/bin/sh -c` on POSIX;
//! - `host(self) Host`, the console host in use;
//! - `read(self, buf) usize`, 0 once the terminal is hung up and its output
//!   read; `write(self, bytes) WriteError!void`;
//! - `resize(self, size)`, until it is hung up;
//! - `wait(self)` until the program ends; `exitCode(self) ?u32` once it has;
//! - `kill(self)`, which ends the program and what it started;
//! - `hangUp(self)`, which ends the output once what is left is read (on
//!   Windows 10 it waits for the reader, so a thread must be reading);
//! - `close(self)`, which kills, hangs up if not done, and frees it all.
//!
//! On Windows alone: `programs(self, gpa)`, the IDs of the processes in the
//! terminal, and `reading(self) Reading`.
//!
//! The host `server` has no bytes to read: it writes what programs write into
//! the caller's screen (`Shared`), answers from it, and gives it its size in
//! `resize`; `read` is 0 at once, and what the screen answers (`takeReplies`)
//! is taken by the host. `write` is as for the others.

const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");

/// A terminal's size in cells.
pub const Size = struct { columns: u16, rows: u16 };

/// A variable to add to the program's environment, or to replace.
pub const Var = rstd.windows.environment.Var;

/// The program's environment: `base` with `changes` added or replaced.
pub const Env = struct {
    base: *const std.process.Environ.Map,
    changes: []const Var = &.{},
};

/// How the terminal's host measures the program's text, where the system
/// lets it be chosen (Windows' pseudo console, by its creation flags); the
/// POSIX pseudo terminal leaves it to the terminal. `graphemes` counts as
/// libghostty-vt does with mode 2027 on; `host` leaves it to the host;
/// `wcswidth` and `console` are the host's older ways.
pub const Widths = enum { host, graphemes, wcswidth, console };

/// The program that keeps the terminal: Windows' own console host
/// (`system`; on POSIX the system's pseudo terminal), which ignores `Widths`
/// as of build 26300, or `server`, rstd's own on Windows (`rstd.windows.conserver`), a thread of
/// this process, which needs `Options.shared`.
pub const Host = enum { system, server };

pub const Shared = @import("Shared.zig");

/// Whether a program waits for input by a call that waits, as `cmd` and
/// PowerShell do at their prompts. One that did so `before`, but not `now`, is
/// at work; of one that `never` did, as those of Cygwin, which ask again and
/// again, nothing is known. `unknown` with the host `system`.
pub const Reading = enum { unknown, never, before, now };

pub const Options = struct {
    widths: Widths = .graphemes,
    /// Windows only.
    host: Host = .system,
    /// The screen the host `server` writes into; the other takes none.
    shared: ?Shared = null,
};

pub const OpenError = error{CannotOpen};

pub const SpawnError = std.mem.Allocator.Error || error{
    /// The command line, the folder or a variable is not valid UTF-8 (on
    /// Windows) or holds a zero byte.
    InvalidText,
    /// A variable's name is empty or holds `=`.
    InvalidName,
    /// A program was started on this terminal before.
    AlreadyStarted,
    CannotStart,
};

pub const WriteError = error{
    /// The terminal was hung up, or the program closed its end.
    Closed,
};

pub const has_pty = switch (sysinfo.target.os.tag) {
    .windows, .linux, .macos => true,
    else => false,
};

/// The system's pseudo terminal, or `void` where there is none.
pub const Pty = switch (sysinfo.target.os.tag) {
    .windows => @import("../_os/windows/pty.zig").Pty,
    .linux, .macos => @import("../_os/posix/pty.zig").Pty,
    else => void,
};

test {
    _ = Shared;
    _ = @import("_test/pty.zig");
    _ = @import("_test/server.zig");
}
