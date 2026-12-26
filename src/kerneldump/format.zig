//! The structures of a 64-bit Windows kernel dump, little-endian: the header
//! from `mindumpdef.h` of the Windows SDK 10.0.26100.0, the kernel's table
//! from `wdbgexts.h` of its Debugging Tools, a module's entry from its
//! `winternl.h`, which names what is used here. What follows the header has
//! no header of Microsoft's: the bitmap's and the ranges' are as
//! kdmp-parser reads them (github.com/0vercl0k/kdmp-parser, MIT), the small
//! dump's as Ghidra and ntoseye do (github.com/NationalSecurityAgency/ghidra,
//! Apache 2.0; github.com/dmaivel/ntoseye, MIT).
// cspell:ignore kdmp ntoseye dmaivel PAGEDU PAGEDUMP FDMP SDMP RDMP KLDR GBDK

const std = @import("std");

pub const page_size = 4096;

/// `DUMP_SIGNATURE64`.
pub const signature = "PAGE";
/// `DUMP_VALID_DUMP64`, and what a 32-bit machine's has.
pub const valid64 = "DU64";
pub const valid32 = "DUMP";

/// `IMAGE_FILE_MACHINE_AMD64`.
pub const machine_x64: u32 = 0x8664;

/// `DUMP_TYPE`, and the three that a debugger writes, which the SDK does not
/// name.
pub const Kind = enum(u32) {
    full = 1,
    summary = 2,
    header = 3,
    triage = 4,
    bitmap_full = 5,
    bitmap_kernel = 6,
    automatic = 7,
    ranges_kernel = 8,
    ranges_kernel_and_user = 9,
    ranges_full = 10,
    _,
};

/// `DUMP_FILE_ATTRIBUTES`.
pub const Attributes = packed struct(u32) {
    hiber_crash: bool = false,
    dump_device_power_off: bool = false,
    insufficient_dumpfile_size: bool = false,
    kernel_generated_triage_dump: bool = false,
    live_dump_generated_dump: bool = false,
    dump_is_generated_offline: bool = false,
    filter_dump_file: bool = false,
    early_boot_crash: bool = false,
    encrypted_dump_data: bool = false,
    decrypted_dump: bool = false,
    reserved: u22 = 0,
};

/// `EXCEPTION_RECORD64`.
pub const Exception = extern struct {
    code: u32,
    flags: u32,
    record: u64,
    address: u64,
    parameter_count: u32,
    pad: u32,
    parameters: [15]u64,
};

/// `PHYSICAL_MEMORY_RUN64`.
pub const Run = extern struct { base_page: u64, page_count: u64 };

/// `PHYSICAL_MEMORY_DESCRIPTOR64` as the header has room for it.
pub const Descriptor = extern struct {
    run_count: u32,
    pad: u32,
    page_count: u64,
    runs: [max_runs]Run,
};
/// `DMP_PHYSICAL_MEMORY_BLOCK_SIZE_64` is 700 bytes.
pub const max_runs = (700 - 16) / 16;

/// `DUMP_HEADER64`; what follows it starts at its size.
pub const Header = extern struct {
    signature: [4]u8,
    valid_dump: [4]u8,
    major_version: u32,
    minor_version: u32,
    directory_table_base: u64,
    pfn_data_base: u64,
    ps_loaded_module_list: u64,
    ps_active_process_head: u64,
    machine_image_type: u32,
    number_processors: u32,
    bug_check_code: u32,
    pad0: u32,
    bug_check_parameters: [4]u64,
    version_user: [32]u8,
    kd_debugger_data_block: u64,
    physical_memory: Descriptor,
    pad1: [16]u8,
    context_record: [3000]u8,
    exception: Exception,
    dump_type: u32,
    pad2: u32,
    required_dump_space: u64,
    system_time: u64,
    comment: [128]u8,
    system_up_time: u64,
    mini_dump_fields: u32,
    secondary_data_state: u32,
    product_type: u32,
    suite_mask: u32,
    writer_status: u32,
    unused1: u8,
    kd_secondary_version: u8,
    unused2: [2]u8,
    attributes: Attributes,
    boot_id: u32,
    reserved: [4008]u8,
};

/// What follows the header of a bitmap dump: a bit for each physical page
/// from here on, then, at `first_page`, the pages whose bit is set.
pub const Bitmap = extern struct {
    /// `FDMP` or `SDMP`.
    signature: [4]u8,
    /// `DUMP`.
    valid_dump: [4]u8,
    unknown: [24]u8,
    first_page: u64,
    present_pages: u64,
    /// How many bits there are.
    pages: u64,
};
pub const bitmap_signatures = [_]*const [4]u8{ "FDMP", "SDMP" };

/// What follows the header of a debugger's dump: ranges of pages (`Run`) up
/// to `first_page`, then the pages.
pub const Ranges = extern struct {
    /// 0x40.
    marker: u32,
    /// `RDMP`.
    signature: [4]u8,
    /// `DUMP`.
    valid_dump: [4]u8,
    unknown: u32,
    metadata_size: u64,
    first_page: u64,
    range_count: u32,
    unknown2: u32,
    /// The pages of a complete dump, which ends its ranges.
    page_count: u64,
};
pub const ranges_signature = "RDMP";

