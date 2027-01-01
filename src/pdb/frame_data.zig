//! The frame data of a PDB: for ranges of x86 code the sizes of the frame
//! and a program that computes the caller's registers, in the stream the
//! DBI's debug header names `new_fpo`. The older records (`fpo`) are not
//! read: what writes them writes these too. RSTD's own; the RAD Debugger
//! reads neither.
//!
//! A program is in postfix, its words set apart by blanks: numbers,
//! registers and variables by `$` names, `+`, `-`, `*`, `/`, `%`, `@` (align
//! down), `^` (read memory) and `=`. It is not run here but read once for the
//! rule it says (`unwind.x86_frames`), which is all that compilers write.

const std = @import("std");
const bytes = @import("../bytes.zig");
const frames = @import("../unwind/x86_frames.zig");
const info = @import("../debug/pdb/info.zig");

const Reg = frames.Reg;

/// The stream's record (`FRAMEDATA` of Microsoft's `cvinfo.h`).
pub const Record = extern struct {
    /// The range is `code_size` bytes from here, an image offset.
    rva_start: u32 = 0,
    code_size: u32 = 0,
    local_size: u32 = 0,
    params_size: u32 = 0,
    max_stack_size: u32 = 0,
    /// The program's offset in the string table.
    program: u32 = 0,
    prolog_size: u16 = 0,
    saved_regs_size: u16 = 0,
    flags: u32 = 0,
};

/// The records of the stream `data`, in its order.
pub const Records = struct {
    data: []const u8,

    pub fn count(r: Records) usize {
        return r.data.len / @sizeOf(Record);
    }

    pub fn get(r: Records, i: usize) Record {
        return bytes.readAt(Record, r.data, i * @sizeOf(Record)) orelse .{};
    }
};

/// The virtual frame, `$T0`, which locals are placed from: the CFA plus
/// `offset`, aligned down to `alignment`, plus `after`.
pub const VirtualFrame = struct {
    offset: i32 = 0,
    alignment: u32 = 1,
    after: i32 = 0,
};

/// What a record says.
pub const Frame = struct {
    rule: frames.Rule = .{},
    virtual_frame: ?VirtualFrame = null,
};

/// The frame of `r`; null where its program is none that is known.
pub fn frameOf(strings: *const info.Strtbl, r: Record) ?Frame {
    return parse(strings.stringFromOff(r.program), r);
}

const Base = union(enum) {
    /// The first return address up the stack.
    search,
    reg: Reg,

    fn eql(a: Base, b: Base) bool {
        return std.meta.eql(a, b);
    }
};

const Value = union(enum) {
    unknown,
    /// A register or variable, to be read or set.
    name: []const u8,
    number: i64,
    place: struct { base: Base, offset: i64 },
    /// What memory holds there.
    content: struct { base: Base, offset: i64 },
    aligned: struct { base: Base, offset: i64, alignment: i64, after: i64 },
};

const Variable = struct { name: []const u8, value: Value };

/// `program` read for its rule.
pub fn parse(program: []const u8, r: Record) ?Frame {
    var m: Machine = .{ .r = r };
    var it = std.mem.tokenizeScalar(u8, program, ' ');
    while (it.next()) |word| m.run(word) catch return null;

    const ip = switch (m.value("$eip")) {
        .content => |c| c,
        else => return null,
    };
    const cfa = add(ip.offset, 4) orelse return null;
    var out: Frame = .{};
    switch (ip.base) {
        .search => {
            // only the address found is the frame's
            if (ip.offset != 0) return null;
            out.rule = .{ .cfa = .search, .offset = std.math.cast(i32, @as(u64, r.local_size) + r.saved_regs_size) orelse return null };
        },
        .reg => |reg| out.rule = .{ .cfa = .register, .reg = reg, .offset = std.math.cast(i32, cfa) orelse return null },
    }
    for (frames.kept, 0..) |reg, i| {
        const v = m.variable(registerName(reg)) orelse continue;
        const c = switch (v.*) {
            .content => |c| c,
            else => continue,
        };
        if (!c.base.eql(ip.base)) continue;
        out.rule.save(i, std.math.cast(i32, c.offset -| cfa) orelse continue, false);
    }
    out.virtual_frame = virtualFrame(m.value("$T0"), ip.base, cfa);
    return out;
}

fn virtualFrame(v: Value, base: Base, cfa: i64) ?VirtualFrame {
    switch (v) {
        .place => |p| {
            if (!p.base.eql(base)) return null;
            return .{ .offset = std.math.cast(i32, p.offset -| cfa) orelse return null };
        },
        .aligned => |a| {
            if (!a.base.eql(base)) return null;
            return .{
                .offset = std.math.cast(i32, a.offset -| cfa) orelse return null,
                .alignment = std.math.cast(u32, a.alignment) orelse return null,
                .after = std.math.cast(i32, a.after) orelse return null,
            };
        },
        else => return null,
    }
}

fn add(a: i64, b: i64) ?i64 {
    return std.math.add(i64, a, b) catch null;
}

