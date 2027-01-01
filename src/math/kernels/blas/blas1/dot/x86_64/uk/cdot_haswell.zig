//! `cdot` block kernel, the assembly as written, from OpenBLAS `kernel/x86_64/cdot_microk_haswell-2.c` (`v0.3.34-794-gdbf2c24c9`); converted by `tools/blas_asm` (retired: issue #618) and maintained by hand. One 32-byte result store, not two of 16, so the driver's load of it forwards (#1662).

pub noinline fn cdot_kernel_16(n_in: isize, x: [*]f32, y: [*]f32, dot: [*]f32) void {
    var n = n_in;
    var i: isize = 0;
    asm volatile (
        \\vzeroupper
        \\        vxorps          %%ymm0, %%ymm0, %%ymm0
        \\        vxorps          %%ymm1, %%ymm1, %%ymm1
        \\        vxorps          %%ymm2, %%ymm2, %%ymm2
        \\        vxorps          %%ymm3, %%ymm3, %%ymm3
        \\        vxorps          %%ymm4, %%ymm4, %%ymm4
        \\        vxorps          %%ymm5, %%ymm5, %%ymm5
        \\        vxorps          %%ymm6, %%ymm6, %%ymm6
        \\        vxorps          %%ymm7, %%ymm7, %%ymm7
        \\        .p2align 4
        \\        1:
        \\        vmovups                  (%[x],%[i],4), %%ymm8
        \\        vmovups                32(%[x],%[i],4), %%ymm9
        \\        vmovups                  (%[y],%[i],4), %%ymm12
        \\        vmovups                32(%[y],%[i],4), %%ymm13
        \\        vmovups                64(%[x],%[i],4), %%ymm10
        \\        vmovups                96(%[x],%[i],4), %%ymm11
        \\        vmovups                64(%[y],%[i],4), %%ymm14
        \\        vmovups                96(%[y],%[i],4), %%ymm15
        \\        vfmadd231ps       %%ymm8 , %%ymm12, %%ymm0
        \\        vfmadd231ps       %%ymm9 , %%ymm13, %%ymm1
        \\        vpermilps      $0xb1 , %%ymm12, %%ymm12
        \\        vpermilps      $0xb1 , %%ymm13, %%ymm13
        \\        vfmadd231ps       %%ymm10, %%ymm14, %%ymm2
        \\        vfmadd231ps       %%ymm11, %%ymm15, %%ymm3
        \\        vpermilps      $0xb1 , %%ymm14, %%ymm14
        \\        vpermilps      $0xb1 , %%ymm15, %%ymm15
        \\        vfmadd231ps       %%ymm8 , %%ymm12, %%ymm4
        \\        addq            $32 , %[i]
        \\        vfmadd231ps       %%ymm9 , %%ymm13, %%ymm5
        \\        vfmadd231ps       %%ymm10, %%ymm14, %%ymm6
        \\        subq            $16 , %[n]
        \\        vfmadd231ps       %%ymm11, %%ymm15, %%ymm7
        \\        jnz             1b
        \\        vaddps        %%ymm0, %%ymm1, %%ymm0
        \\        vaddps        %%ymm2, %%ymm3, %%ymm2
        \\        vaddps        %%ymm0, %%ymm2, %%ymm0
        \\        vaddps        %%ymm4, %%ymm5, %%ymm4
        \\        vaddps        %%ymm6, %%ymm7, %%ymm6
        \\        vaddps        %%ymm4, %%ymm6, %%ymm4
        \\        vextractf128 $1 , %%ymm0 , %%xmm1
        \\        vextractf128 $1 , %%ymm4 , %%xmm5
        \\        vaddps        %%xmm0, %%xmm1, %%xmm0
        \\        vaddps        %%xmm4, %%xmm5, %%xmm4
        \\        vinsertf128  $1 , %%xmm4 , %%ymm0 , %%ymm0
        \\        vmovups       %%ymm0,    (%[dot])
        \\        vzeroupper
        : [i] "+r" (i),
          [n] "+r" (n),
        : [x] "r" (x),
          [y] "r" (y),
          [dot] "r" (dot),
        : .{ .cc = true, .ymm0 = true, .ymm1 = true, .ymm2 = true, .ymm3 = true, .ymm4 = true, .ymm5 = true, .ymm6 = true, .ymm7 = true, .ymm8 = true, .ymm9 = true, .ymm10 = true, .ymm11 = true, .ymm12 = true, .ymm13 = true, .ymm14 = true, .ymm15 = true, .memory = true });
}
