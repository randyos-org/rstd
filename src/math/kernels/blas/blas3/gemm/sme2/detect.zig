//! Whether this CPU runs the SME2 kernels (`s2_usable` of OpenBLAS
//! `kernel/arm64/sme2_gemm_detect.h`, `v0.3.34-794-gdbf2c24c9`, BSD-3-Clause,
//! the OpenBLAS Project): the direct `gemm` (`driver.zig`) and the `vortexm4`
//! object's `gemv` (`blas2/gemv/sme2/`) ask it.

const sysinfo = @import("builtin");
const std = @import("std");
const osinfo = @import("../../../cpu/osinfo.zig");
const job = @import("job.zig");

/// 0 unknown, 1 no, 2 yes.
var usable_state: std.atomic.Value(u8) = .init(0);

/// Whether this CPU runs the kernels: FEAT_SME2 and a 512-bit streaming
/// vector (`s2_usable`), asked of the OS once.
pub fn usable() bool {
    return switch (usable_state.load(.monotonic)) {
        1 => false,
        2 => true,
        else => blk: {
            const ok = detect();
            usable_state.store(if (ok) 2 else 1, .monotonic);
            break :blk ok;
        },
    };
}

fn detect() bool {
    if (comptime sysinfo.target.cpu.arch != .aarch64) return false;
    if (comptime sysinfo.target.os.tag.isDarwin()) {
        return (osinfo.sysctlInt("hw.optional.arm.FEAT_SME2") orelse 0) != 0 and osinfo.sysctlInt("hw.optional.arm.sme_max_svl_b") == job.svl_bytes;
    }
    if (comptime sysinfo.target.os.tag == .linux) {
        const hwcap2_sme2: usize = 1 << 37;
        if (osinfo.hwcap2() & hwcap2_sme2 == 0) return false;
        // `PR_SME_GET_VL`: the streaming vector length in its low 16 bits
        const r = std.os.linux.prctl(64, 0, 0, 0, 0);
        return r < 1 << 32 and r & 0xffff == job.svl_bytes;
    }
    return false;
}
