//! The names of C++ types as Microsoft's compiler mangles them, by the
//! undecorator of System32's dbghelp, which is loaded at its first use.

const std = @import("std");
const win32 = @import("win32");
const dll = @import("../../dll.zig");

const Allocator = std.mem.Allocator;
const Undecorate = @TypeOf(win32.dbghelp.UnDecorateSymbolName);

const system_only: win32.system.library_loader.LOAD_LIBRARY_FLAGS = .{ .LOAD_LIBRARY_SEARCH_SYSTEM32 = 1 };

/// The longest name read.
const max_name = 4096;

/// The type that `raw`, the name in a type descriptor, is of, in `arena`:
/// `ns::foo` for `.?AVfoo@ns@@`; null where it is none. The words before a
/// type that say what it is (`class`) are left out. dbghelp takes one
/// caller at a time.
pub fn typeName(arena: Allocator, raw: []const u8) Allocator.Error!?[]const u8 {
    if (raw.len < 2 or raw[0] != '.' or raw.len > max_name) return null;
    const name = win32.kernel32.LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("dbghelp.dll"), null, system_only) orelse return null;
    // kept loaded
    var lib: dll.WinDll = .{ .handle = name };
    const undecorate = lib.lookup(*const Undecorate, "UnDecorateSymbolName") orelse return null;
    // as a descriptor's symbol, whose type it says
    const symbol = try std.mem.concatWithSentinel(arena, u8, &.{ "??_R0", raw[1..], "@8" }, 0);
    const out = try arena.allocSentinel(u8, max_name, 0);
    const size = undecorate(symbol, out, max_name, 0);
    const end = std.mem.find(u8, out[0..@min(size, max_name)], " `RTTI Type Descriptor'") orelse return null;
    // what is cut short has `?` where a name should be
    if (std.mem.findScalar(u8, out[0..end], '?') != null) return null;
    return try withoutWords(arena, out[0..end]);
}

fn withoutWords(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    next: while (i < text.len) {
        const starts = i == 0 or !(std.ascii.isAlphanumeric(text[i - 1]) or text[i - 1] == '_');
        if (starts) for ([_][]const u8{ "class ", "struct ", "union ", "enum " }) |word| {
            if (!std.mem.startsWith(u8, text[i..], word)) continue;
            i += word.len;
            continue :next;
        };
        const pointer_size = " __ptr64";
        if (std.mem.startsWith(u8, text[i..], pointer_size)) {
            i += pointer_size.len;
            continue;
        }
        try out.append(arena, text[i]);
        i += 1;
    }
    return out.items;
}

test "the names of C++ types in Microsoft's ABI" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][2][]const u8{
        .{ ".?AVruntime_error@std@@", "std::runtime_error" },
        .{ ".?AUinner@ns@@", "ns::inner" },
        .{ ".?AW4color@@", "color" },
        .{ ".H", "int" },
        .{ ".PEBD", "char const *" },
        .{ ".?AV?$vector@HV?$allocator@H@std@@@std@@", "std::vector<int,std::allocator<int> >" },
    }) |x| try std.testing.expectEqualStrings(x[1], try typeName(arena, x[0]) orelse return error.TestUnexpectedResult);
    for ([_][]const u8{ "", ".", "St13runtime_error", ".?AVcut" }) |x| try std.testing.expectEqual(null, try typeName(arena, x));
}
