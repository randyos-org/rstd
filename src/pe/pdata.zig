//! `.pdata`, the x64 function table, and the names an entry point goes by.
//! Ported from the RAD Debugger's `pe/pe.c`
//! (`pe_pdata_off_from_voff__binary_search_x8664`, `pe_get_entry_point_names`)
//! at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const format = rstd.pe.format;
const BinInfo = rstd.pe.BinInfo;

/// The `.pdata` entry `i` of `raw_pdata`.
pub fn entry(raw_pdata: []const u8, i: u64) ?format.IntelPdata {
    return bytes.readAt(format.IntelPdata, raw_pdata, i * @sizeOf(format.IntelPdata));
}

/// The offset in `raw_pdata` of the entry whose function holds `voff`, null
/// where none does. The entries are sorted by their first offset.
/// `pe_pdata_off_from_voff__binary_search_x8664`, which answers 0 for none.
pub fn offFromVoff(raw_pdata: []const u8, voff: u64) ?u64 {
    const count = raw_pdata.len / @sizeOf(format.IntelPdata);
    if (count == 0) return null;
    if (voff < entry(raw_pdata, 0).?.voff_first) return null;
    // the last entry whose first offset is at or below voff
    var lo: u64 = 0;
    var hi: u64 = count;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (voff < entry(raw_pdata, mid).?.voff_first) hi = mid else lo = mid;
    }
    const e = entry(raw_pdata, lo).?;
    if (e.voff_first <= voff and voff < e.voff_one_past_last) return lo * @sizeOf(format.IntelPdata);
    return null;
}

const dll_x86 = [_][]const u8{"__DllMainCRTStartup@12"};
const dll_other = [_][]const u8{"_DllMainCRTStartup"};
const gui = [_][]const u8{ "WinMain", "wWinMain", "WinMainCRTStartup", "wWinMainCRTStartup" };
const cui = [_][]const u8{ "main", "wmain", "mainCRTStartup", "wmainCRTStartup" };

/// The names of the functions a program of this kind starts in, the user's
/// first. `pe_get_entry_point_names`.
pub fn entryPointNames(machine: BinInfo.Machine, subsystem: std.coff.Subsystem, characteristics: std.coff.Header.Flags) []const []const u8 {
    if (characteristics.DLL) return if (machine == .I386) &dll_x86 else &dll_other;
    return switch (subsystem) {
        .WINDOWS_GUI => &gui,
        .WINDOWS_CUI => &cui,
        else => &.{},
    };
}
