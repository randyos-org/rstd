//! Draws a finished bucket on an rgl surface.
//!
//! After `dr_submit_bucket` (`src/draw/draw.c`) and the UI and blur passes
//! of `r_window_submit` (`src/render/d3d11/render_d3d11.c`), commit
//! d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");
const rstd = @import("rstd");
const Bucket = rstd.rgl.drawlist.Bucket;
const Surface = rstd.rgl.Surface;
const render = rstd.rgl.render;

/// Each pass in order: a UI pass's groups, each group's instances in
/// order, and a blur pass's blur of what is drawn before it, its scratch
/// from `gpa`.
pub fn submit(gpa: std.mem.Allocator, surface: *Surface, bucket: *const Bucket) !void {
    for (bucket.passes.items.items) |pass| switch (pass) {
        .ui => |ui| for (ui.rects.items) |group| {
            for (group.batches.batches.items) |b| try render.drawRects(surface, group.params, b.items());
        },
        .blur => |b| try render.blur(gpa, surface, b.rect, b.clip, b.blur_size, b.corner_radii),
        // three draws no viewport, clip or lines
        .geo3d => {},
    };
}
