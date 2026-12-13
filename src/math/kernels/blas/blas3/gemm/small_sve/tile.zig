//! One block of `C` for the SVE small kernels (`__root__.zig`): one or two
//! vectors of rows by `cols` columns, summed over the depth in one `asm`
//! loop, then stored as upstream's `VECTOR_STORE`: `alpha*sum`, then fused
//! with `beta*C` (`svmla_m`), or `alpha*sum` alone under `B0`. Zig has no SVE
//! intrinsics, so each block's loop is the one the intrinsics stand for, as
//! `blas1/axpy/arm64/sve.zig` does.
//!
//! Registers: `B` in `z0` to `z7` (an indexed `fmla` takes its `.s` operand
//! from those), sums in `z8` to `z23`, `A` in `z24` and `z25`, `alpha` and
//! `beta` in `z26` and `z27`, the gather index in `z28`, `C` in `z29`.

const std = @import("std");
const streaming = @import("../sme2/streaming.zig");

const line = streaming.line;

/// How a block reads `op(A)`'s rows: one vector load per row vector and
/// depth step (`contig`: `A` untransposed, or packed), or a gather down a
/// transposed `A`'s columns (`gather`, upstream's `GATHER_LOAD_A`).
pub const AMode = enum { contig, gather };

/// How a block reads `op(B)`'s row at each depth: one quadword per four
/// (`s`) or two (`d`) columns, replicated, under an indexed `fmla`
/// (`quad`: contiguous columns, upstream's `QUADWORD_LOAD_B`), or one
/// broadcast per column (`bcast`, `BROADCAST_LOAD_B`).
pub const BMode = enum { quad, bcast };

pub const Shape = struct {
    /// Row vectors: 1 or 2.
    vecs: u8,
    /// Whether the last row vector is partial (`rows` rows; one vector only).
    tail: bool = false,
    cols: u8,
    a: AMode,
    b: BMode,
    /// `C` is not read (upstream's `B0` build).
    b0: bool,
};

/// A block's operands. Strides and steps in bytes; `a2` is the second row
/// vector's base under `gather`; `lda` the gather's index step, in elements.
pub const Args = struct {
    k: usize = 0,
    a: usize = 0,
    a2: usize = 0,
    a_step: usize = 0,
    lda: usize = 0,
    b: usize = 0,
    b_col: usize = 0,
    b_step: usize = 0,
    c: usize = 0,
    ldc: usize = 0,
    rows: usize = 0,
};

/// Runs the block `s` of `T` (`f32` or `f64`).
pub inline fn run(comptime T: type, comptime s: Shape, x: Args, alpha: T, beta: T) void {
    asm volatile (template(T, s)
        :
        : [k] "r" (x.k),
          [a] "r" (x.a),
          [a2] "r" (x.a2),
          [astep] "r" (x.a_step),
          [lda] "r" (x.lda),
          [b] "r" (x.b),
          [bcol] "r" (x.b_col),
          [bstep] "r" (x.b_step),
          [c] "r" (x.c),
          [ldc] "r" (x.ldc),
          [rows] "r" (x.rows),
          [alpha] "w" (alpha),
          [beta] "w" (beta),
        : clobbers);
}

/// What a block overwrites; `z8` to `z15` hold `d8` to `d15`, which the
/// caller keeps.
const clobbers: std.lang.assembly.Clobbers = .{ .x9 = true, .x10 = true, .x11 = true, .x12 = true, .x13 = true, .x14 = true, .x15 = true, .x16 = true, .x17 = true, .x19 = true, .x20 = true, .x21 = true, .z0 = true, .z1 = true, .z2 = true, .z3 = true, .z4 = true, .z5 = true, .z6 = true, .z7 = true, .z8 = true, .z9 = true, .z10 = true, .z11 = true, .z12 = true, .z13 = true, .z14 = true, .z15 = true, .z16 = true, .z17 = true, .z18 = true, .z19 = true, .z20 = true, .z21 = true, .z22 = true, .z23 = true, .z24 = true, .z25 = true, .z26 = true, .z27 = true, .z28 = true, .z29 = true, .d8 = true, .d9 = true, .d10 = true, .d11 = true, .d12 = true, .d13 = true, .d14 = true, .d15 = true, .p0 = true, .p1 = true, .p2 = true, .nzcv = true, .memory = true };

/// `B`'s column pointers under `bcast`, `x11` to `x17` and `x19` (never
/// `x18`, the platform register).
const bptr = [_][]const u8{ "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x19" };

