//! A target's description of itself (`qXfer:features:read`): its
//! architecture and its registers, from XML in one document or several.
//! The types a description gives its registers are passed over.

const std = @import("std");
const xml = @import("../xml.zig");

const Allocator = std.mem.Allocator;

/// The document every description starts with.
pub const main_document = "target.xml";

pub const Register = struct {
    name: []const u8,
    bits: u32,
    number: u32,
    /// Where it is in the bytes `g` gives.
    offset: u32 = 0,
    group: []const u8 = "",

    pub fn size(r: Register) u32 {
        return (r.bits + 7) / 8;
    }
};

pub const Description = struct {
    /// As gdb names it, such as `i386:x86-64`; empty where not said.
    architecture: []const u8 = "",
    /// By number, as `g` gives them.
    registers: []const Register = &.{},
    /// The bytes of them all.
    size: u32 = 0,

    pub fn byNumber(d: Description, n: u64) ?Register {
        for (d.registers) |r| if (r.number == n) return r;
        return null;
    }

    pub fn byName(d: Description, name: []const u8) ?Register {
        for (d.registers) |r| if (std.mem.eql(u8, r.name, name)) return r;
        return null;
    }
};

pub const Error = xml.Error || error{
    /// A register without a name or a size, or two with one number.
    RegisterInvalid,
    /// Documents that take in one another.
    IncludesTooDeep,
};

/// Reads the description from `source`, whose
/// `document(arena, name) ![]const u8` gives a document by its name.
pub fn read(arena: Allocator, source: anytype) !Description {
    var b: Builder = .{ .arena = arena };
    try b.document(source, main_document, 0);
    std.mem.sort(Register, b.registers.items, {}, struct {
        fn less(_: void, x: Register, y: Register) bool {
            return x.number < y.number;
        }
    }.less);
    var offset: u32 = 0;
    for (b.registers.items, 0..) |*r, i| {
        if (i != 0 and b.registers.items[i - 1].number == r.number) return error.RegisterInvalid;
        r.offset = offset;
        offset = std.math.add(u32, offset, r.size()) catch return error.RegisterInvalid;
    }
    return .{ .architecture = b.architecture, .registers = b.registers.items, .size = offset };
}

const max_depth = 8;
/// More than any register has, so that a size cannot run over.
const max_bits = 1 << 16;

const Builder = struct {
    arena: Allocator,
    architecture: []const u8 = "",
    registers: std.ArrayList(Register) = .empty,
    /// The number of a register that says none.
    next: u32 = 0,

    fn document(b: *Builder, source: anytype, name: []const u8, depth: u32) !void {
        if (depth == max_depth) return error.IncludesTooDeep;
        var r: xml.Reader = .{ .src = try source.document(b.arena, name) };
        while (try r.next(b.arena)) |e| {
            const el = switch (e) {
                .open => |el| el,
                .close => continue,
            };
            if (std.mem.eql(u8, el.name, "architecture")) {
                b.architecture = std.mem.trim(u8, r.text(), " \t\r\n");
            } else if (std.mem.eql(u8, el.name, "xi:include")) {
                try b.document(source, el.get("href") orelse continue, depth + 1);
            } else if (std.mem.eql(u8, el.name, "reg")) try b.register(el);
        }
    }

    fn register(b: *Builder, el: xml.Element) Error!void {
        const bits = std.fmt.parseInt(u32, el.get("bitsize") orelse "", 10) catch return error.RegisterInvalid;
        if (bits == 0 or bits > max_bits) return error.RegisterInvalid;
        const number = if (el.get("regnum")) |n| std.fmt.parseInt(u31, n, 10) catch return error.RegisterInvalid else b.next;
        b.next = number + 1;
        try b.registers.append(b.arena, .{
            .name = el.get("name") orelse return error.RegisterInvalid,
            .bits = bits,
            .number = number,
            .group = el.get("group") orelse "",
        });
    }
};
