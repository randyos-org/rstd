//! The bodies of the console calls that microsoft/terminal's host answers,
//! in the layout of `dep/Console/conmsgl1.h`, `conmsgl2.h` and `conmsgl3.h`
//! (the commit in `upstream.txt`): the same bytes hold what the client
//! passes and what it gets back. Strings and arrays follow the body in the
//! client's input, or take its output.
const console = @import("win32").system.console;

const COORD = console.COORD;
const SMALL_RECT = console.SMALL_RECT;
/// `BOOLEAN`: 0 or not.
const Bool = u8;

// layer 1

pub const GetCodePage = extern struct { code_page: u32, output: Bool };
pub const Mode = extern struct { mode: u32 };
pub const GetEventCount = extern struct { ready: u32 };
pub const GetInput = extern struct { records: u32, flags: u16, unicode: Bool };
pub const Read = extern struct {
    unicode: Bool,
    ctrl_z: Bool,
    exe_name_length: u16,
    initial_bytes: u32,
    ctrl_wakeup_mask: u32,
    control_keys: u32,
    bytes: u32,
};
pub const Write = extern struct { bytes: u32, unicode: Bool };
pub const LangId = extern struct { id: u16 };

// layer 2

/// What a fill writes, and what the calls on strings of cells take.
pub const Element = enum(u32) { ascii = 1, real_unicode = 2, attribute = 3, false_unicode = 4, _ };

pub const Fill = extern struct { at: COORD, element_type: Element, element: u16, length: u32 };
pub const CtrlEvent = extern struct { event: u32, group: u32 };
pub const SetCodePage = extern struct { code_page: u32, output: Bool };
pub const Cursor = extern struct { size: u32, visible: Bool };
pub const ScreenBufferInfo = extern struct {
    size: COORD,
    cursor: COORD,
    scroll: COORD,
    attributes: u16,
    window: COORD,
    max_window: COORD,
    popup_attributes: u16,
    fullscreen: Bool,
    colors: [16]u32,
};
pub const Size = extern struct { size: COORD };
pub const Scroll = extern struct {
    from: SMALL_RECT,
    clip: SMALL_RECT,
    clipped: Bool,
    unicode: Bool,
    to: COORD,
    fill: console.CHAR_INFO,
};
pub const TextAttribute = extern struct { attributes: u16 };
pub const WindowInfo = extern struct { absolute: Bool, window: SMALL_RECT };
pub const CellString = extern struct { at: COORD, element_type: Element, records: u32 };
pub const WriteInput = extern struct { records: u32, unicode: Bool, append: Bool };
pub const Cells = extern struct { region: SMALL_RECT, unicode: Bool };
pub const GetTitle = extern struct { length: u32, unicode: Bool, original: Bool };
pub const SetTitle = extern struct { unicode: Bool };

// layer 3

pub const MouseInfo = extern struct { buttons: u32 };
pub const FontSize = extern struct { index: u32, size: COORD };
pub const CurrentFont = extern struct {
    maximum_window: Bool,
    index: u32,
    size: COORD,
    family: u32,
    weight: u32,
    face: [32]u16,
};
pub const SetDisplayMode = extern struct { flags: u32, size: COORD };
pub const DisplayMode = extern struct { flags: u32 };
pub const AddAlias = extern struct { source_length: u16, target_length: u16, exe_length: u16, unicode: Bool };
pub const GetAlias = AddAlias;
/// A length in bytes, for the calls on aliases and command history.
pub const Length = extern struct { bytes: u32, unicode: Bool };
pub const GetAliases = extern struct { unicode: Bool, bytes: u32 };
pub const ExpungeHistory = extern struct { unicode: Bool };
pub const CommandCount = extern struct { count: u32, unicode: Bool };
/// The console's window, 64 bits wide for clients of either width.
pub const Window = extern struct { hwnd: u64 };
pub const SelectionInfo = extern struct { info: console.CONSOLE_SELECTION_INFO };
pub const ProcessList = extern struct { count: u32 };
pub const History = extern struct { buffer_size: u32, buffers: u32, flags: u32 };
