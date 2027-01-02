const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const menu = rstd.windows.menu;

const L = std.unicode.utf8ToUtf16LeStringLiteral;

fn expectLabel(want: []const u16, text: []const u8, mnemonic: ?u8) !void {
    var buf: [menu.max_label + 1]u16 = undefined;
    try std.testing.expectEqualSlices(u16, want, try menu.label(&buf, text, mnemonic));
}

test "menu label: the mnemonic is marked at a word's start, else at its first place" {
    try expectLabel(L("F&ormat"), "Format", 'o');
    try expectLabel(L("&File"), "File", 'f');
    try expectLabel(L("Save &as..."), "Save as...", 'a');
    try expectLabel(L("Align &lefts"), "Align lefts", 'l');
    try expectLabel(L("E&xit"), "Exit", 'X');
    try expectLabel(L("Plain"), "Plain", null);
}

test "menu label: the shortcut after a tab is kept and not searched" {
    try expectLabel(L("&Open...\tCtrl+O"), "Open...\tCtrl+O", 'O');
    var buf: [menu.max_label + 1]u16 = undefined;
    try std.testing.expectError(error.MnemonicNotInText, menu.label(&buf, "Undo\tCtrl+Z", 'z'));
}

test "menu label: an ampersand of the text is doubled" {
    try expectLabel(L("Cut && &paste"), "Cut & paste", 'p');
}

test "menu label: text beyond ASCII, bad text and long text" {
    try expectLabel(L("&Größe"), "Größe", 'g');
    var buf: [menu.max_label + 1]u16 = undefined;
    try std.testing.expectError(error.InvalidUtf8, menu.label(&buf, "\xff", null));
    const long: [menu.max_label + 1]u8 = @splat('a');
    try std.testing.expectError(error.TextTooLong, menu.label(&buf, &long, null));
    try std.testing.expectError(error.TextTooLong, menu.label(&buf, long[0..menu.max_label], 'a'));
}

test "menu: items, a submenu and a separator are appended" {
    if (sysinfo.target.os.tag != .windows) return error.SkipZigTest;
    const win32 = @import("win32");
    const wm = win32.ui.windows_and_messaging;
    const user32 = win32.user32;
    const bar = user32.CreateMenu() orelse return error.SkipZigTest;
    defer _ = user32.DestroyMenu(bar);
    const sub = user32.CreatePopupMenu() orelse return error.SkipZigTest;
    try menu.appendItem(sub, 7, "Open...\tCtrl+O", 'o');
    try menu.appendSeparator(sub);
    try menu.appendSubmenu(bar, sub, "File", 'f');
    try std.testing.expectEqual(@as(i32, 2), user32.GetMenuItemCount(sub));
    try std.testing.expectEqual(@as(u32, 7), user32.GetMenuItemID(sub, 0));
    var text: [16:0]u16 = undefined;
    const n = user32.GetMenuStringW(bar, 0, &text, text.len, wm.MF_BYPOSITION);
    try std.testing.expectEqualSlices(u16, L("&File"), text[0..@intCast(n)]);
}
