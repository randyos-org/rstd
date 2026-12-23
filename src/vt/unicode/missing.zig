//! The module `rstd_unicode` of a build without Unicode's data
//! (`build/unicode.zig`): `rstd.vt` does not compile, and says why.

pub const available = false;
pub const missing = "rstd.vt needs Unicode's character data: build rstd with -Dunicode-data (a dependent passes .@\"unicode-data\" = true, or buildutils.addRstd's .unicode_data)";
