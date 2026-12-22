//! What the CodeView tests share: a test program's PDB opened, its unit,
//! procedures and marked lines found.

const std = @import("std");
const cv = @import("../__root__.zig");
const pdb = @import("../../pdb/__root__.zig");
const bytes = @import("../../bytes.zig");

const gpa = std.testing.allocator;

/// A test program's PDB with the parts the tests read.
pub const Opened = struct {
    m: pdb.msf.Parsed,
    dbi: pdb.Dbi,
    units: []pdb.CompUnit,
    unit: pdb.CompUnit,
    sections: []std.coff.SectionHeader,
    strtbl: pdb.Strtbl,

    /// Opens `file` and finds the unit whose object's name has `unit_name`.
    pub fn init(file: []const u8, unit_name: []const u8) !Opened {
        var m: pdb.msf.Parsed = try .init(gpa, file);
        errdefer m.deinit(gpa);
        const d: pdb.Dbi = .init(m.stream(pdb.FixedStream.dbi));
        const units = try pdb.dbi.compUnits(gpa, d.rangeData(.module_info));
        errdefer gpa.free(units);
        var unit: ?pdb.CompUnit = null;
        for (units) |u| {
            if (u.sn != pdb.msf.invalid_stream and std.mem.find(u8, u.obj_name, unit_name) != null) unit = u;
        }
        const sections = try pdb.dbi.sectionHeaders(gpa, m.stream(d.dbgStream(.section_header)));
        errdefer gpa.free(sections);
        var info: pdb.Info = try .init(gpa, m.stream(pdb.FixedStream.info));
        defer info.deinit(gpa);
        const strtbl: pdb.Strtbl = .init(m.stream(info.namedStream(pdb.format.names_stream_name)));
        return .{ .m = m, .dbi = d, .units = units, .unit = unit orelse return error.NoUnit, .sections = sections, .strtbl = strtbl };
    }

    pub fn deinit(o: *Opened) void {
        gpa.free(o.sections);
        gpa.free(o.units);
        o.m.deinit(gpa);
    }

    pub fn symbols(o: *const Opened) []const u8 {
        return o.unit.rangeData(&o.m, .symbols);
    }

    pub fn c13Data(o: *const Opened) []const u8 {
        return o.unit.rangeData(&o.m, .c13);
    }

    /// The string block of `/names`, which C13 file checksums name into.
    pub fn strings(o: *const Opened) []const u8 {
        return o.strtbl.data[o.strtbl.strblock_min..o.strtbl.strblock_max];
    }

    /// The virtual offset of section `sec` (counted from 1).
    pub fn sectionVoff(o: *const Opened, sec: u64) u64 {
        if (sec == 0 or sec > o.sections.len) return 0;
        return o.sections[@intCast(sec - 1)].virtual_address;
    }

    /// The leaf stream of the TPI or IPI.
    pub fn leaves(o: *const Opened, gpa_: std.mem.Allocator, sn: pdb.msf.StreamNumber) !cv.LeafStream {
        const t: pdb.Tpi = .init(o.m.stream(sn));
        return cv.LeafStream.init(gpa_, t.leafData(), 1);
    }
};

/// The first procedure named `name` among `symbols`, and the records after
/// it up to its end.
pub const Proc = struct {
    header: cv.sym.Proc32,
    /// Where the procedure's record starts.
    offset: u64,
    /// The records inside it, its END excluded.
    body: []const u8,
};

pub fn findProc(symbols: []const u8, name: []const u8) ?Proc {
    var it = cv.RecIter.init(symbols, .symbol);
    while (true) {
        const at = it.cursor;
        const r = it.next() orelse return null;
        const kind: cv.SymKind = @fromBackingInt(r.header.kind);
        if (!cv.info.isProc32(kind)) continue;
        if (!std.mem.eql(u8, cv.nameFromSymbol(kind, r.data), name)) continue;
        const h = bytes.readAt(cv.sym.Proc32, r.data, 0) orelse return null;
        const body_start = at + 2 + r.header.size;
        // `end` counts from the module stream's start, 4 bytes of signature before `symbols`
        return .{ .header = h, .offset = at, .body = bytes.clampedSlice(symbols, body_start, h.end -| 4) };
    }
}

/// The number of the line of `src` that holds `// mark: NAME`.
pub fn markLine(src: []const u8, name: []const u8) u32 {
    var line: u32 = 1;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| : (line += 1) {
        const at = std.mem.find(u8, l, "mark: ") orelse continue;
        const rest = std.mem.trimEnd(u8, l[at + 6 ..], " \r");
        if (std.mem.eql(u8, rest, name)) return line;
    }
    return 0;
}
