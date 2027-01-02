const std = @import("std");
const rstd = @import("rstd");
const commctrl = rstd.windows.commctrl;

test "commctrl codes: commctrl.h's values, as NMHDR.code holds them" {
    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFD), commctrl.NM_DBLCLK);
    try std.testing.expectEqual(@as(u32, 0xFFFF_FF9B), commctrl.LVN_ITEMCHANGED);
    try std.testing.expectEqual(@as(u32, 0xFFFF_FE3D), commctrl.TVN_SELCHANGEDW);
    try std.testing.expectEqual(@as(u32, 0xFFFF_FDD9), commctrl.TCN_SELCHANGE);
    try std.testing.expectEqual(@as(u32, 0xFFFF_FD09), commctrl.DTN_DATETIMECHANGE);
}
