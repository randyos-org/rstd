//! Draws a finished bucket on an rgl surface.
//!
//! After `dr_submit_bucket` (`src/draw/draw.c`) and the UI pass of
//! `r_window_submit` (`src/render/d3d11/render_d3d11.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const Bucket = @import("Bucket.zig");
const Surface = @import("../Surface.zig");
const render = @import("../render.zig");

/// Each UI pass's groups in order, each group's instances in order.
pub fn submit(surface: *Surface, bucket: *const Bucket) !void {
    for (bucket.passes.items.items) |pass| switch (pass) {
        .ui => |ui| for (ui.rects.items) |group| {
            for (group.batches.batches.items) |b| try render.drawRects(surface, group.params, b.items());
        },
        // no blur yet, and three draws no viewport, clip or lines
        .blur, .geo3d => {},
    };
}
