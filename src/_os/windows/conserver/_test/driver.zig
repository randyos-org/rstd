const std = @import("std");
const Driver = @import("../Driver.zig");
const messages = @import("../messages.zig");

test "conserver driver: a console no program joins ends with its reference" {
    var driver = try Driver.open();
    defer driver.close();
    driver.release();
    var message: messages.Message = undefined;
    try std.testing.expectError(error.Ended, driver.next(null, &message));
}

fn stopSoon(driver: *const Driver) void {
    std.testing.io.sleep(.fromMilliseconds(50), .awake) catch {};
    driver.stop();
}

test "conserver driver: stop ends a wait" {
    var driver = try Driver.open();
    defer driver.close();
    const thread = try std.Thread.spawn(.{}, stopSoon, .{&driver});
    defer thread.join();
    var message: messages.Message = undefined;
    try std.testing.expectError(error.Stopped, driver.next(null, &message));
    try std.testing.expectError(error.Stopped, driver.next(null, &message));
}
