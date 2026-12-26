//! The names of C++ types as the Itanium C++ ABI mangles them, which is what
//! a type's `std::type_info` holds of GCC and Clang: `St13runtime_error` is
//! `std::runtime_error`. Types alone, not functions: what names one, or a
//! local type of one, has no name here.

const std = @import("std");

const Allocator = std.mem.Allocator;

/// Types in types are followed no further than this.
const max_depth = 64;

/// The type `mangled` names, as C++ writes it, in `arena`; null where it is
/// not one this reads. `*` before it, which GCC writes of a type that is
/// compared by address, is passed over.
pub fn typeName(arena: Allocator, mangled: []const u8) Allocator.Error!?[]const u8 {
    var r: Reader = .{ .arena = arena, .text = if (std.mem.startsWith(u8, mangled, "*")) mangled[1..] else mangled };
    const name = r.typeOf(0) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unknown => return null,
    };
    return if (r.at == r.text.len) name else null;
}

const Error = Allocator.Error || error{Unknown};

const Reader = struct {
    arena: Allocator,
    text: []const u8,
    at: usize = 0,
    /// What `S_`, `S0_` and so on stand for.
    seen: std.ArrayList([]const u8) = .empty,

    fn peek(r: *const Reader) u8 {
        return if (r.at < r.text.len) r.text[r.at] else 0;
    }

    fn take(r: *Reader, c: u8) bool {
        if (r.peek() != c) return false;
        r.at += 1;
        return true;
    }

    fn keep(r: *Reader, name: []const u8) Error![]const u8 {
        try r.seen.append(r.arena, name);
        return name;
    }

    fn join(r: *Reader, parts: []const []const u8) Error![]const u8 {
        return std.mem.concat(r.arena, u8, parts);
    }

    fn typeOf(r: *Reader, depth: u32) Error![]const u8 {
        if (depth == max_depth) return error.Unknown;
        const c = r.peek();
        if (basic(c)) |name| {
            r.at += 1;
            return name;
        }
        switch (c) {
            'P', 'R', 'O' => {
                r.at += 1;
                const to = try r.typeOf(depth + 1);
                const mark = switch (c) {
                    'P' => "*",
                    'R' => "&",
                    else => "&&",
                };
                return r.keep(try r.join(&.{ to, if (std.mem.endsWith(u8, to, "*")) "" else " ", mark }));
            },
            'K', 'V' => {
                r.at += 1;
                const of = try r.typeOf(depth + 1);
                const word = if (c == 'K') "const" else "volatile";
                // of a pointer it is written after it
                return r.keep(try r.join(if (std.mem.endsWith(u8, of, "*")) &.{ of, word } else &.{ word, " ", of }));
            },
            'A' => {
                r.at += 1;
                const from = r.at;
                while (std.ascii.isDigit(r.peek())) r.at += 1;
                const count = r.text[from..r.at];
                if (!r.take('_')) return error.Unknown;
                return r.keep(try r.join(&.{ try r.typeOf(depth + 1), "[", count, "]" }));
            },
            'D' => {
                r.at += 1;
                defer r.at += 1;
                return switch (r.peek()) {
                    'n' => "std::nullptr_t",
                    'i' => "char32_t",
                    's' => "char16_t",
                    'u' => "char8_t",
                    else => error.Unknown,
                };
            },
            'N' => return r.nested(depth),
            'S' => {
                if (std.mem.startsWith(u8, r.text[r.at..], "St")) {
                    r.at += 2;
                    return r.arguments(try r.keep(try r.join(&.{ "std::", try r.source() })), depth);
                }
                return r.arguments(try r.substitution(), depth);
            },
            '0'...'9' => return r.arguments(try r.keep(try r.source()), depth),
            else => return error.Unknown,
        }
    }

    /// `N ... E`: each part of it is in the next.
    fn nested(r: *Reader, depth: u32) Error![]const u8 {
        r.at += 1;
        var name: []const u8 = "";
        while (!r.take('E')) switch (r.peek()) {
            'S' => {
                if (name.len != 0) return error.Unknown;
                if (std.mem.startsWith(u8, r.text[r.at..], "St")) {
                    r.at += 2;
                    name = "std";
                } else name = try r.substitution();
            },
            'I' => name = try r.arguments(name, depth),
            'L' => r.at += 1,
            '0'...'9' => {
                const part = try r.source();
                name = try r.keep(if (name.len == 0) part else try r.join(&.{ name, "::", part }));
            },
            else => return error.Unknown,
        };
        return if (name.len == 0) error.Unknown else name;
    }

    /// A length and as many characters, with the ABI tags after them.
    fn source(r: *Reader) Error![]const u8 {
        const from = r.at;
        while (std.ascii.isDigit(r.peek())) r.at += 1;
        const size = std.fmt.parseInt(usize, r.text[from..r.at], 10) catch return error.Unknown;
        if (size == 0 or size > r.text.len - r.at) return error.Unknown;
        var name = r.text[r.at..][0..size];
        r.at += size;
        if (std.mem.startsWith(u8, name, "_GLOBAL__N")) name = "(anonymous namespace)";
        while (r.take('B')) name = try r.join(&.{ name, "[abi:", try r.source(), "]" });
        return name;
    }

    /// `S_`, `S` with a number in base 36 one less, or a letter of its own.
    fn substitution(r: *Reader) Error![]const u8 {
        r.at += 1;
        const c = r.peek();
        const known: ?[]const u8 = switch (c) {
            'a' => "std::allocator",
            'b' => "std::basic_string",
            's' => "std::string",
            'i' => "std::istream",
            'o' => "std::ostream",
            'd' => "std::iostream",
            else => null,
        };
        if (known) |name| {
            r.at += 1;
            return name;
        }
        const from = r.at;
        while (std.ascii.isDigit(r.peek()) or std.ascii.isUpper(r.peek())) r.at += 1;
        const digits = r.text[from..r.at];
        if (!r.take('_')) return error.Unknown;
        const i = if (digits.len == 0) 0 else 1 +| (std.fmt.parseInt(usize, digits, 36) catch return error.Unknown);
        return if (i < r.seen.items.len) r.seen.items[i] else error.Unknown;
    }

    /// `name` with the template's arguments that follow, if any do.
    fn arguments(r: *Reader, name: []const u8, depth: u32) Error![]const u8 {
        if (!r.take('I')) return name;
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(r.arena, name);
        try out.append(r.arena, '<');
        var count: usize = 0;
        try r.list(&out, &count, depth + 1);
        try out.append(r.arena, '>');
        return r.keep(out.items);
    }

    fn list(r: *Reader, out: *std.ArrayList(u8), count: *usize, depth: u32) Error!void {
        if (depth >= max_depth) return error.Unknown;
        while (!r.take('E')) {
            // a pack's are as the others
            if (r.take('J')) {
                try r.list(out, count, depth + 1);
                continue;
            }
            const arg = if (r.take('L')) try r.literal(depth) else try r.typeOf(depth);
            if (count.* != 0) try out.appendSlice(r.arena, ", ");
            try out.appendSlice(r.arena, arg);
            count.* += 1;
        }
    }

    fn literal(r: *Reader, depth: u32) Error![]const u8 {
        const kind = try r.typeOf(depth + 1);
        const from = r.at;
        while (r.peek() == 'n' or std.ascii.isDigit(r.peek())) r.at += 1;
        const digits = r.text[from..r.at];
        if (digits.len == 0 or !r.take('E')) return error.Unknown;
        if (std.mem.eql(u8, kind, "bool")) return if (std.mem.eql(u8, digits, "0")) "false" else "true";
        const is_negative = digits[0] == 'n';
        return r.join(&.{ if (is_negative) "-" else "", if (is_negative) digits[1..] else digits });
    }
};

