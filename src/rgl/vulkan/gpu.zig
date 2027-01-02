//! Vulkan glue for the batches `VkSurface` (__root__.zig) accumulates:
//! pipelines and command-buffer recording. Analyzed only when imported, since
//! `@import("vulkan")` exists only with `-Dvulkan=true`
//! (src/buildutils/vulkan.zig). The caller owns the instance, devices,
//! swapchain, render pass, command pool and sync objects.
//!
//! CAVEAT: `@import("vulkan")` is rstd's own generated vk-zig module. When
//! rgui fetches rstd as a dependency, its vk-zig types are nominally different
//! from rgui's, so handles can't cross. Fix by building rstd in rgui's graph
//! (as wireRglShaders does for SPIR-V) or by moving this file into rgui.

const vk = @import("vulkan");

const rstd = @import("rstd");
const rglvk = rstd.rgl.vulkan;
const RectInstance = rglvk.RectInstance;
const GlyphInstance = rglvk.GlyphInstance;
const ImageInstance = rglvk.ImageInstance;
const Batch = rglvk.Batch;

const shaders = rstd.rgl.shaders;

/// A sampled texture and its upload, sampler and descriptor set.
pub const Texture = @import("Texture.zig");
/// A surface's built-in draws: atlas, image textures, rects, glyphs, images (#409).
pub const SurfaceDraws = @import("SurfaceDraws.zig");
/// A surface's `drawTriangles` (#1109).
pub const Triangles = @import("Triangles.zig");
/// An offscreen color target the rect pipeline draws on (N258).
pub const Canvas = @import("Canvas.zig");
/// `rgl.rect` instances on the GPU (N258).
pub const Rects = @import("Rects.zig");
/// The textures of the groups `Rects` draws (N344).
pub const Textures = @import("Textures.zig");
/// `VkSurface`'s blurs on the device (N345).
pub const Blur = @import("Blur.zig");
/// The loader, an instance, a device and its queue (N343).
pub const Device = @import("Device.zig");
/// Frames drawn with no window, read back (N349).
pub const Offscreen = @import("Offscreen.zig");
/// A window's frames on its swap chain (N347).
pub const Presenter = @import("Presenter.zig");
/// A `VkSurface`'s ops in order on a canvas (N258).
pub const Renderer = @import("Renderer.zig");

/// The push constant every pipeline reads (shaders/layout.zig). The caller
/// fills `screen_size` from the swapchain extent each frame.
pub const Globals = shaders.layout.Globals([2]f32);

pub const Pipeline = struct {
    handle: vk.Pipeline,
    layout: vk.PipelineLayout,
    descriptor_set_layout: vk.DescriptorSetLayout = .null,

    pub fn deinit(self: Pipeline, dev: vk.DeviceProxy) void {
        dev.destroyPipeline(self.handle, null);
        dev.destroyPipelineLayout(self.layout, null);
        if (self.descriptor_set_layout != .null) dev.destroyDescriptorSetLayout(self.descriptor_set_layout, null);
    }
};

fn vertexAttr(location: u32, format: vk.Format, offset: u32) vk.VertexInputAttributeDescription {
    return .{ .binding = 0, .location = location, .format = format, .offset = offset };
}

pub const rect_attrs = [_]vk.VertexInputAttributeDescription{
    vertexAttr(0, .r32g32_sfloat, @offsetOf(RectInstance, "rect_pos")),
    vertexAttr(1, .r32g32_sfloat, @offsetOf(RectInstance, "rect_size")),
    vertexAttr(2, .r32_sfloat, @offsetOf(RectInstance, "rotation")),
    vertexAttr(3, .r32_sfloat, @offsetOf(RectInstance, "corner_radius")),
    vertexAttr(4, .r32_sfloat, @offsetOf(RectInstance, "border_width")),
    vertexAttr(5, .r32g32b32a32_sfloat, @offsetOf(RectInstance, "fill_color")),
    vertexAttr(6, .r32g32b32a32_sfloat, @offsetOf(RectInstance, "border_color")),
    vertexAttr(7, .r32_uint, @offsetOf(RectInstance, "shape_kind")),
};

pub const glyph_attrs = [_]vk.VertexInputAttributeDescription{
    vertexAttr(0, .r32g32_sfloat, @offsetOf(GlyphInstance, "glyph_pos")),
    vertexAttr(1, .r32g32_sfloat, @offsetOf(GlyphInstance, "glyph_size")),
    vertexAttr(2, .r32g32_sfloat, @offsetOf(GlyphInstance, "atlas_pos")),
    vertexAttr(3, .r32g32b32a32_sfloat, @offsetOf(GlyphInstance, "color")),
};