fn registerName(reg: Reg) []const u8 {
    return switch (reg) {
        .eax => "$eax",
        .ecx => "$ecx",
        .edx => "$edx",
        .ebx => "$ebx",
        .esp => "$esp",
        .ebp => "$ebp",
        .esi => "$esi",
        .edi => "$edi",
        _ => "",
    };
}

fn registerOf(name: []const u8) ?Reg {
    for (0..8) |i| {
        const reg: Reg = @fromBackingInt(@as(u8, @intCast(i)));
        if (std.mem.eql(u8, registerName(reg), name)) return reg;
    }
    return null;
}

const Machine = struct {
    r: Record,
    stack: [16]Value = undefined,
    depth: usize = 0,
    vars: [24]Variable = undefined,
    var_count: usize = 0,

    const Error = error{ TooLong, Malformed };

    fn push(m: *Machine, v: Value) Error!void {
        if (m.depth == m.stack.len) return error.TooLong;
        m.stack[m.depth] = v;
        m.depth += 1;
    }

    fn popRaw(m: *Machine) Error!Value {
        if (m.depth == 0) return error.Malformed;
        m.depth -= 1;
        return m.stack[m.depth];
    }

    /// The value on top, a name's its own.
    fn pop(m: *Machine) Error!Value {
        const v = try m.popRaw();
        return switch (v) {
            .name => |n| m.value(n),
            else => v,
        };
    }

    fn variable(m: *const Machine, name: []const u8) ?*const Value {
        for (m.vars[0..m.var_count]) |*v| if (std.mem.eql(u8, v.name, name)) return &v.value;
        return null;
    }

    /// A name's value: as it was set, else what it is from the start.
    fn value(m: *const Machine, name: []const u8) Value {
        if (m.variable(name)) |v| return v.*;
        if (registerOf(name)) |reg| return .{ .place = .{ .base = .{ .reg = reg }, .offset = 0 } };
        const eql = std.mem.eql;
        if (eql(u8, name, ".raSearch") or eql(u8, name, ".raSearchStart")) return .{ .place = .{ .base = .search, .offset = 0 } };
        if (eql(u8, name, ".cbLocals")) return .{ .number = m.r.local_size };
        if (eql(u8, name, ".cbSavedRegs")) return .{ .number = m.r.saved_regs_size };
        if (eql(u8, name, ".cbParams")) return .{ .number = m.r.params_size };
        return .unknown;
    }

    fn set(m: *Machine, name: []const u8, v: Value) Error!void {
        for (m.vars[0..m.var_count]) |*x| {
            if (!std.mem.eql(u8, x.name, name)) continue;
            x.value = v;
            return;
        }
        if (m.var_count == m.vars.len) return error.TooLong;
        m.vars[m.var_count] = .{ .name = name, .value = v };
        m.var_count += 1;
    }

    fn run(m: *Machine, word: []const u8) Error!void {
        if (word[0] == '$' or word[0] == '.') return m.push(.{ .name = word });
        if (word.len == 1) switch (word[0]) {
            '=' => {
                const v = try m.pop();
                return switch (try m.popRaw()) {
                    .name => |n| m.set(n, v),
                    else => error.Malformed,
                };
            },
            '^' => return m.push(switch (try m.pop()) {
                .place => |p| .{ .content = .{ .base = p.base, .offset = p.offset } },
                else => .unknown,
            }),
            '+', '-', '*', '/', '%', '@' => {
                const b = try m.pop();
                return m.push(binary(word[0], try m.pop(), b));
            },
            else => {},
        };
        const n = std.fmt.parseInt(i64, word, 0) catch return error.Malformed;
        try m.push(.{ .number = n });
    }
};

fn binary(op: u8, a: Value, b: Value) Value {
    const y = switch (b) {
        .number => |n| n,
        // a sum is the same either way around
        else => return if (op == '+' and a == .number) binary(op, b, a) else .unknown,
    };
    switch (a) {
        .number => |x| return .{ .number = switch (op) {
            '+' => add(x, y),
            '-' => std.math.sub(i64, x, y) catch null,
            '*' => std.math.mul(i64, x, y) catch null,
            '/' => std.math.divTrunc(i64, x, y) catch null,
            '%' => if (y > 0) @rem(x, y) else null,
            else => if (isAlignment(y)) x & -y else null,
        } orelse return .unknown },
        .place => |p| {
            if (op == '@') return if (isAlignment(y)) .{ .aligned = .{ .base = p.base, .offset = p.offset, .alignment = y, .after = 0 } } else .unknown;
            return .{ .place = .{ .base = p.base, .offset = moved(op, p.offset, y) orelse return .unknown } };
        },
        .aligned => |p| {
            var out = p;
            out.after = moved(op, p.after, y) orelse return .unknown;
            return .{ .aligned = out };
        },
        else => return .unknown,
    }
}

fn moved(op: u8, x: i64, y: i64) ?i64 {
    return switch (op) {
        '+' => add(x, y),
        '-' => std.math.sub(i64, x, y) catch null,
        else => null,
    };
}

fn isAlignment(y: i64) bool {
    return y > 0 and y & (y - 1) == 0;
}
