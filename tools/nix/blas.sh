#!/usr/bin/env bash
# blas.sh <system> <nixpkgs rev> [<bench nix dir> [<out dir>]]: nixpkgs' prebuilt OpenBLAS and BLIS (cache only, --max-jobs 0) for
# blas_bench, and with the nix dir the reference binaries (tools/blasbench/readme.md). Linux: a newc cpio of their closure on stdout,
# /flyoff/lib*.so and glibc's loader; Darwin, or Linux with an out dir (a native Linux host, issue #1397): links under the out dir
# (Darwin's default /tmp/rstd-blas/<system>), paths printed, Linux's with glibc's loader as `ld.so`. $EIGEN_MCPU overrides the Eigen
# shim's CPU. Run on the Nix machine by tools/ssh_test.zig, or there by tools/blasbench/flyoff.sh.
set -euo pipefail
sys=$1
np=github:NixOS/nixpkgs/$2
bench=${3:-}
outdir=${4:-}
export PATH="/nix/var/nix/profiles/default/bin:$PATH"

# openblasCompat: 32-bit integers (plain openblas is ILP64 on x86_64-linux);
# nixpkgs builds BLIS for x86_64-linux only
pkgs=(openblasCompat)
if [ "$sys" = x86_64-linux ]; then pkgs+=(blis); fi
if [ -n "$bench" ]; then pkgs+=(lapack-reference); fi
# the store path of package $1; $2 an out-link (a GC root), else none
real() {
  local link=(--no-link)
  if [ $# -gt 1 ]; then link=(--out-link "$2"); fi
  nix build --max-jobs 0 --print-out-paths "${link[@]}" "$np#legacyPackages.$sys.$1.out"
}
# the Eigen shim for $sys, built here by nixpkgs' Zig; $1 an out-link, else none.
# The CPU is the flyoff host's for each system (readme.md).
eigen() {
  local link=(--no-link) here target mcpu
  if [ $# -gt 0 ]; then link=(--out-link "$1"); fi
  here=$(nix eval --impure --raw --expr builtins.currentSystem)
  case $sys in
  x86_64-linux) target=x86_64-linux-gnu mcpu=znver3 ;;
  aarch64-linux) target=aarch64-linux-gnu mcpu=apple_m1 ;;
  aarch64-darwin) target=aarch64-macos mcpu=apple_m1 ;;
  *)
    echo "blas.sh: no Eigen target for $sys" >&2
    return 2
    ;;
  esac
  mcpu=${EIGEN_MCPU:-$mcpu}
  nix build --impure --print-out-paths "${link[@]}" --expr \
    "(builtins.getFlake \"$np\").legacyPackages.$here.callPackage (/. + \"$bench/eigen.nix\") { target = \"$target\"; mcpu = \"$mcpu\"; }"
}
# AOCL-libFLAME naming its AOCL-BLAS (`libflame.nix`, issue #1398), built here
# from $sys's cached packages; $1 an out-link, else none
flame() {
  local link=(--no-link) here
  if [ $# -gt 0 ]; then link=(--out-link "$1"); fi
  real amd-libflame > /dev/null && real amd-blis > /dev/null || return 1
  here=$(nix eval --impure --raw --expr builtins.currentSystem)
  nix build --impure --print-out-paths "${link[@]}" --expr \
    "let np = builtins.getFlake \"$np\"; t = np.legacyPackages.$sys; in np.legacyPackages.$here.callPackage (/. + \"$bench/libflame.nix\") { inherit (t) amd-libflame amd-blis; target = \"x86_64-linux-gnu\"; }"
}
# OpenBLAS with its AVX-512 kernels, which nixpkgs' leaves out
# (`enableAVX512 ? false`), with its bfloat16 routines (`sbgemm`, #1436):
# built here, for a host that has them (#1398)
openblas512() {
  nix build --impure --print-out-paths --out-link "$1" --expr \
    "let t = (builtins.getFlake \"$np\").legacyPackages.$sys; in (t.openblasCompat.override { enableAVX512 = true; }).overrideAttrs (o: { cmakeFlags = o.cmakeFlags ++ [ \"-DBUILD_BFLOAT16:BOOL=TRUE\" ]; })"
}

case $sys in
*-darwin) [ -n "$outdir" ] || outdir=/tmp/rstd-blas/$sys ;;
esac
if [ -n "$outdir" ]; then
  out=$outdir
  mkdir -p "$out"
  # a native host (#1398): AOCL-BLAS in BLIS's place on AMD, as upstream
  # BLIS 2.1 runs its generic kernels on Zen 5; OpenBLAS's AVX-512 kernels
  # where the CPU has them
  native=
  case $sys in *-linux) native=1 ;; esac
  if [ -n "$native" ] && [ "$sys" = x86_64-linux ] && grep -q AuthenticAMD /proc/cpuinfo; then pkgs=("${pkgs[@]/#blis/amd-blis}"); fi
  for p in "${pkgs[@]}"; do
    if [ "$p" = openblasCompat ] && [ -n "$native" ] && grep -qw avx512f /proc/cpuinfo; then
      s=$(openblas512 "$out/$p")
    else
      s=$(real "$p" "$out/$p")
    fi
    echo "$p: $out/$p -> $s"
  done
  if [ -n "$bench" ]; then
    s=$(eigen "$out/eigen")
    echo "eigen: $out/eigen -> $s"
    if [ "$sys" = x86_64-linux ]; then
      if s=$(flame "$out/libflame"); then
        echo "libflame: $out/libflame -> $s"
      else
        echo "blas.sh: amd-libflame or amd-blis is not in the binary cache; libFLAME's column is skipped" >&2
      fi
    fi
  fi
  # NixOS has no /lib64 loader: the bench runs under nixpkgs' glibc's
  case $sys in
  *-linux)
    s=$(real glibc "$out/glibc")
    ln -sfn "$s/lib/$(cd "$s/lib" && ls ld-linux-*.so.*)" "$out/ld.so"
    echo "ld.so: $out/ld.so -> $(readlink "$out/ld.so")"
    ;;
  esac
  exit 0