pub const image_attrs = [_]vk.VertexInputAttributeDescription{
    vertexAttr(0, .r32g32_sfloat, @offsetOf(ImageInstance, "rect_pos")),
    vertexAttr(1, .r32g32_sfloat, @offsetOf(ImageInstance, "rect_size")),
    vertexAttr(2, .r32g32b32a32_sfloat, @offsetOf(ImageInstance, "color")),
};

/// Premultiplied-alpha "over" blend, shared by all three pipelines; see
/// shaders/shapes.zig's header for why they output premultiplied alpha.
const premultiplied_blend: vk.PipelineColorBlendAttachmentState = .{
    .blend_enable = .true,
    .src_color_blend_factor = .one,
    .dst_color_blend_factor = .one_minus_src_alpha,
    .color_blend_op = .add,
    .src_alpha_blend_factor = .one,
    .dst_alpha_blend_factor = .one_minus_src_alpha,
    .alpha_blend_op = .add,
    .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
};

/// Builds one instanced-quad pipeline (triangle-strip, 4 vertices, no
/// vertex buffer of its own; `quadCorner` derives the corner from
/// `spirv.vertex_index`). `stride`/`attrs` describe the per-instance data
/// bound at binding 0 (`input_rate = .instance`); `needs_sampler` adds a
/// single combined-image-sampler descriptor set (glyph/image; rect needs
/// none). Caller owns `render_pass` and destroys the returned `Pipeline`
/// via `.deinit()` before destroying the device.
/// `createPipelineWith`'s choices beyond the shaders and their inputs.
pub const PipelineOptions = struct {
    /// Premultiplied-alpha "over" by default; `.straight` blends a straight
    /// color by its alpha (shaders/rect.zig); `.none` stores a fragment's
    /// output as is (the shader probes' float results).
    blend: Blend = .premultiplied,
    /// The push constant's size, for both stages.
    push_size: u32 = @sizeOf(Globals),
    /// Instanced quads by default; `Triangles` reads a vertex list.
    input_rate: vk.VertexInputRate = .instance,
    topology: vk.PrimitiveTopology = .triangle_strip,
    cull: vk.CullModeFlags = .{},
    front_face: vk.FrontFace = .clockwise,
    /// The depth test and write, for a render pass with a depth attachment.
    depth: ?Depth = null,

    pub const Depth = struct { compare: vk.CompareOp, write: bool };
    pub const Blend = enum { none, premultiplied, straight };
};

/// `createPipelineWith` with every option at its default.
pub fn createPipeline(
    dev: vk.DeviceProxy,
    render_pass: vk.RenderPass,
    vert_spv: []const u8,
    frag_spv: []const u8,
    attrs: []const vk.VertexInputAttributeDescription,
    stride: u32,
    needs_sampler: bool,
) !Pipeline {
    return createPipelineWith(dev, render_pass, vert_spv, frag_spv, attrs, stride, needs_sampler, .{});
}

