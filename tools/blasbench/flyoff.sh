#!/usr/bin/env bash
# `flyoff.sh zen3 <OpenBLAS dll>`, `flyoff.sh m6 [--collect]` or `flyoff.sh linux <ssh alias> [--collect]`: the flyoff's timing runs
# under the timing rule (readme.md), from the rstd root under MSYS2's bash ($ZIG, $MAC default macmini-m6); `flyoff.sh native` is the
# Linux host's own run, which `linux` starts there. `flyoff.sh run <macos|windows> <dir> <name>:<sections>:<command>...`
# is each host's engine: <command> in <dir> with `@` as the sections, output to runs/<name>-<i>.log. `FLYOFF_OWN="inline sparse"` makes `m6` run those sections, threaded `lapack` with and without Accelerate and `l1`, in place of the flyoff; `FLYOFF_AA=1` makes any host run only the A/A calibration (`--aa`, one thread, #1399). `FLYOFF_ARMPL=<dir on the Mac>` races Arm Performance Libraries in `m6`'s VM (#1423); `flyoff.sh armpl <dir> <nixpkgs rev>` prints its cpio. From the R4 runs' script (2026-10-29).
set -u
here=$(cd "$(dirname "$0")" && pwd)
zig=${ZIG:-zig}
mac=${MAC:-macmini-m6}
say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "$D/progress.log"; }
TAB=$(printf '\t')

# ---- the idle rule, per OS

# one idle check, a line in poll.log; 0 when idle
idle_macos() {
  local q l out procs top5 maxp lim why
  q=$(ps -Ao comm= | grep -c qemu-system)
  l=$(sysctl -n vm.loadavg | awk '{print $2}')
  out=$(top -l 2 -s 5 -o cpu -n 14 -stats pid,command,cpu | awk '/^PID/{n++; next} n==2')
  procs=$(echo "$out" | awk 'NF>=3 {cpu=$NF; $1=""; $NF=""; sub(/^ +/,""); sub(/ +$/,""); print cpu "\t" $0}' | awk -F '\t' '$2!="top" && $2 !~ /^sshd/' | sort -t "$TAB" -k1,1 -g -r)
  top5=$(echo "$procs" | head -5 | awk -F '\t' '{printf "%s %s; ", $2, $1}')
  # the user keeps Activity Monitor open: it and sysmond are out of the 15%
  # test, their share added to the load limit
  maxp=$(echo "$procs" | awk -F '\t' '$2 !~ /^(Activity Monitor|sysmond)$/' | head -1 | cut -f1)
  lim=$(echo "$procs" | awk -F '\t' '$2 ~ /^(Activity Monitor|sysmond)$/ {s+=$1} END{printf "%.2f", 2+s/100}')
  why=""
  [ "$q" != 0 ] && why="${why}qemu "
  awk -v l="$l" -v m="$lim" 'BEGIN{exit !(l>=m)}' && why="${why}load "
  awk -v t="${maxp:-0}" 'BEGIN{exit !(t>15)}' && why="${why}proc "
  local st=IDLE
  [ -n "$why" ] && st="BUSY(${why% })"
  echo "$(date '+%Y-%m-%d %H:%M:%S') load=$l (under $lim) qemu=$q top5=[${top5%; }] $st $1" >> "$D/poll.log"
  [ -z "$why" ]
}

