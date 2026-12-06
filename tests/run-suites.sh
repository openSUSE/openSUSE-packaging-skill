#!/bin/bash
# run-suites.sh — run the script suites in parallel, one log per suite.
#
# The suites are independent: each works in its own mktemp directory with
# its own HOME/TMPDIR, and the fixed paths they name are suite-private or
# text-only, so no suite shares state with another. xargs -P runs them
# side by side; each suite's output is captured to its own log, and this
# script prints one PASS/FAIL line per suite, with its wall time, plus the
# log of every suite that failed. Exit 0 only when every suite passes.
#
#   run-suites.sh                 every suite
#   run-suites.sh --shard K/N     only shard K of N (CI runs each shard as a job)
#   run-suites.sh --list-shards N print "K suite" for every suite, run nothing
#
# Shards come from tests/suite-weights.txt ("<seconds> <suite>"; a suite
# missing from it weighs DEFAULT_WEIGHT): longest first, each suite onto the
# lightest shard so far, ties to the lower shard. Deterministic, and every
# suite lands in exactly one shard (test-run-suites.sh proves it).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
DEFAULT_WEIGHT=60

# Private per-suite mode: run one suite, capture its output, record its
# exit code and wall time. Invoked by the driver below through xargs; not a
# public entry point.
if [ "${1:-}" = --one ]; then
  suite="$2"
  name="$(basename "$suite" .sh)"
  start=$SECONDS
  bash "$suite" > "$RUN_SUITES_LOGDIR/$name.log" 2>&1
  rc=$?
  echo "$((SECONDS - start))" > "$RUN_SUITES_LOGDIR/$name.time"
  echo "$rc" > "$RUN_SUITES_LOGDIR/$name.rc"
  # The .rc file is the verdict; an exit of 255 would make xargs abort the rest.
  exit 0
fi

usage() { printf 'usage: %s [--shard K/N | --list-shards N]\n' "$0" >&2; exit 2; }
posint() { case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac; }

suites=(tests/test-*.sh)

# Print "<shard> <suite>" for every suite, split into $1 shards.
assign() {
  local weights=tests/suite-weights.txt
  [ -f "$weights" ] || weights=/dev/null
  printf '%s\n' "${suites[@]}" \
    | awk -v def="$DEFAULT_WEIGHT" '
        NR == FNR { if ($0 !~ /^[ \t]*(#|$)/) w[$2] = $1; next }
        { print (($0 in w) ? w[$0] : def), $0 }' "$weights" - \
    | LC_ALL=C sort -k1,1nr -k2,2 \
    | awk -v n="$1" '{
        best = 1
        for (i = 2; i <= n; i++) if (load[i] < load[best]) best = i
        load[best] += $1
        print best, $2
      }'
}

shard=""
case "${1:-}" in
  '') ;;
  --list-shards)
    if [ $# != 2 ] || ! posint "$2"; then usage; fi
    assign "$2" | LC_ALL=C sort -k1,1n -k2,2
    exit 0 ;;
  --shard)
    case "$#:${2:-}" in 2:*/*) ;; *) usage ;; esac
    k="${2%/*}" n="${2#*/}"
    if ! posint "$k" || ! posint "$n" || [ "$k" -gt "$n" ]; then usage; fi
    shard="$k/$n"
    mapfile -t suites < <(assign "$n" | awk -v k="$k" '$1 == k { print $2 }' | LC_ALL=C sort)
    ;;
  *) usage ;;
esac

jobs="${RUN_SUITES_JOBS:-$(nproc 2>/dev/null || echo 4)}"
case "$jobs" in *[!0-9]*|'') jobs=4 ;; esac
logdir="$(mktemp -d)"
trap 'rm -rf "$logdir"' EXIT
export RUN_SUITES_LOGDIR="$logdir"
printf 'Running %s suites%s with %s jobs\n' "${#suites[@]}" "${shard:+ (shard $shard)}" "$jobs"
# A shard is empty only when N exceeds the suite count; it passes vacuously.
[ "${#suites[@]}" = 0 ] && exit 0
start=$SECONDS
printf '%s\n' "${suites[@]}" | xargs -P "$jobs" -n 1 bash "$ROOT/tests/run-suites.sh" --one
xargs_rc=$?
rc=0
for suite in "${suites[@]}"; do
  name="$(basename "$suite" .sh)"
  t="$(cat "$logdir/$name.time" 2>/dev/null || echo '?')"
  if [ -f "$logdir/$name.rc" ] && [ "$(< "$logdir/$name.rc")" = 0 ]; then
    printf 'PASS: %s (%ss)\n' "$suite" "$t"
    grep -E 'SKIP|UNKNOWN' "$logdir/$name.log" | sed 's/^/  /'
  else
    printf 'FAIL: %s (%ss)\n' "$suite" "$t"
    rc=1
    if [ -f "$logdir/$name.log" ]; then
      cat "$logdir/$name.log"
    else
      printf '(no log: the suite never ran)\n'
    fi
  fi
done
printf 'Total wall time: %ss\n' "$((SECONDS - start))"
[ "$xargs_rc" = 0 ] || rc=1
exit "$rc"
