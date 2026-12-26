//! dbghelp's lookups in the program's symbols: the address of a source
//! line, the variables of a frame, globals and names. Part of `Engine`:
//! each function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const X64Reg = @import("../../../codeview/regs_x64.zig").X64Reg;
const Engine = @import("Engine.zig");
const memory = @import("memory.zig");
const types = @import("types.zig");
const wide = @import("wide.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const ok = Engine.ok;
const dbg = win32.system.diagnostics.debug;
const kernel32 = win32.kernel32;

/// Where a variable is.
pub const Place = union(enum) {
    /// Its address.
    memory: u64,
    /// In a register, which had these bytes.
    register: memory.Register,
    /// Its value itself.
    constant: u64,
    /// Not in the program at this point, or somewhere not known here.
    nowhere,
};

pub const Variable = struct {
    name: []const u8,
    place: Place,
    size: u32,
    /// Its index is 0 where its type is not known: a public symbol.
    type: types.Type,
    parameter: bool,
};

pub const LineAddress = struct { address: u64, line: u32 };

/// The first code of `file` at `line`, or at the nearest line after it that
/// has any, in the modules loaded: of the file at that path, else of one of
/// its name. dbghelp's own lookup does not match every path.
pub fn lineAddress(e: *Engine, a: Allocator, file: []const u8, line: u32) Error!?LineAddress {
    const path = try wide.from(a, try wide.backslashed(a, file));
    const slash = std.mem.findScalarLast(u16, path, '\\');
    var want: Lines = .{ .line = line, .path = path, .name = if (slash) |i| path[i + 1 ..] else path };
    var loaded: u32 = 0;
    var unloaded: u32 = 0;
    try e.check(e.symbols.GetNumberModules(&loaded, &unloaded));
    for (0..loaded) |i| {
        var base: u64 = 0;
        if (!ok(e.symbols.GetModuleByIndex(@intCast(i), &base))) continue;
        _ = e.help.SymEnumLinesW(e.process, base, null, null, &Lines.onLine, &want);
    }
    return want.by_path orelse want.by_name;
}

const Lines = struct {
    line: u32,
    path: []const u16,
    name: []const u16,
    by_path: ?LineAddress = null,
    by_name: ?LineAddress = null,

    fn onLine(info: ?*dbg.SRCCODEINFOW, raw: ?*anyopaque) callconv(.winapi) i32 {
        const w: *Lines = @ptrCast(@alignCast(raw orelse return 0));
        const at = info orelse return 1;
        if (at.LineNumber < w.line) return 1;
        const path = wide.field(&at.FileName);
        if (same(path, w.path)) {
            keep(&w.by_path, at);
        } else if (path.len > w.name.len and isSlash(path[path.len - w.name.len - 1]) and same(path[path.len - w.name.len ..], w.name)) {
            keep(&w.by_name, at);
        }
        return 1;
    }

    /// The nearest line, and of its records the lowest address.
    fn keep(best: *?LineAddress, at: *const dbg.SRCCODEINFOW) void {
        if (best.*) |b| if (at.LineNumber > b.line or (at.LineNumber == b.line and at.Address >= b.address)) return;
        best.* = .{ .address = at.Address, .line = at.LineNumber };
    }
};

fn isSlash(c: u16) bool {
    return c == '\\' or c == '/';
}

/// Whether two paths are one but for case and the way their slashes lean.
fn same(x: []const u16, y: []const u16) bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| {
        if (p == q or (isSlash(p) and isSlash(q))) continue;
        if (p > 127 or q > 127) {
            // the system's own idea of case, for the whole of both
            return kernel32.CompareStringOrdinal(@ptrCast(x.ptr), @intCast(x.len), @ptrCast(y.ptr), @intCast(y.len), 1) == win32.globalization.CSTR_EQUAL;
        }
        if (std.ascii.toLower(@intCast(p)) != std.ascii.toLower(@intCast(q))) return false;
    }
    return true;
}

