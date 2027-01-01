//! A process's environment as `CreateProcessW` takes it: a block of
//! `NAME=value` strings in UTF-16, each ended by a zero and the block by
//! another, sorted by name without regard to case (the order Windows keeps
//! and its documentation asks for). Built from a parent's variables with
//! some added or replaced.
const std = @import("std");

const Allocator = std.mem.Allocator;
const Map = std.process.Environ.Map;
const unicode = std.unicode;

/// A variable to add, or to replace where the parent has one of its name
/// in any case.
pub const Var = struct { name: []const u8, value: []const u8 };

pub const Error = Allocator.Error || error{
    /// A name or value is not WTF-8.
    InvalidWtf8,
    /// A name is empty or has `=` past its first character.
    InvalidName,
};

/// The block of `base`'s variables with `changes` added or replaced, a
/// later change of a name winning, in `gpa`.
pub fn block(gpa: Allocator, base: *const Map, changes: []const Var) Error![:0]u16 {
    var vars: std.ArrayList(Var) = .empty;
    defer vars.deinit(gpa);
    try vars.ensureTotalCapacity(gpa, base.count() + changes.len);
    for (base.keys(), base.values()) |k, v| {
        if (changed(changes, k)) continue;
        vars.appendAssumeCapacity(.{ .name = k, .value = v });
    }
    for (changes, 0..) |c, i| {
        if (c.name.len == 0 or std.mem.findScalar(u8, c.name[1..], '=') != null) return error.InvalidName;
        if (changed(changes[i + 1 ..], c.name)) continue;
        vars.appendAssumeCapacity(c);
    }
    std.mem.sort(Var, vars.items, {}, lessThan);

    var len: usize = 1;
    for (vars.items) |v| len += v.name.len + v.value.len + 2;
    const out = try gpa.alloc(u16, @max(len, 2));
    errdefer gpa.free(out);
    var i: usize = 0;
    for (vars.items) |v| {
        i += unicode.wtf8ToWtf16Le(out[i..], v.name) catch return error.InvalidWtf8;
        out[i] = '=';
        i += 1;
        i += unicode.wtf8ToWtf16Le(out[i..], v.value) catch return error.InvalidWtf8;
        out[i] = 0;
        i += 1;
    }
    // an empty block is two zeros, which CreateProcessW reads
    if (i == 0) {
        out[0] = 0;
        i = 1;
    }
    out[i] = 0;
    const kept = try gpa.realloc(out, i + 1);
    return kept[0..i :0];
}

/// Whether `changes` has a variable named `name`, in any case.
fn changed(changes: []const Var, name: []const u8) bool {
    for (changes) |c| if (order(c.name, name) == .eq) return true;
    return false;
}

fn lessThan(_: void, a: Var, b: Var) bool {
    return order(a.name, b.name) == .lt;
}

/// Names compared without case, each character in upper case as Windows
/// maps it (`RtlUpcaseUnicodeChar`).
pub fn order(a: []const u8, b: []const u8) std.math.Order {
    var ia = unicode.Wtf8View.initUnchecked(a).iterator();
    var ib = unicode.Wtf8View.initUnchecked(b).iterator();
    while (true) {
        const ca = ia.nextCodepoint() orelse return if (ib.nextCodepoint() == null) .eq else .lt;
        const cb = ib.nextCodepoint() orelse return .gt;
        const o = std.math.order(upper(ca), upper(cb));
        if (o != .eq) return o;
    }
}

fn upper(cp: u21) u21 {
    const unit = std.math.cast(u16, cp) orelse return cp;
    return std.os.windows.toUpperWtf16(unit);
}

test {
    _ = @import("_test/environment.zig");
}
