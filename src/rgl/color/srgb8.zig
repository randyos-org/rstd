//! sRGB bytes to linear light and back by table, for blending many pixels:
//! the same values as `gammaDecodeChannel` and `gammaEncodeChannel` with
//! `floatToByte`, without a power per channel.

const standards = @import("standards.zig");

const law = standards.SrgbStd.gamma_law;

/// Linear light of each byte.
const decode_table: [256]f32 = blk: {
    @setEvalBranchQuota(100000);
    var t: [256]f32 = undefined;
    for (&t, 0..) |*v, i| v.* = standards.gammaDecodeChannel(law, @as(f32, @floatFromInt(i)) / 255);
    break :blk t;
};

/// `thresholds[k]`: the linear light from which a channel rounds to byte k + 1.
const thresholds: [255]f32 = blk: {
    @setEvalBranchQuota(100000);
    var t: [255]f32 = undefined;
    for (&t, 0..) |*v, i| v.* = standards.gammaDecodeChannel(law, (@as(f32, @floatFromInt(i)) + 0.5) / 255);
    break :blk t;
};

/// The linear light of sRGB byte `b`.
pub fn decode(b: u8) f32 {
    return decode_table[b];
}

/// The sRGB byte nearest linear light `l`, clamped to 0 and 1.
pub fn encode(l: f32) u8 {
    var k: u32 = 0;
    var step: u32 = 128;
    while (step > 0) : (step >>= 1) {
        if (k + step <= thresholds.len and l >= thresholds[k + step - 1]) k += step;
    }
    return @intCast(k);
}
