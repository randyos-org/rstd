//! A console program for the debug-format tests: rstd's build compiles it for
//! x86_64-windows and never runs it. `mark:` comments name lines the tests find.

const Point = struct {
    x: i32,
    y: i32,
    weight: f64,
};

pub var counter: u32 = 7;
threadlocal var tls_value: u32 = 3;

noinline fn add(a: u32, b: u32) u32 {
    const sum = a + b; // mark: add_sum
    return sum;
}

noinline fn sliceLen(s: []const u8, opt: ?u32, p: *const Point) usize {
    const extra: usize = opt orelse 0; // mark: slice_len_body
    return s.len + extra + @as(usize, @intCast(p.x));
}

pub fn main() void {
    const p: Point = .{ .x = 1, .y = 2, .weight = 0.5 }; // mark: main_point
    const s: []const u8 = "hi";
    var opt: ?u32 = null;
    opt = add(@intCast(s.len), counter); // mark: main_add
    tls_value += @intCast(sliceLen(s, opt, &p));
    counter = opt orelse 0; // mark: main_counter
}
