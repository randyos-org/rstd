//! From a PDB's bytes to the CodeView converter's parameters: the MSF and
//! its streams read, DBI's units, contributions and sections, the type
//! streams bound to their indices, each unit's symbols and C13 lines.
//! Ported from the RAD Debugger's `rdi_from_pdb/rdi_from_pdb.c`
//! (`p2r_convert2`) and `rdi_from_pdb.h` (`P2R_ConvertParams`) at d33d0a49
//! (MIT; Epic Games Tools). The reference's TPI hash building
//! (`p2r_cv2r_tpi_hash_from_data`) is `rstd.pdb.TpiHash`.

const std = @import("std");
const pdb = @import("../../pdb/__root__.zig");
const codeview = @import("../../codeview/__root__.zig");
const model = @import("../make/model.zig");
const building = @import("../make/building.zig");
const params = @import("cv2r/params.zig");
const canonical = @import("cv2r/canonical.zig");
const parallel = @import("cv2r/parallel.zig");
const convert_ = @import("cv2r/convert.zig");
const frames_ = @import("frames.zig");

const Allocator = std.mem.Allocator;

/// `P2R_ConvertParams`, with the reference's build title and its lane
/// count as parameters.
pub const Params = struct {
    /// The image's name; only the part past its last slash is kept.
    exe_name: []const u8 = "",
    /// The image's bytes, which are only hashed; may be empty.
    exe_data: []const u8 = "",
    pdb_data: []const u8,
    subset_flags: model.SubsetFlags = model.subset_flag_all,
    /// Leave out the PDB's GUID and the producer's name.
    deterministic: bool = false,
    /// Keep a link name only where the name is empty.
    single_symbol_name: bool = false,
    /// What the file says made it (the reference's build title).
    producer_name: []const u8 = "",
    /// Threads to convert and bake on; the result is the same for any.
    thread_count: usize = 1,
};

pub const Error = pdb.msf.Error || convert_.Error || error{
    /// The DBI stream is missing or is not one.
    MissingDbi,
    /// A unit's C13 line info has a sub-section cut short.
    TruncatedLineInfo,
};

/// A type stream's leaves bound to its indices; empty where its records
/// do not read or do not match its header, as the reference goes on
/// without them.
fn leafStream(arena: Allocator, t: *const pdb.Tpi) Allocator.Error!params.LeafStream {
    const stream = codeview.LeafStream.init(arena, t.leafData(), 1) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge, error.Malformed => return .{},
    };
    return params.LeafStream.bind(stream, t.itype_first, t.itype_opl) orelse .{};
}

const UnitStage = struct {
    m: *const pdb.msf.Parsed,
    dbi: *const pdb.Dbi,
    pdb_units: []const pdb.CompUnit,
    out: []params.CompUnit,
    bad_c13: []bool,
    arena: Allocator,

    /// A unit's symbols and C13 stream; the global symbol stream is unit 0.
    fn each(s: *const UnitStage, i: usize) Allocator.Error!void {
        if (i == 0) {
            s.out[0].sym = try .init(s.arena, s.m.stream(s.dbi.sym_sn), 4);
            return;
        }
        const u = &s.pdb_units[i - 1];
        s.out[i].sym = try .init(s.arena, u.rangeData(s.m, .symbols), 4);
        s.out[i].c13 = codeview.C13Stream.fromC13(u.rangeData(s.m, .c13));
        s.bad_c13[i] = s.out[i].c13 == null;
    }
};

