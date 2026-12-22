//! commctrl.h's notification codes that zigwin32 does not generate, as the
//! `u32` that `NMHDR.code` holds (commctrl.h: `NM_FIRST` is 0, `LVN_FIRST`
//! -100, `TVN_FIRST` -400, `TCN_FIRST` -550, `DTN_FIRST2` -753).

/// A double click on a common control (`NM_FIRST - 3`)
pub const NM_DBLCLK: u32 = code(-3);
/// A list view's item changed, its state among what may have (`LVN_FIRST - 1`)
pub const LVN_ITEMCHANGED: u32 = code(-101);
/// A tree view's selection changed (`TVN_FIRST - 51`)
pub const TVN_SELCHANGEDW: u32 = code(-451);
/// A tab control's selected tab changed (`TCN_FIRST - 1`)
pub const TCN_SELCHANGE: u32 = code(-551);
/// A date picker's date changed (`DTN_FIRST2 - 6`)
pub const DTN_DATETIMECHANGE: u32 = code(-759);

fn code(value: i32) u32 {
    return @bitCast(value);
}

test {
    _ = @import("_test/commctrl.zig");
}
