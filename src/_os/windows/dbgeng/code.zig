//! The program's instructions, by the engine's disassembler. Part of
//! `Engine`: each function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const Engine = @import("Engine.zig");
const wide = @import("wide.zig");

const Allocator = std.mem.Allocator;
const ok = Engine.ok;
const dbg = win32.system.diagnostics.debug;

pub const Instruction = struct {
    address: u64,
    /// The next one's.
    next: u64,
    /// Its bytes in hexadecimal, `4883ec28`.
    bytes: []const u8,
    /// `sub rsp,28h`.
    text: []const u8,
};

/// The address `delta` instructions from `address`, before it where
/// negative; null where there is no code.
pub fn nearInstruction(e: *Engine, address: u64, delta: i32) ?u64 {
    var near: u64 = 0;
    return if (ok(e.control.GetNearInstruction(address, delta, &near))) near else null;
}

/// The instruction at `address`, in `a`; null where there is none.
pub fn disassemble(e: *Engine, a: Allocator, address: u64) Allocator.Error!?Instruction {
    var buf: [512:0]u16 = undefined;
    var size: u32 = 0;
    var next: u64 = 0;
    if (!ok(e.control.DisassembleWide(address, 0, &buf, buf.len, &size, &next)) or next <= address) return null;
    const read = parse(try wide.written(a, &buf, size));
    // where memory cannot be read the engine gives question marks
    if (std.mem.startsWith(u8, read.bytes, "?")) return null;
    // one blank between the name and its operands
    const gap = std.mem.findAny(u8, read.text, " \t") orelse return .{ .address = address, .next = next, .bytes = read.bytes, .text = read.text };
    const text = try a.print("{s} {s}", .{ read.text[0..gap], std.mem.trimStart(u8, read.text[gap..], " \t") });
    return .{ .address = address, .next = next, .bytes = read.bytes, .text = text };
}

/// The bytes and the text of the engine's line of an instruction: its
/// address, its bytes, its name and operands.
pub fn parse(line: []const u8) struct { bytes: []const u8, text: []const u8 } {
    var it = std.mem.tokenizeAny(u8, std.mem.trimEnd(u8, line, "\r\n "), " \t");
    _ = it.next();
    const bytes = it.next() orelse "";
    return .{ .bytes = bytes, .text = std.mem.trim(u8, it.rest(), " \t") };
}