/// `p2r_convert2`: the bake parameters of `p.pdb_data`, allocated from
/// `arena` (see `rstd.rdi.frompdb.convert`). The reference reads the
/// global and public symbol indices too, but nothing uses them.
pub fn convert(arena: Allocator, p: Params) Error!model.BakeParams {
    const m: pdb.msf.Parsed = try .init(arena, p.pdb_data);
    // the reference only logs a PDB linked with /DEBUG:FASTLINK
    const info: pdb.Info = try .init(arena, m.stream(pdb.FixedStream.info));
    const strtbl: pdb.Strtbl = .init(m.stream(info.namedStream(pdb.format.names_stream_name)));
    const raw_strtbl = strtbl.data[strtbl.strblock_min..strtbl.strblock_max];
    const dbi: pdb.Dbi = .init(m.stream(pdb.FixedStream.dbi));
    if (dbi.data.len == 0) return error.MissingDbi;
    const tpi: pdb.Tpi = .init(m.stream(pdb.FixedStream.tpi));
    const ipi: pdb.Tpi = .init(m.stream(pdb.FixedStream.ipi));
    const coff_sections = try pdb.dbi.sectionHeaders(arena, m.stream(dbi.dbgStream(.section_header)));

    var hash_data = m.stream(tpi.hash_sn);
    if (p.subset_flags & (model.Subset.types.flag() | model.Subset.udts.flag()) == 0) hash_data = "";
    const tpi_hash: pdb.TpiHash = try .init(arena, &strtbl, &tpi, hash_data);
    const tpi_leaf = try leafStream(arena, &tpi);
    const ipi_leaf = try leafStream(arena, &ipi);
    const pdb_units = try pdb.dbi.compUnits(arena, dbi.rangeData(.module_info));
    const contributions = try pdb.dbi.contributions(arena, dbi.rangeData(.sec_con), coff_sections);

    // each unit's ranges, the global stream's unit first
    const units = try arena.alloc(params.CompUnit, pdb_units.len + 1);
    for (units, 0..) |*u, i| {
        u.* = .{ .sym = undefined, .c13_external_strings = raw_strtbl };
        if (i == 0) {
            u.obj_name = "*global*";
        } else {
            u.obj_name = pdb_units[i - 1].obj_name;
            u.group_name = pdb_units[i - 1].group_name;
        }
    }
    for (contributions) |contrib| {
        if (contrib.mod >= pdb_units.len) continue;
        try building.rng1u64ChunkListPush(arena, &units[contrib.mod + 1].ranges, 256, .{ .min = contrib.voff_first, .max = contrib.voff_opl });
    }

    const bad_c13 = try arena.alloc(bool, units.len);
    @memset(bad_c13, false);
    const stage: UnitStage = .{ .m = &m, .dbi = &dbi, .pdb_units = pdb_units, .out = units, .bad_c13 = bad_c13, .arena = arena };
    try parallel.run(p.thread_count, units.len, &stage, UnitStage.each);
    if (std.mem.findScalar(bool, bad_c13, true) != null) return error.TruncatedLineInfo;

    const sections = try arena.alloc(params.Section, coff_sections.len);
    for (sections, coff_sections) |*dst, *src| {
        dst.* = .{
            .name = src.name[0 .. std.mem.findScalar(u8, &src.name, 0) orelse src.name.len],
            .flags = canonical.binarySectionFlagsFromCoff(src.flags),
            .voff = src.virtual_address,
            .vsize = src.virtual_size,
            .foff = src.pointer_to_raw_data,
            .fsize = src.size_of_raw_data,
        };
    }

    var frames: frames_.Frames = .{};
    if (dbi.machine == @backingInt(std.coff.IMAGE.FILE.MACHINE.I386)) frames = try .read(arena, m.stream(dbi.dbgStream(.new_fpo)), &strtbl);

    const cv2r_params: params.ConvertParams = .{
        .exe_name = p.exe_name,
        .exe_data = p.exe_data,
        .guid = .{ .bytes = std.mem.asBytes(&info.auth_guid).* },
        .comp_units = units,
        .comp_unit_contributions = contributions,
        .sections = sections,
        .tpi_leaf = tpi_leaf,
        .ipi_leaf = ipi_leaf,
        .tpi_hash = tpi_hash,
        .subset_flags = p.subset_flags,
        .deterministic = p.deterministic,
        .single_symbol_name = p.single_symbol_name,
        .producer_name = p.producer_name,
        .thread_count = p.thread_count,
        .frames = frames,
    };
    var out = try convert_.convert(arena, &cv2r_params);
    out.frames = try frames.table(arena);
    return out;
}
