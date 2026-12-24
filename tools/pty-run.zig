//! `pty-run <host> <columns>x<rows> <script> <out> <command line>`: runs a
//! program on one of `rstd.pty`'s console hosts (`packaged`, `system`,
//! `server`), types what the script says and writes what its screen shows to
//! `<out>`, so that the hosts can be compared with real programs. On `server`
//! the console calls the program made go to `<out>.calls`: how often each,
//! with which answer, and then one by one.
//!
//! The environment `PTY_RUN_CONPTY` names the folder of the packaged host.
//! With `PTY_RUN_QUIET` set no calls are written, for measuring. A line of the
//! script is one of these; an empty one or one with `#` is passed over:
//!
//!     type <text>       each character as its key, as key records
//!     press <key> ...   `enter`, `up`, `f7`, `ctrl+c`, `ctrl+shift+left`
//!     send <text>       bytes as they are, with Zig's escapes
//!     wait <text>       until a line of the screen has it, 15 s at most
//!     gone <text>       until no line has it
//!     idle [ms]         until nothing has changed for so long (400)
//!     sleep <ms>
//!     spin <us>         the same without giving up the processor, so that what
//!                       follows does not come with the system's timer
//!     size <columns>x<rows>
//!     dump <name>       the screen, with its colors
//!     lines <name>      its text and the history above it
//!     end               waits for the program's end
//!
//! Windows only, without a window; the program is ended with the script.

const std = @import("std");
const rstd = @import("rstd");

const pty = rstd.pty;
const conserver = rstd.windows.conserver;
const Screen = rstd.vt.Screen;
const user32 = rstd.win32.user32;
const Io = std.Io;

