//! dbghelp's functions, of the copy the Debugger Engine itself loads
//! (System32's): asked with the engine's handle of the program, it answers
//! from the symbols the engine has. Loaded with the engine, so that a
//! program that links this has no import of dbghelp.

const win32 = @import("win32");
const dll = @import("../../../dll.zig");

const Dbghelp = @This();
const d = win32.dbghelp;

SymEnumLinesW: *const @TypeOf(d.SymEnumLinesW),
SymEnumSourceFilesW: *const @TypeOf(d.SymEnumSourceFilesW),
SymEnumSymbolsW: *const @TypeOf(d.SymEnumSymbolsW),
SymEnumTypesByNameW: *const @TypeOf(d.SymEnumTypesByNameW),
SymEnumerateModulesW64: *const @TypeOf(d.SymEnumerateModulesW64),
SymFromNameW: *const @TypeOf(d.SymFromNameW),
SymGetLineFromAddrW64: *const @TypeOf(d.SymGetLineFromAddrW64),
SymGetModuleInfoW64: *const @TypeOf(d.SymGetModuleInfoW64),
SymGetTypeInfo: *const @TypeOf(d.SymGetTypeInfo),
SymSetContext: *const @TypeOf(d.SymSetContext),

/// The functions `lib` has; null where one is missing.
pub fn from(lib: *dll.WinDll) ?Dbghelp {
    var out: Dbghelp = undefined;
    const info = @typeInfo(Dbghelp).@"struct";
    inline for (info.field_names, info.field_types) |name, F| @field(out, name) = lib.lookup(F, name ++ "") orelse return null;
    return out;
}
