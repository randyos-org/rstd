//! A kernel dump in the adapter: the bug check, the processors and a call
//! stack, for which the PDB is fetched. The machine is made up, of a program
//! stopped as if it were a driver (`kerneldump.Writer`).

const std = @import("std");
const arch = @import("../../../../arch/__root__.zig");
const pe = @import("../../../../pe/__root__.zig");
const kerneldump = @import("../../../../kerneldump/__root__.zig");
const Engine = @import("../Engine.zig");
const harness = @import("harness.zig");
const Session = @import("Session.zig");

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;
const Writer = kerneldump.Writer;
const Context = [arch.x64.wincontext.size]u8;
const page_size = kerneldump.format.page_size;
const pdb_name = "dbgeng-debuggee.pdb";

/// A symbol server: puts the PDB in the store, once.
const Server = struct {
    arena: std.mem.Allocator,
    store: std.Io.Dir,
    from: []const u8,
    asked: usize = 0,

    fn put(ctx: *anyopaque, pdb: Engine.Pdb) void {
        const s: *Server = @ptrCast(@alignCast(ctx));
        s.asked += 1;
        s.copy(pdb) catch |err| std.debug.print("the PDB: {t}\n", .{err});
    }

    fn copy(s: *Server, pdb: Engine.Pdb) !void {
        try testing.expectEqualStrings(pdb_name, pdb.name);
        const id = try pdb.storeId(s.arena);
        try s.store.createDirPath(io, try s.arena.print("{s}/{s}", .{ pdb.name, id }));
        try std.Io.Dir.cwd().copyFile(s.from, s.store, try s.arena.print("{s}/{s}/{s}", .{ pdb.name, id, pdb.name }), io, .{});
    }
};

/// The program stopped in `add`, as a machine's second processor.
fn dumpOf(a: std.mem.Allocator, program: []const u8) ![]const u8 {
    var r: harness.Run = try .start(.x64, "values");
    defer r.deinit();
    _ = (try r.e.breakAtLine(a, harness.source, harness.mark("add_sum"))) orelse return error.NoCode;
    const thread = (try r.go(.go)).breakpoint.thread;
    const frames = try r.e.stack(thread);
    const base = r.e.moduleBase(frames[0].instruction) orelse return error.NoModule;
    var regs: arch.x64.RegBlock = .{};
    for (try r.e.allRegisters(a)) |reg| {
        inline for (.{ "rip", "rsp", "rbp", "rbx", "rsi", "rdi", "rax", "rcx", "rdx", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15" }) |name| {
            if (std.mem.eql(u8, reg.name, name)) @field(regs, name) = std.mem.readInt(u64, reg.bytes[0..8], .little);
        }
    }

    var w: Writer = try .init(a, 4);
    w.header.bug_check_code = 0xd1;
    w.header.bug_check_parameters = .{ 1, 2, 0, regs.rip };
    const image = try std.Io.Dir.cwd().readFileAlloc(io, program, a, .limited(16 << 20));
    const info: pe.BinInfo = try .init(a, image);
    var page: [page_size]u8 = undefined;
    var off: u64 = 0;
    while (off < info.image_size) : (off += page_size) {
        if (r.e.read(base + off, &page) != page.len) continue;
        // the PDB it was built with is not to be found where the image says
        if (std.mem.find(u8, &page, "RSDS")) |at| if (page[at + 25] == ':') {
            page[at + 24] = '?';
        };
        try w.put(base + off, &page);
    }
    const top = std.mem.alignBackward(u64, regs.rsp, page_size);
    var end = top;
    while (end < top + 16 * page_size and r.e.read(end, &page) == page.len) : (end += page_size) try w.put(end, &page);

    // the second made the bug check
    const contexts = [_]Context{ Writer.contextAt(0xffff_f800_0100_1234, 0xffff_8000_0000_5f00), Writer.contextOf(&regs) };
    try w.machine(&.{
        .{ .base = 0xffff_f800_0100_0000, .size = 0x9000, .path = "\\SystemRoot\\system32\\no_kernel.exe", .time_date_stamp = 1 },
        .{ .base = base, .size = @intCast(info.image_size), .path = "\\??\\C:\\made\\up.sys", .time_date_stamp = info.timestamp },
    }, &.{
        .{ .context = &contexts[0], .stack = .{ .min = 0xffff_8000_0000_0000, .max = 0xffff_8000_0000_6000 } },
        .{ .context = &contexts[1], .stack = .{ .min = top, .max = end } },
    });
    @memcpy(w.header.context_record[0..contexts[1].len], &contexts[1]);
    return w.finish(.bitmap);
}

test "dbgeng adapter: a kernel dump" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const program = try harness.program(a, .x64);
    try tmp.dir.writeFile(io, .{ .sub_path = "kernel.dmp", .data = try dumpOf(a, program) });
    try tmp.dir.createDirPath(io, "store");
    const here = try tmp.dir.realPathFileAlloc(io, ".", a);
    var store = try tmp.dir.openDir(io, "store", .{});
    defer store.close(io);
    var server: Server = .{ .arena = a, .store = store, .from = try a.print("{s}pdb", .{program[0 .. program.len - "exe".len]}) };

    var s: Session = undefined;
    try s.start(.{ .stores = &.{try std.Io.Dir.path.join(a, &.{ here, "store" })}, .fetch = .{ .ctx = &server, .call = &Server.put } });
    defer s.end(false);
    _ = try s.ask(s.client.launch(gpa, .{ .dumpPath = try std.Io.Dir.path.join(a, &.{ here, "kernel.dmp" }) }));
    try s.until(.initialized);
    _ = try s.ask(s.client.configurationDone(gpa));
    const st = try s.until(.stopped);
    try testing.expectEqualStrings("bug check", st.reason_text);
    try testing.expect(std.mem.startsWith(u8, st.text orelse "", "Bug check 0xd1 (DRIVER_IRQL_NOT_LESS_OR_EQUAL) with 0x1, 0x2, 0x0, "));

    const threads = (try s.ask(s.client.threads(gpa))).threads;
    try testing.expectEqual(2, threads.len);
    for ([_][]const u8{ "Processor 0", "Processor 1" }, threads) |name, t| try testing.expectEqualStrings(name, t.name);
    try testing.expectEqual(threads[1].id, st.thread.?);
    try testing.expectEqual(0, server.asked);
    for (0..2) |_| {
        const frames = try s.frames(threads[1].id);
        for ([_][]const u8{ "add", "values", "main" }, frames[0..3]) |name, f| try testing.expectEqualStrings(name, f.name);
        try testing.expectEqual(harness.mark("add_sum"), frames[0].line);
        try testing.expectEqualStrings("3", try s.value(frames[0].id, "a"));
        try testing.expectEqualStrings("6", try s.value(frames[0].id, "b"));
    }
    try testing.expectEqual(1, server.asked);
    // nothing in it runs
    _ = try s.refused(s.client.continueRun(gpa, threads[1].id, false));
}
