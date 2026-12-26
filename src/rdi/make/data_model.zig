//! C's integer types by data model, and the data model of an operating
//! system and architecture. Ported from the RAD Debugger's
//! `lib_rdi_make/rdi_make.c` (`rdim_*_from_data_model`) and
//! `rdi_make/rdi_make_local.c` (`rdim_data_model_from_os_arch`) at
//! d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const types = @import("../types.zig");
const model = @import("model.zig");

const TypeKind = types.TypeKind;
const DataModel = model.DataModel;

/// `rdim_short_type_kind_from_data_model`.
pub fn shortTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32, .llp64, .lp64, .ilp64 => .s16,
        .silp64 => .s64,
    };
}

/// `rdim_unsigned_short_type_kind_from_data_model`.
pub fn unsignedShortTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32, .llp64, .lp64, .ilp64 => .u16,
        .silp64 => .u64,
    };
}

/// `rdim_int_type_from_data_model`.
pub fn intTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32, .llp64, .lp64 => .s32,
        .ilp64, .silp64 => .s64,
    };
}

/// `rdim_unsigned_int_type_from_data_model`.
pub fn unsignedIntTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32, .llp64, .lp64 => .u32,
        .ilp64, .silp64 => .u64,
    };
}

/// `rdim_long_type_kind_from_data_model`.
pub fn longTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32, .llp64 => .s32,
        .lp64, .ilp64, .silp64 => .s64,
    };
}

/// `rdim_unsigned_long_type_kind_from_data_model`.
pub fn unsignedLongTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32, .llp64 => .u32,
        .lp64, .ilp64, .silp64 => .u64,
    };
}

/// `rdim_long_long_type_kind_from_data_model`.
pub fn longLongTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32, .llp64, .lp64, .ilp64, .silp64 => .s64,
    };
}

/// `rdim_unsigned_long_long_type_kind_from_data_model`.
pub fn unsignedLongLongTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32, .llp64, .lp64, .ilp64, .silp64 => .u64,
    };
}

/// `rdim_pointer_size_t_type_kind_from_data_model`.
pub fn pointerSizeTypeKind(m: DataModel) TypeKind {
    return switch (m) {
        .null => .null,
        .ilp32 => .u32,
        .llp64, .lp64, .ilp64, .silp64 => .u64,
    };
}

/// `rdim_data_model_from_os_arch`, with the reference's table: 64-bit
/// Linux is LLP64 there too.
pub fn fromOsArch(os: std.Target.Os.Tag, arch: std.Target.Cpu.Arch) DataModel {
    return switch (os) {
        .windows => switch (arch) {
            .x86, .x86_64 => .llp64,
            else => .null,
        },
        .linux => switch (arch) {
            .x86 => .ilp32,
            .x86_64 => .llp64,
            else => .null,
        },
        .macos => switch (arch) {
            .x86_64 => .lp64,
            else => .null,
        },
        else => .null,
    };
}
