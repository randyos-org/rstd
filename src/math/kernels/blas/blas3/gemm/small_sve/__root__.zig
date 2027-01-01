//! The SVE cores' small-matrix kernels (`kernel/arm64/[sd]gemm_small_kernel_{nn,nt,tn,tt}_sve.c`,
//! with `B0`; `v0.3.34-794-gdbf2c24c9`, BSD-3-Clause, the OpenBLAS Project),
//! for the cores whose `KERNEL` file includes `KERNEL.ARMV8SVE` (`small.zig`'s
//! `.sve` permit). Upstream's blocks: two vectors of rows, then one, then a
//! partial one, by its column groups per form; `B` packed for `nn` and `s`
//! `nt`, `A` for `tn` and `tt`, where upstream packs. Each element is its sum over
//! the depth in order, fused, then `alpha` and `beta` as the generic kernels
//! store them, so the bits match theirs (issue #1315). Upstream `malloc`s its
//! packs; these take a 16 KiB stack buffer and read unpacked where a pack
//! does not fit. Complex keeps the generic kernels, as upstream.

const types = @import("../../../types.zig");
const gk = @import("../kernel/__root__.zig");
const small_kernel = @import("../small_kernel.zig");
const tile = @import("tile.zig");

const BlasLong = types.BlasLong;
const Shape = tile.Shape;

/// The small kernels of `T`: SVE's for real `T`, the generic ones for complex.
pub fn Kernels(comptime T: type, comptime geo: gk.Geometry) type {
    return if (comptime types.isComplex(T)) small_kernel.Kernels(T, geo) else Sve(T);
}

pub const Form = enum { nn, nt, tn, tt };

/// Upstream's column groups by form, widest first, then single columns.
fn groups(comptime T: type, comptime form: Form) []const u8 {
    const d = T == f64;
    return switch (form) {
        .nn, .nt => if (d) &.{ 4, 2 } else &.{4},
        .tn => if (d) &.{ 8, 4, 2 } else &.{ 8, 4 },
        .tt => if (d) &.{ 4, 2 } else &.{ 8, 4 },
    };
}

