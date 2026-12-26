//! How the two ends of a link come to trust each other: the stub's hello,
//! the debugger's proof that it knows the secret, and the stub's welcome,
//! which proves the same. The secret is never sent: each proof is an
//! HMAC-SHA-256 with it over what both said, random bytes of both among
//! that. Each message has a fixed size, so nothing is allocated for them.

const std = @import("std");

const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;

/// Goes up with any change to the messages of the link.
pub const protocol: u32 = 1;

/// The first of what each end sends; these bytes and the number after them
/// stay as they are in every version.
const magic = "rstd-dmn".*;

pub const nonce_size = 32;
pub const version_size = 32;
pub const hello_size = 80;
pub const proof_size = 112;
pub const welcome_size = 36;

pub const System = enum(u8) { other, windows };
pub const Machine = enum(u8) { other, x64 };

/// What the stub makes at each start and shows its user, who gives it to
/// the debugger.
pub const Secret = struct {
    bytes: [16]u8,

    /// 26 letters and digits in groups of five, and one.
    pub const text_size = 31;

    /// Crockford's, without letters that look like digits.
    const alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"; // cspell:disable-line

    pub fn make(io: std.Io) std.Io.RandomSecureError!Secret {
        var s: Secret = undefined;
        try io.randomSecure(&s.bytes);
        return s;
    }

    pub fn text(s: *const Secret, buf: *[text_size]u8) []const u8 {
        // two zero bits after the 128
        const v = @as(u130, std.mem.readInt(u128, &s.bytes, .big)) << 2;
        var at: usize = 0;
        for (0..26) |i| {
            if (i != 0 and i % 5 == 0) {
                buf[at] = '-';
                at += 1;
            }
            buf[at] = alphabet[@as(u5, @truncate(v >> @intCast(125 - 5 * i)))];
            at += 1;
        }
        return buf[0..at];
    }

    /// The secret typed as `t`, in either case, with or without its dashes;
    /// null where it is none.
    pub fn parse(t: []const u8) ?Secret {
        var v: u130 = 0;
        var n: usize = 0;
        for (t) |raw| {
            const c = switch (std.ascii.toUpper(raw)) {
                '-', ' ', '\t', '\r', '\n' => continue,
                'O' => '0',
                'I', 'L' => '1',
                else => |x| x,
            };
            const digit = std.mem.findScalar(u8, alphabet, c) orelse return null;
            if (n == 26) return null;
            v = (v << 5) | digit;
            n += 1;
        }
        if (n != 26 or v & 3 != 0) return null;
        var s: Secret = undefined;
        std.mem.writeInt(u128, &s.bytes, @truncate(v >> 2), .big);
        return s;
    }
};

pub const State = enum(u8) {
    ready,
    /// Another debugger is connected; the connection is closed.
    busy,
};

/// What an end says of itself; `version` is a text for people.
pub const About = struct {
    protocol: u32 = protocol,
    version_text: [version_size]u8 = @splat(0),

    pub fn init(version: []const u8) About {
        var a: About = .{};
        const n = @min(version.len, version_size);
        @memcpy(a.version_text[0..n], version[0..n]);
        return a;
    }

    /// Its printable part, as it comes from the other end.
    pub fn versionText(a: *const About) []const u8 {
        for (a.version_text, 0..) |c, i| if (c < ' ' or c > '~') return a.version_text[0..i];
        return &a.version_text;
    }
};

pub const Hello = struct { about: About, state: State, system: System, machine: Machine };

pub fn makeHello(h: Hello, nonce: *const [nonce_size]u8) [hello_size]u8 {
    var out: [hello_size]u8 = undefined;
    out[0..8].* = magic;
    std.mem.writeInt(u32, out[8..12], h.about.protocol, .little);
    out[12..16].* = .{ @backingInt(h.state), @backingInt(h.system), @backingInt(h.machine), 0 };
    out[16..48].* = nonce.*;
    out[48..80].* = h.about.version_text;
    return out;
}