fn template(comptime T: type, comptime s: Shape) []const u8 {
    @setEvalBranchQuota(2_000_000);
    if (s.vecs != 1 and s.vecs != 2) @compileError("one or two row vectors");
    if (s.tail and s.vecs != 1) @compileError("a partial block is one vector");
    if (s.cols == 0 or s.cols > 8) @compileError("one to eight columns");
    const d = T == f64;
    // element suffix, size letter for loads, scalar register letter, gather extend
    const e = if (d) "d" else "s";
    const ld = if (d) "d" else "w";
    const ext = if (d) "lsl #3" else "uxtw #2";
    // values a quadword holds
    const per_q: usize = if (d) 2 else 4;
    if (s.b == .quad and s.cols % per_q != 0) @compileError("whole quadwords of columns");
    // assembles in any aarch64 object; runs only on an SVE core
    var t: []const u8 = ".arch_extension sve\n";
    t = t ++ line("ptrue p0.{s}", .{e});
    if (s.tail) {
        t = t ++ line("whilelt p1.{s}, xzr, %[rows]", .{e});
    } else {
        t = t ++ line("ptrue p1.{s}", .{e});
        t = t ++ line("ptrue p2.{s}", .{e});
    }
    t = t ++ line("mov z26.{s}, %[alpha:{s}]", .{ e, e });
    t = t ++ line("mov z27.{s}, %[beta:{s}]", .{ e, e });
    for (0..s.vecs * s.cols) |r| t = t ++ line("dup z{d}.{s}, #0", .{ 8 + r, e });
    t = t ++ line("mov x9, %[a]", .{});
    if (s.a == .gather) {
        t = t ++ line("mov x10, %[a2]", .{});
        t = t ++ line("index z28.{s}, #0, %[lda:{s}]", .{ e, if (d) "x" else "w" });
    }
    switch (s.b) {
        .quad => t = t ++ line("mov x11, %[b]", .{}),
        .bcast => {
            t = t ++ line("mov x11, %[b]", .{});
            for (1..s.cols) |c| t = t ++ line("add {s}, {s}, %[bcol]", .{ bptr[c], bptr[c - 1] });
        },
    }
    t = t ++ line("mov x20, %[k]", .{});
    t = t ++ line("cbz x20, 2f", .{});
    t = t ++ "1:\n";
    // `op(A)`'s rows at this depth
    for (0..s.vecs) |v| switch (s.a) {
        .contig => t = t ++ line("ld1{s} {{z{d}.{s}}}, p{d}/z, [x9, #{d}, mul vl]", .{ ld, 24 + v, e, 1 + v, v }),
        .gather => t = t ++ line("ld1{s} {{z{d}.{s}}}, p{d}/z, [{s}, z28.{s}, {s}]", .{ ld, 24 + v, e, 1 + v, if (v == 0) "x9" else "x10", e, ext }),
    };
    // `op(B)`'s row, and the products
    switch (s.b) {
        .quad => {
            for (0..s.cols / per_q) |q| t = t ++ line("ld1rq{s} {{z{d}.{s}}}, p0/z, [x11, #{d}]", .{ ld, q, e, 16 * q });
            for (0..s.vecs) |v| for (0..s.cols) |c| {
                t = t ++ line("fmla z{d}.{s}, z{d}.{s}, z{d}.{s}[{d}]", .{ 8 + v * s.cols + c, e, 24 + v, e, c / per_q, e, c % per_q });
            };
        },
        .bcast => {
            for (0..s.cols) |c| t = t ++ line("ld1r{s} {{z{d}.{s}}}, p0/z, [{s}]", .{ ld, c, e, bptr[c] });
            for (0..s.vecs) |v| for (0..s.cols) |c| {
                t = t ++ line("fmla z{d}.{s}, p0/m, z{d}.{s}, z{d}.{s}", .{ 8 + v * s.cols + c, e, 24 + v, e, c, e });
            };
        },
    }
    t = t ++ line("add x9, x9, %[astep]", .{});
    if (s.a == .gather) t = t ++ line("add x10, x10, %[astep]", .{});
    switch (s.b) {
        .quad => t = t ++ line("add x11, x11, %[bstep]", .{}),
        .bcast => for (0..s.cols) |c| {
            t = t ++ line("add {s}, {s}, %[bstep]", .{ bptr[c], bptr[c] });
        },
    }
    t = t ++ line("subs x20, x20, #1", .{});
    t = t ++ line("b.ne 1b", .{});
    t = t ++ "2:\n";
    // the stores, column by column
    t = t ++ line("mov x21, %[c]", .{});
    for (0..s.cols) |c| {
        for (0..s.vecs) |v| {
            const z = 8 + v * s.cols + c;
            t = t ++ line("fmul z{d}.{s}, p{d}/m, z{d}.{s}, z26.{s}", .{ z, e, 1 + v, z, e, e });
            if (!s.b0) {
                t = t ++ line("ld1{s} {{z29.{s}}}, p{d}/z, [x21, #{d}, mul vl]", .{ ld, e, 1 + v, v });
                t = t ++ line("fmla z{d}.{s}, p{d}/m, z29.{s}, z27.{s}", .{ z, e, 1 + v, e, e });
            }
            t = t ++ line("st1{s} {{z{d}.{s}}}, p{d}, [x21, #{d}, mul vl]", .{ ld, z, e, 1 + v, v });
        }
        if (c + 1 < s.cols) t = t ++ line("add x21, x21, %[ldc]", .{});
    }
    return t;
}

/// Elements of `T` in one SVE vector: `cntw`, `cntd`.
pub inline fn lanes(comptime T: type) usize {
    return asm volatile (".arch_extension sve\n" ++ (if (T == f64) "cntd %[n]" else "cntw %[n]")
        : [n] "=r" (-> usize),
    );
}
