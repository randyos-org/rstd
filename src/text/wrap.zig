//! A line broken into rows no wider than a number of columns, as a
//! fixed-width font shows it: after the last space or tab that fits, or
//! within a word longer than a row. Spaces and tabs at a row's end may go
//! past it, so that no row begins with the spaces between two words. Each
//! row counts its columns, and its tabs' stops, from its own start.

const std = @import("std");
const columns_mod = @import("columns.zig");

const Allocator = std.mem.Allocator;

/// The rows of a line after its first, one at a time.
pub const Rows = struct {
    line: []const u8,
    columns: u64,
    tab_width: u64,
    at: usize = 0,

    /// The byte offset in the line where the next row begins; null after
    /// the last.
    pub fn next(self: *Rows) ?usize {
        if (self.columns == 0) return null;
        var col: u64 = 0;
        // where a new row may begin: after a space or tab of this row
        var brk: ?usize = null;
        var i = self.at;
        while (i < self.line.len) {
            const c = self.line[i];
            const n = @min(self.line.len - i, std.unicode.utf8ByteSequenceLength(c) catch 1);
            const w = columns_mod.next(c, col, self.tab_width) - col;
            const space = c == ' ' or c == '\t';
            if (col + w > self.columns and col > 0 and !space) {
                self.at = brk orelse i;
                return self.at;
            }
            col += w;
            if (space) brk = i + n;
            i += n;
        }
        self.at = self.line.len;
        return null;
    }
};

/// Appends to `out` the byte offsets in `line` where its rows after the
/// first begin, for rows of `columns` columns; none when `columns` is 0.
pub fn rowStarts(gpa: Allocator, line: []const u8, columns: u64, tab_width: u64, out: *std.ArrayList(u64)) Allocator.Error!void {
    var rows: Rows = .{ .line = line, .columns = columns, .tab_width = tab_width };
    while (rows.next()) |at| try out.append(gpa, at);
}

/// How many rows `line` takes in rows of `columns` columns.
pub fn rowCount(line: []const u8, columns: u64, tab_width: u64) u64 {
    var rows: Rows = .{ .line = line, .columns = columns, .tab_width = tab_width };
    var n: u64 = 1;
    while (rows.next() != null) n += 1;
    return n;
}