# Windows' per-process CPU (% of one core) and processor queue over 5 s, as
# "<cpu>\t<name>" lines and a last "queue\t<length>" line
win_sample() {
  typeperf '\Process(*)\% Processor Time' '\System\Processor Queue Length' -si 5 -sc 2 2>/dev/null | tr -d '\r' | awk -F '","' '
    /^"\(PDH-CSV/ { for (i = 2; i <= NF; i++) { h = $i; gsub(/"/, "", h); if (h ~ /Processor Queue/) name[i] = "queue"; else { sub(/.*Process\(/, "", h); sub(/\).*/, "", h); name[i] = h } } next }
    /^"[0-9]/ { last = $0 }
    END { n = split(last, v, "\",\""); for (i = 2; i <= n; i++) { x = v[i]; gsub(/"/, "", x); if (name[i] == "queue") q = x; else if (name[i] != "_Total" && name[i] != "Idle") printf "%.1f\t%s\n", x, name[i] } printf "queue\t%s\n", q }'
}

# a workstation in use is never quiet (#1395): a run waits only for another
# QEMU or the other processes passing 4 cores together; this script's tools
# are left out
idle_windows() {
  local q s procs top5 sum ql why
  q=$(tasklist //FO CSV //NH 2>/dev/null | grep -ci '^"qemu-system')
  s=$(win_sample)
  ql=$(echo "$s" | awk -F '\t' '$1=="queue"{print $2}')
  procs=$(echo "$s" | awk -F '\t' '$1!="queue" && $2 !~ /^(typeperf|bash|sh|ssh|conhost|tasklist|awk|Taskmgr)(#[0-9]+)?$/' | sort -t "$TAB" -k1,1 -g -r)
  top5=$(echo "$procs" | head -5 | awk -F '\t' '{printf "%s %s; ", $2, $1}')
  sum=$(echo "$procs" | awk -F '\t' '{s+=$1} END{printf "%.0f", s}')
  why=""
  [ "$q" != 0 ] && why="${why}qemu "
  [ "${sum:-0}" -gt 400 ] && why="${why}others "
  local st=IDLE
  [ -n "$why" ] && st="BUSY(${why% })"
  echo "$(date '+%Y-%m-%d %H:%M:%S') queue=$ql others=$sum qemu=$q top5=[${top5%; }] $st $1" >> "$D/poll.log"
  [ -z "$why" ]
}

# Linux's per-process CPU (% of one core) over 5 s, as "<cpu>\t<name>" lines,
# busiest first
lin_sample() {
  top -b -n 2 -d 5 -w 200 | awk '/^top -/ {n++; next} n==2 && $1 ~ /^[0-9]+$/ && $9 > 0 && $12 != "top" {print $9 "\t" $12}' | sort -t "$TAB" -k1,1 -g -r
}

# a native Linux host (#1397): macOS's rule, from /proc/loadavg and top;
# atopweb, a monitoring service that stays, is out of the 15% test, its
# share added to the load limit
idle_linux() {
  local q l procs top5 maxp lim why
  q=$(pgrep -c qemu-system || true)
  l=$(cut -d ' ' -f1 /proc/loadavg)
  procs=$(lin_sample | awk -F '\t' '$2 !~ /^(sshd|sshd-session|bash)$/')
  top5=$(echo "$procs" | head -5 | awk -F '\t' '{printf "%s %s; ", $2, $1}')
  maxp=$(echo "$procs" | awk -F '\t' '$2 != "atopweb"' | head -1 | cut -f1)
  lim=$(echo "$procs" | awk -F '\t' '$2 == "atopweb" {s+=$1} END{printf "%.2f", 2+s/100}')
  why=""
  [ "${q:-0}" != 0 ] && why="${why}qemu "
  awk -v l="$l" -v m="$lim" 'BEGIN{exit !(l>=m)}' && why="${why}load "
  awk -v t="${maxp:-0}" 'BEGIN{exit !(t>15)}' && why="${why}proc "
  local st=IDLE
  [ -n "$why" ] && st="BUSY(${why% })"
  echo "$(date '+%Y-%m-%d %H:%M:%S') load=$l (under $lim) qemu=$q top5=[${top5%; }] $st $1" >> "$D/poll.log"
  [ -z "$why" ]
}

waitidle() { until "idle_$rule" "$1"; do sleep 30; done; }

snap() {
  echo "$1 $(date '+%Y-%m-%d %H:%M:%S %Z')"
  if [ "$rule" = macos ]; then
    uptime
    top -l 2 -s 5 -n 8 -o cpu -stats command,cpu | tail -9
    echo "QEMU $(ps -Ao comm= | grep -c qemu-system)"
  elif [ "$rule" = linux ]; then
    uptime
    lin_sample | head -9
    echo "QEMU $(pgrep -c qemu-system || true)"
  else
    win_sample | sort -t "$TAB" -k1,1 -g -r | head -9
    echo "QEMU $(tasklist //FO CSV //NH 2>/dev/null | grep -ci '^"qemu-system')"
  fi
}

# one line in the watch file when another process is over 15% of a core (a
# brief spike does not move a best-of-batches time) or another
# QEMU runs; $1 the QEMUs the run itself starts
watch1() {
  if [ "$rule" = macos ]; then
    ps -Ao pcpu=,comm= | awk -v own="$1" -v t="$(date +%H:%M:%S)" '{c=$2; sub(/.*\//,"",c)} c ~ /^qemu-system/ {q++} $1>15 && c !~ /^(blas_bench|qemu-system|sshd|nix|Activity|sysmond|ps$)/ {s=s c "=" $1 " "} END {if (q>own) s=s "qemu=" q; if (s!="") print t, s}'
  elif [ "$rule" = linux ]; then
    # the bench under its loader: `ld.so`, or the alone run's `ld-linux-*` (#1402)
    lin_sample | awk -F '\t' -v own="$1" -v t="$(date +%H:%M:%S)" '$2 ~ /^qemu-system/ {q++} $1>15 && $2 !~ /^(blas_bench|ld\.so|ld-linux.*|qemu-system|atopweb|sshd|sshd-session|bash)$/ {s=s $2 "=" $1 " "} END {if (q>own) s=s "qemu=" q; if (s!="") print t, s}'
  else
    win_sample | awk -F '\t' -v own="$1" -v t="$(date +%H:%M:%S)" '$1=="queue"{next} $2 ~ /^qemu-system/ {q++} $1>15 && $2 !~ /^(blas_bench|qemu-system|typeperf|bash|sh|ssh|conhost|tasklist|awk|Taskmgr)(#[0-9]+)?$/ {s=s $2 "=" $1 " "} END {if (q>own) s=s "qemu=" q; if (s!="") print t, s}'
  fi
}

# one run: name sections command
one() {
  local name=$1 secs=$2 cmd=$3 t pid wpid kpid rc start tok w own=0
  case $cmd in *qemu-system*) own=1 ;; esac
  # a restarted session keeps the runs it finished
  if grep -qx 'rc=0 secs=[0-9]*' "$R/$name.after" 2> /dev/null; then
    say "kept $name"
    return 0
  fi
  for t in 1 2 3 4; do
    waitidle "(before $name)"
    say "start $name try $t: $secs"
    snap BEFORE > "$R/$name.before" 2>&1
    : > "$R/$name.watch"
    # the watch and the timer stop with this try's marker: MSYS2's kill can
    # miss a subshell waiting on a Windows process, and an orphaned watch
    # wrote into later runs' files
    tok="$R/.$name.$t.running"
    touch "$tok"
    (while [ -e "$tok" ]; do
      w=$(watch1 "$own")
      [ -e "$tok" ] && [ -n "$w" ] && echo "$w" >> "$R/$name.watch"
      sleep 20
    done) &
    wpid=$!
    start=$(date +%s)
    (cd "$D" && eval "${cmd//@/$secs}") > "$R/$name.log" 2>&1 < /dev/null &
    pid=$!
    (sleep 7200 && [ -e "$tok" ] && kill $pid) 2> /dev/null &
    kpid=$!
    wait $pid
    rc=$?
    rm -f "$tok"
    # QEMU exits 0 whatever the bench does; the guest's init tells
    if [ $own = 1 ] && [ $rc = 0 ] && ! grep -q '^linuxtest: /test exited 0' "$R/$name.log"; then rc=1; fi
    kill $kpid $wpid 2> /dev/null
    wait $kpid $wpid 2> /dev/null
    {
      snap AFTER
      echo "rc=$rc secs=$(($(date +%s) - start))"
    } > "$R/$name.after" 2>&1
    say "end $name rc=$rc watch=$(wc -l < "$R/$name.watch" | tr -d ' ')"
    # a crash repeats; its configuration stops (#1401)
    if [ $rc != 0 ]; then
      say "failed $name rc=$rc"
      return 1
    fi
    # disturbed: a minute of it (3 samples). Passes with single spikes to 77%
    # matched clean ones as closely as clean ones match each other (M6,
    # 2026-11-19: median 0.3%, 90th percentile 3%). Windows keeps every run:
    # its watch only records (#1395)
    if [ "$rule" = windows ] || [ "$(wc -l < "$R/$name.watch")" -lt 3 ] || [ $t = 4 ]; then return 0; fi
    for f in before after log watch; do mv "$R/$name.$f" "$R/$name.dist$t.$f"; done
    say "disturbed $name: $(tr '\n' ' ' < "$R/$name.dist$t.watch")"
  done
}

# a configuration twice, then its noisy sections up to 3 more times; 1 when
# a run failed, without a `final:` line, so a restart reruns it
cfg() {
  local c=$1 all=$2 cmd=$3 i secs
  # a restarted session skips what it finished
  grep -q " $c final:" "$D/progress.log" 2> /dev/null && return 0
  for i in 1 2; do one "$c-$i" "$all" "$cmd" || return 1; done
  for i in 3 4 5; do
    "$merge" --merge "$R/$c.merged.md" $(ls "$R/$c"-[0-9].log | sort) > "$R/$c.report"
    # `?`: a table `--merge` cannot read (no section marker, no rates); not rerun
    secs=$(grep '^NOISY' "$R/$c.report" | awk '$2 != "?" {print $2}' | sort -u | tr '\n' ' ')
    say "$c: $(grep -c '^NOISY' "$R/$c.report") noisy rows before run $i [$secs]"
    [ -z "$secs" ] && break
    one "$c-$i" "$secs" "$cmd" || return 1
  done
  "$merge" --merge "$R/$c.merged.md" $(ls "$R/$c"-[0-9].log | sort) > "$R/$c.report"
  say "$c final: $(grep -c '^NOISY' "$R/$c.report") noisy, $(grep -c MISMATCH "$R/$c.report") mismatches"
}

# the engine: rule dir config...
engine() {
  rule=$1
  D=$(cd "$2" && pwd)
  shift 2
  R=$D/runs
  mkdir -p "$R"
  merge=$D/blas_bench
  [ -x "$merge.exe" ] && merge=$merge.exe
  [ -x "$D/merge" ] && merge=$D/merge
  trap 'say exit; [ -e "$D/DONE" ] || echo "ended early $(date "+%F %T"); see progress.log" > "$D/DONE"' EXIT
  rm -f "$D/DONE"
  # the first window: idle, then idle again 2 minutes on
  while :; do
    waitidle "(first window)"
    sleep 120
    "idle_$rule" "(first window, recheck)" && break
  done
  say "idle window"
  local spec name secs cmd failed=
  for spec in "$@"; do
    name=${spec%%:*}
    secs=${spec#*:}
    cmd=${secs#*:}
    secs=${secs%%:*}
    cfg "$name" "$secs" "$cmd" || failed="$failed $name"
  done
  say "ALLDONE${failed:+; failed:$failed}"
  echo "finished $(date '+%F %T')${failed:+ with failed configurations:$failed}; see progress.log and runs/" > "$D/DONE"
}

# the VM's command for the engine: QEMU's arguments (vm.args), the kernel and
# initramfs, the bench's arguments (vm.append), threads $2 and `@`; $1 runs
# QEMU's argv (Nix's shell on the Mac)
vm_cmd() {
  local args armpl=
  args=$(tr '\n' ' ' < "$D/vm.args")
  # ArmPL's serial build at one thread, its OpenMP build otherwise
  if [ -s "$D/armpl.cpio" ]; then
    armpl=" --armpl=/flyoff/armpl/libarmpl_lp64_mp.so"
    [ "$2" = 1 ] && armpl=" --armpl=/flyoff/armpl/libarmpl_lp64.so"
  fi
  echo "$1 $args -kernel linux -initrd initramfs.cpio -append \"$(cat "$D/vm.append")$armpl --threads=$2 @\" | tr -d '\\r'"
}

# ArmPL's LP64 libraries from its install dir $1 under /flyoff/armpl, as a
# newc cpio on stdout: the OpenMP build calls libgomp without naming it, so
# it names nixpkgs' (rev $2), packed beside it
armpl_cpio() {
  local t np=github:NixOS/nixpkgs/$2 gomp
  t=$(mktemp -d)
  mkdir -p "$t/flyoff/armpl"
  cp "$1"/lib/libarmpl_lp64.so "$1"/lib/libarmpl_lp64_mp.so "$1"/lib/libamath.so "$1"/lib/libastring.so "$t/flyoff/armpl/" || return 1
  gomp=$(nix build --max-jobs 0 --no-link --print-out-paths "$np#legacyPackages.aarch64-linux.gcc.cc.lib") || return 1
  cp "$gomp/lib/libgomp.so.1" "$t/flyoff/armpl/" || return 1
  chmod u+w "$t/flyoff/armpl/"*
  nix shell "$np#patchelf" -c patchelf --add-needed libgomp.so.1 "$t/flyoff/armpl/libarmpl_lp64_mp.so" || return 1
  (cd "$t" && find flyoff | cpio -o -H newc 2> /dev/null)
  rm -rf "$t"
}

# the one-thread sections, and the threaded ones (indicative)
all_secs="lib1 lib2 lib3 lapack"
thr_secs="lib3 lapack"

case ${1:-} in
run)
  shift
  engine "$@"
  ;;
armpl)
  export PATH=/nix/var/nix/profiles/default/bin:$PATH
  armpl_cpio "$2" "$3"
  ;;
zen3)
  [ $# -ge 2 ] || {
    echo "usage: flyoff.sh zen3 <OpenBLAS dll>" >&2
    exit 2
  }
  dll=$(cygpath -w "$2" 2> /dev/null || echo "$2")
  "$zig" build flyoff-stage-zen3 "-Dtest-host=$mac" || exit 1
  D=$(pwd)/zig-out/flyoff-zen3
  bench="./blas_bench.exe --openblas='$dll'"
  # $FLYOFF_AA: the A/A calibration alone (#1399)
  if [ -n "${FLYOFF_AA:-}" ]; then
    engine windows "$D" "win-aa:$all_secs:$bench --aa=1 --threads=1 @"
    exit
  fi
  engine windows "$D" \
    "win-1t:$all_secs:$bench --threads=1 @" \
    "win-thr:$thr_secs:$bench --threads=default @" \
    "lx-1t:$all_secs:$(vm_cmd '' 1)" \
    "lx-thr:$thr_secs:$(vm_cmd '' default)"
  ;;
native)
  # on a Linux host with Nix, from the rstd root (#1397): the bench and the
  # libraries natively, no VM; $FLYOFF_BUILD_ARGS go to `zig build`
  D=$(pwd)/zig-out/flyoff-native
  mkdir -p "$D"
  touch "$D/progress.log"
  # shellcheck disable=SC2086
  "$zig" build flyoff-stage-native ${FLYOFF_BUILD_ARGS:-} >> "$D/progress.log" 2>&1 || {
    say "zig build flyoff-stage-native failed"
    echo "ended early: zig build" > "$D/DONE"
    exit 1
  }
  sys=$(uname -m)-linux
  rev=$(sed -n 's/.*"rev": *"\([0-9a-f]*\)".*/\1/p' tools/nix/flake.lock | head -1)
  say "flyoff start; $(uname -sr); $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2-); $(nproc) CPUs"
  # the Eigen shim for this CPU, as Zig names it
  [ -n "${EIGEN_MCPU:-}" ] || EIGEN_MCPU=$("$zig" build-obj --show-builtin 2> /dev/null | sed -n 's/.*\.model = &.*\.cpu\.\([a-z0-9_]*\),.*/\1/p')
  export EIGEN_MCPU
  bash tools/nix/blas.sh "$sys" "$rev" "$(pwd)/tools/blasbench/nix" "$D/libs" >> "$D/progress.log" 2>&1 || {
    say "blas.sh $sys failed"
    echo "ended early: blas.sh $sys" > "$D/DONE"
    exit 1
  }
  L=$D/libs
  # NixOS has no /lib64 loader: the bench, and the engine's `--merge`, run under nixpkgs' glibc's
  printf '#!/usr/bin/env bash\nexec "%s/ld.so" "%s/blas_bench" "$@"\n' "$L" "$D" > "$D/merge"
  chmod +x "$D/merge"
  bench="$L/ld.so ./blas_bench --openblas=$L/openblasCompat/lib/libopenblas.so --reference=$L/lapack-reference/lib/liblapack.so --eigen=$L/eigen/lib/libeigen_shim.so"
  [ -e "$L/blis" ] && bench="$bench --blis=$L/blis/lib/libblis.so"
  [ -e "$L/amd-blis" ] && bench="$bench --blis=$L/amd-blis/lib/libblis-mt.so"
  if [ -n "${FLYOFF_AA:-}" ]; then
    engine linux "$D" "lx-aa:$all_secs:$L/ld.so ./blas_bench --openblas=$L/openblasCompat/lib/libopenblas.so --aa=1 --threads=1 @"
    exit
  fi
  [ -e "$L/libflame" ] && bench="$bench --aocl-libflame=$L/libflame/lib/libflame.so"
  engine linux "$D" \
    "lx-1t:$all_secs:$bench --threads=1 @" \
    "lx-thr:$thr_secs:$bench --threads=default @"
  ;;
