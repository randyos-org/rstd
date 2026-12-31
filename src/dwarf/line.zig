//! Line number programs (DWARF 5, 6.2), versions 2 to 5: the files and
//! directories of a unit and the rows its program makes. Written after the
//! RAD Debugger's `dwarf/dwarf_parse.c` (`dw_line_table_from_data` and its
//! kin) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const cursor = @import("cursor.zig");
const form = @import("form.zig");
const header = @import("header.zig");
const File = @import("File.zig");
const Unit = @import("unit.zig").Unit;

const AT = std.dwarf.AT;
const LNCT = std.dwarf.LNCT;
const LNE = std.dwarf.LNE;
const LNS = std.dwarf.LNS;
const Allocator = std.mem.Allocator;
const Cursor = cursor.Cursor;

pub const Error = Allocator.Error || form.Error || header.Error || error{
    /// A header whose numbers a program cannot run on.
    BadLineHeader,
};

pub const SourceFile = struct {
    name: []const u8,
    /// Its directory's index in `Table.dirs`.
    dir: u64,
    md5: ?[16]u8 = null,
    /// When it was changed, 0 where that is not said.
    timestamp: u64 = 0,
};

pub const Row = struct {
    address: u64,
    /// An index in `Table.files`; it may be past its end.
    file: u32,
    /// 0 for code of no line.
    line: u32,
    column: u16,
    is_stmt: bool,
    /// The address past the sequence, whose other fields say nothing.
    end_sequence: bool,
};

pub const Table = struct {
    /// As the program counts them. Before DWARF 5 the first of each was
    /// left to the unit, whose directory and name are put there.
    dirs: []const []const u8,
    files: []const SourceFile,
    rows: []const Row,
};

/// The line table of unit `unit`, allocated from `arena`; null for a unit
/// with none.
pub fn ofUnit(arena: Allocator, f: *const File, unit: u32) Error!?Table {
    const u = &f.units[unit];
    // a split unit's lines stay in the image
    const own = u.skeleton orelse u;
    const v = own.attr(0, AT.stmt_list) orelse return null;
    const off = v.toOffset() orelse return null;
    return try parse(arena, own, off, u.rootString(AT.comp_dir), u.rootString(AT.name));
}

/// How a program reads its numbers.
const Machine = struct {
    enc: form.Encoding,
    min_inst_len: u64,
    max_ops: u64,
    default_is_stmt: bool,
    line_base: i64,
    line_range: u8,
    opcode_base: u8,
    /// The operand count of each standard opcode from 1 on.
    opcode_lengths: []const u8,
};

fn parse(arena: Allocator, u: *const Unit, off: u64, comp_dir: []const u8, unit_name: []const u8) Error!Table {
    const section = u.sections.line;
    var c: Cursor = .at(section, off);
    const length: header.Length = try .read(&c);
    c = .at(section[0..@intCast(length.end)], c.pos());
    var m: Machine = undefined;
    m.enc = .{ .version = try c.int(u16), .format = length.format, .addr_size = u.header.encoding.addr_size };
    if (m.enc.version < 2 or m.enc.version > 5) return error.UnsupportedVersion;
    if (m.enc.version >= 5) {
        m.enc.addr_size = try c.int(u8);
        _ = try c.int(u8); // the size of a segment selector
    }
    const header_len = try c.sized(m.enc.offsetSize());
    const program_off = c.pos() +| header_len;
    m.min_inst_len = try c.int(u8);
    m.max_ops = if (m.enc.version >= 4) try c.int(u8) else 1;
    m.default_is_stmt = try c.int(u8) != 0;
    m.line_base = try c.int(i8);
    m.line_range = try c.int(u8);
    m.opcode_base = try c.int(u8);
    if (m.max_ops == 0 or m.line_range == 0 or m.opcode_base == 0) return error.BadLineHeader;
    m.opcode_lengths = try c.bytes(m.opcode_base - 1);

    var dirs: std.ArrayList([]const u8) = .empty;
    var files: std.ArrayList(SourceFile) = .empty;
    if (m.enc.version >= 5) {
        for (try entries(arena, u, &c, m.enc)) |e| try dirs.append(arena, e.name);
        try files.appendSlice(arena, try entries(arena, u, &c, m.enc));
    } else {
        try dirs.append(arena, comp_dir);
        try files.append(arena, .{ .name = unit_name, .dir = 0 });
        while (true) {
            const dir = try c.cstr();
            if (dir.len == 0) break;
            try dirs.append(arena, dir);
        }
        while (true) {
            const name = try c.cstr();
            if (name.len == 0) break;
            try files.append(arena, try oldEntry(&c, name));
        }
    }
    c = .at(c.r.buffer[0..c.r.end], program_off);
    const rows = try run(arena, &c, &m, &files);
    return .{ .dirs = dirs.items, .files = files.items, .rows = rows };
}

