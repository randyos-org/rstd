//! Which function answers which console call.
const cells = @import("cells.zig");
const calls = @import("calls.zig");
const handles = @import("handles.zig");
const messages = @import("messages.zig");
const policy = @import("policy.zig");
const processes = @import("processes.zig");
const queries = @import("queries.zig");
const reads = @import("reads.zig");
const recall = @import("recall.zig");
const sizes = @import("sizes.zig");
const window = @import("window.zig");
const Console = @import("Console.zig");
const Driver = @import("Driver.zig");
const Request = @import("Request.zig");

/// The answer to `request.call`, any but a write; `pending` has changed
/// nothing. With the screen's lock held.
pub fn answer(console: *Console, request: *Request, driver: *const Driver) Request.DataError!messages.Status {
    const gpa = console.gpa;
    if (policy.guards(request.call) and !console.clients.trusts(request.message.descriptor.process)) return .access_denied;
    return switch (request.call) {
        .get_mode => queries.getMode(console, request),
        .set_mode => queries.setMode(console, request),
        .get_code_page => queries.getCodePage(console, request),
        .set_code_page => queries.setCodePage(console, request),
        .get_lang_id => queries.getLangId(console, request),
        .get_cursor => queries.getCursor(console, request),
        .set_cursor => queries.setCursor(console, request),
        .set_cursor_position => queries.setCursorPosition(console, request),
        .set_text_attribute => queries.setTextAttribute(console, request),
        .get_screen_buffer_info => queries.getScreenBufferInfo(console, request),
        .get_largest_window_size => queries.getLargestWindowSize(console, request),
        .set_screen_buffer_size => sizes.setScreenBufferSize(console, request),
        .set_window_info => sizes.setWindowInfo(console, request),
        .set_screen_buffer_info => sizes.setScreenBufferInfo(console, request),
        .get_font_size => window.getFontSize(request),
        .get_current_font => window.getCurrentFont(console, request),
        .set_current_font => window.setCurrentFont(request),
        .get_display_mode => window.getDisplayMode(request),
        .set_display_mode => window.setDisplayMode(console, request),
        .get_selection_info => window.getSelectionInfo(request),
        .get_mouse_info => window.getMouseInfo(request),
        .get_window => window.getWindow(console, request),
        .get_title => try queries.getTitle(console, request, gpa),
        .set_title => try queries.setTitle(console, request, gpa, driver),
        .get_event_count => reads.getEventCount(console, request),
        .get_input => try reads.getInput(console, request, gpa),
        .read => try reads.readText(console, request, gpa, driver),
        .flush_input => reads.flush(console, request),
        .write_input => try reads.writeInput(console, request, gpa, driver),
        .get_process_list => try processes.getProcessList(console, request, gpa),
        .generate_ctrl_event => processes.generateCtrlEvent(console, request),
        .set_active_screen_buffer => try handles.setActive(console, request),
        .fill => try cells.fill(console, request, gpa),
        .scroll => try cells.scroll(console, request, gpa),
        .read_cells => try cells.readRect(console, request, gpa),
        .write_cells => try cells.writeRect(console, request, gpa, driver),
        .read_cell_string => try cells.readString(console, request, gpa),
        .write_cell_string => try cells.writeString(console, request, gpa, driver),
        .expunge_command_history => try recall.expungeHistory(console, request, gpa, driver),
        .set_number_of_commands => try recall.setNumberOfCommands(console, request, gpa, driver),
        .get_command_history_length => try recall.getHistoryLength(console, request, gpa, driver),
        .get_command_history => try recall.getHistory(console, request, gpa, driver),
        .get_history => recall.getHistoryInfo(console, request),
        .set_history => recall.setHistoryInfo(console, request, gpa),
        .add_alias => try recall.addAlias(console, request, gpa, driver),
        .get_alias => try recall.getAlias(console, request, gpa, driver),
        .get_aliases_length => try recall.getAliasesLength(console, request, gpa, driver),
        .get_aliases => try recall.getAliases(console, request, gpa, driver),
        .get_alias_exes_length => try recall.getAliasExesLength(console, request, gpa),
        .get_alias_exes => try recall.getAliasExes(console, request, gpa),
        else => .not_implemented,
    };
}
