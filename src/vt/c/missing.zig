//! The module `rstd_ghostty` of a build without libghostty-vt
//! (`build/vt.zig`): `rstd.vt` does not compile, and says why.

pub const missing = "rstd.vt needs libghostty-vt: build rstd with -Dvt (a dependent passes .vt = true, or buildutils.addRstd's .vt) for Windows, Linux or macOS on x86_64 or aarch64";
