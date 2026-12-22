//! Line tables (address to line), source line maps (line to addresses) and
//! address maps (address to index). Ported from the RAD Debugger's
//! `lib_rdi/rdi_parse.c` ("line info" and "vmap lookups") at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("format.zig");
const parse_ = @import("parse.zig");

const Parsed = parse_.Parsed;
const View = parse_.View;

/// `RDI_ParsedLineTable`: line `i` covers `[voffs[i], voffs[i + 1])`;
/// `cols[i]` is its columns where `i < col_count`.
pub const ParsedLineTable = struct {
    voffs: View(u64) = .{},
    lines: View(format.Line) = .{},
    cols: View(format.Column) = .{},
    count: u64 = 0,
    col_count: u64 = 0,
};

/// `rdi_parsed_from_line_table`.
pub fn parsedFromLineTable(p: *const Parsed, lt: format.LineTable) ParsedLineTable {
    const all_voffs = p.table(.line_info_voffs);
    const all_lines = p.table(.line_info_lines);
    const all_cols = p.table(.line_info_columns);
    var count: u64 = lt.lines_count;
    var col_count: u64 = lt.cols_count;
    var voffs = all_voffs.sub(lt.voffs_base_idx, std.math.maxInt(u64));
    var lns = all_lines.sub(lt.lines_base_idx, std.math.maxInt(u64));
    var cols = all_cols.sub(lt.cols_base_idx, std.math.maxInt(u64));
    if (lt.voffs_base_idx >= all_voffs.len) {
        voffs = all_voffs;
        count = 0;
    }
    if (lt.lines_base_idx >= all_lines.len) {
        lns = all_lines;
        count = 0;
    }
    if (lt.cols_base_idx >= all_cols.len) {
        cols = all_cols;
        col_count = 0;
    }
    return .{ .voffs = voffs, .lines = lns, .cols = cols, .count = count, .col_count = col_count };
}

/// The index of the first line at `voff` and how many lines start there.
pub const LineRange = struct {
    idx: u64 = std.math.maxInt(u64),
    n: u64 = 0,
};

/// `rdi_line_info_idx_range_from_voff`: as the reference, only `voff`s
/// before the start of the last line are found.
pub fn lineInfoIdxRangeFromVoff(lt: ParsedLineTable, voff: u64) LineRange {
    var result: LineRange = .{};
    if (lt.count == 0 or lt.voffs.get(0) > voff or voff >= lt.voffs.get(lt.count - 1)) return result;
    var first: u64 = 0;
    var opl: u64 = lt.count;
    while (true) {
        const mid = (first + opl) / 2;
        const v = lt.voffs.get(mid);
        if (v < voff) {
            first = mid;
        } else if (v > voff) {
            opl = mid;
        } else {
            first = mid;
            break;
        }
        if (opl - first <= 1) break;
    }
    // the shallowest line at this voff, then how many share it
    result.idx = first;
    while (result.idx != 0 and lt.voffs.get(result.idx - 1) == voff) result.idx -= 1;
    var i = result.idx;
    while (i < lt.count and lt.voffs.get(i) == voff) : (i += 1) result.n += 1;
    return result;
}

/// `rdi_line_info_idx_from_voff`: of the lines starting at `voff`, the
/// last with a file; `maxInt(u64)` where none covers it.
pub fn lineInfoIdxFromVoff(lt: ParsedLineTable, voff: u64) u64 {
    const r = lineInfoIdxRangeFromVoff(lt, voff);
    var idx = r.n;
    while (idx > 0) {
        idx -= 1;
        if (r.idx + idx < lt.count and lt.lines.get(r.idx + idx).file_idx != 0) return r.idx + idx;
    }
    return r.idx;
}

/// `RDI_ParsedSourceLineMap`: line number `nums[i]` has the addresses
/// `voffs[ranges[i]..ranges[i + 1]]`.
pub const ParsedSourceLineMap = struct {
    nums: View(u32) = .{},
    ranges: View(u32) = .{},
    voffs: View(u64) = .{},
    count: u64 = 0,
    voff_count: u64 = 0,
};

/// `rdi_parsed_from_source_line_map`.
pub fn parsedFromSourceLineMap(p: *const Parsed, map: format.SourceLineMap) ParsedSourceLineMap {
    const all_nums = p.table(.source_line_map_numbers);
    const all_rngs = p.table(.source_line_map_ranges);
    const all_voffs = p.table(.source_line_map_voffs);
    var count: u64 = map.line_count;
    var voff_count: u64 = map.voff_count;
    var nums = all_nums.sub(map.line_map_nums_base_idx, std.math.maxInt(u64));
    var rngs = all_rngs.sub(map.line_map_range_base_idx, std.math.maxInt(u64));
    var voffs = all_voffs.sub(map.line_map_voff_base_idx, std.math.maxInt(u64));
    if (map.line_map_nums_base_idx >= all_nums.len) {
        nums = all_nums;
        count = 0;
    }
    if (map.line_map_range_base_idx >= all_rngs.len) {
        rngs = all_rngs;
        count = 0;
    }
    if (map.line_map_voff_base_idx >= all_voffs.len) {
        voffs = all_voffs;
        voff_count = 0;
    }
    return .{ .nums = nums, .ranges = rngs, .voffs = voffs, .count = count, .voff_count = voff_count };
}

/// `rdi_line_voffs_from_num`: the addresses of line `linenum`, or of the
/// next line after it that has any.
pub fn lineVoffsFromNum(map: ParsedSourceLineMap, linenum: u32) View(u64) {
    var closest: u64 = 0;
    if (map.count > 0 and map.nums.get(0) <= linenum) {
        var first: u64 = 0;
        var opl: u64 = map.count;
        while (true) {
            const mid = (first + opl) / 2;
            const n = map.nums.get(mid);
            if (n < linenum) {
                first = mid;
            } else if (n > linenum) {
                opl = mid;
            } else {
                first = mid;
                break;
            }
            if (opl - first <= 1) break;
        }
        closest = first;
    }
    // round up instead of down where possible
    if (closest + 1 < map.count and map.nums.get(closest) < linenum) closest += 1;
    if (closest >= map.count) return .{};
    const first: u64 = map.ranges.get(closest);
    const opl: u64 = map.ranges.get(closest + 1);
    if (opl > map.voff_count or first > opl) return .{};
    return map.voffs.sub(first, opl - first);
}

/// `rdi_vmap_idx_from_voff`: the index of the range holding `voff`, 0
/// where none does.
pub fn vmapIdxFromVoff(vmap: View(format.VMapEntry), voff: u64) u64 {
    if (vmap.len == 0 or vmap.get(0).voff > voff or voff >= vmap.get(vmap.len - 1).voff) return 0;
    var first: u64 = 0;
    var opl: u64 = vmap.len;
    while (true) {
        const mid = (first + opl) / 2;
        const v = vmap.get(mid).voff;
        if (v < voff) {
            first = mid;
        } else if (v > voff) {
            opl = mid;
        } else {
            first = mid;
            break;
        }
        if (opl - first <= 1) break;
    }
    return vmap.get(first).idx;
}

/// `rdi_vmap_idx_from_section_kind_voff`.
pub fn vmapIdxFromSectionKindVoff(p: *const Parsed, comptime kind: format.SectionKind, voff: u64) u64 {
    return vmapIdxFromVoff(p.table(kind), voff);
}
