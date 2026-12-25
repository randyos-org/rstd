//! The structures of a Windows minidump (`.dmp`), little-endian. Ported from
//! the RAD Debugger's `minidump/minidump.h` at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");

/// "MDMP".
pub const magic: u32 = 0x504d444d;

/// `MDMP_StreamKind`, the streams a debugger reads or shows.
pub const StreamKind = enum(u32) {
    unused = 0,
    thread_list = 3,
    module_list = 4,
    memory_list = 5,
    exception = 6,
    system_info = 7,
    thread_ex_list = 8,
    memory64_list = 9,
    comment_a = 10,
    comment_w = 11,
    handle_data = 12,
    function_table = 13,
    unloaded_module_list = 14,
    misc_info = 15,
    memory_info_list = 16,
    thread_info_list = 17,
    handle_operation_list = 18,
    token = 19,
    system_memory_info = 21,
    process_vm_counters = 22,
    ipt_trace = 23,
    thread_names = 24,
    _,
};

pub const Header = extern struct {
    magic: u32,
    /// The format's version in the low half, the writer's own in the high one.
    version: u32,
    stream_count: u32,
    directory_foff: u32,
    checksum: u32,
    time_date_stamp: u32,
    /// `MINIDUMP_TYPE`.
    flags: u64,
};

pub const Location = extern struct {
    size: u32,
    foff: u32,
};

pub const Directory = extern struct {
    kind: u32,
    location: Location,
};

pub const MemoryDescriptor = extern struct {
    start: u64,
    location: Location,
};

/// Its bytes follow those of the descriptor before it.
pub const MemoryDescriptor64 = extern struct {
    start: u64,
    size: u64,
};

pub const Thread = extern struct {
    id: u32,
    suspend_count: u32,
    priority_class: u32,
    priority: u32,
    teb: u64,
    stack: MemoryDescriptor,
    context: Location,
};

/// `VS_FIXEDFILEINFO`.
pub const FixedFileInfo = extern struct {
    signature: u32,
    struct_version: u32,
    file_version_ms: u32,
    file_version_ls: u32,
    product_version_ms: u32,
    product_version_ls: u32,
    file_flags_mask: u32,
    file_flags: u32,
    file_os: u32,
    file_type: u32,
    file_subtype: u32,
    file_date_ms: u32,
    file_date_ls: u32,
};

/// `MDMP_Module` up to its two reserved numbers, which would be unaligned;
/// a module takes `module_size` bytes.
pub const Module = extern struct {
    image_base: u64,
    image_size: u32,
    checksum: u32,
    time_date_stamp: u32,
    name_foff: u32,
    version_info: FixedFileInfo,
    cv_record: Location,
    misc_record: Location,
    pad: u32,
};
pub const module_size = 108;

pub const max_exception_parameters = 15;

pub const Exception = extern struct {
    code: u32,
    flags: u32,
    record: u64,
    address: u64,
    parameter_count: u32,
    pad: u32,
    parameters: [max_exception_parameters]u64,
};

pub const ExceptionStream = extern struct {
    thread_id: u32,
    pad: u32,
    exception: Exception,
    context: Location,
};

/// A thread's ID (4 bytes) and the file offset of its name (8 bytes).
pub const thread_name_size = 12;

/// `MDMP_Arch`.
pub const Arch = enum(u16) {
    x86 = 0,
    arm = 5,
    ia64 = 6,
    x64 = 9,
    arm64 = 12,
    unknown = 0xffff,
    _,
};

/// `MDMP_SystemInfo`, whose processor-dependent end is left out.
pub const SystemInfo = extern struct {
    arch: u16,
    processor_level: u16,
    processor_revision: u16,
    processor_count: u8,
    product_type: u8,
    major_version: u32,
    minor_version: u32,
    build_number: u32,
    platform_id: u32,
    csd_version_foff: u32,
    suite_mask: u16,
    pad: u16,
};

/// `XSTATE_FEATURE`: where the processor's XSAVE area has a component.
pub const XStateFeature = extern struct { offset: u32, size: u32 };
/// Where `MINIDUMP_MISC_INFO_5` has `XSTATE_CONFIG_FEATURE_MSC_INFO.Features`,
/// and how many there are.
pub const misc_xstate_features = 848;
pub const xstate_feature_count = 64;

comptime {
    if (@sizeOf(Header) != 32 or @sizeOf(Directory) != 12 or @sizeOf(Thread) != 48 or @sizeOf(Module) != 96 or
        @sizeOf(ExceptionStream) != 168 or @sizeOf(SystemInfo) != 32) @compileError("minidump layout");
    if (@offsetOf(Module, "misc_record") != 84 or @sizeOf(FixedFileInfo) != 52) @compileError("minidump layout");
}

test {
    std.testing.refAllDecls(@This());
}
