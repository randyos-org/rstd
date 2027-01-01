//! `ImageAges`: what each image of a swap chain takes from the canvas (#506).

const ImageAges = @import("../ImageAges.zig");
const PixelBox = @import("../../rect.zig").PixelBox;
const zigstd = @import("../../../zigstd.zig");

const whole: PixelBox = .{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 80 };

fn box(x0: u32, y0: u32, x1: u32, y1: u32) PixelBox {
    return .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 };
}

test "ImageAges: an image takes what changed since it last took a frame" {
    var a: ImageAges = .{};
    // three images in turn; each takes the whole canvas first
    for (0..3) |i| {
        a.next(box(0, 0, 1, 1));
        try zigstd.testExpectEqual(@as(?PixelBox, whole), a.behind(i, whole));
        a.take(i);
    }
    // image 0 last took frame 1: frames 2, 3 and 4 changed since
    a.next(box(10, 10, 20, 20));
    try zigstd.testExpectEqual(@as(?PixelBox, box(0, 0, 20, 20)), a.behind(0, whole));
    a.take(0);
    try zigstd.testExpectEqual(@as(?PixelBox, null), a.behind(0, whole));
    // a frame with no change: image 1 takes only frames 3 and 4's
    a.next(null);
    try zigstd.testExpectEqual(@as(?PixelBox, box(0, 0, 20, 20)), a.behind(1, whole));
    a.take(1);
    // image 0 needs nothing more
    a.next(null);
    try zigstd.testExpectEqual(@as(?PixelBox, null), a.behind(0, whole));
}

test "ImageAges: too old, forgotten or past the last image, the whole canvas" {
    var a: ImageAges = .{};
    a.next(whole);
    a.take(0);
    for (0..ImageAges.kept - 1) |_| a.next(box(1, 1, 2, 2));
    try zigstd.testExpectEqual(@as(?PixelBox, box(1, 1, 2, 2)), a.behind(0, whole));
    a.next(box(1, 1, 2, 2));
    try zigstd.testExpectEqual(@as(?PixelBox, whole), a.behind(0, whole));
    a.take(0);
    a.forget();
    try zigstd.testExpectTrue(!a.shows(0));
    try zigstd.testExpectEqual(@as(?PixelBox, whole), a.behind(0, whole));
    a.take(ImageAges.max_images);
    try zigstd.testExpectEqual(@as(?PixelBox, whole), a.behind(ImageAges.max_images, whole));
}
