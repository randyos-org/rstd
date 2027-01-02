pub const clipboard = @import("clipboard.zig");
pub const clipboard_image = @import("clipboard_image.zig");
pub const commctrl = @import("commctrl.zig");
pub const compressed_file = @import("compressed_file.zig");
pub const console = @import("console.zig");
/// `void` elsewhere, and without libghostty-vt (no `-Dvt`, or 32-bit x86),
/// which keeps its screens.
pub const conserver = if (sysinfo.target.os.tag == .windows and ghostty.available) @import("conserver/__root__.zig") else void;
pub const conpty = @import("conpty.zig");
pub const connect = @import("connect.zig");
pub const environment = @import("environment.zig");
pub const FontFallback = @import("FontFallback.zig");
pub const fonts = @import("fonts.zig");
pub const http = @import("http.zig");
pub const constants = @import("constants.zig");
pub const job = @import("job.zig");
pub const local_time = @import("local_time.zig");
pub const menu = @import("menu.zig");
pub const pipe = @import("pipe.zig");
pub const messages = @import("messages.zig");
pub const present = @import("present.zig");
pub const process = @import("process.zig");
pub const shell = @import("shell.zig");
pub const stdio = @import("stdio.zig");

const sysinfo = @import("builtin");
const ghostty = @import("../../vt/ghostty.zig");
const rstd = @import("rstd");
const zigstd = rstd.zigstd;

test {
    zigstd.testRefAllDecls(@This());
}
