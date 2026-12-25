//! Windows's Debugger Engine (`dbgeng.dll`, the engine of WinDbg, which is
//! part of Windows): `Engine` runs and inspects a program, `Language` is
//! how its values are shown, and `C` that of C and C++.

pub const Engine = @import("Engine.zig");
pub const Language = @import("Language.zig");
pub const C = @import("c/C.zig");

test {
    _ = Engine;
    _ = C;
    _ = @import("c/write.zig");
}
