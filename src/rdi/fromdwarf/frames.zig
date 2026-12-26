//! DWARF's call frame information, `.debug_frame` and `.eh_frame`, brought
//! to `unwind.x86_frames` (DWARF 5, 6.4). A 64-bit PE image has `.pdata`
//! for it. What a rule cannot hold, a register kept in
//! another or an expression of more than a register and an offset, is left
//! out. RSTD's own.

const std = @import("std");
const x86_frames = @import("../../unwind/x86_frames.zig");
const format = @import("../format.zig");
const Cursor = @import("../../dwarf/cursor.zig").Cursor;

const Allocator = std.mem.Allocator;
const CFA = std.dwarf.CFA;
const OP = std.dwarf.OP;
const Reg = x86_frames.Reg;
const Rule = x86_frames.Rule;
const Span = x86_frames.Span;

/// A section with frames.
pub const Section = @import("Image.zig").Frames;

pub const Error = Allocator.Error || @import("../../dwarf/cursor.zig").Error || error{Unsupported};

/// Adds the spans of `section`'s functions to `out`, those of an image loaded
/// at `image_base`. An entry that does not read is passed over.
pub fn read(arena: Allocator, out: *std.ArrayList(Span), section: Section, arch: format.Arch, image_base: u64) Allocator.Error!void {
    var at: u64 = 0;
    while (entryAt(section, at)) |e| : (at = e.next) {
        if (e.is_cie) continue;
        function(arena, out, section, arch, image_base, e) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    }
}

/// A CIE or FDE: its bytes after the ID, up to `next`.
const Entry = struct {
    body: u64,
    next: u64,
    is_cie: bool,
    /// An FDE's CIE.
    cie: u64 = 0,
};

fn entryAt(section: Section, at: u64) ?Entry {
    var c: Cursor = .at(section.data, at);
    const len = c.int(u32) catch return null;
    // a zero ends `.eh_frame`, and one longer than 4 GB is none of these
    if (len < 4 or len >= 0xfffffff0) return null;
    const id_at = c.pos();
    const id = c.int(u32) catch return null;
    const next = id_at + len;
    if (next > section.data.len) return null;
    const cie_id: u32 = if (section.kind == .eh_frame) 0 else 0xffffffff;
    return .{
        .body = c.pos(),
        .next = next,
        .is_cie = id == cie_id,
        .cie = if (section.kind == .eh_frame) id_at -| id else id,
    };
}

const Cie = struct {
    code_align: u64,
    data_align: i64,
    pointer: u8 = 0,
    augmented: bool = false,
    program: []const u8,

    fn parse(section: Section, arch: format.Arch, at: u64) Error!Cie {
        const e = entryAt(section, at) orelse return error.Unsupported;
        if (!e.is_cie) return error.Unsupported;
        var c: Cursor = .at(section.data[0..@intCast(e.next)], e.body);
        const version = try c.int(u8);
        const augmentation = try c.cstr();
        // the size of an address, and of a segment
        if (version >= 4) _ = try c.int(u16);
        var cie: Cie = .{ .code_align = try c.uleb(), .data_align = try c.sleb(), .program = "" };
        // the return address's column
        if (version == 1) _ = try c.int(u8) else _ = try c.uleb();
        if (augmentation.len != 0) {
            if (augmentation[0] != 'z') return error.Unsupported;
            cie.augmented = true;
            const len = try c.uleb();
            const end = c.pos() +| len;
            for (augmentation[1..]) |x| switch (x) {
                'R' => cie.pointer = try c.int(u8),
                'L' => _ = try c.int(u8),
                'P' => {
                    const encoding = try c.int(u8);
                    _ = try pointer(&c, section, arch, encoding);
                },
                // a signal's frame, whose address is not after a call
                'S' => {},
                else => return error.Unsupported,
            };
            c = .at(section.data[0..@intCast(e.next)], end);
        }
        cie.program = try c.bytes(e.next -| c.pos());
        return cie;
    }
};

/// An address as `encoding` (`DW_EH_PE_*`) has it.
fn pointer(c: *Cursor, section: Section, arch: format.Arch, encoding: u8) Error!u64 {
    const at = section.vaddr + c.pos();
    const v: u64 = switch (encoding & 0x0f) {
        0x00 => if (arch == .x86) try c.int(u32) else try c.int(u64),
        0x02 => try c.int(u16),
        0x03 => try c.int(u32),
        0x04, 0x0c => try c.int(u64),
        0x0a => @bitCast(@as(i64, try c.int(i16))),
        0x0b => @bitCast(@as(i64, try c.int(i32))),
        else => return error.Unsupported,
    };
    const address = switch (encoding & 0x70) {
        0x00 => v,
        0x10 => v +% at,
        else => return error.Unsupported,
    };
    return if (arch == .x86) @as(u32, @truncate(address)) else address;
}