pub fn createPipelineWith(
    dev: vk.DeviceProxy,
    render_pass: vk.RenderPass,
    vert_spv: []const u8,
    frag_spv: []const u8,
    attrs: []const vk.VertexInputAttributeDescription,
    stride: u32,
    needs_sampler: bool,
    options: PipelineOptions,
) !Pipeline {
    var descriptor_set_layout: vk.DescriptorSetLayout = .null;
    if (needs_sampler) {
        const binding: [1]vk.DescriptorSetLayoutBinding = .{.{
            .binding = 0,
            .descriptor_type = .combined_image_sampler,
            .descriptor_count = 1,
            .stage_flags = .{ .fragment = true },
        }};
        descriptor_set_layout = try dev.createDescriptorSetLayout(&.{
            .binding_count = binding.len,
            .p_bindings = &binding,
        }, null);
    }
    errdefer if (descriptor_set_layout != .null) dev.destroyDescriptorSetLayout(descriptor_set_layout, null);

    const push_constant_range: [1]vk.PushConstantRange = .{.{
        .stage_flags = .{ .vertex = true, .fragment = true },
        .offset = 0,
        .size = options.push_size,
    }};

    const layout = try dev.createPipelineLayout(&.{
        .set_layout_count = if (needs_sampler) 1 else 0,
        .p_set_layouts = if (needs_sampler) (&descriptor_set_layout)[0..1] else null,
        .push_constant_range_count = push_constant_range.len,
        .p_push_constant_ranges = &push_constant_range,
    }, null);
    errdefer dev.destroyPipelineLayout(layout, null);

    const vert = try dev.createShaderModule(&.{ .code_size = vert_spv.len, .p_code = @ptrCast(@alignCast(vert_spv.ptr)) }, null);
    defer dev.destroyShaderModule(vert, null);
    const frag = try dev.createShaderModule(&.{ .code_size = frag_spv.len, .p_code = @ptrCast(@alignCast(frag_spv.ptr)) }, null);
    defer dev.destroyShaderModule(frag, null);

    const stages: [2]vk.PipelineShaderStageCreateInfo = .{
        .{ .stage = .{ .vertex = true }, .module = vert, .p_name = "main" },
        .{ .stage = .{ .fragment = true }, .module = frag, .p_name = "main" },
    };

    const binding_desc: [1]vk.VertexInputBindingDescription = .{.{
        .binding = 0,
        .stride = stride,
        .input_rate = options.input_rate,
    }};

    const vertex_input: vk.PipelineVertexInputStateCreateInfo = .{
        // no attributes, no buffer to bind (a full-target pass)
        .vertex_binding_description_count = if (attrs.len == 0) 0 else binding_desc.len,
        .p_vertex_binding_descriptions = &binding_desc,
        .vertex_attribute_description_count = @intCast(attrs.len),
        .p_vertex_attribute_descriptions = attrs.ptr,
    };

    const input_assembly: vk.PipelineInputAssemblyStateCreateInfo = .{
        .topology = options.topology,
        .primitive_restart_enable = .false,
    };

    const viewport_state: vk.PipelineViewportStateCreateInfo = .{
        .viewport_count = 1,
        .p_viewports = undefined,
        .scissor_count = 1,
        .p_scissors = undefined,
    };

    const rasterization: vk.PipelineRasterizationStateCreateInfo = .{
        .depth_clamp_enable = .false,
        .rasterizer_discard_enable = .false,
        .polygon_mode = .fill,
        .cull_mode = options.cull,
        .front_face = options.front_face,
        .depth_bias_enable = .false,
        .depth_bias_constant_factor = 0,
        .depth_bias_clamp = 0,
        .depth_bias_slope_factor = 0,
        .line_width = 1,
    };

    const multisample: vk.PipelineMultisampleStateCreateInfo = .{
        .rasterization_samples = .{ .@"1" = true },
        .sample_shading_enable = .false,
        .min_sample_shading = 1,
        .alpha_to_coverage_enable = .false,
        .alpha_to_one_enable = .false,
    };

    var blend = premultiplied_blend;
    switch (options.blend) {
        .none => blend.blend_enable = .false,
        .premultiplied => {},
        .straight => blend.src_color_blend_factor = .src_alpha,
    }
    const blend_attachments: [1]vk.PipelineColorBlendAttachmentState = .{blend};
    const color_blend: vk.PipelineColorBlendStateCreateInfo = .{
        .logic_op_enable = .false,
        .logic_op = .copy,
        .attachment_count = blend_attachments.len,
        .p_attachments = &blend_attachments,
        .blend_constants = .{ 0, 0, 0, 0 },
    };

    const keep: vk.StencilOpState = .{ .fail_op = .keep, .pass_op = .keep, .depth_fail_op = .keep, .compare_op = .always, .compare_mask = 0, .write_mask = 0, .reference = 0 };
    const depth_stencil: vk.PipelineDepthStencilStateCreateInfo = if (options.depth) |d| .{
        .depth_test_enable = .true,
        .depth_write_enable = if (d.write) .true else .false,
        .depth_compare_op = d.compare,
        .depth_bounds_test_enable = .false,
        .stencil_test_enable = .false,
        .front = keep,
        .back = keep,
        .min_depth_bounds = 0,
        .max_depth_bounds = 1,
    } else undefined;

    const dyn_states: [2]vk.DynamicState = .{ .viewport, .scissor };
    const dynamic_state: vk.PipelineDynamicStateCreateInfo = .{
        .dynamic_state_count = dyn_states.len,
        .p_dynamic_states = &dyn_states,
    };

    const create_info: [1]vk.GraphicsPipelineCreateInfo = .{.{
        .stage_count = stages.len,
        .p_stages = &stages,
        .p_vertex_input_state = &vertex_input,
        .p_input_assembly_state = &input_assembly,
        .p_tessellation_state = null,
        .p_viewport_state = &viewport_state,
        .p_rasterization_state = &rasterization,
        .p_multisample_state = &multisample,
        .p_depth_stencil_state = if (options.depth != null) &depth_stencil else null,
        .p_color_blend_state = &color_blend,
        .p_dynamic_state = &dynamic_state,
        .layout = layout,
        .render_pass = render_pass,
        .subpass = 0,
        .base_pipeline_handle = .null,
        .base_pipeline_index = -1,
    }};

    var pipeline: [1]vk.Pipeline = undefined;
    _ = try dev.createGraphicsPipelines(.null, &create_info, null, &pipeline);

    return .{ .handle = pipeline[0], .layout = layout, .descriptor_set_layout = descriptor_set_layout };
}

