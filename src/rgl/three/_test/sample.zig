//! `nearestIndex`: the texel a coordinate falls in, at its edges too (T505).

const sample = @import("../sample.zig");
const rstd = @import("rstd");
const zigstd = rstd.zigstd;

test "nearestIndex: the texel t falls in, its first edge included, wrapped or clamped" {
    try zigstd.testExpectEqual(@as(u32, 0), sample.nearestIndex(0, 16, .repeat));
    try zigstd.testExpectEqual(@as(u32, 0), sample.nearestIndex(0, 16, .clamp));
    try zigstd.testExpectEqual(@as(u32, 1), sample.nearestIndex(1.0 / 16.0, 16, .repeat));
    try zigstd.testExpectEqual(@as(u32, 15), sample.nearestIndex(0.999, 16, .repeat));
    try zigstd.testExpectEqual(@as(u32, 0), sample.nearestIndex(1, 16, .repeat));
    try zigstd.testExpectEqual(@as(u32, 15), sample.nearestIndex(1, 16, .clamp));
    try zigstd.testExpectEqual(@as(u32, 0), sample.nearestIndex(-1, 16, .repeat));
    try zigstd.testExpectEqual(@as(u32, 15), sample.nearestIndex(-0.01, 16, .repeat));
    try zigstd.testExpectEqual(@as(u32, 0), sample.nearestIndex(-0.01, 16, .clamp));
}
