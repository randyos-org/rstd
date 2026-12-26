const std = @import("std");
const h = @import("../handshake.zig");

const testing = std.testing;
const nonces = [2][h.nonce_size]u8{ @splat(3), @splat(4) };
const secret: h.Secret = .{ .bytes = "sixteen letters.".* };
const other: h.Secret = .{ .bytes = "sixteen letters!".* };

fn helloOf(state: h.State) [h.hello_size]u8 {
    return h.makeHello(.{ .about = .init("0.1.0"), .state = state, .system = .windows, .machine = .x64 }, &nonces[0]);
}

test "demon link: a secret is typed as it is shown" {
    var buf: [h.Secret.text_size]u8 = undefined;
    for ([_][16]u8{ @splat(0), @splat(0xff), secret.bytes }) |bytes| {
        const s: h.Secret = .{ .bytes = bytes };
        const text = s.text(&buf);
        try testing.expectEqual(buf.len, text.len);
        const back = h.Secret.parse(text) orelse return error.NotParsed;
        try testing.expectEqualSlices(u8, &bytes, &back.bytes);
        var low: [h.Secret.text_size]u8 = undefined;
        const lower = h.Secret.parse(std.ascii.lowerString(&low, text)) orelse return error.NotParsed;
        try testing.expectEqualSlices(u8, &bytes, &lower.bytes);
    }
    const zeros: [26]u8 = @splat('0');
    const o: [26]u8 = @splat('o');
    try testing.expect(h.Secret.parse(&zeros) != null);
    try testing.expect(h.Secret.parse(&o) != null);
    for ([_][]const u8{ "", zeros[1..], zeros ++ "0", zeros[1..] ++ "1", zeros[1..] ++ "!" }) |t| try testing.expect(h.Secret.parse(t) == null);
}

test "demon link: who knows the secret is let in, and nobody else" {
    const hello = helloOf(.ready);
    const said = h.readHello(&hello) orelse return error.NoHello;
    try testing.expectEqualStrings("0.1.0", said.about.versionText());
    try testing.expectEqual(h.protocol, said.about.protocol);

    const proof = h.makeProof(&secret, .init("0.2.0"), &hello, &nonces[1]);
    const judged = h.judge(&secret, &hello, &proof);
    try testing.expectEqual(.welcome, judged.verdict);
    try testing.expectEqualStrings("0.2.0", judged.about.versionText());
    try testing.expectEqual(.wrong_secret, h.judge(&other, &hello, &proof).verdict);
    // the secret is in neither
    try testing.expect(std.mem.find(u8, &proof, &secret.bytes) == null);

    // a proof is of its hello alone, and of all that it says
    var again = hello;
    again[20] ^= 1;
    try testing.expectEqual(.wrong_secret, h.judge(&secret, &again, &proof).verdict);
    for ([_]usize{ 12, 16, 47, 48, 79, 80, 111 }) |at| {
        var bad = proof;
        bad[at] ^= 1;
        try testing.expectEqual(.wrong_secret, h.judge(&secret, &hello, &bad).verdict);
    }
    try testing.expectEqual(.wrong_secret, h.judge(&secret, &hello, &h.makeProof(null, .init(""), &hello, &nonces[1])).verdict);

    const welcome = h.makeWelcome(.welcome, &secret, &hello, &proof);
    try testing.expectEqual(.welcome, h.readWelcome(&secret, &hello, &proof, &welcome));
    // one who says so without the secret, or sends the debugger's code back
    try testing.expectEqual(.stranger, h.readWelcome(&secret, &hello, &proof, &h.makeWelcome(.welcome, &other, &hello, &proof)));
    var echo = welcome;
    echo[4..].* = proof[80..].*;
    try testing.expectEqual(.stranger, h.readWelcome(&secret, &hello, &proof, &echo));
    try testing.expectEqual(.wrong_secret, h.readWelcome(&secret, &hello, &proof, &h.makeWelcome(.wrong_secret, &secret, &hello, &proof)));
}

test "demon link: another version is told as one, and a stranger as none" {
    var hello = helloOf(.busy);
    try testing.expectEqual(.busy, (h.readHello(&hello) orelse return error.NoHello).state);
    std.mem.writeInt(u32, hello[8..12], h.protocol + 1, .little);
    // what only this version has is not looked at
    @memset(hello[12..16], 0xff);
    const said = h.readHello(&hello) orelse return error.NoHello;
    try testing.expectEqual(h.protocol + 1, said.about.protocol);
    try testing.expectEqualStrings("0.1.0", said.about.versionText());

    const proof = h.makeProof(null, .{ .protocol = 7, .version_text = "9.9\x1b[31m".* ++ @as([24]u8, @splat(0)) }, &hello, &nonces[1]);
    const judged = h.judge(&secret, &hello, &proof);
    try testing.expectEqual(.other_protocol, judged.verdict);
    try testing.expectEqual(7, judged.about.protocol);
    // no control characters reach a console
    try testing.expectEqualStrings("9.9", judged.about.versionText());

    hello[0] ^= 1;
    try testing.expect(h.readHello(&hello) == null);
    const web: [h.proof_size]u8 = "GET / HTTP/1.1\r\n".* ++ @as([h.proof_size - 16]u8, @splat(' '));
    try testing.expectEqual(.stranger, h.judge(&secret, &hello, &web).verdict);
}
