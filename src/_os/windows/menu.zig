//! Menu items from plain UTF-8 text. The letter that picks an item from the
//! keyboard is named beside the text, not marked in it with `&`, so the text
//! stays a readable word for a spelling checker and for another platform.
const std = @import("std");
const win32 = @import("win32");

const user32 = win32.user32;
const wm = win32.ui.windows_and_messaging;

/// The longest label, in UTF-8 bytes, once its marks are in
pub const max_label = 255;

pub const LabelError = error{ TextTooLong, InvalidUtf8, MnemonicNotInText };
pub const AppendError = LabelError || error{AppendFailed};

/// `text` as Windows wants a menu's label, in `buf`: `&` before `mnemonic`
/// (an ASCII letter or digit, in either case) where a word begins with it,
/// else at its first place; every `&` of the text doubled. Whatever follows
/// a tab (the shortcut's name) is not searched.
pub fn label(buf: *[max_label + 1]u16, text: []const u8, mnemonic: ?u8) LabelError![:0]u16 {
    const at: ?usize = if (mnemonic) |m| try place(text, m) else null;
    var marked: [max_label]u8 = undefined;
    var len: usize = 0;
    for (text, 0..) |c, i| {
        const extra: usize = if (i == at or c == '&') 1 else 0;
        if (len + extra + 1 > marked.len) return error.TextTooLong;
        if (extra == 1) {
            marked[len] = '&';
            len += 1;
        }
        marked[len] = c;
        len += 1;
    }
    // UTF-16 never takes more units than UTF-8 takes bytes
    const n = try std.unicode.utf8ToUtf16Le(buf[0..max_label], marked[0..len]);
    buf[n] = 0;
    return buf[0..n :0];
}

// where the mark goes: the first word that begins with the letter, else
// the letter's first place
fn place(text: []const u8, mnemonic: u8) error{MnemonicNotInText}!usize {
    const end = std.mem.findScalar(u8, text, '\t') orelse text.len;
    var first: ?usize = null;
    for (text[0..end], 0..) |c, i| {
        if (std.ascii.toLower(c) != std.ascii.toLower(mnemonic)) continue;
        if (i == 0 or text[i - 1] == ' ') return i;
        if (first == null) first = i;
    }
    return first orelse error.MnemonicNotInText;
}

/// Adds an item that sends the command `id`
pub fn appendItem(menu: wm.HMENU, id: usize, text: []const u8, mnemonic: ?u8) AppendError!void {
    try append(menu, wm.MF_STRING, id, text, mnemonic);
}

/// Adds an item that opens `sub`
pub fn appendSubmenu(menu: wm.HMENU, sub: wm.HMENU, text: []const u8, mnemonic: ?u8) AppendError!void {
    try append(menu, wm.MF_POPUP, @intFromPtr(sub), text, mnemonic);
}

/// Adds a line between items
pub fn appendSeparator(menu: wm.HMENU) error{AppendFailed}!void {
    if (user32.AppendMenuW(menu, wm.MF_SEPARATOR, 0, null) == 0) return error.AppendFailed;
}

fn append(menu: wm.HMENU, flags: wm.MENU_ITEM_FLAGS, id: usize, text: []const u8, mnemonic: ?u8) AppendError!void {
    var buf: [max_label + 1]u16 = undefined;
    const wide = try label(&buf, text, mnemonic);
    if (user32.AppendMenuW(menu, flags, id, wide.ptr) == 0) return error.AppendFailed;
}

test {
    _ = @import("_test/menu.zig");
}