fn basic(c: u8) ?[]const u8 {
    return switch (c) {
        'v' => "void",
        'w' => "wchar_t",
        'b' => "bool",
        'c' => "char",
        'a' => "signed char",
        'h' => "unsigned char",
        's' => "short",
        't' => "unsigned short",
        'i' => "int",
        'j' => "unsigned int",
        'l' => "long",
        'm' => "unsigned long",
        'x' => "long long",
        'y' => "unsigned long long",
        'n' => "__int128",
        'o' => "unsigned __int128",
        'f' => "float",
        'd' => "double",
        'e' => "long double",
        'g' => "__float128",
        else => null,
    };
}

test "the names of C++ types in the Itanium ABI" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][2][]const u8{
        .{ "i", "int" },
        .{ "PKc", "const char *" },
        .{ "PPc", "char **" },
        .{ "PKPKc", "const char *const *" },
        .{ "Dn", "std::nullptr_t" },
        .{ "St13runtime_error", "std::runtime_error" },
        .{ "*N2ns5innerE", "ns::inner" },
        .{ "N12_GLOBAL__N_15innerE", "(anonymous namespace)::inner" },
        .{ "N2ns3boxIiLb1ELin4EE5errorE", "ns::box<int, true, -4>::error" },
        .{ "NSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEEE", "std::__1::basic_string<char, std::__1::char_traits<char>, std::__1::allocator<char>>" },
        .{ "St6vectorISt4pairIiS0_IiiEESaIS2_EE", "std::vector<std::pair<int, std::pair<int, int>>, std::allocator<std::pair<int, std::pair<int, int>>>>" },
        .{ "3BoxIJidEE", "Box<int, double>" },
        .{ "A4_i", "int[4]" },
    }) |x| try std.testing.expectEqualStrings(x[1], try typeName(arena, x[0]) orelse return error.TestUnexpectedResult);
    // a function, a type of a function, and what is cut short or goes on
    for ([_][]const u8{ "", "FivE", "Z4mainE3foo", "N2ns", "5abc", "S_", "ii", "St", "3BoxIi", "99999999999999999999a" }) |x| {
        try std.testing.expectEqual(null, try typeName(arena, x));
    }
    const deep: [1000]u8 = @splat('P');
    try std.testing.expectEqual(null, try typeName(arena, &deep));
}