/// The last of the lines whose code starts at `address` exactly; null where
/// none does. LLVM's Fortran compiler writes empty records before a
/// statement's own, of which the engine gives the first.
pub fn lastLineAt(e: *Engine, address: u64) ?u32 {
    var line = std.mem.zeroes(dbg.IMAGEHLP_LINEW64);
    line.SizeOfStruct = @sizeOf(dbg.IMAGEHLP_LINEW64);
    var displacement: u32 = 0;
    if (e.help.SymGetLineFromAddrW64(e.process, address, &displacement, &line) == 0 or displacement != 0) return null;
    var last: LastAt = .{ .address = address };
    _ = e.help.SymEnumLinesW(e.process, e.moduleBase(address) orelse return null, null, line.FileName, &LastAt.onLine, &last);
    return last.line;
}

const LastAt = struct {
    address: u64,
    line: ?u32 = null,

    fn onLine(info: ?*dbg.SRCCODEINFOW, raw: ?*anyopaque) callconv(.winapi) i32 {
        const w: *LastAt = @ptrCast(@alignCast(raw orelse return 0));
        const at = info orelse return 1;
        if (at.Address == w.address) w.line = at.LineNumber;
        return 1;
    }
};

/// The variables of frame `index` of `thread`, in `a`: its parameters and
/// locals, those of its inner blocks first, and its statics.
pub fn variables(e: *Engine, a: Allocator, thread: u32, index: u32) Error![]Variable {
    if (!try e.select(thread, index)) return &.{};
    var c: Collect = .{ .a = a, .e = e };
    _ = e.help.SymEnumSymbolsW(e.process, 0, null, &Collect.onSymbol, &c);
    if (c.failed) return error.OutOfMemory;
    return c.out.items;
}

/// The globals of the module at `base` whose names match `mask`, `*` for
/// any characters: variables and functions, and public symbols, which have
/// no type.
pub fn globalsNamed(e: *Engine, a: Allocator, base: u64, mask: []const u8) Error![]Variable {
    var c: Collect = .{ .a = a, .e = e };
    _ = e.help.SymEnumSymbolsW(e.process, base, try wide.from(a, mask), &Collect.onSymbol, &c);
    if (c.failed) return error.OutOfMemory;
    return c.out.items;
}

/// What an enumeration gives, kept.
pub const Collect = struct {
    a: Allocator,
    e: *Engine,
    out: std.ArrayList(Variable) = .empty,
    failed: bool = false,

    pub fn onSymbol(info: ?*dbg.SYMBOL_INFOW, _: u32, raw: ?*anyopaque) callconv(.winapi) i32 {
        const c: *Collect = @ptrCast(@alignCast(raw orelse return 0));
        const s = info orelse return 1;
        const v = variable(c.e, c.a, s, nameIn(s)) catch {
            c.failed = true;
            return 0;
        };
        c.out.append(c.a, v) catch {
            c.failed = true;
            return 0;
        };
        return 1;
    }
};

fn nameIn(s: *const dbg.SYMBOL_INFOW) []const u16 {
    const p: [*]const u16 = @ptrCast(&s.Name);
    return wide.field(p[0..s.NameLen]);
}

fn variable(e: *Engine, a: Allocator, s: *const dbg.SYMBOL_INFOW, name: []const u16) Allocator.Error!Variable {
    const of: types.Type = .{ .module = s.ModBase, .index = s.TypeIndex };
    return .{
        .name = try wide.to(a, name),
        .place = placeOf(e, s),
        // a local's own size is not to be relied on
        .size = if (types.typeInfo(e, u64, of, .TI_GET_LENGTH)) |n| std.math.lossyCast(u32, n) else s.Size,
        .type = of,
        .parameter = s.Flags.PARAMETER != 0,
    };
}

fn placeOf(e: *Engine, s: *const dbg.SYMBOL_INFOW) Place {
    const f = s.Flags;
    const is_null = f._19 != 0;
    // the address is in the frame, at the register and the offset
    const indirect = f._23 != 0;
    if (is_null or f.TLSREL != 0) return .nowhere;
    if (f.CONSTANT != 0 or f.VALUEPRESENT != 0) return .{ .constant = s.Value };
    if (f.REGREL != 0 or indirect or f.FRAMEREL != 0) {
        const base = baseOf(e, s) orelse return .nowhere;
        const at = narrow(e, base +% s.Address);
        if (!indirect) return .{ .memory = at };
        var p: [8]u8 = @splat(0);
        const n = e.machine.pointerSize();
        if (e.read(at, p[0..n]) != n) return .nowhere;
        return .{ .memory = std.mem.readInt(u64, &p, .little) };
    }
    if (f.REGISTER != 0) return .{ .register = e.registerValue(registerName(e.machine, s.Register) orelse return .nowhere) orelse return .nowhere };
    return .{ .memory = s.Address };
}

