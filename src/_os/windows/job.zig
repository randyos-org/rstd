//! Job objects: a process put in a job takes the processes it starts in
//! with it, so that ending the job ends them all, which ending the process
//! alone does not. A job is closed with its processes ended.
const std = @import("std");
const win32 = @import("win32");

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

    /// Closes the job, ending what still runs in it unless it was let go.
    pub fn close(self: Job) void {
        _ = kernel32.CloseHandle(self.handle);
    }
};

/// Lets a thread started suspended run.
pub fn resumeThread(thread: HANDLE) void {
    _ = kernel32.ResumeThread(thread);
}

test {
    _ = @import("_test/job.zig");
}
