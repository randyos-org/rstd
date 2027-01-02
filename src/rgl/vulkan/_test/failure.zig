//! `failure.mayPass`: which failures of a window's frames on Vulkan are
//! tried again later (N518).

const rstd = @import("rstd");
const failure = rstd.rgl.vulkan.failure;
const zigstd = rstd.zigstd;

test "Vulkan failures: a surface or device that cannot be had for now may pass" {
    for ([_]anyerror{ error.Unknown, error.SurfaceLostKHR, error.OutOfDateKHR, error.DeviceLost, error.InitializationFailed, error.OutOfDeviceMemory, error.NativeWindowInUseKHR }) |err|
        try zigstd.testExpectTrue(failure.mayPass(err));
}

test "Vulkan failures: no loader, device, format or extension is final" {
    for ([_]anyerror{ error.NoVulkanLoader, error.NoVulkanDevice, error.NoSrgbFormat, error.SwapchainNotCopyable, error.IncompatibleDriver, error.ExtensionNotPresent }) |err|
        try zigstd.testExpectTrue(!failure.mayPass(err));
}