pub const Pipelines = struct {
    rect: Pipeline,
    glyph: Pipeline,
    image: Pipeline,

    pub fn create(dev: vk.DeviceProxy, render_pass: vk.RenderPass) !Pipelines {
        const rect = try createPipeline(dev, render_pass, shaders.rgl_vert, shaders.rgl_frag, &rect_attrs, @sizeOf(RectInstance), false);
        errdefer rect.deinit(dev);
        const glyph = try createPipeline(dev, render_pass, shaders.glyph_vert, shaders.glyph_frag, &glyph_attrs, @sizeOf(GlyphInstance), true);
        errdefer glyph.deinit(dev);
        const image = try createPipeline(dev, render_pass, shaders.image_vert, shaders.image_frag, &image_attrs, @sizeOf(ImageInstance), true);
        return .{ .rect = rect, .glyph = glyph, .image = image };
    }

    pub fn deinit(self: Pipelines, dev: vk.DeviceProxy) void {
        self.rect.deinit(dev);
        self.glyph.deinit(dev);
        self.image.deinit(dev);
    }
};

/// The first memory type of `mem_props` that `reqs` allows and has `flags`.
pub fn findMemoryType(mem_props: vk.PhysicalDeviceMemoryProperties, reqs: vk.MemoryRequirements, flags: vk.MemoryPropertyFlags) ?u32 {
    for (mem_props.memory_types[0..mem_props.memory_type_count], 0..) |mem_type, i| {
        const bit: u32 = @as(u32, 1) << @truncate(i);
        if (reqs.memory_type_bits & bit != 0 and mem_type.property_flags.contains(flags)) return @truncate(i);
    }
    return null;
}

/// A host-visible vertex buffer that grows (recreating itself) to fit an
/// upload. Takes a `Batch`'s raw bytes, so built-in and custom pipelines share
/// it; one per pipeline per frame in flight.
///
/// TODO: recreates the buffer on every growth and has no double-buffering;
/// revisit once a live per-frame caller exists.
pub const InstanceBuffer = struct {
    buf: vk.Buffer = .null,
    mem: vk.DeviceMemory = .null,
    capacity_bytes: usize = 0,

    pub fn deinit(self: *InstanceBuffer, dev: vk.DeviceProxy) void {
        if (self.buf != .null) dev.destroyBuffer(self.buf, null);
        if (self.mem != .null) dev.freeMemory(self.mem, null);
        self.* = .{};
    }

    /// Recreates the buffer if `bytes` doesn't fit the current one, then
    /// uploads via a map/copy/unmap (no persistent mapping).
    pub fn upload(self: *InstanceBuffer, dev: vk.DeviceProxy, mem_props: vk.PhysicalDeviceMemoryProperties, bytes: []const u8) !void {
        return self.uploadUsage(dev, mem_props, bytes, .{ .vertex_buffer = true });
    }

    /// `upload` for a buffer of `usage` (a texture's staging copy: `transfer_src`).
    pub fn uploadUsage(self: *InstanceBuffer, dev: vk.DeviceProxy, mem_props: vk.PhysicalDeviceMemoryProperties, bytes: []const u8, usage: vk.BufferUsageFlags) !void {
        if (bytes.len == 0) return;
        try self.reserve(dev, mem_props, bytes.len, usage);
        const dst = try self.map(dev);
        defer self.unmap(dev);
        @memcpy(dst[0..bytes.len], bytes);
    }

    /// Makes the buffer of `usage` again if it holds fewer than `size`
    /// bytes; what it held is not kept then.
    pub fn reserve(self: *InstanceBuffer, dev: vk.DeviceProxy, mem_props: vk.PhysicalDeviceMemoryProperties, size: usize, usage: vk.BufferUsageFlags) !void {
        if (size <= self.capacity_bytes) return;
        self.deinit(dev);
        self.buf = try dev.createBuffer(&.{
            .size = size,
            .usage = usage,
            .sharing_mode = .exclusive,
        }, null);
        errdefer self.deinit(dev);

        const reqs = dev.getBufferMemoryRequirements(self.buf);
        const mem_type = findMemoryType(mem_props, reqs, .{ .host_visible = true, .host_coherent = true }) orelse return error.NoSuitableMemoryType;
        self.mem = try dev.allocateMemory(&.{ .allocation_size = reqs.size, .memory_type_index = mem_type }, null);
        try dev.bindBufferMemory(self.buf, self.mem, 0);
        self.capacity_bytes = size;
    }

    /// The buffer's bytes, mapped until `unmap`.
    pub fn map(self: *const InstanceBuffer, dev: vk.DeviceProxy) ![]u8 {
        const mapped = try dev.mapMemory(self.mem, 0, vk.WHOLE_SIZE, .{});
        const p: [*]u8 = @ptrCast(mapped orelse return error.MemoryMapFailed);
        return p[0..self.capacity_bytes];
    }

    pub fn unmap(self: *const InstanceBuffer, dev: vk.DeviceProxy) void {
        dev.unmapMemory(self.mem);
    }
};