const Runner = struct {
    gpa: std.mem.Allocator,
    io: Io,
    screen: Screen,
    lock: Io.Mutex = .init,
    p: pty.Pty = undefined,
    out: *Io.Writer,
    failures: usize = 0,

    fn read(self: *Runner) void {
        var buf: [1 << 16]u8 = undefined;
        while (true) {
            const n = self.p.read(&buf);
            if (n == 0) return;
            var replies: [Screen.max_replies]u8 = undefined;
            self.lock.lockUncancelable(self.io);
            self.screen.feed(buf[0..n]);
            const r = self.screen.takeReplies(&replies);
            self.lock.unlock(self.io);
            if (r.len != 0) self.p.write(r) catch {};
        }
    }

    fn sleep(self: *Runner, ms: i64) !void {
        try self.io.sleep(.fromMilliseconds(ms), .awake);
    }

    fn version(self: *Runner) u64 {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        return self.screen.version;
    }

    fn idle(self: *Runner, ms: i64) !void {
        var last = self.version();
        var still: i64 = 0;
        var all: i64 = 0;
        while (still < ms) : (still += 20) {
            try self.sleep(20);
            all += 20;
            const now = self.version();
            if (now != last) still = 0;
            last = now;
            if (all > 20_000) return self.fail("still changing", "");
        }
    }

    fn fail(self: *Runner, what: []const u8, text: []const u8) !void {
        self.failures += 1;
        try self.out.print("!! {s}: {s}\n", .{ what, text });
        std.debug.print("!! {s}: {s}\n", .{ what, text });
        try self.dump("then", true);
    }

    fn has(self: *Runner, text: []const u8) !bool {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        for (0..self.screen.rows) |r| {
            const line = try lineText(self.gpa, self.screen.row(@intCast(r)));
            defer self.gpa.free(line);
            if (std.mem.find(u8, line, text) != null) return true;
        }
        return false;
    }

    fn wait(self: *Runner, text: []const u8, there: bool) !void {
        for (0..750) |_| {
            if (try self.has(text) == there) return;
            try self.sleep(20);
        }
        try self.fail(if (there) "never there" else "never gone", text);
    }

    fn write(self: *Runner, bytes: []const u8) !void {
        self.p.write(bytes) catch return self.fail("closed", bytes);
    }

    /// A key record, as a terminal sends it that was asked for them.
    fn record(self: *Runner, code: u16, unit: u16, down: bool, state: u32) !void {
        var buf: [64]u8 = undefined;
        const scan = user32.MapVirtualKeyW(code, .K_TO_VSC);
        try self.write(try std.mem.print(&buf, "\x1b[{d};{d};{d};{d};{d};1_", .{ code, scan, unit, @intFromBool(down), state }));
    }

    const Mods = struct { shift: bool = false, ctrl: bool = false, alt: bool = false };

    fn key(self: *Runner, code: u16, unit: u16, mods: Mods) !void {
        const held = [_]struct { bool, u16, u32 }{ .{ mods.ctrl, 0x11, 0x8 }, .{ mods.alt, 0x12, 0x2 }, .{ mods.shift, 0x10, 0x10 } };
        var state: u32 = if (code >= 0x21 and code <= 0x2E) 0x100 else 0;
        for (held) |h| if (h[0]) {
            state |= h[2];
            try self.record(h[1], 0, true, state & 0xFF);
        };
        try self.record(code, unit, true, state);
        try self.record(code, unit, false, state);
        for (held) |h| if (h[0]) {
            state &= ~h[2];
            try self.record(h[1], 0, false, state & 0xFF);
        };
    }

    fn typeText(self: *Runner, text: []const u8) !void {
        var it = (try std.unicode.Utf8View.init(text)).iterator();
        while (it.nextCodepoint()) |char| {
            var units: [2]u16 = undefined;
            var utf8: [4]u8 = undefined;
            const n = try std.unicode.utf8ToUtf16Le(&units, utf8[0..try std.unicode.utf8Encode(char, &utf8)]);
            for (units[0..n]) |u| {
                const v: u16 = @bitCast(user32.VkKeyScanW(u));
                if (v == 0xFFFF) try self.key(0, u, .{}) else try self.key(v & 0xFF, u, .{ .shift = v & 0x100 != 0, .ctrl = v & 0x200 != 0, .alt = v & 0x400 != 0 });
            }
        }
    }

    fn press(self: *Runner, name: []const u8) !void {
        var mods: Mods = .{};
        var rest = name;
        while (std.mem.findScalar(u8, rest, '+')) |i| : (rest = rest[i + 1 ..]) {
            const m = std.meta.stringToEnum(enum { ctrl, alt, shift }, rest[0..i]) orelse return self.fail("no key", name);
            switch (m) {
                .ctrl => mods.ctrl = true,
                .alt => mods.alt = true,
                .shift => mods.shift = true,
            }
        }
        if (rest.len == 1) {
            const upper = std.ascii.toUpper(rest[0]);
            const unit: u16 = if (mods.ctrl and !mods.alt and std.ascii.isAlphabetic(upper)) upper - 0x40 else if (mods.ctrl) 0 else rest[0];
            const v: u16 = @bitCast(user32.VkKeyScanW(rest[0]));
            return self.key(v & 0xFF, unit, mods);
        }
        if (rest[0] == 'f') if (std.fmt.parseInt(u16, rest[1..], 10)) |n| return self.key(0x6F + n, 0, mods) else |_| {};
        for (named) |k| if (std.mem.eql(u8, k[0], rest)) {
            const unit: u16 = if (k[1] == 8 and mods.ctrl) 0x7F else if (k[1] == '\r' and mods.ctrl) '\n' else k[2];
            return self.key(k[1], unit, mods);
        };
        return self.fail("no key", name);
    }

    fn resize(self: *Runner, text: []const u8) !void {
        const size = try parseSize(text);
        if (self.p.host() != .server) {
            self.lock.lockUncancelable(self.io);
            defer self.lock.unlock(self.io);
            try self.screen.resize(size.columns, size.rows);
        }
        self.p.resize(size);
    }

    fn dump(self: *Runner, name: []const u8, colors: bool) !void {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        const s = &self.screen;
        const m = s.modes;
        try self.out.print("== {s}\nsize {d}x{d} cursor {d},{d} title \"{s}\"\nmodes {any}\n", .{ name, s.columns, s.rows, s.cursor.column, s.cursor.row, s.title(), m });
        const count = s.lineCount();
        const from = if (colors) count - s.rows else 0;
        for (from..count) |i| {
            const line = try lineText(self.gpa, s.line(i));
            defer self.gpa.free(line);
            try self.out.print("{d:>3}|{s}\n", .{ @as(i64, @intCast(i)) - @as(i64, @intCast(count - s.rows)), line });
            if (colors) try self.styles(s.line(i));
        }
        try self.out.flush();
    }

    /// The looks in a row that are not the plain one, each with where it is.
    fn styles(self: *Runner, cells: []const rstd.vt.Cell) !void {
        const plain: rstd.vt.Style = .{};
        var i: usize = 0;
        while (i < cells.len) {
            const style = cells[i].style;
            var end = i + 1;
            while (end < cells.len and std.meta.eql(cells[end].style, style)) end += 1;
            defer i = end;
            if (std.meta.eql(style, plain)) continue;
            try self.out.print("    {d}-{d}", .{ i, end - 1 });
            for ([_]rstd.vt.Color{ style.fg, style.bg }, [_][]const u8{ "fg", "bg" }) |color, what| switch (color) {
                .default => {},
                .index => |n| try self.out.print(" {s} {d}", .{ what, n }),
                .rgb => |c| try self.out.print(" {s} #{x:0>2}{x:0>2}{x:0>2}", .{ what, c[0], c[1], c[2] }),
            };
            inline for (.{ "bold", "faint", "italic", "underline", "blink", "inverse", "hidden", "strike" }) |f| {
                if (@field(style, f)) try self.out.writeAll(" " ++ f);
            }
            try self.out.writeByte('\n');
        }
    }

    fn finish(self: *Runner) !void {
        for (0..500) |_| {
            if (self.p.exitCode()) |code| {
                try self.sleep(200);
                return self.out.print("== ended with {d}\n", .{code});
            }
            try self.sleep(20);
        }
        try self.fail("has not ended", "");
    }

    fn step(self: *Runner, line: []const u8) !void {
        const word = line[0 .. std.mem.findScalar(u8, line, ' ') orelse line.len];
        const rest = if (word.len < line.len) line[word.len + 1 ..] else "";
        const what = std.meta.stringToEnum(enum { type, press, send, wait, gone, idle, sleep, spin, size, dump, lines, end }, word) orelse return self.fail("no command", line);
        switch (what) {
            .type => try self.typeText(rest),
            .press => {
                var it = std.mem.tokenizeScalar(u8, rest, ' ');
                while (it.next()) |k| try self.press(k);
            },
            .send => {
                const quoted = try std.mem.concat(self.gpa, u8, &.{ "\"", rest, "\"" });
                defer self.gpa.free(quoted);
                const bytes = try std.zig.string_literal.parseAlloc(self.gpa, quoted);
                defer self.gpa.free(bytes);
                try self.write(bytes);
            },
            .wait => try self.wait(rest, true),
            .gone => try self.wait(rest, false),
            .idle => try self.idle(if (rest.len == 0) 400 else try std.fmt.parseInt(i64, rest, 10)),
            .sleep => try self.sleep(try std.fmt.parseInt(i64, rest, 10)),
            .spin => {
                const from = std.Io.Clock.awake.now(self.io);
                const us = try std.fmt.parseInt(i64, rest, 10);
                while (from.durationTo(std.Io.Clock.awake.now(self.io)).toMicroseconds() < us) std.atomic.spinLoopHint();
            },
            .size => try self.resize(rest),
            .dump => try self.dump(rest, true),
            .lines => try self.dump(rest, false),
            .end => try self.finish(),
        }
    }
};

