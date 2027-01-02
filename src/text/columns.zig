//! Columns of a text as a fixed-width font shows it: a character is one
//! column, a character of several code points one for each, and a tab goes to
//! the next stop of `tab_width` columns from where the count starts.

const rstd = @import("rstd");
const clusters = rstd.text.clusters;
const Buffer = rstd.text.Buffer;
const Range = rstd.text.Range;

/// The column after the character that begins with `byte`, at `col`.
pub fn next(byte: u8, col: u64, tab_width: u64) u64 {
    if (byte == '\t' and tab_width != 0) return (col / tab_width + 1) * tab_width;
    return col + 1;
}

/// The columns of `buf`'s characters from `from` to `to`, counted from 0
/// at `from`.
pub fn between(buf: *const Buffer, from: u64, to: u64, tab_width: u64) u64 {
    var col: u64 = 0;
    var o = from;
    while (o < to) : (o = buf.nextChar(o)) col = next(buf.byteAt(o), col, tab_width);
    return col;
}

/// The column of `offset` on its line.
pub fn of(buf: *const Buffer, offset: u64, tab_width: u64) u64 {
    const line = buf.lineRange(buf.lineOf(offset));
    return between(buf, line.min, @min(offset, line.max), tab_width);
}

/// The offset in `r` nearest column `col`, counted from 0 at `r.min`, or
/// `r.max` when the columns end before it; never within a character of
/// several code points.
pub fn offsetIn(buf: *const Buffer, r: Range, col: u64, tab_width: u64) u64 {
    var c: u64 = 0;
    var o = r.min;
    while (o < r.max) {
        const end = @min(clusters.endOf(buf, o), r.max);
        const start = o;
        var n = c;
        while (o < end) : (o = buf.nextChar(o)) n = next(buf.byteAt(o), n, tab_width);
        if (n > col) return if (n - col <= col - c) end else start;
        o = end;
        c = n;
    }
    return r.max;
}

/// The offset on line `row` nearest column `col`, or the line's end.
pub fn offsetOn(buf: *const Buffer, row: u64, col: u64, tab_width: u64) u64 {
    return offsetIn(buf, buf.lineRange(row), col, tab_width);
}
