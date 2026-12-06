#!/bin/bash
# test-run-suites.sh — proves run-suites.sh --shard splits the suites so that
# every suite runs in exactly one shard: for each N the shards' union is
# tests/test-*.sh with no duplicates and no shard index outside 1..N, the split
# is deterministic, every suite-weights.txt entry names a suite that exists,
# and malformed --shard / --list-shards arguments exit 2 instead of running a
# wrong subset. Exit 0 = all assertions hold. Run from anywhere.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is the assertion idiom:
# pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RS="$HERE/run-suites.sh"
fails=0
say()  { printf '%s\n' "$*"; }
pass() { say "PASS: $*"; }
fail() { say "FAIL: $*"; fails=$((fails+1)); }

cd "$HERE/.." || exit 1
all="$(printf '%s\n' tests/test-*.sh | LC_ALL=C sort)"
count="$(printf '%s\n' "$all" | wc -l)"

for n in 1 2 3 4 5 "$count" $((count + 1)); do
  out="$(bash "$RS" --list-shards "$n")"; rc=$?
  [ "$rc" = 0 ] || { fail "--list-shards $n exited $rc"; continue; }
  got="$(printf '%s\n' "$out" | awk '{ print $2 }' | LC_ALL=C sort)"
  [ "$got" = "$all" ] && pass "N=$n: union of shards = all suites" \
    || fail "N=$n: union differs: $(diff <(printf '%s\n' "$all") <(printf '%s\n' "$got") | tr '\n' ' ')"
  dups="$(printf '%s\n' "$got" | uniq -d)"
  [ -z "$dups" ] && pass "N=$n: no suite in two shards" || fail "N=$n: duplicated: $dups"
  bad="$(printf '%s\n' "$out" | awk -v n="$n" '$1 !~ /^[0-9]+$/ || $1 < 1 || $1 > n')"
  [ -z "$bad" ] && pass "N=$n: shard indexes in 1..$n" || fail "N=$n: bad index: $bad"
  [ "$(bash "$RS" --list-shards "$n")" = "$out" ] && pass "N=$n: deterministic" \
    || fail "N=$n: two runs differ"
done

stale="$(awk '$0 !~ /^[ \t]*(#|$)/ { print $2 }' tests/suite-weights.txt \
  | while read -r s; do [ -f "$s" ] || printf '%s ' "$s"; done)"
[ -z "$stale" ] && pass "suite-weights.txt names only existing suites" \
  || fail "suite-weights.txt names missing suites: $stale"

for args in "--shard" "--shard 0/3" "--shard 4/3" "--shard 1/0" "--shard x/3" \
            "--shard 3" "--shard 1/3 extra" "--list-shards" "--list-shards 0" "--bogus"; do
  # shellcheck disable=SC2086  # $args is deliberately split into words
  bash "$RS" $args >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && pass "rejects '$args'" || fail "'$args' exited $rc, want 2"
done

[ "$fails" = 0 ] || { say "$fails assertion(s) failed"; exit 1; }
say "all assertions passed"
