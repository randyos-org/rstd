//! What a program says of its CPU dispatch: the level its calls run at and
//! why, and the copy each module of copies runs (`riptide cpu`, for one).

const std = @import("std");
const rstd = @import("rstd");
const cpu = rstd.cpu;

const Writer = std.Io.Writer;

/// Writes the level calls run at, the detected one, the cap, the floor, and
/// whether this target dispatches, a line each.
pub fn writeLevels(w: *Writer) Writer.Error!void {
    try w.print("level: {t}\n", .{cpu.level()});
    try w.print("detected: {t}\n", .{cpu.detected()});
    if (cpu.cap()) |c| try w.print("cap: {t}\n", .{c}) else try w.print("cap: none ({s} names no level)\n", .{cpu.env_name});
    try w.print("floor: {t}\n", .{cpu.floor});
    try w.writeAll(if (cpu.dispatching) "dispatch: on\n" else "dispatch: off (one copy on this target)\n");
}

/// Writes `name`, the level of the copy of `kernels` that `cpu.call` runs,
/// and every copy it has, lowest first, on one line.
pub fn writeCopies(w: *Writer, name: []const u8, comptime kernels: type) Writer.Error!void {
    try w.print("{s}: {t} (copies:", .{ name, cpu.chosen(kernels) });
    inline for (kernels.levels) |l| {
        const level: cpu.Level = l;
        try w.print(" {t}", .{level});
    }
    try w.writeAll(")\n");
}