fi

case $sys in
x86_64-linux) ld=lib64/ld-linux-x86-64.so.2 ;;
aarch64-linux) ld=lib/ld-linux-aarch64.so.1 ;;
*)
  echo "blas.sh: no loader path for $sys" >&2
  exit 2
  ;;
esac
roots=()
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/flyoff" "$t/${ld%/*}"
# each package's root, and its library under /flyoff
link() { # <store path> <library in its lib/> <name under /flyoff>
  roots+=("$1")
  ln -s "$1/lib/$2" "$t/flyoff/$3"
}
# (assigned first: `set -e` sees a failed substitution only there)
p=$(real openblasCompat)
link "$p" libopenblas.so libopenblas.so
if [ "$sys" = x86_64-linux ]; then
  p=$(real blis)
  link "$p" libblis.so libblis.so
fi
if [ -n "$bench" ]; then
  p=$(real lapack-reference)
  link "$p" liblapack.so liblapack.so
  p=$(eigen)
  link "$p" libeigen_shim.so libeigen.so
  if [ "$sys" = x86_64-linux ]; then
    if p=$(flame); then
      link "$p" libflame.so libflame.so
    else
      echo "blas.sh: amd-libflame or amd-blis is not in the binary cache; libFLAME's column is skipped" >&2
    fi
  fi
fi
glibc=$(real glibc)
roots+=("$glibc")
ln -s "$glibc/lib/${ld##*/}" "$t/$ld"

# directories before what they hold, names relative to /
{
  printf 'nix\nnix/store\n'
  for s in $(nix-store -qR "${roots[@]}"); do
    printf '%s\n' "${s#/}"
    if [ -d "$s/lib" ]; then
      printf '%s\n' "${s#/}/lib"
      (cd / && find "${s#/}/lib" -maxdepth 1 \( -type f -o -type l \) -name '*.so*')
    fi
  done
} | (cd / && cpio -o -H newc 2>/dev/null)
(cd "$t" && find flyoff "${ld%%/*}" | cpio -o -H newc 2>/dev/null)
