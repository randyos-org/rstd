//! A Vulkan device (N343): the loader, opened when the program runs, an
//! instance, the first device with a graphics queue (that presents to a
//! window's surface, when one is asked for), its queue and a command pool.
//! Lives in place: `init` fills a `Device` the caller owns, as the proxies
//! point into it. Analyzed only with `-Dvulkan`, as `gpu.zig`.

const std = @import("std");
const sysinfo = @import("builtin");
const vk = @import("vulkan");
const dll = @import("../../dll.zig");
const Texture = @import("Texture.zig");

const Allocator = std.mem.Allocator;
const Device = @This();

const loader_name = switch (sysinfo.os.tag) {
    .windows => "vulkan-1.dll",
    .macos => "libvulkan.1.dylib",
    else => "libvulkan.so.1",
};

var get_instance_proc_addr: vk.PfnGetInstanceProcAddr = undefined;

fn getInstanceProcAddr(instance: ?vk.Instance, proc: [*:0]const u8) vk.PfnVoidFunction {
    return get_instance_proc_addr(instance, proc);
}

lib: dll.Dll,
base: vk.BaseWrapper,
inst_wrapper: vk.InstanceWrapper,
inst: vk.InstanceProxy,
phys: vk.PhysicalDevice,
props: vk.PhysicalDeviceProperties,
mem_props: vk.PhysicalDeviceMemoryProperties,
dev_wrapper: vk.DeviceWrapper,
dev: vk.DeviceProxy,
family: u32,
queue: vk.Queue,
pool: vk.CommandPool,
/// The window's surface, when one was asked for; the device's to destroy.
surface: vk.SurfaceKHR = .null,

/// A Win32 window to present to: its module and its handle.
pub const Win32Window = struct { hinstance: *anyopaque, hwnd: *anyopaque };

pub const Options = struct {
    /// The application's name, for the driver.
    name: [*:0]const u8 = "rgl",
    /// Makes the window's surface and picks a device that presents to it,
    /// with the swap chain extension; Windows only.
    window: ?Win32Window = null,
};

pub const Error = error{ NoVulkanLoader, NoVulkanDevice, WindowsOnly } || Allocator.Error;

/// `NoVulkanLoader` where the loader cannot be opened, `NoVulkanDevice`
/// where no device fits; the driver's own errors otherwise.
pub fn init(d: *Device, gpa: Allocator, options: Options) !void {
    if (options.window != null and sysinfo.os.tag != .windows) return error.WindowsOnly;
    d.lib = dll.Dll.openZ(loader_name) catch return error.NoVulkanLoader;
    errdefer d.lib.close();
    get_instance_proc_addr = d.lib.lookup(vk.PfnGetInstanceProcAddr, "vkGetInstanceProcAddr") orelse return error.NoVulkanLoader;
    d.base = vk.BaseWrapper.load(getInstanceProcAddr);

    const app: vk.ApplicationInfo = .{
        .p_application_name = options.name,
        .application_version = 0,
        .p_engine_name = "rgl",
        .engine_version = 0,
        .api_version = vk.API_VERSION_1_2.toU32(),
    };
    const surface_exts = [_][*:0]const u8{ vk.instance_extensions.khr_surface.name, vk.instance_extensions.khr_win_32_surface.name };
    const exts: []const [*:0]const u8 = if (options.window != null) &surface_exts else &.{};
    const inst = try d.base.createInstance(&.{
        .p_application_info = &app,
        .enabled_extension_count = @intCast(exts.len),
        .pp_enabled_extension_names = exts.ptr,
    }, null);
    d.inst_wrapper = vk.InstanceWrapper.load(inst, d.base.dispatch.vkGetInstanceProcAddr.?);
    d.inst = .init(inst, &d.inst_wrapper);
    errdefer d.inst.destroyInstance(null);

    d.surface = .null;
    if (options.window) |w| d.surface = try d.inst.createWin32SurfaceKHR(&.{ .hinstance = @ptrCast(w.hinstance), .hwnd = @ptrCast(w.hwnd) }, null);
    errdefer if (d.surface != .null) d.inst.destroySurfaceKHR(d.surface, null);

    // the first device with a graphics queue (lavapipe in CI), which
    // presents to the surface when there is one
    const devices = try d.inst.enumeratePhysicalDevicesAlloc(gpa);
    defer gpa.free(devices);
    d.family = for (devices) |p| {
        if (try d.graphicsFamily(gpa, p)) |f| {
            d.phys = p;
            break f;
        }
    } else return error.NoVulkanDevice;
    d.props = d.inst.getPhysicalDeviceProperties(d.phys);
    d.mem_props = d.inst.getPhysicalDeviceMemoryProperties(d.phys);

    const priority = [_]f32{1};
    const queues = [_]vk.DeviceQueueCreateInfo{.{ .queue_family_index = d.family, .queue_count = 1, .p_queue_priorities = &priority }};
    const swapchain_ext = [_][*:0]const u8{vk.device_extensions.khr_swapchain.name};
    const dev_exts: []const [*:0]const u8 = if (options.window != null) &swapchain_ext else &.{};
    const dev = try d.inst.createDevice(d.phys, &.{
        .queue_create_info_count = queues.len,
        .p_queue_create_infos = &queues,
        .enabled_extension_count = @intCast(dev_exts.len),
        .pp_enabled_extension_names = dev_exts.ptr,
    }, null);
    d.dev_wrapper = vk.DeviceWrapper.load(dev, d.inst_wrapper.dispatch.vkGetDeviceProcAddr.?);
    d.dev = .init(dev, &d.dev_wrapper);
    errdefer d.dev.destroyDevice(null);
    d.queue = d.dev.getDeviceQueue(d.family, 0);
    d.pool = try d.dev.createCommandPool(&.{ .flags = .{ .reset_command_buffer = true }, .queue_family_index = d.family }, null);
}

/// Waits for the device to finish (a lost one is let go all the same).
pub fn deinit(d: *Device) void {
    d.dev.deviceWaitIdle() catch {};
    d.dev.destroyCommandPool(d.pool, null);
    d.dev.destroyDevice(null);
    if (d.surface != .null) d.inst.destroySurfaceKHR(d.surface, null);
    d.inst.destroyInstance(null);
    d.lib.close();
}

/// The device's name, as the driver reports it.
pub fn name(d: *const Device) []const u8 {
    return std.mem.sliceTo(&d.props.device_name, 0);
}

/// What a texture's upload needs.
pub fn context(d: *const Device) Texture.Context {
    return .{ .dev = d.dev, .mem_props = d.mem_props, .queue = d.queue, .pool = d.pool };
}

/// A queue family of `p` with graphics, which presents to the surface
/// when there is one.
fn graphicsFamily(d: *const Device, gpa: Allocator, p: vk.PhysicalDevice) !?u32 {
    const families = try d.inst.getPhysicalDeviceQueueFamilyPropertiesAlloc(p, gpa);
    defer gpa.free(families);
    for (families, 0..) |f, i| {
        if (!f.queue_flags.graphics) continue;
        const family: u32 = @intCast(i);
        if (d.surface != .null and try d.inst.getPhysicalDeviceSurfaceSupportKHR(p, family, d.surface) != .true) continue;
        return family;
    }
    return null;
}
