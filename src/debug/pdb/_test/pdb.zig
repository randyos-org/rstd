//! The MSF and info stream readers on the test programs' PDBs
//! (`build/testbins.zig`), checked against their images.

const std = @import("std");
const bins = @import("rstd_test_bins");
const pdb = @import("../__root__.zig");
const pe = @import("../../../pe/__root__.zig");

const testing = std.testing;
const gpa = testing.allocator;

/// The PE debug directory's CodeView record of `image`.
fn codeviewRecord(image: []const u8) !pe.DebugInfo {
    var bi: pe.BinInfo = try .init(gpa, image);
    defer bi.deinit(gpa);
    const infos = try pe.debugInfos(gpa, image, try bi.directory(image, .debug));
    defer gpa.free(infos);
    for (infos) |d| if (d.header.type == .CODEVIEW) return d;
    return error.NoCodeView;
}

test "pdb: the MSF's streams and the info stream match the image" {
    inline for (.{ .{ bins.prog_c_pdb, bins.prog_c_image }, .{ bins.prog_zig_pdb, bins.prog_zig_image }, .{ bins.lib_c_pdb, bins.lib_c_image } }) |c| {
        var m: pdb.msf.Parsed = try .init(gpa, c[0]);
        defer m.deinit(gpa);
        try testing.expect(m.streams.len > 5);
        try testing.expect(std.math.isPowerOfTwo(m.page_size));
        var info: pdb.Info = try .init(gpa, m.stream(pdb.FixedStream.info));
        defer info.deinit(gpa);
        try testing.expectEqual(pdb.format.InfoVersion.vc70, info.version);
        const cv = try codeviewRecord(c[1]);
        try testing.expect(info.auth_guid.eql(cv.guid));
        try testing.expectEqual(cv.age, info.age);
        try testing.expect(info.features.has_id_stream);
        const names = info.namedStream(pdb.format.names_stream_name);
        try testing.expect(names != pdb.msf.invalid_stream);
        const strtbl: pdb.Strtbl = .init(m.stream(names));
        try testing.expect(strtbl.bucket_count > 0);
        // every string in a bucket is found again by its hash
        for (0..strtbl.bucket_count) |i| {
            const s = strtbl.stringFromIndex(@intCast(i));
            if (s.len == 0) continue;
            try testing.expectEqual(@as(?u32, @intCast(i)), strtbl.indexFromString(s));
        }
    }
}

test "pdb: truncated MSFs and streams past the end are errors" {
    const data = bins.prog_c_pdb;
    try testing.expectError(error.TruncatedMsf, pdb.msf.RawStreamTable.init(gpa, data[0..40]));
    try testing.expectError(error.NotMsf, pdb.msf.RawStreamTable.init(gpa, "not an msf at all"));
    var st: pdb.msf.RawStreamTable = try .init(gpa, data);
    defer st.deinit(gpa);
    // the directory still reads, the largest stream's pages are gone
    var big: u16 = 0;
    for (st.streams, 0..) |s, i| if (s.size > st.streams[big].size) {
        big = @intCast(i);
    };
    try testing.expectError(error.StreamPastEnd, st.streamData(gpa, data[0..@intCast(st.page_size * 4)], big, .{ .max = std.math.maxInt(u64) }));
    // a range of a stream reads as the same bytes of the whole
    const whole = try st.streamData(gpa, data, big, .{ .max = std.math.maxInt(u64) });
    defer gpa.free(whole);
    const part = try st.streamData(gpa, data, big, .{ .min = st.page_size - 10, .max = 3 * st.page_size + 7 });
    defer gpa.free(part);
    try testing.expectEqualSlices(u8, whole[@intCast(st.page_size - 10)..@intCast(3 * st.page_size + 7)], part);
}
