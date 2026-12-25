//! Windows exception codes a debugger meets, the RAD Debugger's own, and
//! the reasons of a fast fail; `W32_DMN_EXCEPTION_*` and
//! `W32_DMN_FAST_FAIL_*` of `src/win32/demon/win32_demon.h`, commit
//! d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const Arch = @import("../../../arch/__root__.zig").Arch;

pub const Exception = struct {
    pub const breakpoint: u32 = 0x80000003;
    pub const single_step: u32 = 0x80000004;
    pub const long_jump: u32 = 0x80000026;
    pub const access_violation: u32 = 0xC0000005;
    pub const array_bounds_exceeded: u32 = 0xC000008C;
    pub const data_type_misalignment: u32 = 0x80000002;
    pub const guard_page_violation: u32 = 0x80000001;
    pub const flt_denormal_operand: u32 = 0xC000008D;
    pub const flt_divide_by_zero: u32 = 0xC000008E;
    pub const flt_inexact_result: u32 = 0xC000008F;
    pub const flt_invalid_operation: u32 = 0xC0000090;
    pub const flt_overflow: u32 = 0xC0000091;
    pub const flt_stack_check: u32 = 0xC0000092;
    pub const flt_underflow: u32 = 0xC0000093;
    pub const int_divide_by_zero: u32 = 0xC0000094;
    pub const int_overflow: u32 = 0xC0000095;
    pub const privileged_instruction: u32 = 0xC0000096;
    pub const illegal_instruction: u32 = 0xC000001D;
    pub const in_page_error: u32 = 0xC0000006;
    pub const invalid_disposition: u32 = 0xC0000026;
    pub const noncontinuable: u32 = 0xC0000025;
    pub const stack_overflow: u32 = 0xC00000FD;
    pub const invalid_handle: u32 = 0xC0000008;
    pub const unwind_consolidate: u32 = 0x80000029;
    pub const dll_not_found: u32 = 0xC0000135;
    pub const ordinal_not_found: u32 = 0xC0000138;
    pub const entry_point_not_found: u32 = 0xC0000139;
    pub const dll_init_failed: u32 = 0xC0000142;
    pub const control_c_exit: u32 = 0xC000013A;
    pub const flt_multiple_faults: u32 = 0xC00002B4;
    pub const flt_multiple_traps: u32 = 0xC00002B5;
    pub const nat_consumption: u32 = 0xC00002C9;
    pub const heap_corruption: u32 = 0xC0000374;
    pub const stack_buffer_overrun: u32 = 0xC0000409;
    pub const invalid_cruntime_param: u32 = 0xC0000417;
    pub const assert_failure: u32 = 0xC0000420;
    pub const no_memory: u32 = 0xC0000017;
    /// A C++ `throw` of Microsoft's runtime.
    pub const throw: u32 = 0xE06D7363;
    pub const set_thread_name: u32 = 0x406D1388;
    pub const clrdbg_notification: u32 = 0x04242420;
    pub const clr: u32 = 0xE0434352;
    // the RAD Debugger's own, raised by a program that talks to it
    pub const raddbg_set_thread_color: u32 = 0x00524144;
    pub const raddbg_set_breakpoint: u32 = 0x00524145;
    pub const raddbg_set_vaddr_range_note: u32 = 0x00524156;
    pub const raddbg_load_module: u32 = 0x00524157;
};

/// `STATUS_WX86_BREAKPOINT` and `STATUS_WX86_SINGLE_STEP`: what 32-bit code
/// in a WOW64 process raises instead of the two.
const wx86_breakpoint: u32 = 0x4000001F;
const wx86_single_step: u32 = 0x4000001E;

/// `code`, a 32-bit one as the other programs' is.
pub fn fromWow64(code: u32) u32 {
    return switch (code) {
        wx86_breakpoint => Exception.breakpoint,
        wx86_single_step => Exception.single_step,
        else => code,
    };
}

/// The code that raised a breakpoint or a step of this `code`: in a WOW64
/// process, some of it is 64-bit.
pub fn archOf(code: u32) Arch {
    return if (fromWow64(code) == code) .x64 else .x86;
}