pub fn Sve(comptime T: type) type {
    const cc = types.kernelCc(T);
    const es = @sizeOf(T);
    return struct {
        pub fn gemm_small_kernel_nn(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemm(.nn, false, .of(m, n, k, a, lda, alpha, b, ldb, beta, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_nt(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemm(.nt, false, .of(m, n, k, a, lda, alpha, b, ldb, beta, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_tn(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemm(.tn, false, .of(m, n, k, a, lda, alpha, b, ldb, beta, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_tt(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemm(.tt, false, .of(m, n, k, a, lda, alpha, b, ldb, beta, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_b0_nn(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemm(.nn, true, .of(m, n, k, a, lda, alpha, b, ldb, 0, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_b0_nt(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemm(.nt, true, .of(m, n, k, a, lda, alpha, b, ldb, 0, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_b0_tn(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemm(.tn, true, .of(m, n, k, a, lda, alpha, b, ldb, 0, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_b0_tt(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemm(.tt, true, .of(m, n, k, a, lda, alpha, b, ldb, 0, c, ldc));
            return 0;
        }

        /// One call's operands.
        const Ops = struct {
            m: usize,
            n: usize,
            k: usize,
            a: [*]const T,
            lda: usize,
            alpha: T,
            b: [*]const T,
            ldb: usize,
            beta: T,
            c: [*]T,
            ldc: usize,

            fn of(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) Ops {
                return .{ .m = @intCast(m), .n = @intCast(n), .k = @intCast(k), .a = a, .lda = @intCast(lda), .alpha = alpha, .b = b, .ldb = @intCast(ldb), .beta = beta, .c = c, .ldc = @intCast(ldc) };
            }
        };

        /// The pack buffer's elements: 16 KiB.
        const pack_len = 16384 / es;

        fn gemm(comptime form: Form, comptime b0: bool, o: Ops) void {
            if (o.m == 0 or o.n == 0) return;
            const vl = tile.lanes(T);
            var buf: [pack_len]T align(64) = undefined;
            switch (form) {
                // `j` outer: `B`'s column group packed once for every row block
                .nn, .nt => {
                    // `dgemm_small_kernel_nt_sve.c` reads `B` in place; the others pack it
                    const pack = (form == .nn or T == f32) and o.m >= 2 * vl and o.n >= 8 and o.k >= 8 and 4 * o.k <= pack_len;
                    var j: usize = 0;
                    inline for (comptime groups(T, form)) |g| {
                        while (j + g <= o.n) : (j += g) {
                            if (pack and g == 4) {
                                packB(form, o, j, &buf);
                                rowBlocks(b0, g, .quad, o, j, @intFromPtr(&buf), 0, 4 * es);
                            } else if (form == .nt and (g * es) % 16 == 0) {
                                rowBlocks(b0, g, .quad, o, j, @intFromPtr(o.b + j), 0, o.ldb * es);
                            } else {
                                const bs = bStride(form, o);
                                rowBlocks(b0, g, .bcast, o, j, @intFromPtr(o.b + j * bs.col), bs.col * es, bs.step * es);
                            }
                        }
                    }
                    const bs = bStride(form, o);
                    while (j < o.n) : (j += 1) rowBlocks(b0, 1, .bcast, o, j, @intFromPtr(o.b + j * bs.col), bs.col * es, bs.step * es);
                },
                // `i` outer: the row block's `A` packed once for every column group
                .tn, .tt => {
                    const pack = o.m >= 2 * vl and o.n >= 8 and 2 * vl * o.k <= pack_len;
                    var i: usize = 0;
                    while (i + 2 * vl <= o.m) : (i += 2 * vl) {
                        if (pack) {
                            packA(o, i, 2 * vl, &buf);
                            colGroups(form, b0, .{ .vecs = 2, .cols = 1, .a = .contig, .b = .bcast, .b0 = b0 }, o, i, 0, .{ .a = @intFromPtr(&buf), .a_step = 2 * vl * es });
                        } else colGroups(form, b0, .{ .vecs = 2, .cols = 1, .a = .gather, .b = .bcast, .b0 = b0 }, o, i, 0, gatherA(o, i, vl));
                    }
                    while (i + vl <= o.m) : (i += vl) colGroups(form, b0, .{ .vecs = 1, .cols = 1, .a = .gather, .b = .bcast, .b0 = b0 }, o, i, 0, gatherA(o, i, vl));
                    if (i < o.m) colGroups(form, b0, .{ .vecs = 1, .tail = true, .cols = 1, .a = .gather, .b = .bcast, .b0 = b0 }, o, i, o.m - i, gatherA(o, i, vl));
                },
            }
        }

        /// `op(B)`'s column `j + c`, depth `l`, as `b[l * step + (j + c) * col]`.
        const Stride = struct { col: usize, step: usize };
        fn bStride(comptime form: Form, o: Ops) Stride {
            return switch (form) {
                .nn, .tn => .{ .col = o.ldb, .step = 1 },
                .nt, .tt => .{ .col = 1, .step = o.ldb },
            };
        }

        /// `op(B)`'s columns `j` to `j + 3`, by depth: `buf[4 l + c]`.
        fn packB(comptime form: Form, o: Ops, j: usize, buf: []T) void {
            const bs = bStride(form, o);
            for (0..o.k) |l| for (0..4) |c| {
                buf[4 * l + c] = o.b[l * bs.step + (j + c) * bs.col];
            };
        }

        /// A transposed `A`'s rows `i` to `i + rows - 1` of `op(A)`, by depth:
        /// `buf[rows l + r]`.
        fn packA(o: Ops, i: usize, rows: usize, buf: []T) void {
            for (0..rows) |r| {
                const col = o.a + (i + r) * o.lda;
                for (0..o.k) |l| buf[rows * l + r] = col[l];
            }
        }

        /// A transposed `A`'s row vectors from `i`, gathered.
        fn gatherA(o: Ops, i: usize, vl: usize) tile.Args {
            return .{ .a = @intFromPtr(o.a + i * o.lda), .a2 = @intFromPtr(o.a + (i + vl) * o.lda), .a_step = es, .lda = o.lda };
        }

        /// `nn`, `nt`: columns `j` to `j + g - 1` of `C`, every row block.
        fn rowBlocks(comptime b0: bool, comptime g: u8, comptime bm: tile.BMode, o: Ops, j: usize, b: usize, b_col: usize, b_step: usize) void {
            const vl = tile.lanes(T);
            const base: tile.Args = .{ .k = o.k, .a = 0, .a_step = o.lda * es, .b = b, .b_col = b_col, .b_step = b_step, .c = 0, .ldc = o.ldc * es };
            var i: usize = 0;
            while (i + 2 * vl <= o.m) : (i += 2 * vl) block(.{ .vecs = 2, .cols = g, .a = .contig, .b = bm, .b0 = b0 }, o, base, i, j, 0);
            while (i + vl <= o.m) : (i += vl) block(.{ .vecs = 1, .cols = g, .a = .contig, .b = bm, .b0 = b0 }, o, base, i, j, 0);
            if (i < o.m) block(.{ .vecs = 1, .tail = true, .cols = g, .a = .contig, .b = bm, .b0 = b0 }, o, base, i, j, o.m - i);
        }

        inline fn block(comptime s: Shape, o: Ops, base: tile.Args, i: usize, j: usize, rows: usize) void {
            var x = base;
            x.a = @intFromPtr(o.a + i);
            x.c = @intFromPtr(o.c + i + j * o.ldc);
            x.rows = rows;
            tile.run(T, s, x, o.alpha, o.beta);
        }

        /// `tn`, `tt`: rows from `i` (the shape `s` names their vectors and
        /// how `A` is read, through `ax`), every column group.
        fn colGroups(comptime form: Form, comptime b0: bool, comptime s: Shape, o: Ops, i: usize, rows: usize, ax: tile.Args) void {
            const bs = bStride(form, o);
            var x = ax;
            x.k = o.k;
            x.ldc = o.ldc * es;
            x.rows = rows;
            var j: usize = 0;
            inline for (comptime groups(T, form)) |g| {
                const sg = comptime cols(s, g, if (form == .tt and (g * es) % 16 == 0) .quad else .bcast, b0);
                while (j + g <= o.n) : (j += g) {
                    x.b = @intFromPtr(o.b + j * bs.col);
                    x.b_col = bs.col * es;
                    x.b_step = bs.step * es;
                    x.c = @intFromPtr(o.c + i + j * o.ldc);
                    tile.run(T, sg, x, o.alpha, o.beta);
                }
            }
            const s1 = comptime cols(s, 1, .bcast, b0);
            while (j < o.n) : (j += 1) {
                x.b = @intFromPtr(o.b + j * bs.col);
                x.b_col = 0;
                x.b_step = bs.step * es;
                x.c = @intFromPtr(o.c + i + j * o.ldc);
                tile.run(T, s1, x, o.alpha, o.beta);
            }
        }

        /// The shape `s` at `g` columns, read as `b`.
        fn cols(s: Shape, g: u8, b: tile.BMode, b0: bool) Shape {
            var r = s;
            r.cols = g;
            r.b = b;
            r.b0 = b0;
            return r;
        }
    };
}
