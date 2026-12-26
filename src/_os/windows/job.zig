//! Job objects: a process put in a job takes the processes it starts in
//! with it, so that ending the job ends them all, which ending the process
//! alone does not. A job is closed with its processes ended.
const std = @import("std");
const win32 = @import("win32");
const job_split = @import("job_split.zig");

const Allocator = std.mem.Allocator;
const kernel32 = win32.kernel32;
const jobs = win32.system.job_objects;
const HANDLE = win32.foundation.HANDLE;

pub const Job = struct {
    handle: HANDLE,

    /// A job whose processes end when it is closed.
    pub fn create() error{CannotCreate}!Job {
        const h = kernel32.CreateJobObjectW(null, null) orelse return error.CannotCreate;
        errdefer _ = kernel32.CloseHandle(h);
        var info = std.mem.zeroes(jobs.JOBOBJECT_EXTENDED_LIMIT_INFORMATION);
        info.BasicLimitInformation.LimitFlags = jobs.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (kernel32.SetInformationJobObject(h, jobs.JobObjectExtendedLimitInformation, &info, @sizeOf(@TypeOf(info))) == 0) return error.CannotCreate;
        return .{ .handle = h };
    }

    /// Puts `process` in the job; a process started suspended for it is
    /// then let go on by `resumeThread` of its first thread.
    pub fn assign(self: Job, process: HANDLE) error{CannotAssign}!void {
        if (kernel32.AssignProcessToJobObject(self.handle, process) == 0) return error.CannotAssign;
    }

    /// Ends every process in the job with `exit_code`.
    pub fn terminate(self: Job, exit_code: u32) void {
        _ = kernel32.TerminateJobObject(self.handle, exit_code);
    }

    /// Lifts the job's limit, so that what runs in it outlives its closing.
    pub fn letGo(self: Job) error{CannotLetGo}!void {
        const info = std.mem.zeroes(jobs.JOBOBJECT_EXTENDED_LIMIT_INFORMATION);
        if (kernel32.SetInformationJobObject(self.handle, jobs.JobObjectExtendedLimitInformation, @constCast(&info), @sizeOf(@TypeOf(info))) == 0) return error.CannotLetGo;
    }

    /// Whether `process` is in the job, or in one nested in it.
    pub fn has(self: Job, process: HANDLE) bool {
        var in: i32 = 0;
        return kernel32.IsProcessInJob(process, self.handle, &in) != 0 and in != 0;
    }

    /// The IDs of the processes in the job, in no order.
    pub fn processIds(self: Job, gpa: Allocator) (Allocator.Error || error{CannotQuery})![]u32 {
        const List = jobs.JOBOBJECT_BASIC_PROCESS_ID_LIST;
        const head = @offsetOf(List, "ProcessIdList") / @sizeOf(usize);
        var buf = try gpa.alloc(usize, head + 64);
        defer gpa.free(buf);
        while (true) {
            const ok = kernel32.QueryInformationJobObject(self.handle, jobs.JobObjectBasicProcessIdList, buf.ptr, @intCast(buf.len * @sizeOf(usize)), null) != 0;
            const list: *const List = @ptrCast(buf.ptr);
            if (ok) {
                const ids = try gpa.alloc(u32, list.NumberOfProcessIdsInList);
                for (ids, buf[head..][0..ids.len]) |*id, v| id.* = @intCast(v);
                return ids;
            }
            if (kernel32.GetLastError() != win32.foundation.ERROR_MORE_DATA) return error.CannotQuery;
            const len = head + list.NumberOfAssignedProcesses + 64;
            gpa.free(buf);
            buf = &.{};
            buf = try gpa.alloc(usize, len);
        }
    }

    /// Lets the process `pid` of the job outlive its closing, with the
    /// programs it started; one whose own parent has ended is not known as
    /// started by it. The job has no limit after this, and the other
    /// processes are held by the jobs returned, the caller's to close and
    /// free. On an error all is as before.
    pub fn splitOff(self: Job, gpa: Allocator, pid: u32) job_split.Error![]Job {
        return job_split.splitOff(self, gpa, pid);
    }

    /// Closes the job, ending what still runs in it unless it was let go.
    pub fn close(self: Job) void {
        _ = kernel32.CloseHandle(self.handle);
    }
};

/// Lets a thread started suspended run.
pub fn resumeThread(thread: HANDLE) void {
    _ = kernel32.ResumeThread(thread);
}

/// Whether this process ends when the job it is in is closed: its innermost
/// job alone, as Windows says nothing of those around it.
pub fn endsWithJob() bool {
    var info = std.mem.zeroes(jobs.JOBOBJECT_EXTENDED_LIMIT_INFORMATION);
    if (kernel32.QueryInformationJobObject(null, jobs.JobObjectExtendedLimitInformation, &info, @sizeOf(@TypeOf(info)), null) == 0) return false;
    return @as(u32, @bitCast(info.BasicLimitInformation.LimitFlags)) & @as(u32, @bitCast(jobs.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)) != 0;
}

test {
    _ = @import("_test/job.zig");
}
