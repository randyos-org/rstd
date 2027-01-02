//! Tests: configuration options and modes read from the specification's
//! examples (agentclientprotocol.com, "Session Config Options", "Session
//! Modes"; schema 1.39.1), set, and kept by a session.

const std = @import("std");
const rstd = @import("rstd");
const Client = rstd.acp.Client;
const Session = rstd.acp.Session;
const options = rstd.acp.options;

const testing = std.testing;

const list =
    \\[{"id":"mode","name":"Session Mode","description":"Controls how the agent requests permission","category":"mode","type":"select","currentValue":"ask",
    \\  "options":[{"value":"ask","name":"Ask","description":"Request permission before making any changes"},{"value":"code","name":"Code"}]},
    \\ {"id":"model","name":"Model","category":"model","type":"select","currentValue":"model-9",
    \\  "options":[{"group":"recommended","name":"Recommended","options":[{"value":"model-1","name":"Model 1"}]}]},
    \\ {"id":"later","name":"Later","type":"slider","currentValue":3},
    \\ {"id":"brave_mode","name":"Brave Mode","type":"boolean","category":"_custom","currentValue":true}]
;
const modes =
    \\{"currentModeId":"ask","availableModes":[{"id":"ask","name":"Ask","description":"d"},{"id":"architect","name":"Architect"},{"id":"code","name":"Code"}]}
;

test "acp options: read, a type not known left out, set and kept" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();
    var s: Session = .init(gpa);
    defer s.deinit();

    const start = try c.initialize(arena, .{ .name = "r", .title = "R", .version = "1" }, .{ .boolean_options = true });
    try testing.expect(std.mem.find(u8, start, "\"session\":{\"configOptions\":{\"boolean\":{}}}") != null);
    _ = try c.newSession(arena, "C:\\p", &.{});
    const made = (try c.handle(arena, try arena.print("{{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{{\"sessionId\":\"s1\",\"modes\":{s},\"configOptions\":{s}}}}}", .{ modes, list }))).session;
    try testing.expectEqualStrings("s1", made.id);
    // the options take the place of the modes
    try s.setState(made.state);
    try testing.expect(!s.modes);
    try testing.expectEqual(@as(usize, 3), s.options.len);
    try testing.expectEqualStrings("Ask", s.options[0].valueName());
    try testing.expectEqual(options.Category.mode, s.options[0].category);
    try testing.expectEqualStrings("Recommended", s.options[1].value.select.choices[0].group);
    // a value that is no choice is shown as it is
    try testing.expectEqualStrings("model-9", s.options[1].valueName());
    try testing.expectEqualStrings("on", s.options[2].valueName());
    try testing.expectEqual(options.Category.other, s.options[2].category);
    try s.setMode("code");
    try testing.expectEqualStrings("Ask", s.options[0].valueName());

    const pick = try c.setOption(arena, "s1", "mode", .{ .select = "code" });
    try testing.expect(std.mem.endsWith(u8, pick, "\"method\":\"session/set_config_option\",\"params\":{\"sessionId\":\"s1\",\"configId\":\"mode\",\"value\":\"code\"}}"));
    const set = (try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"configOptions\":[{\"id\":\"mode\",\"name\":\"Session Mode\",\"type\":\"select\",\"currentValue\":\"code\",\"options\":[]}]}}")).options;
    try testing.expectEqualStrings("s1", set.session);
    try s.setOptions(set.options);
    try testing.expectEqual(@as(usize, 1), s.options.len);
    try testing.expectEqualStrings("code", s.options[0].value.select.current);
    const flip = try c.setOption(arena, "s1", "brave_mode", .{ .boolean = false });
    try testing.expect(std.mem.endsWith(u8, flip, "\"configId\":\"brave_mode\",\"type\":\"boolean\",\"value\":false}}"));

    const u = try c.handle(arena, try arena.print("{{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{{\"sessionId\":\"s1\",\"update\":{{\"sessionUpdate\":\"config_option_update\",\"configOptions\":{s}}}}}}}", .{list}));
    try s.apply(u.update.update);
    try testing.expectEqual(@as(usize, 3), s.options.len);
}

test "acp options: an agent's modes as an option, set and changed by it" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c: Client = .init(gpa);
    defer c.deinit();
    var s: Session = .init(gpa);
    defer s.deinit();

    _ = try c.newSession(arena, "C:\\p", &.{});
    const made = (try c.handle(arena, try arena.print("{{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{{\"sessionId\":\"s1\",\"modes\":{s}}}}}", .{modes}))).session;
    try s.setState(made.state);
    try testing.expect(s.modes);
    try testing.expectEqualStrings("Ask", s.options[0].valueName());
    try testing.expectEqual(@as(usize, 3), s.options[0].value.select.choices.len);

    const body = try c.setMode(arena, "s1", "code");
    try testing.expect(std.mem.endsWith(u8, body, "\"method\":\"session/set_mode\",\"params\":{\"sessionId\":\"s1\",\"modeId\":\"code\"}}"));
    const set = (try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}")).mode;
    try s.setMode(set.mode);
    try testing.expectEqualStrings("Code", s.options[0].valueName());
    const u = try c.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":{\"sessionUpdate\":\"current_mode_update\",\"currentModeId\":\"architect\"}}}");
    try s.apply(u.update.update);
    try testing.expectEqualStrings("Architect", s.options[0].valueName());
    // no options, no modes
    try s.setState(.{});
    try testing.expectEqual(@as(usize, 0), s.options.len);
}