/// Keys by name, with their codes and what they type.
const named = [_]struct { []const u8, u16, u16 }{
    .{ "enter", 0x0D, '\r' }, .{ "tab", 0x09, '\t' }, .{ "esc", 0x1B, 0x1B },   .{ "backspace", 0x08, 8 },
    .{ "space", 0x20, ' ' },  .{ "pageup", 0x21, 0 }, .{ "pagedown", 0x22, 0 }, .{ "end", 0x23, 0 },
    .{ "home", 0x24, 0 },     .{ "left", 0x25, 0 },   .{ "up", 0x26, 0 },       .{ "right", 0x27, 0 },
    .{ "down", 0x28, 0 },     .{ "insert", 0x2D, 0 }, .{ "delete", 0x2E, 0 },   .{ "break", 0x03, 3 },
};

fn lineText(gpa: std.mem.Allocator, cells: []const rstd.vt.Cell) ![]u8 {
    var out: Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    var end = cells.len;
    while (end > 0 and cells[end - 1].char == ' ') end -= 1;
    for (cells[0..end]) |*c| {
        if (c.part == .right or c.part == .pad) continue;
        try out.writer.print("{u}", .{c.char});
        for (c.joined()) |m| try out.writer.print("{u}", .{m});
    }
    return out.toOwnedSlice();
}

fn parseSize(text: []const u8) !pty.Size {
    const x = std.mem.findScalar(u8, text, 'x') orelse return error.NoSize;
    return .{ .columns = try std.fmt.parseInt(u16, text[0..x], 10), .rows = try std.fmt.parseInt(u16, text[x + 1 ..], 10) };
}

