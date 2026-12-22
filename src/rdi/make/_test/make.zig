//! Tests of the RDI maker: the baking helpers on their own, and made-up
//! input baked, read back with the reader, packed and converted back.

test {
    _ = @import("parts.zig");
    _ = @import("bake.zig");
    _ = @import("compress.zig");
}