/// What a stub said first; null where it is none. Of one with another
/// protocol only `about` means something.
pub fn readHello(b: *const [hello_size]u8) ?Hello {
    if (!std.mem.eql(u8, b[0..8], &magic)) return null;
    const about: About = .{ .protocol = std.mem.readInt(u32, b[8..12], .little), .version_text = b[48..80].* };
    if (about.protocol != protocol) return .{ .about = about, .state = .ready, .system = .other, .machine = .other };
    return .{
        .about = about,
        .state = std.enums.fromInt(State, b[12]) orelse return null,
        .system = std.enums.fromInt(System, b[13]) orelse .other,
        .machine = std.enums.fromInt(Machine, b[14]) orelse .other,
    };
}

const debugger_role = "rstd demon link: debugger";
const stub_role = "rstd demon link: stub";

fn mac(secret: *const Secret, role: []const u8, hello: *const [hello_size]u8, proof: []const u8) [32]u8 {
    var h: Hmac = .init(&secret.bytes);
    h.update(role);
    h.update(hello);
    h.update(proof);
    return h.finalResult();
}

/// The part of a proof its code is over.
const said_size = proof_size - 32;

/// The debugger's answer to `hello`; without a secret it proves nothing and
/// only says who it is, as one of another version does.
pub fn makeProof(secret: ?*const Secret, about: About, hello: *const [hello_size]u8, nonce: *const [nonce_size]u8) [proof_size]u8 {
    var out: [proof_size]u8 = @splat(0);
    out[0..8].* = magic;
    std.mem.writeInt(u32, out[8..12], about.protocol, .little);
    out[16..48].* = nonce.*;
    out[48..80].* = about.version_text;
    if (secret) |s| out[said_size..].* = mac(s, debugger_role, hello, out[0..said_size]);
    return out;
}

pub const Verdict = enum(u8) {
    welcome,
    wrong_secret,
    other_protocol,
    /// It did not begin as a debugger of this kind does; nothing is said to
    /// it.
    stranger,
};

pub const Judged = struct { verdict: Verdict, about: About = .{ .protocol = 0 } };

/// What a stub thinks of the answer to its `hello`.
pub fn judge(secret: *const Secret, hello: *const [hello_size]u8, proof: *const [proof_size]u8) Judged {
    if (!std.mem.eql(u8, proof[0..8], &magic)) return .{ .verdict = .stranger };
    const about: About = .{ .protocol = std.mem.readInt(u32, proof[8..12], .little), .version_text = proof[48..80].* };
    if (about.protocol != protocol) return .{ .verdict = .other_protocol, .about = about };
    const want = mac(secret, debugger_role, hello, proof[0..said_size]);
    const right = std.crypto.timing_safe.eql([32]u8, want, proof[said_size..].*);
    return .{ .verdict = if (right) .welcome else .wrong_secret, .about = about };
}

pub fn makeWelcome(verdict: Verdict, secret: *const Secret, hello: *const [hello_size]u8, proof: *const [proof_size]u8) [welcome_size]u8 {
    var out: [welcome_size]u8 = @splat(0);
    out[0] = @backingInt(verdict);
    if (verdict == .welcome) out[4..].* = mac(secret, stub_role, hello, proof);
    return out;
}

/// What the stub thought; `.stranger` where it does not prove that it knows
/// the secret itself.
pub fn readWelcome(secret: *const Secret, hello: *const [hello_size]u8, proof: *const [proof_size]u8, b: *const [welcome_size]u8) Verdict {
    const verdict = std.enums.fromInt(Verdict, b[0]) orelse return .stranger;
    if (verdict != .welcome) return verdict;
    const want = mac(secret, stub_role, hello, proof);
    return if (std.crypto.timing_safe.eql([32]u8, want, b[4..].*)) .welcome else .stranger;
}
