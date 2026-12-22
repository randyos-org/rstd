//! What the converter's tests share: a test program's PDB converted and
//! read back, its source files found, and the ground truth read from the
//! PDB with `rstd.codeview`.

const std = @import("std");
const frompdb = @import("../__root__.zig");
const rdi = @import("../../__root__.zig");
const cv = @import("../../../codeview/__root__.zig");
const bytes = @import("../../../bytes.zig");
pub const cv_common = @import("../../../codeview/_test/common.zig");

const gpa = std.testing.allocator;

/// A PDB converted to an RDI file and parsed.
pub const Converted = struct {
    file: []u8,
    p: rdi.Parsed,

    pub fn init(pdb_data: []const u8, image: []const u8, thread_count: usize) !Converted {
        const file = try frompdb.toFile(gpa, .{
            .exe_name = "C:\\out\\prog.exe",
            .exe_data = image,
            .pdb_data = pdb_data,
            .deterministic = true,
            .thread_count = thread_count,
        });
        errdefer gpa.free(file);
        return .{ .file = file, .p = try rdi.parse(file) };
    }

    pub fn deinit(c: *Converted) void {
        gpa.free(c.file);
    }

    /// The source file whose path's last part is `name`, and its index.
    pub fn sourceFile(c: *const Converted, name: []const u8) ?struct { file: rdi.format.SourceFile, idx: u64 } {
        const files = c.p.table(.source_files);
        var i: u64 = 1;
        while (i < files.len) : (i += 1) {
            const f = files.get(i);
            const path = rdi.lookup.normalPathFromSourceFile(&c.p, f);
            if (std.mem.eql(u8, lastPart(path), name)) return .{ .file = f, .idx = i };
        }
        return null;
    }

    /// The checksum of a source file, copied into `buf`; empty for none.
    pub fn checksum(c: *const Converted, f: rdi.format.SourceFile, buf: *[32]u8) []const u8 {
        switch (f.checksum_kind) {
            .md5 => return copy(buf, &c.p.element(.md5_checksums, f.checksum_idx).bytes),
            .sha1 => return copy(buf, &c.p.element(.sha1_checksums, f.checksum_idx).bytes),
            .sha256 => return copy(buf, &c.p.element(.sha256_checksums, f.checksum_idx).bytes),
            else => return "",
        }
    }

    fn copy(buf: *[32]u8, src: []const u8) []const u8 {
        @memcpy(buf[0..src.len], src);
        return buf[0..src.len];
    }
};

/// What follows the last slash of `path`.
pub fn lastPart(path: []const u8) []const u8 {
    const at = std.mem.findLastAny(u8, path, "/\\") orelse return path;
    return path[at + 1 ..];
}

/// A procedure of the PDB: its name and address.
pub const PdbProc = struct {
    name: []const u8,
    voff: u64,
    len: u32,
};

/// The procedures of an opened PDB's unit.
pub fn unitProcs(o: *const cv_common.Opened) ![]PdbProc {
    var out: std.ArrayList(PdbProc) = .empty;
    errdefer out.deinit(gpa);
    var it = cv.RecIter.init(o.symbols(), .symbol);
    while (it.next()) |r| {
        const kind: cv.SymKind = @fromBackingInt(r.header.kind);
        if (kind != .lproc32 and kind != .gproc32) continue;
        const h = bytes.readAt(cv.sym.Proc32, r.data, 0) orelse continue;
        try out.append(gpa, .{ .name = cv.nameFromSymbol(kind, r.data), .voff = o.sectionVoff(h.sec) + h.off, .len = h.len });
    }
    return out.toOwnedSlice(gpa);
}

/// The address of the global variable `name`, among the unit's records
/// and then the global symbol stream's.
pub fn globalVoff(o: *const cv_common.Opened, name: []const u8) ?u64 {
    for ([_][]const u8{ o.symbols(), o.m.stream(o.dbi.sym_sn) }) |data| {
        var it = cv.RecIter.init(data, .symbol);
        while (it.next()) |r| {
            const kind: cv.SymKind = @fromBackingInt(r.header.kind);
            if (kind != .gdata32 and kind != .ldata32) continue;
            if (!std.mem.eql(u8, cv.nameFromSymbol(kind, r.data), name)) continue;
            const h = bytes.readAt(cv.sym.Data32, r.data, 0) orelse continue;
            return o.sectionVoff(h.sec) + h.off;
        }
    }
    return null;
}

/// The name of the PUB32 record at `voff` of the global symbol stream,
/// the last one where there are several.
pub fn pubName(o: *const cv_common.Opened, voff: u64) ?[]const u8 {
    var found: ?[]const u8 = null;
    var it = cv.RecIter.init(o.m.stream(o.dbi.sym_sn), .symbol);
    while (it.next()) |r| {
        if (r.header.kind != @backingInt(cv.SymKind.pub32)) continue;
        const h = bytes.readAt(cv.sym.Pub32, r.data, 0) orelse continue;
        if (o.sectionVoff(h.sec) + h.off == voff) found = cv.nameFromSymbol(.pub32, r.data);
    }
    return found;
}

/// The names of the `mark:` comments of `src`.
pub fn markNames(src: []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| {
        const at = std.mem.find(u8, l, "mark: ") orelse continue;
        try out.append(gpa, std.mem.trimEnd(u8, l[at + 6 ..], " \r"));
    }
    return out.toOwnedSlice(gpa);
}
