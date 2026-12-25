//! Windows's Debugger Engine (`dbgeng.dll`, the engine of WinDbg, which is
//! part of Windows): `Engine` runs and inspects a program, `Language` is
//! how its values are shown, `C` that of C and C++, and `Adapter` a debug
//! adapter on them (`rstd.dap`).

pub const Engine = @import("Engine.zig");
pub const Language = @import("Language.zig");
pub const C = @import("c/C.zig");
pub const Adapter = @import("adapter/Adapter.zig");

test {
    _ = Engine;
    _ = C;
    _ = Adapter;
    _ = @import("c/write.zig");
    _ = @import("adapter/hits.zig");
}
