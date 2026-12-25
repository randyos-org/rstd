//! Text being edited: a buffer (a piece table with a line index, an undo
//! history and several selections) read from and written to files in
//! their own encodings and line endings, made for an editor and for an
//! incremental parser that follows its changes.

const edit_mod = @import("edit.zig");

pub const Buffer = @import("Buffer.zig");
pub const History = @import("History.zig");
pub const Range = @import("Range.zig");
pub const Saved = @import("Saved.zig");
pub const Selection = @import("Selection.zig");
pub const Snapshot = @import("Snapshot.zig");
pub const clusters = @import("clusters.zig");
pub const columns = @import("columns.zig");
pub const cursors = @import("cursors.zig");
pub const diff = @import("diff.zig");
pub const find = @import("find.zig");
pub const format = @import("format.zig");
pub const gitignore = @import("gitignore.zig");
pub const history_graph = @import("history_graph.zig");
pub const lines = @import("lines.zig");
pub const pattern = @import("pattern.zig");
pub const search = @import("search.zig");
pub const unusual = @import("unusual.zig");
pub const whitespace = @import("whitespace.zig");
pub const wrap = @import("wrap.zig");

pub const Point = Buffer.Point;
pub const Change = Buffer.Change;
pub const Replacement = edit_mod.Replacement;
pub const EditError = edit_mod.EditError;

test {
    _ = @import("_test/buffer.zig");
    _ = @import("_test/clusters.zig");
    _ = @import("_test/cursors.zig");
    _ = @import("_test/diff.zig");
    _ = @import("_test/file.zig");
    _ = @import("_test/find.zig");
    _ = @import("_test/gitignore.zig");
    _ = @import("_test/history.zig");
    _ = @import("_test/history_graph.zig");
    _ = @import("_test/lines.zig");
    _ = @import("_test/pattern.zig");
    _ = @import("_test/saved.zig");
    _ = @import("_test/search.zig");
    _ = @import("_test/snapshot.zig");
    _ = @import("_test/unusual.zig");
    _ = @import("_test/whitespace.zig");
    _ = @import("_test/wrap.zig");
}
