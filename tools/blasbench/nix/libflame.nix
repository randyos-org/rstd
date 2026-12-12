# AOCL-libFLAME with its BLAS: nixpkgs' `libflame.so` leaves its `cblas_*`
# undefined and names no BLAS, as AOCL loads AOCL-BLAS beside it. This copy
# names AOCL-BLAS (`amd-blis`), so `dlopen` resolves them in its own scope
# and the bench's other libraries keep theirs (issue #1398). libFLAME 5.3.2
# also takes `?gemmtr_` (LAPACK 3.12.1's name for `?gemmt_`), which nixpkgs'
# AOCL-BLAS 5.1 lacks: `libgemmtr.so` jumps each to its `?gemmt_`, all
# arguments as they are. Built by nixpkgs' Zig for Zig target `target`, on
# whatever system builds it. tools/nix/blas.sh builds it.
{
  stdenvNoCC,
  zig,
  patchelf,
  amd-libflame,
  amd-blis,
  target,
}:
stdenvNoCC.mkDerivation {
  pname = "rstd-bench-libflame";
  inherit (amd-libflame) version;
  dontUnpack = true;
  nativeBuildInputs = [
    zig
    patchelf
  ];
  buildPhase = ''
    runHook preBuild
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-global ZIG_LOCAL_CACHE_DIR=$TMPDIR/zig-local
    blis=$(cd ${amd-blis}/lib && ls libblis-mt.so.* | sort | head -1)
    {
      printf '.text\n'
      for p in s d c z; do
        printf '.globl %sgemmtr_\n.type %sgemmtr_, @function\n%sgemmtr_:\n  jmp %sgemmt_@PLT\n' $p $p $p $p
      done
      printf '.section .note.GNU-stack,"",@progbits\n'
    } > gemmtr.S
    zig cc -target ${target} -shared -fPIC gemmtr.S -o libgemmtr.so ${amd-blis}/lib/$blis -Wl,-rpath,${amd-blis}/lib
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm755 libgemmtr.so $out/lib/libgemmtr.so
    install -Dm755 ${amd-libflame}/lib/libflame.so $out/lib/libflame.so
    patchelf --add-needed "$blis" --add-needed libgemmtr.so --add-rpath ${amd-blis}/lib:$out/lib $out/lib/libflame.so
    runHook postInstall
  '';
  dontFixup = true;
}
