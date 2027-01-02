//! Where the time zones come from, and what counts as wrong in their file.
const std = @import("std");
const units = @import("rstd").units;

/// The URL of the folder with the latest release of the IANA Time Zone
/// Database, and the names of the files fetched from it.
pub const base_url = "https://data.iana.org/time-zones/tzdb/";
pub const version_file = "version";
pub const data_file = "tzdata.zi";
/// The server is asked again this long after it answered.
pub const check_interval: std.Io.Duration = .fromSeconds(units.day2sec);
/// Added to the name of the time zone file, for the file that says when the
/// server was asked, and the release known then.
pub const check_file_suffix = ".asked";
/// A server that sends nothing for this long is given up.
pub const timeout: std.Io.Duration = .fromSeconds(10);
/// The first and last year the file may name, all in the Gregorian calendar.
pub const year_range = [2]i64{ 1600, 2500 };
/// Seconds from 1970; times beyond are cut to it.
pub const max_seconds = 1e15;
/// The largest file of time zones read.
pub const max_bytes = 1 << 20;
