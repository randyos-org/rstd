//! Which algorithm `getrf`, `potrf`, `trtri` and `lauum` take (issue #1297):
//! ReLAPACK's recursion for `getrf`, OpenBLAS's for the others;
//! `-Drelapack` takes all four from ReLAPACK, as OpenBLAS's
//! `RELAPACK_REPLACE`.

const options = @import("lapack_options");

pub const Algorithm = enum { openblas, relapack };

const others: Algorithm = if (options.relapack) .relapack else .openblas;

pub const getrf: Algorithm = .relapack;
pub const potrf = others;
pub const trtri = others;
pub const lauum = others;