linux)
  # from here: `native` on the Linux host at SSH alias $2, in its rstd clone
  # ($FLYOFF_DIR, default rstd-work/rstd) at this checkout's HEAD, which must
  # be on GitHub; results to zig-out/flyoff-<alias>. $FLYOFF_ZIG is the
  # host's Zig, $EIGEN_MCPU the Eigen shim's CPU there (blas.sh).
  [ $# -ge 2 ] || {
    echo "usage: flyoff.sh linux <ssh alias> [--collect]" >&2
    exit 2
  }
  host=$2
  dir=${FLYOFF_DIR:-rstd-work/rstd}
  D=$(pwd)/zig-out/flyoff-$host
  ssh=(ssh -o BatchMode=yes -o ConnectTimeout=30 -o ServerAliveInterval=30 "$host")
  if [ "${3:-}" != --collect ]; then
    sha=$(git rev-parse HEAD)
    "${ssh[@]}" "cd $dir && git fetch -q origin && git checkout -q --detach $sha && rm -rf zig-out/flyoff-native && mkdir -p zig-out/flyoff-native && ZIG=\${FLYOFF_ZIG:-\$HOME/zig-toolchain/current/bin/zig} EIGEN_MCPU=${EIGEN_MCPU:-} FLYOFF_BUILD_ARGS=\"${FLYOFF_BUILD_ARGS:-}\" FLYOFF_AA=${FLYOFF_AA:-} bash -c 'nohup bash tools/blasbench/flyoff.sh native > zig-out/flyoff-native/run.log 2>&1 < /dev/null &'" || exit 1
    echo "flyoff: started on $host in ~/$dir at ${sha:0:8}; waiting for DONE (Ctrl-C leaves it running; collect with flyoff.sh linux $host --collect)"
    until "${ssh[@]}" "test -e $dir/zig-out/flyoff-native/DONE" 2> /dev/null; do sleep 300; done
  fi
  "${ssh[@]}" "cat $dir/zig-out/flyoff-native/DONE"
  mkdir -p "$D"
  scp -q -r "$host:$dir/zig-out/flyoff-native/runs" "$host:$dir/zig-out/flyoff-native/progress.log" "$host:$dir/zig-out/flyoff-native/poll.log" "$D/" && echo "flyoff: results in $D/runs"
  ;;