/// `TRIAGE_DUMP64`, what follows the header of a small dump; its offsets are
/// the file's.
pub const Triage = extern struct {
    service_pack_build: u32,
    size_of_dump: u32,
    valid_offset: u32,
    context_offset: u32,
    exception_offset: u32,
    mm_offset: u32,
    unloaded_drivers_offset: u32,
    prcb_offset: u32,
    process_offset: u32,
    thread_offset: u32,
    call_stack_offset: u32,
    size_of_call_stack: u32,
    driver_list_offset: u32,
    driver_count: u32,
    string_pool_offset: u32,
    string_pool_size: u32,
    broken_driver_offset: u32,
    triage_options: u32,
    /// Where the stack kept starts, its lowest address.
    top_of_stack: u64,
    architecture_specific: [2]u64,
    data_page_address: u64,
    data_page_offset: u32,
    data_page_size: u32,
    debugger_data_offset: u32,
    debugger_data_size: u32,
    data_blocks_offset: u32,
    data_blocks_count: u32,
};

/// What a small dump ends with, at `valid_offset` (`TRIAGE_DUMP_VALID`).
pub const triage_end = "TRGD";

/// `TRIAGE_DATA_BLOCK`.
pub const DataBlock = extern struct { address: u64, offset: u32, size: u32 };

/// An entry of a small dump's list of drivers: where its name is in the
/// file, a count of characters and then the characters, and `ModuleEntry`.
pub const Driver = extern struct {
    name_offset: u32,
    pad: u32,
    entry: ModuleEntry,
};

/// `UNICODE_STRING` of a 64-bit system.
pub const UnicodeString = extern struct { length: u16, maximum_length: u16, pad: u32, buffer: u64 };

/// An entry of `PsLoadedModuleList` (`KLDR_DATA_TABLE_ENTRY`) up to its time
/// stamp; `LDR_DATA_TABLE_ENTRY` in `winternl.h` has the fields used here at
/// the same places.
pub const ModuleEntry = extern struct {
    flink: u64,
    blink: u64,
    reserved1: [4]u64,
    dll_base: u64,
    entry_point: u64,
    size_of_image: u32,
    pad: u32,
    full_dll_name: UnicodeString,
    base_dll_name: UnicodeString,
    reserved2: [2]u64,
    checksum: u32,
    pad2: u32,
    time_date_stamp: u32,
    pad3: u32,
};

/// `KDBG_TAG`.
pub const debugger_data_tag = "KDBG";

/// `KDDEBUGGER_DATA64`, by the places of the fields used here.
pub const debugger_data = struct {
    pub const tag = 0x10;
    pub const size = 0x14;
    pub const kern_base = 0x18;
    /// `PaeEnabled:1`, `KiBugCheckRecoveryActive:1`, `PagingLevels:4`.
    pub const flags = 0x36;
    pub const ps_loaded_module_list = 0x48;
    pub const ki_processor_block = 0x218;
    pub const offset_kthread_apc_process = 0x2a0;
    pub const size_eprocess = 0x2a8;
    pub const offset_prcb_current_thread = 0x2b4;
    pub const offset_prcb_proc_state_context = 0x2bc;
    pub const offset_prcb_number = 0x2be;
    pub const size_ethread = 0x2c0;
    pub const offset_prcb_context = 0x338;
    pub const offset_kthread_stack_limit = 0x340;
    pub const offset_kthread_stack_base = 0x344;
    /// As much of the table as holds them all.
    pub const end = 0x348;
};

/// What the header has where nothing was written: `signature` again and
/// again.
pub const unwritten: u64 = @bitCast(@as([8]u8, "PAGEPAGE".*));

comptime {
    if (@sizeOf(Header) != 0x2000 or @offsetOf(Header, "bug_check_parameters") != 0x40 or @offsetOf(Header, "physical_memory") != 0x88 or
        @offsetOf(Header, "context_record") != 0x348 or @offsetOf(Header, "exception") != 0xf00 or @offsetOf(Header, "dump_type") != 0xf98 or
        @offsetOf(Header, "attributes") != 0x1050) @compileError("DUMP_HEADER64 layout");
    if (@offsetOf(Bitmap, "first_page") != 0x20 or @sizeOf(Bitmap) != 0x38 or @sizeOf(Ranges) != 0x30) @compileError("dump layout");
    if (@sizeOf(Triage) != 0x80 or @offsetOf(Triage, "data_page_address") != 0x60 or @sizeOf(DataBlock) != 16) @compileError("TRIAGE_DUMP64 layout");
    if (@sizeOf(Driver) != 0x90 or @offsetOf(ModuleEntry, "dll_base") != 0x30 or @offsetOf(ModuleEntry, "full_dll_name") != 0x48 or
        @offsetOf(ModuleEntry, "time_date_stamp") != 0x80) @compileError("module entry layout");
}

test {
    std.testing.refAllDecls(@This());
}
