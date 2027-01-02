//! One process of a job let go: no process can leave a job, so the others
//! go into new jobs nested in it, and it loses its limit.
const std = @import("std");
const rstd = @import("rstd");
const win32 = @import("win32");
const job_mod = rstd.windows.job;

const Allocator = std.mem.Allocator;
const Job = job_mod.Job;
const kernel32 = win32.kernel32;
const tool_help = win32.system.diagnostics.tool_help;
const HANDLE = win32.foundation.HANDLE;

/// A process of the job, its handle open.
const Member = struct {
    pid: u32,
    parent: u32,
    /// When it was started, in `FILETIME`'s units.
    created: u64,
    handle: HANDLE,
    let_go: bool,
};

pub const Error = Allocator.Error || error{CannotLetGo};

/// `Job.splitOff`.
pub fn splitOff(job: Job, gpa: Allocator, pid: u32) Error![]Job {
    var held: std.ArrayList(Job) = .empty;
    errdefer {
        // what they hold is still the old job's
        for (held.items) |j| {
            j.letGo() catch {};
            j.close();
        }
        held.deinit(gpa);
    }
    // again, for what a process started before it was moved
    while (try pass(job, gpa, pid, &held)) {}
    const jobs = try held.toOwnedSlice(gpa);
    errdefer gpa.free(jobs);
    held = .fromOwnedSlice(jobs);
    try job.letGo();
    return jobs;
}

/// Moves each process that is not let go and not yet in one of `held`;
/// whether there was one.
fn pass(job: Job, gpa: Allocator, pid: u32, held: *std.ArrayList(Job)) Error!bool {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var members: std.ArrayList(Member) = .empty;
    defer for (members.items) |m| {
        _ = kernel32.CloseHandle(m.handle);
    };
    try fill(job, arena, pid, &members);
    letGoStarted(members.items);
    var moved = false;
    for (members.items) |m| {
        if (m.let_go) continue;
        const in = for (held.items) |j| {
            if (j.has(m.handle)) break true;
        } else false;
        if (in) continue;
        try move(gpa, m.handle, held);
        moved = true;
    }
    return moved;
}

/// The job's processes that run, without the console hosts, which end with
/// the last program of their console; `pid` is let go.
fn fill(job: Job, arena: Allocator, pid: u32, members: *std.ArrayList(Member)) Error!void {
    const pids = job.processIds(arena) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.CannotQuery => return error.CannotLetGo,
    };
    const snapshot = kernel32.CreateToolhelp32Snapshot(.{ .SNAPPROCESS = 1 }, 0);
    if (snapshot == win32.foundation.INVALID_HANDLE_VALUE) return error.CannotLetGo;
    defer _ = kernel32.CloseHandle(snapshot);
    var entry = std.mem.zeroes(tool_help.PROCESSENTRY32W);
    entry.dwSize = @sizeOf(tool_help.PROCESSENTRY32W);
    var more = kernel32.Process32FirstW(snapshot, &entry);
    while (more != 0) : (more = kernel32.Process32NextW(snapshot, &entry)) {
        const id = entry.th32ProcessID;
        if (std.mem.findScalar(u32, pids, id) == null or isConsoleHost(&entry)) continue;
        try members.ensureUnusedCapacity(arena, 1);
        const h = kernel32.OpenProcess(.{ .TERMINATE = 1, .SET_QUOTA = 1, .QUERY_LIMITED_INFORMATION = 1, .SYNCHRONIZE = 1 }, 0, id) orelse {
            // one let go needs no handle but for what it started
            if (id != pid and kernel32.GetLastError() == win32.foundation.ERROR_ACCESS_DENIED) return error.CannotLetGo;
            continue;
        };
        // the ID may be another process's by now
        if (!job.has(h)) {
            _ = kernel32.CloseHandle(h);
            continue;
        }
        members.appendAssumeCapacity(.{ .pid = id, .parent = entry.th32ParentProcessID, .created = createdAt(h), .handle = h, .let_go = id == pid });
    }
}

fn isConsoleHost(entry: *const tool_help.PROCESSENTRY32W) bool {
    const name = std.unicode.utf8ToUtf16LeStringLiteral("conhost.exe");
    const it = std.mem.sliceTo(&entry.szExeFile, 0);
    if (it.len != name.len) return false;
    for (it, name) |a, b| {
        if (a > 0x7f or std.ascii.toLower(@intCast(a)) != b) return false;
    }
    return true;
}

fn createdAt(process: HANDLE) u64 {
    var t: [4]win32.foundation.FILETIME = undefined;
    if (kernel32.GetProcessTimes(process, &t[0], &t[1], &t[2], &t[3]) == 0) return 0;
    return (@as(u64, t[0].dwHighDateTime) << 32) | t[0].dwLowDateTime;
}

/// Marks what the ones let go started, and what those did. A parent's ID
/// that is an older process's than its own is not its parent's.
fn letGoStarted(members: []Member) void {
    var changed = true;
    while (changed) {
        changed = false;
        for (members) |*m| {
            if (m.let_go) continue;
            for (members) |p| {
                if (!p.let_go or p.pid != m.parent or p.created > m.created) continue;
                m.let_go = true;
                changed = true;
                break;
            }
        }
    }
}

/// Puts `process` in one of `held`, or in a new one: one in a job of the
/// program's own nests only with what is in that job too.
fn move(gpa: Allocator, process: HANDLE, held: *std.ArrayList(Job)) Error!void {
    for (held.items) |j| {
        if (j.assign(process)) return else |_| {}
    }
    try held.ensureUnusedCapacity(gpa, 1);
    const new = Job.create() catch return error.CannotLetGo;
    new.assign(process) catch {
        new.close();
        // one that is ending cannot be moved, and need not be
        if (kernel32.WaitForSingleObject(process, 1000) != win32.foundation.WAIT_OBJECT_0) return error.CannotLetGo;
        return;
    };
    held.appendAssumeCapacity(new);
}
