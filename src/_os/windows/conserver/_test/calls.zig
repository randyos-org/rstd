//! The calls' bodies, against what a C compiler makes of microsoft/terminal's
//! `dep/Console/conmsgl1.h`, `conmsgl2.h` and `conmsgl3.h` for x86_64, and
//! the table's shape (the commit in `../upstream.txt`).
const std = @import("std");
const bodies = @import("../bodies.zig");
const calls = @import("../calls.zig");
const messages = @import("../messages.zig");

const Call = calls.Call;
const expectEqual = std.testing.expectEqual;

test "conserver calls: the size of each body" {
    const sizes = [_]struct { Call, u32 }{
        .{ .get_code_page, 8 },
        .{ .get_mode, 4 },
        .{ .set_mode, 4 },
        .{ .get_event_count, 4 },
        .{ .get_input, 8 },
        .{ .read, 20 },
        .{ .write, 8 },
        .{ .get_lang_id, 2 },
        .{ .fill, 16 },
        .{ .generate_ctrl_event, 8 },
        .{ .set_active_screen_buffer, 0 },
        .{ .flush_input, 0 },
        .{ .set_code_page, 8 },
        .{ .get_cursor, 8 },
        .{ .set_cursor, 8 },
        .{ .get_screen_buffer_info, 92 },
        .{ .set_screen_buffer_info, 92 },
        .{ .set_screen_buffer_size, 4 },
        .{ .set_cursor_position, 4 },
        .{ .get_largest_window_size, 4 },
        .{ .scroll, 26 },
        .{ .set_text_attribute, 2 },
        .{ .set_window_info, 10 },
        .{ .read_cell_string, 12 },
        .{ .write_input, 8 },
        .{ .write_cells, 10 },
        .{ .write_cell_string, 12 },
        .{ .read_cells, 10 },
        .{ .get_title, 8 },
        .{ .set_title, 1 },
        .{ .get_mouse_info, 4 },
        .{ .get_font_size, 8 },
        .{ .get_current_font, 84 },
        .{ .set_display_mode, 8 },
        .{ .get_display_mode, 4 },
        .{ .add_alias, 8 },
        .{ .get_alias, 8 },
        .{ .get_aliases_length, 8 },
        .{ .get_alias_exes_length, 8 },
        .{ .get_aliases, 8 },
        .{ .get_alias_exes, 8 },
        .{ .expunge_command_history, 1 },
        .{ .set_number_of_commands, 8 },
        .{ .get_command_history_length, 8 },
        .{ .get_command_history, 8 },
        .{ .get_window, 8 },
        .{ .get_selection_info, 16 },
        .{ .get_process_list, 4 },
        .{ .get_history, 12 },
        .{ .set_history, 12 },
        .{ .set_current_font, 84 },
    };
    try expectEqual(51, sizes.len);
    for (sizes) |s| {
        try expectEqual(s[1], s[0].bodySize());
        try std.testing.expect(s[1] <= messages.max_body);
    }
}

test "conserver calls: offsets where padding could move them" {
    try expectEqual(12, @offsetOf(bodies.Fill, "length"));
    try expectEqual(22, @offsetOf(bodies.ScreenBufferInfo, "popup_attributes"));
    try expectEqual(28, @offsetOf(bodies.ScreenBufferInfo, "colors"));
    try expectEqual(18, @offsetOf(bodies.Scroll, "to"));
    try expectEqual(22, @offsetOf(bodies.Scroll, "fill"));
    try expectEqual(2, @offsetOf(bodies.WindowInfo, "window"));
    try expectEqual(4, @offsetOf(bodies.Read, "initial_bytes"));
    try expectEqual(20, @offsetOf(bodies.CurrentFont, "face"));
    try expectEqual(4, @offsetOf(bodies.GetAliases, "bytes"));
    try expectEqual(6, @offsetOf(bodies.AddAlias, "unicode"));
}

test "conserver calls: each number of the three layers is answered, deprecated or unknown" {
    var answered: usize = 0;
    var deprecated: usize = 0;
    for (calls.counts, 1..) |count, layer| {
        for (0..count + 1) |i| switch (calls.lookup(@intCast(layer << 24 | i))) {
            .call => answered += 1,
            .deprecated => deprecated += 1,
            .unknown => try expectEqual(count, i),
        };
    }
    try expectEqual(51, answered);
    try expectEqual(26, deprecated);
    try expectEqual(.unknown, calls.lookup(0));
    try expectEqual(.unknown, calls.lookup(0x04000000));
}