fn baseOf(e: *Engine, s: *const dbg.SYMBOL_INFOW) ?u64 {
    if (s.Flags.FRAMEREL != 0) return e.selected.frame_offset;
    if (s.Register == cv_vframe) return virtualFrame(e, s);
    const r = e.registerValue(registerName(e.machine, s.Register) orelse return null) orelse return null;
    return std.mem.readInt(u64, r.bytes[0..8], .little);
}

fn narrow(e: *Engine, address: u64) u64 {
    return if (e.machine.pointerSize() == 4) address & 0xffff_ffff else address;
}

/// CodeView's virtual frame pointer of a 32-bit program, `CV_ALLREG_VFRAME`.
const cv_vframe = 30006;

/// `CV_ALLREG_VFRAME` of the selected frame. Where it is only the PDB's frame
/// data tells, which dbghelp does not give but the engine's evaluator uses:
/// it is had from the address of the first of the frame's variables, `s`.
fn virtualFrame(e: *Engine, s: *const dbg.SYMBOL_INFOW) ?u64 {
    if (e.selected.virtual_frame) |base| return base;
    var buf: [512]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buf);
    const a = fixed.allocator();
    const text = a.print("&{f}", .{std.unicode.fmtUtf16Le(nameIn(s))}) catch return null;
    const at = switch ((e.evaluate(a, text) catch null) orelse return null) {
        .int => |n| n.value,
        .float => return null,
    };
    e.selected.virtual_frame = at -% s.Address;
    return e.selected.virtual_frame;
}

/// The engine's name of CodeView's register `number`; null for one it has
/// none for.
fn registerName(machine: Engine.Machine, number: u32) ?[]const u8 {
    switch (machine) {
        // the 32-bit registers have the same numbers in both
        .x86, .x64 => return std.enums.tagName(X64Reg, std.enums.fromInt(X64Reg, number) orelse return null),
        .arm64 => return switch (number) {
            10...40 => arm64_w[number - 10],
            50...78 => arm64_x[number - 50],
            79 => "fp",
            80 => "lr",
            81 => "sp",
            83 => "pc",
            else => null,
        },
    }
}

const arm64_x = numbered("x", 29);
const arm64_w = numbered("w", 31);

fn numbered(comptime letter: []const u8, comptime n: usize) [n][]const u8 {
    @setEvalBranchQuota(20_000);
    var out: [n][]const u8 = undefined;
    for (&out, 0..) |*s, i| s.* = std.fmt.comptimePrint("{s}{d}", .{ letter, i });
    const done = out;
    return done;
}

/// The global `name`, a function or a variable, in the modules loaded; the
/// first of them that has it. dbghelp takes the first `_` off a name, so
/// that both spellings are tried, and looks for a bare name only in modules
/// whose symbols it has read, so that each module is asked by name.
pub fn global(e: *Engine, a: Allocator, name: []const u8) Error!?Variable {
    if (name.len == 0) return null;
    const plain = if (name.len > 1 and name[0] == '_') name[1..] else name;
    const names: []const []const u8 = if (plain.len < name.len) &.{ name, plain } else &.{name};
    if (std.mem.findScalar(u8, name, '!') != null) return named(e, a, name, name);
    var list: ModuleNames = .{ .a = a };
    _ = e.help.SymEnumerateModulesW64(e.process, &ModuleNames.onModule, &list);
    if (list.failed) return error.OutOfMemory;
    for (list.out.items) |m| for (names) |n| {
        if (try named(e, a, try a.print("{s}!{s}", .{ m, n }), name)) |v| return v;
    };
    return null;
}

const max_name = 1024;

