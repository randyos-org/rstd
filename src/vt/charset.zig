//! Character sets a program may choose for G0 and G1 (`ESC ( F`,
//! `ESC ) F`) and shift between (SI, SO): ASCII, and DEC's Special
//! Graphics, whose letters draw lines (`ESC ( 0`), as xterm maps them to
//! Unicode (its `charsets.c`, and the VT100 User Guide's table 3-9).

pub const Charset = enum { ascii, dec_special };

/// The set a designation's final byte names; null for one not kept.
pub fn ofFinal(final: u8) ?Charset {
    return switch (final) {
        '0' => .dec_special,
        'B', 'A', '1', '2' => .ascii,
        else => null,
    };
}

/// DEC Special Graphics for 0x5f to 0x7e.
const special = [_]u21{
    0x00a0, // _ blank
    0x25c6, 0x2592, 0x2409, 0x240c, 0x240d, 0x240a, 0x00b0, 0x00b1, // ` a b c d e f g
    0x2424, 0x240b, 0x2518, 0x2510, 0x250c, 0x2514, 0x253c, 0x23ba, // h i j k l m n o
    0x23bb, 0x2500, 0x23bc, 0x23bd, 0x251c, 0x2524, 0x2534, 0x252c, // p q r s t u v w
    0x2502, 0x2264, 0x2265, 0x03c0, 0x2260, 0x00a3, 0x00b7, // x y z { | } ~
};

/// `c` as `set` draws it.
pub fn map(set: Charset, c: u21) u21 {
    return switch (set) {
        .ascii => c,
        .dec_special => if (c >= 0x5f and c <= 0x7e) special[c - 0x5f] else c,
    };
}