/// What follows a file's name before DWARF 5: directory, time and size.
fn oldEntry(c: *Cursor, name: []const u8) cursor.Error!SourceFile {
    const dir = try c.uleb();
    const timestamp = try c.uleb();
    _ = try c.uleb();
    return .{ .name = name, .dir = dir, .timestamp = timestamp };
}

/// A DWARF 5 table of directories or files, preceded by its columns.
fn entries(arena: Allocator, u: *const Unit, c: *Cursor, enc: form.Encoding) Error![]SourceFile {
    const Column = struct { content: u64, form: u64 };
    const columns = try arena.alloc(Column, try c.int(u8));
    for (columns) |*col| col.* = .{ .content = try c.uleb(), .form = try c.uleb() };
    const count = try c.uleb();
    // entries without a column would take no bytes, however many
    if (columns.len == 0) return if (count == 0) &.{} else error.BadLineHeader;
    var out: std.ArrayList(SourceFile) = .empty;
    for (0..std.math.cast(usize, count) orelse return error.BadLineHeader) |_| {
        var e: SourceFile = .{ .name = "", .dir = 0 };
        for (columns) |col| {
            const v = try form.read(c, col.form, 0, enc);
            switch (col.content) {
                LNCT.path => e.name = u.string(v) orelse "",
                LNCT.directory_index => e.dir = v.toUnsigned() orelse 0,
                LNCT.timestamp => e.timestamp = v.toUnsigned() orelse 0,
                LNCT.MD5 => switch (v) {
                    .data16 => |d| e.md5 = d,
                    else => {},
                },
                else => {},
            }
        }
        try out.append(arena, e);
    }
    return out.items;
}

/// The registers of the state machine.
const State = struct {
    address: u64 = 0,
    op_index: u64 = 0,
    file: u64 = 1,
    line: i64 = 1,
    column: u64 = 0,
    is_stmt: bool,

    fn row(s: *const State, end_sequence: bool) Row {
        return .{
            .address = s.address,
            .file = std.math.lossyCast(u32, s.file),
            .line = std.math.lossyCast(u32, s.line),
            .column = std.math.lossyCast(u16, s.column),
            .is_stmt = s.is_stmt,
            .end_sequence = end_sequence,
        };
    }

    fn advance(s: *State, m: *const Machine, ops: u64) void {
        const all = s.op_index +% ops;
        s.address +%= m.min_inst_len *% (all / m.max_ops);
        s.op_index = all % m.max_ops;
    }
};

fn run(arena: Allocator, c: *Cursor, m: *const Machine, files: *std.ArrayList(SourceFile)) Error![]const Row {
    var rows: std.ArrayList(Row) = .empty;
    const start: State = .{ .is_stmt = m.default_is_stmt };
    var s = start;
    while (!c.atEnd()) {
        const op = try c.int(u8);
        if (op >= m.opcode_base) {
            const adjusted = op - m.opcode_base;
            s.advance(m, adjusted / m.line_range);
            s.line +%= m.line_base + adjusted % m.line_range;
            try rows.append(arena, s.row(false));
            continue;
        }
        switch (op) {
            LNS.extended_op => {
                const len = try c.uleb();
                const operands = try c.bytes(len);
                if (len == 0) continue;
                var x: Cursor = .at(operands, 1);
                switch (operands[0]) {
                    LNE.end_sequence => {
                        try rows.append(arena, s.row(true));
                        s = start;
                    },
                    LNE.set_address => {
                        s.address = try x.sized(std.math.lossyCast(u8, @min(len - 1, 8)));
                        s.op_index = 0;
                    },
                    LNE.define_file => try files.append(arena, try oldEntry(&x, try x.cstr())),
                    else => {},
                }
            },
            LNS.copy => try rows.append(arena, s.row(false)),
            LNS.advance_pc => s.advance(m, try c.uleb()),
            LNS.advance_line => s.line +%= try c.sleb(),
            LNS.set_file => s.file = try c.uleb(),
            LNS.set_column => s.column = try c.uleb(),
            LNS.negate_stmt => s.is_stmt = !s.is_stmt,
            LNS.const_add_pc => s.advance(m, (255 - m.opcode_base) / m.line_range),
            LNS.fixed_advance_pc => {
                s.address +%= try c.int(u16);
                s.op_index = 0;
            },
            LNS.set_isa => _ = try c.uleb(),
            LNS.set_basic_block, LNS.set_prologue_end, LNS.set_epilogue_begin => {},
            // one this does not know: its operands are skipped
            else => for (0..m.opcode_lengths[op - 1]) |_| {
                _ = try c.uleb();
            },
        }
    }
    return rows.items;
}
