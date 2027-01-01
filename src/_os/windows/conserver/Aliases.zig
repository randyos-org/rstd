//! `doskey`'s macros: words that a program's first word on a line is taken
//! for, by program. Learned from microsoft/terminal's `src/host/alias.cpp`.
const std = @import("std");
const win32 = @import("win32");

const Aliases = @This();
const Allocator = std.mem.Allocator;
const eql = std.os.windows.eqlIgnoreCaseWtf16;

/// One stays once made, with no macros left too.
programs: std.ArrayList(Program) = .empty,

pub const Program = struct {
    /// In lower case, as `Macro.name`.
    exe: []u16,
    macros: std.ArrayList(Macro) = .empty,

    fn find(self: *const Program, name: []const u16) ?usize {
        for (self.macros.items, 0..) |m, i| if (eql(m.name, name)) return i;
        return null;
    }

    fn drop(self: *Program, gpa: Allocator, i: usize) void {
        const m = self.macros.orderedRemove(i);
        gpa.free(m.name);
        gpa.free(m.text);
    }

    fn clear(self: *Program, gpa: Allocator) void {
        while (self.macros.items.len != 0) self.drop(gpa, self.macros.items.len - 1);
    }
};

pub const Macro = struct { name: []u16, text: []u16 };

pub fn deinit(self: *Aliases, gpa: Allocator) void {
    for (self.programs.items) |*p| {
        p.clear(gpa);
        p.macros.deinit(gpa);
        gpa.free(p.exe);
    }
    self.programs.deinit(gpa);
}

pub fn of(self: *const Aliases, exe: []const u16) ?*Program {
    for (self.programs.items) |*p| if (eql(p.exe, exe)) return p;
    return null;
}

/// Sets a macro, or with no `text` takes it away.
pub fn set(self: *Aliases, gpa: Allocator, exe: []const u16, name: []const u16, text: []const u16) Allocator.Error!void {
    if (text.len == 0) {
        const p = self.of(exe) orelse return;
        if (p.find(name)) |i| p.drop(gpa, i);
        return;
    }
    const p = self.of(exe) orelse blk: {
        try self.programs.ensureUnusedCapacity(gpa, 1);
        self.programs.appendAssumeCapacity(.{ .exe = try lower(gpa, exe) });
        break :blk &self.programs.items[self.programs.items.len - 1];
    };
    const new = try gpa.dupe(u16, text);
    errdefer gpa.free(new);
    if (p.find(name)) |i| {
        gpa.free(p.macros.items[i].text);
        p.macros.items[i].text = new;
        return;
    }
    try p.macros.ensureUnusedCapacity(gpa, 1);
    p.macros.appendAssumeCapacity(.{ .name = try lower(gpa, name), .text = new });
}

fn lower(gpa: Allocator, text: []const u16) Allocator.Error![]u16 {
    const out = try gpa.dupe(u16, text);
    if (out.len != 0) _ = win32.user32.CharLowerBuffW(@ptrCast(out.ptr), @intCast(out.len));
    return out;
}

pub fn get(self: *const Aliases, exe: []const u16, name: []const u16) ?[]const u16 {
    const p = self.of(exe) orelse return null;
    return p.macros.items[p.find(name) orelse return null].text;
}

/// What Alt+F10 does.
pub fn clearOfCmd(self: *Aliases, gpa: Allocator) void {
    if (self.of(std.unicode.utf8ToUtf16LeStringLiteral("cmd.exe"))) |p| p.clear(gpa);
}

/// What `line` stands for, whose first word may be a macro: a line or
/// several, each with its end. Null where it is none.
pub fn expand(self: *const Aliases, gpa: Allocator, exe: []const u16, line: []const u16) Allocator.Error!?[]u16 {
    // the first word and the nine after it
    var words: [10][]const u16 = @splat(&.{});
    var n: usize = 0;
    var i: usize = 0;
    // a line that begins with a blank has no first word
    while (n < words.len and i < line.len and line[i] != ' ') : (n += 1) {
        const stop = std.mem.findScalarPos(u16, line, i, ' ') orelse line.len;
        words[n] = line[i..stop];
        i = std.mem.findNonePos(u16, line, stop, &.{' '}) orelse line.len;
    }
    const text = self.get(exe, words[0]) orelse return null;
    var out: std.ArrayList(u16) = .empty;
    errdefer out.deinit(gpa);
    var at: usize = 0;
    while (at < text.len) : (at += 1) {
        if (text[at] != '$' or at + 1 == text.len) {
            try out.append(gpa, text[at]);
            continue;
        }
        at += 1;
        switch (text[at]) {
            '1'...'9' => |c| try out.appendSlice(gpa, words[c - '0']),
            '*' => if (n > 1) try out.appendSlice(gpa, line[words[1].ptr - line.ptr ..]),
            'l', 'L' => try out.append(gpa, '<'),
            'g', 'G' => try out.append(gpa, '>'),
            'b', 'B' => try out.append(gpa, '|'),
            't', 'T' => try out.appendSlice(gpa, &.{ '\r', '\n' }),
            else => |c| try out.appendSlice(gpa, &.{ '$', c }),
        }
    }
    try out.appendSlice(gpa, &.{ '\r', '\n' });
    return try out.toOwnedSlice(gpa);
}

test {
    _ = @import("_test/aliases.zig");
}
