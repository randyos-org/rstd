//! Where each function's frame is, by the address in it, for x86 and for x64
//! images without `.pdata`: what a PDB's frame data or DWARF's call frame
//! information says, brought to one form. Without it a frame pointer is all
//! there is to go by (`pe_x86.zig`, `elf_x64.zig`).
//! RSTD's own.

const std = @import("std");
const bytes = @import("../bytes.zig");

/// The x86 registers by their number in an instruction, which is DWARF's too.
pub const Reg = enum(u8) { eax, ecx, edx, ebx, esp, ebp, esi, edi, _ };

/// The x64 registers by DWARF's numbers, which are the instructions' from `r8` on.
pub const Reg64 = enum(u8) { rax, rdx, rcx, rbx, rsi, rdi, rbp, rsp, r8, r9, r10, r11, r12, r13, r14, r15, _ };

/// The registers an x86 function gives back as it found them.
pub const kept = [_]Reg{ .ebx, .ebp, .esi, .edi };

/// Those of an x64 function that is not Windows'.
pub const kept64 = [_]Reg64{ .rbx, .rbp, .r12, .r13, .r14, .r15 };

/// How the canonical frame address (the address after the return address) is
/// found.
pub const Cfa = enum(u8) {
    /// Not known.
    none,
    /// `reg` plus `offset`.
    register,
    /// What memory holds at `reg` plus `offset`.
    memory,
    /// After the first return address from `esp` plus `offset` up.
    search,
    /// No function called this one.
    outermost,
    _,
};

/// A frame; the bits of `saved` and `by_register` are `kept`'s, or for x64
/// `kept64`'s, and `reg` is then a `Reg64`'s number.
pub const Rule = extern struct {
    cfa: Cfa = .none,
    reg: Reg = .esp,
    /// The registers whose values are in the frame, at `at`.
    saved: u8 = 0,
    /// Those `at` is from `reg` for, where it is from the CFA else.
    by_register: u8 = 0,
    offset: i32 = 0,
    at: [kept64.len]i32 = @splat(0),

    pub fn save(r: *Rule, i: usize, at: i32, by_register: bool) void {
        const bit = @as(u8, 1) << @intCast(i);
        r.saved |= bit;
        if (by_register) r.by_register |= bit else r.by_register &= ~bit;
        r.at[i] = at;
    }

    pub fn forget(r: *Rule, i: usize) void {
        const bit = @as(u8, 1) << @intCast(i);
        r.saved &= ~bit;
        r.by_register &= ~bit;
        r.at[i] = 0;
    }
};

/// The index of `reg` in `kept`.
pub fn keptIndex(reg: Reg) ?usize {
    return std.mem.findScalar(Reg, &kept, reg);
}

/// The index of `reg` in `kept64`.
pub fn keptIndex64(reg: Reg64) ?usize {
    return std.mem.findScalar(Reg64, &kept64, reg);
}

/// The rule from an image offset up to the next row's; `rule` is one more
/// than its index, 0 for none.
pub const Row = extern struct {
    voff: u32 = 0,
    rule: u32 = 0,
};

/// The rows of an image by `voff`, as they are in a file.
pub const Table = struct {
    rows: []const u8 = "",
    rules: []const u8 = "",

    pub fn rowCount(t: Table) usize {
        return t.rows.len / @sizeOf(Row);
    }

    pub fn ruleCount(t: Table) usize {
        return t.rules.len / @sizeOf(Rule);
    }

    pub fn row(t: Table, i: usize) Row {
        return bytes.readAt(Row, t.rows, i * @sizeOf(Row)) orelse .{};
    }

    /// A row's rule, null for none.
    pub fn ruleOf(t: Table, r: Row) ?Rule {
        if (r.rule == 0) return null;
        const at = @as(u64, r.rule - 1) * @sizeOf(Rule);
        if (at + @sizeOf(Rule) > t.rules.len) return null;
        return std.mem.bytesToValue(Rule, t.rules[@intCast(at)..][0..@sizeOf(Rule)]);
    }

    /// The rule at the image offset `voff`.
    pub fn find(t: Table, voff: u64) ?Rule {
        var lo: usize = 0;
        var hi = t.rowCount();
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (t.row(mid).voff <= voff) lo = mid + 1 else hi = mid;
        }
        return if (lo == 0) null else t.ruleOf(t.row(lo - 1));
    }
};

/// A rule over a range of image offsets.
pub const Span = struct {
    first: u32,
    opl: u32,
    rule: Rule,
};

/// Rows made of spans; everything is allocated from the arena given.
pub const Builder = struct {
    rows: std.ArrayList(Row) = .empty,
    rules: std.ArrayList(Rule) = .empty,
    indices: std.AutoHashMapUnmanaged([@sizeOf(Rule)]u8, u32) = .empty,

    /// The table of `spans`, which are sorted here; where they overlap, the
    /// one that starts last holds, as in frame data, whose records each run
    /// to their function's end.
    pub fn fill(b: *Builder, arena: std.mem.Allocator, spans: []Span) std.mem.Allocator.Error!void {
        std.mem.sort(Span, spans, {}, struct {
            fn f(_: void, x: Span, y: Span) bool {
                return x.first < y.first;
            }
        }.f);
        var open: std.ArrayList(Span) = .empty;
        for (spans) |s| {
            if (s.opl <= s.first) continue;
            try b.closeUpTo(arena, &open, s.first);
            try b.push(arena, s.first, try b.ruleIndex(arena, s.rule));
            try open.append(arena, s);
        }
        try b.closeUpTo(arena, &open, std.math.maxInt(u32));
    }

    pub fn table(b: *const Builder) Table {
        return .{ .rows = std.mem.sliceAsBytes(b.rows.items), .rules = std.mem.sliceAsBytes(b.rules.items) };
    }

    /// Ends the spans that end at or before `voff`: the one below holds on.
    fn closeUpTo(b: *Builder, arena: std.mem.Allocator, open: *std.ArrayList(Span), voff: u32) std.mem.Allocator.Error!void {
        while (open.items.len != 0) {
            const end = open.items[open.items.len - 1].opl;
            if (end > voff) return;
            while (open.items.len != 0 and open.items[open.items.len - 1].opl <= end) _ = open.pop();
            const below: u32 = if (open.getLastOrNull()) |s| try b.ruleIndex(arena, s.rule) else 0;
            try b.push(arena, end, below);
        }
    }

    fn push(b: *Builder, arena: std.mem.Allocator, voff: u32, rule: u32) std.mem.Allocator.Error!void {
        if (b.rows.getLastOrNull()) |last| {
            if (last.voff == voff) _ = b.rows.pop();
        }
        if (b.rows.getLastOrNull()) |last| {
            if (last.rule == rule) return;
        }
        try b.rows.append(arena, .{ .voff = voff, .rule = rule });
    }

    fn ruleIndex(b: *Builder, arena: std.mem.Allocator, rule: Rule) std.mem.Allocator.Error!u32 {
        const gop = try b.indices.getOrPut(arena, std.mem.toBytes(rule));
        if (!gop.found_existing) {
            try b.rules.append(arena, rule);
            gop.value_ptr.* = @intCast(b.rules.items.len);
        }
        return gop.value_ptr.*;
    }
};
