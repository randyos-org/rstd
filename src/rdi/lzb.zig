//! LZB, RAD's simple LZ codec, as RDI packs sections with it: the decoder
//! and the "very fast" encoder. Ported from the RAD Debugger's
//! `lib_rdi/rdi_parse.c` (`rr_lzb_simple_decode`,
//! `rr_lzb_simple_encode_veryfast`, `LZB_Output`, `LZB_OutputLast`) at
//! d33d0a49 (MIT; Epic Games Tools; the codec is RAD Game Tools').
//!
//! The reference copies in 8-byte words past the ends of its buffers; this
//! port writes exactly the bytes the format holds, so it gives the same
//! output, and bad input is an error rather than a stray write. A match
//! is copied a byte at a time; the reference's word copies give the same
//! bytes for every offset its encoder emits (offsets under 8 take the
//! escape path, which the reference also copies by bytes).

const std = @import("std");

/// `LZB_LRL_ESCAPE`, `LZB_MLCONTROL_ESCAPE`.
const lrl_escape = 15;
const ml_control_escape = 15;
/// `LZB_MML`: the shortest match.
const mml = 4;
/// `LZB_END_OF_BLOCK_NO_MATCH_ZONE`: the last bytes are always literals.
const end_no_match_zone = 8;
/// `FAST_MULTISTEP_LITERALS_SHIFT` of the very fast encoder.
const multistep_literals_shift = 4;
/// `LZB_MAX_OFFSET`.
const max_offset = 0xFFFF;
/// The hash table's size in bits that `rdim_compress` gives the encoder.
pub const default_table_size_bits = 14;

pub const DecodeError = error{CorruptData};

/// `rr_lzb_simple_decode`: decodes `comp` into all of `raw`, returning
/// how many bytes of `comp` it took. Where `comp` is as long as `raw`, it
/// is `raw` stored as is.
pub fn decode(comp: []const u8, raw: []u8) DecodeError!usize {
    if (comp.len > raw.len) return error.CorruptData;
    if (comp.len == raw.len) {
        @memcpy(raw, comp);
        return comp.len;
    }
    return decodeNotExpanded(comp, raw);
}

fn take(comp: []const u8, cp: *usize) DecodeError!u8 {
    if (cp.* >= comp.len) return error.CorruptData;
    defer cp.* += 1;
    return comp[cp.*];
}

fn take16(comp: []const u8, cp: *usize) DecodeError!u16 {
    if (comp.len - cp.* < 2) return error.CorruptData;
    defer cp.* += 2;
    return std.mem.readInt(u16, comp[cp.*..][0..2], .little);
}

/// `LZB_AddExcessBW`: up to five bytes added to `val`, wrapping as the
/// reference's 32-bit shifts do.
fn addExcess(comp: []const u8, cp: *usize, val: u64) DecodeError!u64 {
    var v = val;
    var b: u32 = try take(comp, cp);
    if (b < 192) return v +% b;
    v +%= b;
    b = try take(comp, cp);
    v +%= b << 6;
    if (b < 128) return v;
    b = try take(comp, cp);
    v +%= b << 13;
    if (b < 128) return v;
    b = try take(comp, cp);
    v +%= b << 20;
    if (b < 128) return v;
    b = try take(comp, cp);
    return v +% (b << 27);
}

fn copyLiterals(comp: []const u8, cp: *usize, raw: []u8, rp: usize, n: u64) DecodeError!void {
    if (n > comp.len - cp.* or n > raw.len - rp) return error.CorruptData;
    const len: usize = @intCast(n);
    @memcpy(raw[rp..][0..len], comp[cp.*..][0..len]);
    cp.* += len;
}

fn copyMatch(raw: []u8, rp: usize, off: u64, ml: u64) DecodeError!void {
    if (off == 0 or off > rp or ml > raw.len - rp) return error.CorruptData;
    const from = rp - @as(usize, @intCast(off));
    for (0..@intCast(ml)) |i| raw[rp + i] = raw[from + i];
}

