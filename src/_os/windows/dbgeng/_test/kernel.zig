//! Kernel dumps in the engine. No machine's is at hand, so they are of a
//! machine that `kerneldump.Writer` makes up; the engine is then also a
//! check of that writer, and what it writes itself one of `kerneldump`.

const std = @import("std");
const win32 = @import("win32");
const arch = @import("../../../../arch/__root__.zig");
const kerneldump = @import("../../../../kerneldump/__root__.zig");
const Engine = @import("../Engine.zig");

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;
const Writer = kerneldump.Writer;
const Context = [arch.x64.wincontext.size]u8;
const dbg = win32.system.diagnostics.debug;

const parameters: [4]u64 = .{ data_vaddr, 2, 0, 0xffff_f801_2345_6789 };
const data_vaddr: u64 = 0xffff_a000_0000_0008;
const text = "a kernel's own";
const rips = [_]u64{ 0xffff_f800_0100_1234, 0xffff_f800_0200_0321 };
const stacks = [_]u64{ 0xffff_8000_0000_5f00, 0xffff_8000_0001_5e00 };
const modules = [_]Writer.Module{
    .{ .base = 0xffff_f800_0100_0000, .size = 0x9000, .path = "\\SystemRoot\\system32\\ntoskrnl.exe", .time_date_stamp = 0x1234, .checksum = 5 },
    .{ .base = 0xffff_f800_0200_0000, .size = 0x3000, .path = "\\??\\C:\\made\\up.sys", .time_date_stamp = 6 },
};

const Machine = struct {
    arena: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,

    fn init() Machine {
        return .{ .arena = .init(gpa), .tmp = testing.tmpDir(.{}) };
    }

    fn deinit(m: *Machine) void {
        m.tmp.cleanup();
        m.arena.deinit();
    }

    /// The path of a file of the test's.
    fn path(m: *Machine, name: []const u8) ![]const u8 {
        const a = m.arena.allocator();
        return std.Io.Dir.path.join(a, &.{ try m.tmp.dir.realPathFileAlloc(io, ".", a), name });
    }

    /// A dump of it in one of the forms, a small one for null; its path.
    fn write(m: *Machine, form: ?Writer.Form) ![]const u8 {
        const a = m.arena.allocator();
        var w: Writer = try .init(a, 4);
        w.header.major_version = 15;
        w.header.minor_version = 26100;
        w.header.bug_check_code = 0xd1;
        w.header.bug_check_parameters = parameters;
        try w.put(data_vaddr, text);
        var contexts: [2]Context = undefined;
        for (&contexts, rips, stacks) |*c, rip, rsp| {
            c.* = Writer.contextAt(rip, rsp);
            try w.put(rsp, "what is on it");
        }
        try w.machine(&modules, &.{
            .{ .context = &contexts[0], .stack = .{ .min = 0xffff_8000_0000_0000, .max = 0xffff_8000_0000_6000 } },
            .{ .context = &contexts[1], .stack = .{ .min = 0xffff_8000_0001_0000, .max = 0xffff_8000_0001_6000 } },
        });
        const file = if (form) |f| try w.finish(f) else try w.finishSmall(.{
            .context = &contexts[0],
            .stack = .{ .vaddr = stacks[0], .data = &@as([256]u8, @splat(0)) },
            .modules = &modules,
        });
        try m.tmp.dir.writeFile(io, .{ .sub_path = "kernel.dmp", .data = file });
        return m.path("kernel.dmp");
    }
};

test "dbgeng: a kernel dump in each form" {
    for ([_]?Writer.Form{ .runs, .bitmap, .ranges, .ranges_full, null }) |form| {
        var m: Machine = .init();
        defer m.deinit();
        const a = m.arena.allocator();
        const path = try m.write(form);
        var e: Engine = try .init(gpa);
        defer e.deinit();
        try e.openDump(.{}, path);

        const threads = try e.threads(a);
        try testing.expectEqual(@as(usize, if (form == null) 1 else 2), threads.len);
        for (threads, 0..) |t, i| {
            const frames = try e.stack(t.id);
            try testing.expectEqual(rips[i], frames[0].instruction);
        }
        const found = try e.modules(a);
        try testing.expectEqual(modules.len, found.len);
        for (modules, found) |want, got| {
            try testing.expectEqual(want.base, got.base);
            try testing.expectEqualStrings(want.path, got.path);
        }
        var bytes: [text.len]u8 = undefined;
        // a small one has the stack alone
        if (form != null) {
            try testing.expectEqual(text.len, e.read(data_vaddr, &bytes));
            try testing.expectEqualStrings(text, &bytes);
        } else try testing.expectEqual(0, e.read(data_vaddr, &bytes));
    }
}

test "dbgeng: a small kernel dump that the engine wrote is read" {
    var m: Machine = .init();
    defer m.deinit();
    const a = m.arena.allocator();
    const small = try m.path("small.dmp");
    {
        const path = try m.write(.runs);
        var e: Engine = try .init(gpa);
        defer e.deinit();
        try e.openDump(.{}, path);
        const command = try std.unicode.utf8ToUtf16LeAllocZ(a, try a.print(".dump /m \"{s}\"", .{small}));
        try e.check(e.control.ExecuteWide(dbg.DEBUG_OUTCTL_IGNORE, command, dbg.DEBUG_EXECUTE_NOT_LOGGED));
    }
    var d: kerneldump.Dump = try .init(gpa, try std.Io.Dir.cwd().readFileAlloc(io, small, a, .limited(1 << 24)));
    defer d.deinit(gpa);
    try testing.expectEqual(kerneldump.format.Kind.triage, d.kind);
    try testing.expectEqual(0xd1, d.bug_check.code);
    try testing.expectEqualSlices(u64, &parameters, &d.bug_check.parameters);
    try testing.expectEqual(modules.len, d.modules.len);
    for (modules, d.modules) |want, got| {
        try testing.expectEqual(want.base, got.range.min);
        try testing.expectEqualStrings(want.path, got.path);
    }
    try testing.expectEqual(1, d.processors.len);
    const regs = kerneldump.Dump.registers(&d.processors[0]) orelse return error.NoRegisters;
    try testing.expectEqual(rips[0], regs.rip);
    try testing.expectEqual(stacks[0], regs.rsp);
    var bytes: [13]u8 = undefined;
    try testing.expectEqual(bytes.len, d.space.read(stacks[0], &bytes));
    try testing.expectEqualStrings("what is on it", &bytes);
}
