//! Which failures of a window's frames on Vulkan may pass with time (N518),
//! so that the window may draw in another way for now and make its
//! presenter again later: a surface the window system cannot give for the
//! moment (while a screen saver holds the display, Windows answers a query
//! of the surface's capabilities with `VK_ERROR_UNKNOWN`), a surface lost
//! or out of date, a lost device, a swap chain or memory that cannot be had
//! for now. What is missing for good, which a later try would not find
//! either, is final: the loader, a device, an sRGB format, the extensions.

/// Whether `err`, from `Presenter.init` or `Presenter.drawRegion`, may pass.
pub fn mayPass(err: anyerror) bool {
    return switch (err) {
        error.NoVulkanLoader,
        error.NoVulkanDevice,
        error.WindowsOnly,
        error.NoSrgbFormat,
        error.SwapchainNotCopyable,
        error.IncompatibleDriver,
        error.ExtensionNotPresent,
        error.LayerNotPresent,
        error.FeatureNotPresent,
        error.CommandLoadFailure,
        => false,
        else => true,
    };
}