/// `rr_lzb_simple_decode_notexpanded`.
fn decodeNotExpanded(comp: []const u8, raw: []u8) DecodeError!usize {
    var cp: usize = 0;
    var rp: usize = 0;
    while (true) {
        if (rp >= raw.len) return error.CorruptData;
        const control = try take(comp, &cp);
        var lrl: u64 = control & 0xF;
        var ml_control: u64 = control >> 4;

        // a literal run of 9 or more that reaches the end ends the stream;
        // a 9 there may stand for fewer (`LZB_FORCELASTLRL9`)
        if (lrl >= lrl_escape) lrl = try addExcess(comp, &cp, lrl);
        if (lrl > 8 and lrl >= raw.len - rp) {
            if (lrl == 9) lrl = raw.len - rp;
            if (lrl != raw.len - rp) return error.CorruptData;
            try copyLiterals(comp, &cp, raw, rp, lrl);
            break;
        }
        try copyLiterals(comp, &cp, raw, rp, lrl);
        rp += @intCast(lrl);
        if (raw.len - rp < mml) return error.CorruptData;

        var ml = ml_control + mml;
        if (ml_control < ml_control_escape) {
            try copyMatch(raw, rp, try take16(comp, &cp), ml);
        } else {
            const excess1 = try take(comp, &cp);
            const excess_low: u64 = excess1 & 127;
            if (excess1 & 128 != 0) {
                // an offset under 8, in the excess byte's low bits
                ml_control = excess_low >> 3;
                ml = ml_control + mml;
                if (ml_control == 0xF) ml = try addExcess(comp, &cp, ml);
                try copyMatch(raw, rp, excess1 & 7, ml);
            } else {
                const off = try take16(comp, &cp);
                ml += excess_low;
                if (excess_low == 127) ml = try addExcess(comp, &cp, ml);
                try copyMatch(raw, rp, off, ml);
            }
        }
        rp += @intCast(ml);
    }
    return cp;
}

/// An output cursor that reports running out of room as expansion.
const Out = struct {
    buf: []u8,
    pos: usize = 0,

    fn put(o: *Out, b: u8) error{Expanded}!void {
        if (o.pos >= o.buf.len) return error.Expanded;
        o.buf[o.pos] = b;
        o.pos += 1;
    }

    fn put16(o: *Out, v: u16) error{Expanded}!void {
        try o.put(@truncate(v));
        try o.put(@truncate(v >> 8));
    }

    fn putSlice(o: *Out, s: []const u8) error{Expanded}!void {
        if (s.len > o.buf.len - o.pos) return error.Expanded;
        @memcpy(o.buf[o.pos..][0..s.len], s);
        o.pos += s.len;
    }

    /// `LZB_PutExcessBW`.
    fn putExcess(o: *Out, val: u32) error{Expanded}!void {
        var v = val;
        if (v < 192) return o.put(@intCast(v));
        v -= 192;
        try o.put(@intCast(192 + (v & 0x3F)));
        v >>= 6;
        inline for (0..3) |_| {
            if (v < 128) return o.put(@intCast(v));
            v -= 128;
            try o.put(@intCast(128 + (v & 0x7F)));
            v >>= 7;
        }
        try o.put(@intCast(v));
    }
};

/// `LZB_Output`: a literal run and the match after it.
fn output(o: *Out, literals: []const u8, match_len: u32, mo: u32) error{Expanded}!void {
    const lrl: u32 = @intCast(literals.len);
    const send_ml = match_len - mml;
    const ml_in_control: u32 = @min(send_ml, ml_control_escape);
    if (mo >= 8) {
        if (lrl < lrl_escape) {
            try o.put(@intCast(lrl | (ml_in_control << 4)));
        } else {
            try o.put(@intCast(lrl_escape | (ml_in_control << 4)));
            try o.putExcess(lrl - lrl_escape);
        }
        try o.putSlice(literals);
        if (ml_in_control < ml_control_escape) {
            try o.put16(@intCast(mo));
        } else {
            const ml_excess = send_ml - ml_control_escape;
            if (ml_excess < 127) {
                try o.put(@intCast(ml_excess));
                try o.put16(@intCast(mo));
            } else {
                try o.put(127);
                try o.put16(@intCast(mo));
                try o.putExcess(ml_excess - 127);
            }
        }
    } else {
        const lrl_in_control: u32 = @min(lrl, lrl_escape);
        try o.put(@intCast(lrl_in_control | (ml_control_escape << 4)));
        if (lrl_in_control == lrl_escape) try o.putExcess(lrl - lrl_escape);
        try o.putSlice(literals);
        try o.put(@intCast(128 + (ml_in_control << 3) + mo));
        if (ml_in_control == ml_control_escape) try o.putExcess(send_ml - ml_control_escape);
    }
}