/// Records with `record(data, cmd)` into a one-time command buffer of
/// `ctx`'s pool, submits it to its queue and waits for the queue.
pub fn submitOnce(ctx: Texture.Context, data: anytype, comptime record: fn (@TypeOf(data), vk.CommandBuffer) void) !void {
    const dev = ctx.dev;
    var cmd: [1]vk.CommandBuffer = undefined;
    try dev.allocateCommandBuffers(&.{ .command_pool = ctx.pool, .level = .primary, .command_buffer_count = 1 }, &cmd);
    defer dev.freeCommandBuffers(ctx.pool, &cmd);
    try dev.beginCommandBuffer(cmd[0], &.{ .flags = .{ .one_time_submit = true } });
    record(data, cmd[0]);
    try dev.endCommandBuffer(cmd[0]);
    const info = [_]vk.SubmitInfo{.{ .command_buffer_count = 1, .p_command_buffers = &cmd }};
    try dev.queueSubmit(ctx.queue, &info, .null);
    try dev.queueWaitIdle(ctx.queue);
}

/// Per-pipeline, per-frame-in-flight instance buffers. `SurfaceDraws`
/// records the built-in ones (rects, glyphs on the atlas, images on their
/// textures); a custom pipeline owns its own `InstanceBuffer` the same way
/// and calls `recordBatch` directly.
pub const FrameResources = struct {
    rect: InstanceBuffer = .{},
    glyph: InstanceBuffer = .{},
    image: InstanceBuffer = .{},

    pub fn deinit(self: *FrameResources, dev: vk.DeviceProxy) void {
        self.rect.deinit(dev);
        self.glyph.deinit(dev);
        self.image.deinit(dev);
    }
};

/// Uploads `batch` and records its draw into `cmd`, inside an active render
/// pass whose dynamic viewport and scissor the caller set. Any pipeline works;
/// only the instance size matters. `descriptor_set`, if given, is bound first
/// (glyph and image need one). No-op for a null or empty batch.
///
/// The caller calls `clearBatches(surface)` once the GPU has consumed the
/// submission (its fence signaled); the instance data must live until then.
pub fn recordBatch(
    dev: vk.DeviceProxy,
    mem_props: vk.PhysicalDeviceMemoryProperties,
    cmd: vk.CommandBuffer,
    pipeline: Pipeline,
    resources: *InstanceBuffer,
    batch: ?*const Batch,
    globals: Globals,
    descriptor_set: ?vk.DescriptorSet,
) !void {
    const b = batch orelse return;
    if (b.bytes.items.len == 0) return;

    try resources.upload(dev, mem_props, b.bytes.items);

    dev.cmdBindPipeline(cmd, .graphics, pipeline.handle);
    if (descriptor_set) |ds| {
        dev.cmdBindDescriptorSets(cmd, .graphics, pipeline.layout, 0, (&ds)[0..1], null);
    }
    dev.cmdPushConstants(cmd, pipeline.layout, .{ .vertex = true, .fragment = true }, 0, @sizeOf(Globals), &globals);
    const offsets = [_]vk.DeviceSize{0};
    dev.cmdBindVertexBuffers(cmd, 0, (&resources.buf)[0..1], &offsets);
    dev.cmdDraw(cmd, 4, @intCast(b.count()), 0, 0);
}
