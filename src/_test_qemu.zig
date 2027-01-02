//! Root of the tests that run on emulated machines (see `build/qemutest.zig`):
//! hardware-independent code only, since there is no OS underneath (so nothing
//! that needs files or threads; the runner's heap serves allocations). Extend
//! as more of rstd qualifies. The WASI tests (`build/wasmtest.zig`) share it.
//! The rig file in `src/`: a module's tests are those
//! its own files reach, and it cannot import past its directory. The rest is
//! under `test/`.

const sysinfo = @import("builtin");

// The names of `src/__root__.zig` that this module reaches, so that its files,
// which import it as `rstd`, find them at the same paths.
pub const bytes = @import("bytes.zig");
pub const dll = @import("dll.zig");
pub const log = @import("log.zig");
pub const math = @import("math/__root__.zig");
pub const mem = @import("mem.zig");
pub const sort = @import("sort.zig");
pub const zigstd = @import("zigstd.zig");

/// The UEFI rigs' `std.Io` (`test/qemu/uefi.zig`), which this module imports
/// as `qemutest_root`; the runner's files cannot reach `src/`.
pub const uefi_io = if (sysinfo.target.os.tag == .uefi) @import("_os/uefi/io/__root__.zig") else struct {};

test {
    // the whole BLAS tree; `-Dqemu-test-filter` picks what runs
    _ = @import("math/kernels/blas/__root__.zig");
    _ = @import("math/kernels/lapack/__root__.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/io/_test/dirread.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/io/_test/devpath.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/io/_test/tcp.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/io/_test/udp.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/io/_test/lookup.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/net/_test/net.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/net/_test/udp4.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/net/_test/tcp4.zig");
    if (sysinfo.target.os.tag == .uefi) _ = @import("_os/uefi/net/_test/tcp6.zig");
}