fn function(arena: Allocator, out: *std.ArrayList(Span), section: Section, arch: format.Arch, image_base: u64, e: Entry) Error!void {
    const cie: Cie = try .parse(section, arch, e.cie);
    var c: Cursor = .at(section.data[0..@intCast(e.next)], e.body);
    const start = try pointer(&c, section, arch, cie.pointer);
    const len = try pointer(&c, section, arch, cie.pointer & 0x0f);
    if (cie.augmented) _ = try c.bytes(try c.uleb());
    // one of a function that the linker left out is at 0
    if (start < image_base or start == 0) return;

    var m: Machine = .{ .arena = arena, .out = out, .section = section, .arch = arch, .cie = &cie, .image_base = image_base, .loc = start };
    var first: Cursor = .at(cie.program, 0);
    try m.run(&first);
    m.initial = m.state;
    try m.run(&c);
    try m.advance(start +| len);
}

/// The rules at one address, and the register each `by_register` place is
/// from.
const State = struct {
    rule: Rule = .{},
    from: [x86_frames.kept64.len]Reg = @splat(.esp),
    returns: enum { below_cfa, elsewhere, never } = .below_cfa,
};

const Machine = struct {
    arena: Allocator,
    out: *std.ArrayList(Span),
    section: Section,
    arch: format.Arch,
    cie: *const Cie,
    image_base: u64,
    loc: u64,
    state: State = .{},
    initial: State = .{},
    remembered: std.ArrayList(State) = .empty,

    /// The state holds up to `to`.
    fn advance(m: *Machine, to: u64) Error!void {
        if (to < m.loc) return error.Unsupported;
        var rule = m.state.rule;
        for (m.state.from, 0..) |from, i| {
            const bit = @as(u8, 1) << @intCast(i);
            if (rule.by_register & bit != 0 and from != rule.reg) rule.forget(i);
        }
        switch (m.state.returns) {
            .below_cfa => {},
            .elsewhere => rule = .{},
            .never => rule = .{ .cfa = .outermost },
        }
        if (to != m.loc) try m.out.append(m.arena, .{
            .first = std.math.cast(u32, m.loc - m.image_base) orelse return error.Unsupported,
            .opl = std.math.cast(u32, to - m.image_base) orelse return error.Unsupported,
            .rule = rule,
        });
        m.loc = to;
    }

    fn skip(m: *Machine, units: u64) Error!void {
        const n = std.math.cast(u32, units *| m.cie.code_align) orelse return error.Unsupported;
        try m.advance(m.loc +| n);
    }

    fn cfa(m: *Machine, kind: x86_frames.Cfa, reg: u64, offset: i64) Error!void {
        m.state.rule.cfa = kind;
        m.state.rule.reg = @fromBackingInt(std.math.cast(u8, reg) orelse return error.Unsupported);
        m.state.rule.offset = std.math.cast(i32, offset) orelse return error.Unsupported;
    }

    /// Register `reg` is saved at `offset`, from the CFA or from `by`.
    fn save(m: *Machine, reg: u64, offset: i64, by: ?Reg) Error!void {
        if (reg == m.returnColumn()) m.state.returns = if (by == null and offset == -@as(i64, @intCast(m.arch.addrSize()))) .below_cfa else .elsewhere;
        const i = m.keptIndex(reg) orelse return;
        m.state.rule.save(i, std.math.cast(i32, offset) orelse return error.Unsupported, by != null);
        if (by) |r| m.state.from[i] = r;
    }

    fn forget(m: *Machine, reg: u64) void {
        if (reg == m.returnColumn()) m.state.returns = .elsewhere;
        if (m.keptIndex(reg)) |i| m.state.rule.forget(i);
    }

    fn restore(m: *Machine, reg: u64) void {
        if (reg == m.returnColumn()) m.state.returns = m.initial.returns;
        const i = m.keptIndex(reg) orelse return;
        const bit = @as(u8, 1) << @intCast(i);
        const was = m.initial.rule;
        m.state.rule.forget(i);
        if (was.saved & bit != 0) m.state.rule.save(i, was.at[i], was.by_register & bit != 0);
        m.state.from[i] = m.initial.from[i];
    }

    /// The column of the return address.
    fn returnColumn(m: *const Machine) u64 {
        return if (m.arch == .x86) 8 else 16;
    }

    fn keptIndex(m: *const Machine, reg: u64) ?usize {
        const n = std.math.cast(u8, reg) orelse return null;
        return if (m.arch == .x86) x86_frames.keptIndex(@fromBackingInt(n)) else x86_frames.keptIndex64(@fromBackingInt(n));
    }

    fn factored(m: *const Machine, n: i64) i64 {
        return n *| m.cie.data_align;
    }

    fn run(m: *Machine, c: *Cursor) Error!void {
        while (!c.atEnd()) {
            const op = try c.int(u8);
            const low = op & 0x3f;
            switch (op & 0xc0) {
                CFA.advance_loc => try m.skip(low),
                CFA.offset => try m.save(low, m.factored(try unsigned(c)), null),
                CFA.restore => m.restore(low),
                else => try m.extended(c, op),
            }
        }
    }

    fn extended(m: *Machine, c: *Cursor, op: u8) Error!void {
        switch (op) {
            CFA.nop => {},
            CFA.set_loc => try m.advance(try pointer(c, m.section, m.arch, m.cie.pointer)),
            CFA.advance_loc1 => try m.skip(try c.int(u8)),
            CFA.advance_loc2 => try m.skip(try c.int(u16)),
            CFA.advance_loc4 => try m.skip(try c.int(u32)),
            CFA.offset_extended => {
                const reg = try c.uleb();
                try m.save(reg, m.factored(try unsigned(c)), null);
            },
            CFA.offset_extended_sf => {
                const reg = try c.uleb();
                try m.save(reg, m.factored(try c.sleb()), null);
            },
            CFA.restore_extended => m.restore(try c.uleb()),
            CFA.undefined => {
                const reg = try c.uleb();
                m.forget(reg);
                if (reg == m.returnColumn()) m.state.returns = .never;
            },
            CFA.same_value => m.forget(try c.uleb()),
            CFA.register, CFA.val_offset => {
                m.forget(try c.uleb());
                _ = try c.uleb();
            },
            CFA.val_offset_sf => {
                m.forget(try c.uleb());
                _ = try c.sleb();
            },
            CFA.remember_state => try m.remembered.append(m.arena, m.state),
            CFA.restore_state => m.state = m.remembered.pop() orelse return error.Unsupported,
            CFA.def_cfa => {
                const reg = try c.uleb();
                try m.cfa(.register, reg, try unsigned(c));
            },
            CFA.def_cfa_sf => {
                const reg = try c.uleb();
                try m.cfa(.register, reg, m.factored(try c.sleb()));
            },
            CFA.def_cfa_register => try m.cfa(.register, try c.uleb(), m.state.rule.offset),
            CFA.def_cfa_offset => try m.cfa(.register, @backingInt(m.state.rule.reg), try unsigned(c)),
            CFA.def_cfa_offset_sf => try m.cfa(.register, @backingInt(m.state.rule.reg), m.factored(try c.sleb())),
            CFA.def_cfa_expression => {
                const x = place(try c.bytes(try c.uleb())) orelse return m.cfa(.none, 0, 0);
                try m.cfa(if (x.loaded) .memory else .register, @backingInt(x.reg), x.offset);
            },
            CFA.expression => {
                const reg = try c.uleb();
                const x = place(try c.bytes(try c.uleb())) orelse return m.forget(reg);
                if (x.loaded) return m.forget(reg);
                try m.save(reg, x.offset, x.reg);
            },
            CFA.val_expression => {
                m.forget(try c.uleb());
                _ = try c.bytes(try c.uleb());
            },
            CFA.GNU_args_size => _ = try c.uleb(),
            else => return error.Unsupported,
        }
    }
};

fn unsigned(c: *Cursor) Error!i64 {
    return std.math.cast(i64, try c.uleb()) orelse error.Unsupported;
}

const Place = struct { reg: Reg, offset: i64, loaded: bool };

/// An expression that is a register plus an offset, or what memory has there.
fn place(x: []const u8) ?Place {
    var c: Cursor = .at(x, 0);
    const op = c.int(u8) catch return null;
    if (op < OP.breg0 or op > OP.breg15) return null;
    var p: Place = .{ .reg = @fromBackingInt(op - OP.breg0), .offset = c.sleb() catch return null, .loaded = false };
    if (c.atEnd()) return p;
    p.loaded = (c.int(u8) catch return null) == OP.deref;
    return if (p.loaded and c.atEnd()) p else null;
}

test {
    _ = @import("_test/frames.zig");
}