/// The calls of the programs, written once they have ended.
const Calls = struct {
    var gpa: std.mem.Allocator = undefined;
    var io: Io = undefined;
    var lock: Io.Mutex = .init;
    var names: std.ArrayList(struct { client: usize, name: []const u8 }) = .empty;
    var each: Io.Writer.Allocating = undefined;
    var counts: std.array_hash_map.String(u64) = .empty;

    /// The most written one by one.
    const max = 4 << 20;

    fn nameOf(client: usize) []const u8 {
        for (names.items) |n| if (n.client == client) return n.name;
        return "?";
    }

    fn told(request: *const conserver.Request, status: conserver.messages.Status) void {
        lock.lockUncancelable(io);
        defer lock.unlock(io);
        add(request, status) catch {};
    }

    fn add(request: *const conserver.Request, status: conserver.messages.Status) !void {
        const d = &request.message.descriptor;
        var buf: [128]u8 = undefined;
        const what = switch (d.kind) {
            .call => blk: {
                const n = request.message.u.call.header.number;
                break :blk switch (conserver.calls.lookup(n)) {
                    .call => |c| @tagName(c),
                    .deprecated => try std.mem.print(&buf, "deprecated {x}", .{n}),
                    .unknown => try std.mem.print(&buf, "unknown {x}", .{n}),
                };
            },
            else => |k| @tagName(k),
        };
        var client = d.process;
        if (d.kind == .connect and status == .success) {
            const info: *const conserver.messages.ConnectInfo = @ptrCast(request.in.items);
            const connection: *const conserver.messages.Connection = @ptrCast(@alignCast(request.answer.write.data.?));
            client = connection.process;
            try names.append(gpa, .{ .client = client, .name = try std.unicode.wtf16LeToWtf8Alloc(gpa, info.exe[0..@min(info.exe.len, info.exe_length / 2)]) });
        }
        const line = try gpa.print("{s} {s}: {t}", .{ nameOf(client), what, status });
        const entry = try counts.getOrPut(gpa, line);
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += 1;
        const w = &each.writer;
        if (w.end < max) {
            try w.print("{d} {d} {s} obj {x} in {d} out {d} info {d}", .{ std.Io.Clock.awake.now(io).toMilliseconds(), client, line, d.object, d.input_size, d.output_size, request.answer.information });
            if (d.kind == .call) try w.print(" body {x}", .{request.message.u.call.body[0..@min(24, request.message.u.call.header.body_size)]});
            if (d.kind == .call or d.kind == .raw_write) if (request.has_input) try w.print(" text \"{f}\"", .{std.zig.fmtString(request.in.items[0..@min(160, request.in.items.len)])});
            if (request.call == .get_input and d.kind == .call) try records(w, request.out.items[0..request.answer.information]);
            try w.writeByte('\n');
        }
        if (entry.found_existing) gpa.free(line);
    }

    fn records(w: *Io.Writer, bytes: []const u8) !void {
        const Record = rstd.win32.system.console.INPUT_RECORD;
        for (std.mem.bytesAsSlice(Record, bytes)) |r| switch (r.EventType) {
            1 => try w.print(" key({d} {d} {x})", .{ r.Event.KeyEvent.bKeyDown, r.Event.KeyEvent.wVirtualKeyCode, r.Event.KeyEvent.uChar.UnicodeChar }),
            4 => try w.print(" size({d} {d})", .{ r.Event.WindowBufferSizeEvent.dwSize.X, r.Event.WindowBufferSizeEvent.dwSize.Y }),
            else => |t| try w.print(" event({d})", .{t}),
        };
    }

    fn write(path: []const u8) !void {
        lock.lockUncancelable(io);
        defer lock.unlock(io);
        var out: Io.Writer.Allocating = .init(gpa);
        for (counts.keys(), counts.values()) |k, v| try out.writer.print("{d:>7} {s}\n", .{ v, k });
        try out.writer.print("\n{s}", .{each.written()});
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.written() });
    }
};

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 6) {
        std.debug.print("usage: pty-run <packaged|system|server> <columns>x<rows> <script> <out> <command line>\n", .{});
        return 2;
    }
    const host = std.meta.stringToEnum(pty.Host, args[1]) orelse return error.NoHost;
    const size = try parseSize(args[2]);
    const script = try Io.Dir.cwd().readFileAlloc(io, args[3], gpa, .limited(1 << 20));
    var out: Io.Writer.Allocating = .init(gpa);
    var self: Runner = .{ .gpa = gpa, .io = io, .screen = try Screen.init(gpa, size.columns, size.rows, 2000), .out = &out.writer };
    Calls.gpa = gpa;
    Calls.io = io;
    Calls.each = .init(gpa);
    if (init.environ_map.get("PTY_RUN_QUIET") == null) conserver.Server.trace = Calls.told;
    // Ctrl+C ignored here would be ignored by the program too, which inherits it
    _ = rstd.win32.kernel32.SetConsoleCtrlHandler(null, 0);
    self.p = try pty.Pty.openWith(size, .{ .host = host, .host_folder = init.environ_map.get("PTY_RUN_CONPTY"), .shared = .{ .io = io, .screen = &self.screen, .lock = &self.lock } });
    try self.p.spawn(gpa, args[5], null, null);
    const reader: ?std.Thread = if (host == .server) null else try std.Thread.spawn(.{}, Runner.read, .{&self});
    var lines = std.mem.tokenizeAny(u8, script, "\r\n");
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        try self.step(line);
        if (self.failures == 3) break;
    }
    self.p.kill();
    self.p.hangUp();
    if (reader) |t| t.join();
    self.p.close();
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = args[4], .data = out.written() });
    if (host == .server) try Calls.write(try gpa.print("{s}.calls", .{args[4]}));
    return @intFromBool(self.failures != 0);
}