/// `LZB_OutputLast` (with `LZB_FORCELASTLRL9` and `LZB_END_WITH_LITERALS`):
/// the closing literal run, its count at least 9.
fn outputLast(o: *Out, literals: []const u8) error{Expanded}!void {
    const lrl: u32 = @intCast(literals.len);
    const lrl_in_control: u32 = @max(@min(lrl, lrl_escape), 9);
    try o.put(@intCast(lrl_in_control));
    if (lrl_in_control == lrl_escape) try o.putExcess(lrl - lrl_escape);
    try o.putSlice(literals);
}

fn read32(raw: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, raw[at..][0..4], .little);
}

fn read64(raw: []const u8, at: usize) u64 {
    return std.mem.readInt(u64, raw[at..][0..8], .little);
}

/// `rr_lzb_simple_encode_veryfast`: encodes `raw` into `comp`, which must
/// be as long as `raw`, with a hash table of `table.len` (a power of two,
/// 2^12 to 2^24) entries. Returns the encoded length, or stores `raw` as
/// is and returns its length where encoding does not make it shorter.
pub fn encodeVeryFast(table: []u16, raw: []const u8, comp: []u8) usize {
    std.debug.assert(comp.len >= raw.len and std.math.isPowerOfTwo(table.len));
    @memset(table, 0);
    if (encodeVeryFastSub(table, raw, comp)) |len| {
        if (len < raw.len) return len;
    } else |_| {}
    @memcpy(comp[0..raw.len], raw);
    return raw.len;
}

/// `rr_lzb_simple_encode_veryfast_sub`; `error.Expanded` where the
/// reference returns `rawLen + 1`.
fn encodeVeryFastSub(table: []u16, raw: []const u8, comp: []u8) error{Expanded}!usize {
    if (raw.len <= end_no_match_zone + mml) return error.Expanded;
    var o: Out = .{ .buf = comp[0..raw.len] };
    // `compExpandedPtr`
    const expanded_at = raw.len - 8;
    const match_end = raw.len - end_no_match_zone;
    const end_safe = match_end - mml;
    const mask: u32 = @intCast(table.len - 1);
    var literals_start: usize = 0;
    // the first byte is always a literal
    var rp: usize = 1;

    outer: while (true) {
        var rp32 = read32(raw, rp);
        var h = hashOf(rp32, mask);
        var match_off: usize = 0;
        found: {
            // first with a step of 1, half the usual count
            var step1: usize = 1 << (multistep_literals_shift - 1);
            while (step1 > 0) : (step1 -= 1) {
                match_off = probe(table, h, rp);
                if (match_off != 0 and rp32 == read32(raw, rp - match_off)) break :found;
                rp += 1;
                if (rp >= end_safe) break :outer;
                rp32 = read32(raw, rp);
                h = hashOf(rp32, mask);
            }
            // then with a step that grows as matches fail
            var failed: usize = 2 << multistep_literals_shift;
            while (true) {
                match_off = probe(table, h, rp);
                if (match_off != 0 and rp32 == read32(raw, rp - match_off)) break :found;
                const step = failed >> multistep_literals_shift;
                failed += 1;
                rp += step;
                if (rp >= end_safe) break :outer;
                rp32 = read32(raw, rp);
                h = hashOf(rp32, mask);
            }
        }

        // catch expansion while writing
        if (o.pos + (rp - literals_start) >= expanded_at) return error.Expanded;

        const match_start = rp;
        rp += 4;
        while (rp < end_safe) {
            const diff = read64(raw, rp) ^ read64(raw, rp - match_off);
            if (diff == 0) {
                rp += 8;
                continue;
            }
            rp += @ctz(diff) / 8;
            break;
        }
        rp = @min(rp, match_end);
        try output(&o, raw[literals_start..match_start], @intCast(rp - match_start), @intCast(match_off));
        literals_start = rp;
        if (rp >= end_safe) break;
    }

    const last = raw[literals_start..];
    if (last.len > 0) {
        if (o.pos + last.len >= expanded_at) return error.Expanded;
        try outputLast(&o, last);
    }
    return o.pos;
}

/// The very fast encoder's `FAST_HASH_FUNC`.
fn hashOf(dword: u32, mask: u32) u32 {
    return ((dword *% 2654435761) >> 16) & mask;
}

/// Swaps `rp`'s position into the table and returns the 16-bit distance
/// to the position that was there (0 where it was `rp` itself).
fn probe(table: []u16, h: u32, rp: usize) usize {
    const prev = table[h];
    table[h] = @truncate(rp);
    const off: u16 = @truncate(rp -% prev);
    std.debug.assert(off <= max_offset and off <= rp);
    return off;
}
