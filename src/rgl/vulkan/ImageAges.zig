//! What each image of a swap chain shows, so that a frame copies into the
//! image it draws on only what changed since that image last took one
//! (#506): an image presented two frames ago takes the union of the two
//! frames' changes. The changes of the last `kept` frames are kept; an
//! older image, or one that shows nothing yet, takes the whole canvas.
//! Plain data, without the device.

const rstd = @import("rstd");
const PixelBox = rstd.rgl.rect.PixelBox;

const ImageAges = @This();

pub const kept = 8;
/// More images than this always take the whole canvas.
pub const max_images = 16;

/// Frames so far; frame `n` changed within `changes[n % kept]`.
frame: u64 = 0,
changes: [kept]?PixelBox = @splat(null),
/// By image, the frame it last took; 0 for none.
took: [max_images]u64 = @splat(0),

/// A new frame, which changed within `changed` (null for nothing).
pub fn next(a: *ImageAges, changed: ?PixelBox) void {
    a.frame += 1;
    a.changes[slot(a.frame)] = changed;
}

/// Whether image `i` shows any frame.
pub fn shows(a: *const ImageAges, i: usize) bool {
    return i < max_images and a.took[i] != 0;
}

/// What image `i` takes from the canvas to show this frame: `whole` when it
/// shows none of the last `kept`, else the union of the changes since the
/// frame it shows; null when it shows this one.
pub fn behind(a: *const ImageAges, i: usize, whole: PixelBox) ?PixelBox {
    if (!a.shows(i) or a.frame - a.took[i] >= kept) return whole;
    var out: ?PixelBox = null;
    var n = a.took[i] + 1;
    while (n <= a.frame) : (n += 1) if (a.changes[slot(n)]) |c| {
        out = if (out) |o| o.unite(c) else c;
    };
    return out;
}

/// Where frame `n` keeps its changes.
fn slot(n: u64) usize {
    return @intCast(n % kept);
}

/// Image `i` now shows this frame.
pub fn take(a: *ImageAges, i: usize) void {
    if (i < max_images) a.took[i] = a.frame;
}

/// No image shows a frame (a new swap chain, or one to show again whole).
pub fn forget(a: *ImageAges) void {
    a.took = @splat(0);
}
