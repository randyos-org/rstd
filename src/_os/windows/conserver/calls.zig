//! The console calls by number: a layer from 1 in the top byte, the place in
//! the layer below. The order is that of `dep/Console/conmsgl1.h`,
//! `conmsgl2.h` and `conmsgl3.h` of microsoft/terminal, and which are
//! answered at all and with how long a body is that of the table in
//! `src/server/ApiSorter.cpp` (the commit in `upstream.txt`).
const std = @import("std");
const bodies = @import("bodies.zig");

/// The calls there are in each layer, those no longer answered included.
pub const counts = [3]u32{ 10, 22, 45 };

/// The calls that microsoft/terminal's host answers.
pub const Call = enum(u32) {
    get_code_page = 0x01000000,
    get_mode = 0x01000001,
    set_mode = 0x01000002,
    get_event_count = 0x01000003,
    get_input = 0x01000004,
    read = 0x01000005,
    write = 0x01000006,
    get_lang_id = 0x01000008,

    fill = 0x02000000,
    generate_ctrl_event = 0x02000001,
    set_active_screen_buffer = 0x02000002,
    flush_input = 0x02000003,
    set_code_page = 0x02000004,
    get_cursor = 0x02000005,
    set_cursor = 0x02000006,
    get_screen_buffer_info = 0x02000007,
    set_screen_buffer_info = 0x02000008,
    set_screen_buffer_size = 0x02000009,
    set_cursor_position = 0x0200000A,
    get_largest_window_size = 0x0200000B,
    scroll = 0x0200000C,
    set_text_attribute = 0x0200000D,
    set_window_info = 0x0200000E,
    read_cell_string = 0x0200000F,
    write_input = 0x02000010,
    write_cells = 0x02000011,
    write_cell_string = 0x02000012,
    read_cells = 0x02000013,
    get_title = 0x02000014,
    set_title = 0x02000015,

    get_mouse_info = 0x03000001,
    get_font_size = 0x03000003,
    get_current_font = 0x03000004,
    set_display_mode = 0x0300000D,
    get_display_mode = 0x03000011,
    add_alias = 0x03000012,
    get_alias = 0x03000013,
    get_aliases_length = 0x03000014,
    get_alias_exes_length = 0x03000015,
    get_aliases = 0x03000016,
    get_alias_exes = 0x03000017,
    expunge_command_history = 0x03000018,
    set_number_of_commands = 0x03000019,
    get_command_history_length = 0x0300001A,
    get_command_history = 0x0300001B,
    get_window = 0x0300001F,
    get_selection_info = 0x03000028,
    get_process_list = 0x03000029,
    get_history = 0x0300002A,
    set_history = 0x0300002B,
    set_current_font = 0x0300002C,

    /// The least bytes its body has; a shorter one is refused.
    pub fn bodySize(self: Call) u32 {
        return switch (self) {
            .get_code_page => @sizeOf(bodies.GetCodePage),
            .get_mode, .set_mode => @sizeOf(bodies.Mode),
            .get_event_count => @sizeOf(bodies.GetEventCount),
            .get_input => @sizeOf(bodies.GetInput),
            .read => @sizeOf(bodies.Read),
            .write => @sizeOf(bodies.Write),
            .get_lang_id => @sizeOf(bodies.LangId),
            .fill => @sizeOf(bodies.Fill),
            .generate_ctrl_event => @sizeOf(bodies.CtrlEvent),
            .set_active_screen_buffer, .flush_input => 0,
            .set_code_page => @sizeOf(bodies.SetCodePage),
            .get_cursor, .set_cursor => @sizeOf(bodies.Cursor),
            .get_screen_buffer_info, .set_screen_buffer_info => @sizeOf(bodies.ScreenBufferInfo),
            .set_screen_buffer_size, .set_cursor_position, .get_largest_window_size => @sizeOf(bodies.Size),
            .scroll => @sizeOf(bodies.Scroll),
            .set_text_attribute => @sizeOf(bodies.TextAttribute),
            .set_window_info => @sizeOf(bodies.WindowInfo),
            .read_cell_string, .write_cell_string => @sizeOf(bodies.CellString),
            .write_input => @sizeOf(bodies.WriteInput),
            .write_cells, .read_cells => @sizeOf(bodies.Cells),
            .get_title => @sizeOf(bodies.GetTitle),
            .set_title => @sizeOf(bodies.SetTitle),
            .get_mouse_info => @sizeOf(bodies.MouseInfo),
            .get_font_size => @sizeOf(bodies.FontSize),
            .get_current_font, .set_current_font => @sizeOf(bodies.CurrentFont),
            .set_display_mode => @sizeOf(bodies.SetDisplayMode),
            .get_display_mode => @sizeOf(bodies.DisplayMode),
            .add_alias, .get_alias => @sizeOf(bodies.AddAlias),
            .get_aliases_length, .get_alias_exes_length, .get_alias_exes, .get_command_history_length, .get_command_history => @sizeOf(bodies.Length),
            .get_aliases => @sizeOf(bodies.GetAliases),
            .expunge_command_history => @sizeOf(bodies.ExpungeHistory),
            .set_number_of_commands => @sizeOf(bodies.CommandCount),
            .get_window => @sizeOf(bodies.Window),
            .get_selection_info => @sizeOf(bodies.SelectionInfo),
            .get_process_list => @sizeOf(bodies.ProcessList),
            .get_history, .set_history => @sizeOf(bodies.History),
        };
    }
};

/// What a number means.
pub const Lookup = union(enum) {
    call: Call,
    /// A call Windows once had and its host now refuses.
    deprecated,
    unknown,
};

pub fn lookup(number: u32) Lookup {
    if (std.enums.fromInt(Call, number)) |c| return .{ .call = c };
    const layer = number >> 24;
    if (layer < 1 or layer > counts.len) return .unknown;
    return if (number & 0xFFFFFF < counts[layer - 1]) .deprecated else .unknown;
}

test {
    _ = @import("_test/calls.zig");
}