mac-run)
  # on the Mac, in the staged directory: the libraries, then the runs
  D=$(cd "$2" && pwd)
  export PATH=/nix/var/nix/profiles/default/bin:$PATH
  rev=$(sed -n 's/.*"rev": *"\([0-9a-f]*\)".*/\1/p' "$D/nix/flake.lock" | head -1)
  # appended to: a restarted session reads what the last one finished (`cfg`)
  touch "$D/progress.log"
  say "flyoff start; macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
  bash "$D/nix/blas.sh" aarch64-darwin "$rev" "$D/bench-nix" >> "$D/progress.log" 2>&1 || {
    say "blas.sh darwin failed"
    echo "ended early: blas.sh darwin" > "$D/DONE"
    exit 1
  }
  bash "$D/nix/blas.sh" aarch64-linux "$rev" "$D/bench-nix" > "$D/libs.cpio" 2>> "$D/progress.log" || {
    say "blas.sh linux failed"
    echo "ended early: blas.sh linux" > "$D/DONE"
    exit 1
  }
  rm -f "$D/armpl.cpio"
  if [ -s "$D/armpl" ]; then
    armpl_cpio "$(cat "$D/armpl")" "$rev" > "$D/armpl.cpio" 2>> "$D/progress.log" || {
      say "armpl cpio failed"
      echo "ended early: armpl" > "$D/DONE"
      exit 1
    }
  fi
  cat "$D/base.cpio" "$D/libs.cpio" > "$D/initramfs.cpio"
  # a second archive: the kernel unpacks each in turn
  [ -s "$D/armpl.cpio" ] && cat "$D/armpl.cpio" >> "$D/initramfs.cpio"
  L=/tmp/rstd-blas/aarch64-darwin
  bench="./blas_bench --openblas=$L/openblasCompat/lib/libopenblas.dylib --reference=$L/lapack-reference/lib/liblapack.dylib --eigen=$L/eigen/lib/libeigen_shim.dylib"
  qemu="nix shell ./nix#qemu -c"
  if [ -s "$D/aa" ]; then
    engine macos "$D" "mac-aa:$all_secs:./blas_bench --openblas=$L/openblasCompat/lib/libopenblas.dylib --aa=1 --threads=1 @"
    exit
  fi
  # $FLYOFF_OWN (`own`, from `m6`): only those sections of rstd against
  # itself, `lapack` threaded with and without Accelerate, and the kernel
  # race (`l1`) here and in the VM, not the library flyoff
  if [ -s "$D/own" ]; then
    own=$(cat "$D/own")
    engine macos "$D" \
      "mac-own:$own:$bench --threads=1 @" \
      "mac-own-thr:$own:$bench --threads=default @" \
      "mac-lapack-accel:lapack:$bench --threads=default @" \
      "mac-lapack-kern:lapack:$bench --threads=default --rstd-accelerate=0 @" \
      "mac-l1:l1:$bench --threads=1 @" \
      "lx-l1:l1:$(vm_cmd "$qemu" 1)"
    exit
  fi
  engine macos "$D" \
    "mac-accel:$all_secs:$bench --threads=1 @" \
    "mac-kern:$all_secs:$bench --threads=1 --rstd-accelerate=0 @" \
    "mac-thr:$thr_secs:$bench --threads=default @" \
    "lx:$all_secs:$(vm_cmd "$qemu" 1)" \
    "lx-thr:$thr_secs:$(vm_cmd "$qemu" default)"
  ;;
