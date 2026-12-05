#!/bin/bash
# run-suites.sh — run the script suites in parallel, one log per suite.
#
# The suites are independent: each works in its own mktemp directory with
# its own HOME/TMPDIR, and the fixed paths they name are suite-private or
# text-only, so no suite shares state with another. xargs -P runs them
# side by side; each suite's output is captured to its own log, and this
# script prints one PASS/FAIL line per suite plus the log of every suite
# that failed. Exit 0 only when every suite passes.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

# Private per-suite mode: run one suite, capture its output, record its
# exit code. Invoked by the driver below through xargs; not a public
# entry point.
if [ "${1:-}" = --one ]; then
  suite="$2"
  name="$(basename "$suite" .sh)"
  bash "$suite" > "$RUN_SUITES_LOGDIR/$name.log" 2>&1
  rc=$?
  echo "$rc" > "$RUN_SUITES_LOGDIR/$name.rc"
  # The .rc file is the verdict; an exit of 255 would make xargs abort the rest.
  exit 0
fi

suites=(tests/test-*.sh)
jobs="${RUN_SUITES_JOBS:-$(nproc 2>/dev/null || echo 4)}"
case "$jobs" in *[!0-9]*|'') jobs=4 ;; esac
logdir="$(mktemp -d)"
trap 'rm -rf "$logdir"' EXIT
export RUN_SUITES_LOGDIR="$logdir"
printf 'Running %s suites with %s jobs\n' "${#suites[@]}" "$jobs"
printf '%s\n' "${suites[@]}" | xargs -P "$jobs" -n 1 bash "$ROOT/tests/run-suites.sh" --one
xargs_rc=$?
rc=0
for suite in "${suites[@]}"; do
  name="$(basename "$suite" .sh)"
  if [ -f "$logdir/$name.rc" ] && [ "$(< "$logdir/$name.rc")" = 0 ]; then
    printf 'PASS: %s\n' "$suite"
    grep -E 'SKIP|UNKNOWN' "$logdir/$name.log" | sed 's/^/  /'
  else
    printf 'FAIL: %s\n' "$suite"
    rc=1
    if [ -f "$logdir/$name.log" ]; then
      cat "$logdir/$name.log"
    else
      printf '(no log: the suite never ran)\n'
    fi
  fi
done
[ "$xargs_rc" = 0 ] || rc=1
exit "$rc"