fn named(e: *Engine, a: Allocator, full: []const u8, name: []const u8) Error!?Variable {
    var buf: [@sizeOf(dbg.SYMBOL_INFOW) + max_name * 2]u8 align(8) = undefined;
    const info: *dbg.SYMBOL_INFOW = @ptrCast(&buf);
    info.SizeOfStruct = @sizeOf(dbg.SYMBOL_INFOW);
    info.MaxNameLen = max_name;
    if (e.help.SymFromNameW(e.process, try wide.from(a, full), info) == 0) return null;
    var v = try variable(e, a, info, &.{});
    v.name = try a.dupe(u8, name);
    return v;
}

/// dbghelp's names of the modules, which are not always the engine's.
const ModuleNames = struct {
    a: Allocator,
    out: std.ArrayList([]const u8) = .empty,
    failed: bool = false,

    fn onModule(name: ?[*:0]const u16, _: u64, raw: ?*anyopaque) callconv(.winapi) i32 {
        const m: *ModuleNames = @ptrCast(@alignCast(raw orelse return 0));
        m.add(std.mem.span(name orelse return 1)) catch {
            m.failed = true;
            return 0;
        };
        return 1;
    }

    fn add(m: *ModuleNames, name: []const u16) Allocator.Error!void {
        try m.out.append(m.a, try wide.to(m.a, name));
    }
};

pub const Symbol = struct { module: []const u8, name: []const u8, displacement: u64 };

/// The symbol at or before `address`, in `a`; null for none.
pub fn symbolAt(e: *Engine, a: Allocator, address: u64) Allocator.Error!?Symbol {
    var name: [max_name:0]u16 = undefined;
    var size: u32 = 0;
    var displacement: u64 = 0;
    if (!ok(e.symbols.GetNameByOffsetWide(address, &name, name.len, &size, &displacement)) or size < 2) return null;
    const text = try wide.written(a, &name, size);
    const bang = std.mem.findScalar(u8, text, '!') orelse return .{ .module = text, .name = "", .displacement = displacement };
    return .{ .module = text[0..bang], .name = text[bang + 1 ..], .displacement = displacement };
}

pub const SourceLine = struct { file: []const u8, line: u32 };

/// The source line of the code at `address`, in `a`; null where unknown.
pub fn sourceAt(e: *Engine, a: Allocator, address: u64) Allocator.Error!?SourceLine {
    var file: [max_name:0]u16 = undefined;
    var size: u32 = 0;
    var line: u32 = 0;
    if (!ok(e.symbols.GetLineByOffsetWide(address, &line, &file, file.len, &size, null))) return null;
    return .{ .file = try wide.written(a, &file, size), .line = line };
}

/// Where the function that begins at `start` has set up its frame, so that
/// its variables are in place: at its second line record. `start` itself
/// where it has none.
pub fn afterPrologue(e: *Engine, a: Allocator, start: u64) Error!u64 {
    var line = std.mem.zeroes(dbg.IMAGEHLP_LINEW64);
    line.SizeOfStruct = @sizeOf(dbg.IMAGEHLP_LINEW64);
    var displacement: u32 = 0;
    if (e.help.SymGetLineFromAddrW64(e.process, start, &displacement, &line) == 0) return start;
    var after: After = .{ .start = start };
    _ = e.help.SymEnumLinesW(e.process, e.moduleBase(start) orelse return start, null, line.FileName, &After.onLine, &after);
    const second = after.nearest orelse return start;
    const f = try e.symbolAt(a, second) orelse return start;
    return if (second - f.displacement == start) second else start;
}

const After = struct {
    start: u64,
    nearest: ?u64 = null,

    fn onLine(info: ?*dbg.SRCCODEINFOW, raw: ?*anyopaque) callconv(.winapi) i32 {
        const w: *After = @ptrCast(@alignCast(raw orelse return 0));
        const at = (info orelse return 1).Address;
        if (at > w.start and at < w.nearest orelse std.math.maxInt(u64)) w.nearest = at;
        return 1;
    }
};

/// Whether a source line's code begins at `address`.
pub fn startsLine(e: *Engine, address: u64) bool {
    var line = std.mem.zeroes(dbg.IMAGEHLP_LINEW64);
    line.SizeOfStruct = @sizeOf(dbg.IMAGEHLP_LINEW64);
    var displacement: u32 = 0;
    return e.help.SymGetLineFromAddrW64(e.process, address, &displacement, &line) != 0 and displacement == 0;
}