/// Why a `__fastfail` ended a process: the first parameter of a
/// `stack_buffer_overrun` exception.
pub const FastFail = struct {
    pub const legacy_gs_violation: u64 = 0;
    pub const vtguard_check_failure: u64 = 1;
    pub const stack_cookie_check_failure: u64 = 2;
    pub const corrupt_list_entry: u64 = 3;
    pub const incorrect_stack: u64 = 4;
    pub const invalid_arg: u64 = 5;
    pub const gs_cookie_init: u64 = 6;
    pub const fatal_app_exit: u64 = 7;
    pub const range_check_failure: u64 = 8;
    pub const unsafe_registry_access: u64 = 9;
    pub const guard_icall_check_failure: u64 = 10;
    pub const guard_write_check_failure: u64 = 11;
    pub const invalid_fiber_switch: u64 = 12;
    pub const invalid_set_of_context: u64 = 13;
    pub const invalid_reference_count: u64 = 14;
    pub const invalid_jump_buffer: u64 = 18;
    pub const mrdata_modified: u64 = 19;
    pub const certification_failure: u64 = 20;
    pub const invalid_exception_chain: u64 = 21;
    pub const crypto_library: u64 = 22;
    pub const invalid_call_in_dll_callout: u64 = 23;
    pub const invalid_image_base: u64 = 24;
    pub const dload_protection_failure: u64 = 25;
    pub const unsafe_extension_call: u64 = 26;
    pub const deprecated_service_invoked: u64 = 27;
    pub const invalid_buffer_access: u64 = 28;
    pub const invalid_balanced_tree: u64 = 29;
    pub const invalid_next_thread: u64 = 30;
    pub const guard_icall_check_suppressed: u64 = 31;
    pub const apcs_disabled: u64 = 32;
    pub const invalid_idle_state: u64 = 33;
    pub const mrdata_protection_failure: u64 = 34;
    pub const unexpected_heap_exception: u64 = 35;
    pub const invalid_lock_state: u64 = 36;
    pub const guard_jumptable: u64 = 37;
    pub const invalid_longjump_target: u64 = 38;
    pub const invalid_dispatch_context: u64 = 39;
    pub const invalid_thread: u64 = 40;
    pub const invalid_syscall_number: u64 = 41;
    pub const invalid_file_operation: u64 = 42;
    pub const lpac_access_denied: u64 = 43;
    pub const guard_ss_failure: u64 = 44;
    pub const loader_continuity_failure: u64 = 45;
    pub const guard_export_suppression_failure: u64 = 46;
    pub const invalid_control_stack: u64 = 47;
    pub const set_context_denied: u64 = 48;
    pub const invalid_iat: u64 = 49;
    pub const heap_metadata_corruption: u64 = 50;
    pub const payload_restriction_violation: u64 = 51;
    pub const low_label_access_denied: u64 = 52;
    pub const enclave_call_failure: u64 = 53;
    pub const unhandled_lss_exception: u64 = 54;
    pub const adminless_access_denied: u64 = 55;
    pub const unexpected_call: u64 = 56;
    /// A shadow stack's return address did not match.
    pub const control_invalid_return_address: u64 = 57;
    pub const unexpected_host_behavior: u64 = 58;
    pub const flags_corruption: u64 = 59;
    pub const veh_corruption: u64 = 60;
    pub const etw_corruption: u64 = 61;
    pub const rio_abort: u64 = 62;
    pub const invalid_pfn: u64 = 63;
    pub const guard_icall_check_failure_xfg: u64 = 64;
    pub const cast_guard: u64 = 65;
    pub const host_visibility_change: u64 = 66;
    pub const kernel_cet_shadow_stack_assist: u64 = 67;
    pub const patch_callback_failed: u64 = 68;
    pub const ntdll_patch_failed: u64 = 69;
    pub const invalid_fls_data: u64 = 70;
    pub const invalid_fast_fail_code: u64 = 0xFFFFFFFF;
};