m6)
  D=$(pwd)/zig-out/flyoff-m6
  ssh=(ssh -o BatchMode=yes -o ConnectTimeout=30 -o ServerAliveInterval=30 "$mac")
  if [ "${2:-}" != --collect ]; then
    "$zig" build flyoff-stage-m6 || exit 1
    rm -rf "$D/runs"
    printf '%s' "${FLYOFF_OWN:-}" > "$D/own"
    printf '%s' "${FLYOFF_AA:-}" > "$D/aa"
    printf '%s' "${FLYOFF_ARMPL:-}" > "$D/armpl"
    "${ssh[@]}" 'rm -rf rstd-flyoff' || exit 1
    scp -q -r "$D" "$mac:rstd-flyoff" || exit 1
    # through bash: the Mac's zsh runs a backgrounded `nohup` at nice 5
    "${ssh[@]}" 'cd rstd-flyoff && chmod +x blas_bench && bash -c "nohup caffeinate -is bash flyoff.sh mac-run . > run.log 2>&1 < /dev/null &"' || exit 1
    echo "flyoff: started on $mac in ~/rstd-flyoff; waiting for DONE (Ctrl-C leaves it running; collect with flyoff.sh m6 --collect)"
    until "${ssh[@]}" 'test -e rstd-flyoff/DONE' 2> /dev/null; do sleep 300; done
  fi
  "${ssh[@]}" 'cat rstd-flyoff/DONE'
  scp -q -r "$mac:rstd-flyoff/runs" "$mac:rstd-flyoff/progress.log" "$mac:rstd-flyoff/poll.log" "$D/" && echo "flyoff: results in $D/runs"
  ;;
*)
  sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
  ;;
esac
