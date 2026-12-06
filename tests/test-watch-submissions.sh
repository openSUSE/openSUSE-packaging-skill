#!/bin/bash
# test-watch-submissions.sh — the delta watcher, offline: a fake `geectl`
# serves the outgoing/incoming request searches and the per-id final-state
# lookups from JSON fixtures, and the PR leg; `tea` must never run. Proves that a
# request that left the set is named with its final state under --resolve (one
# search call per 50 ids, never one per id), that a failed lookup says so
# instead of guessing, that the outgoing set is never capped (a cap turns
# every request past it into a RESOLVE line), and that the PR leg reads the
# whole open set through geectl, failing soft.
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass || fail`: pass and fail both return 0
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/.." && pwd)"
W="$REPO/skills/opensuse-packaging/scripts/watch-submissions.sh"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
FIX="$work/fix"; export FIX
export GEECTL_OBS_USERNAME=tester
mkdir -p "$work/bin" "$FIX/req"
cat > "$work/bin/geectl" <<'EOF'
#!/bin/bash
echo "geectl $*" >> "$FIX/calls"
if [ "$1 $2 $3" = "--format json gitea" ]; then
  [ "$4" = whoami ] || { echo "fake geectl: unexpected $*" >&2; exit 99; }
  [ ! -e "$FIX/whoami-fails" ] || { echo "ERROR: no Gitea token configured" >&2; exit 1; }
  echo '{"login": "gtester", "full_name": "", "email": ""}'; exit 0
fi
if [ "$1 $2 $3 $4" = "--format json pull-request search" ]; then
  [ "${*:5}" = "--backend gitea --state open --creator gtester" ] \
    || { echo "fake geectl: unexpected search $*" >&2; exit 99; }
  [ ! -e "$FIX/gitea-fails" ] || { echo "ERROR: no Gitea token configured" >&2; exit 1; }
  cat "$FIX/gitea.json"; exit 0
fi
# Every read names its format: a configured default must not change what the script parses.
_a=(); _f=""; while [ $# -gt 0 ]; do case $1 in --format) [ -z "$_f" ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }; _f=$2; [ "$2" = json ] || _a+=("$1" "$2"); shift 2 ;; *) _a+=("$1"); shift ;; esac; done
[ -n "$_f" ] || { echo "fake geectl: no --format: ${_a[*]}" >&2; exit 99; }
set -- "${_a[@]}"
[ "$1" = request ] && [ "$2" = search ] || { echo "fake geectl: unexpected $*" >&2; exit 99; }
if [ "$3" = --creator ]; then cat "$FIX/outgoing.json"; exit 0; fi
if [ "$3" = --reviewer ]; then cat "$FIX/incoming.json"; exit 0; fi
ids=()
while [ $# -gt 0 ]; do
  case "$1" in --request-id) ids+=("$2"); shift 2;; *) shift;; esac
done
for id in "${ids[@]}"; do
  [ "$(cat "$FIX/req/$id" 2>/dev/null)" = @NET ] && { echo "Connection refused" >&2; exit 1; }
done
{ printf '%s' '{"requests":['; first=1
  for id in "${ids[@]}"; do
    [ $first = 1 ] || printf ','
    first=0
    cat "$FIX/req/$id" 2>/dev/null
  done
  printf '%s' ']}'; }
EOF
# A tripwire: the container image may hold no tea.
cat > "$work/bin/tea" <<'EOF'
#!/bin/bash
echo "tea $*" >> "$FIX/calls"
exit 99
EOF
chmod +x "$work/bin/geectl" "$work/bin/tea"

req() { # <id> <package> [creator]
  printf '{"id": %s, "creator": "%s", "title": "", "description": "", "actions": [{"type": "submit", "source_project": "home:<user>:branches:devel:languages:python", "source_package": "%s", "source_rev": "1", "target_project": "openSUSE:Factory", "target_package": "%s"}], "state": {"name": "review", "who": "", "when": "", "created": ""}, "reviews": [], "history": []}\n' \
    "$1" "${3:-tester}" "$2" "$2"
}
outgoing() { { printf '%s' '{"requests":['; first=1; for i in "$@"; do [ $first = 1 ] || printf ','; first=0; req "$i" "pkg$i"; done; printf '%s' ']}'; } > "$FIX/outgoing.json"; }
final() { # <id> <state> <who> [superseded_by | decline comment]
  case $2 in
    superseded) printf '{"id": %s, "state": {"name": "superseded", "who": "%s", "superseded_by": "%s"}}\n' "$1" "$3" "$4" ;;
    declined) printf '{"id": %s, "state": {"name": "declined", "who": "%s", "comment": "%s"}}\n' "$1" "$3" "$4" ;;
    *) printf '{"id": %s, "state": {"name": "%s", "who": "%s"}}\n' "$1" "$2" "$3" ;;
  esac > "$FIX/req/$1"
}
echo '{"requests":[]}' > "$FIX/incoming.json"
pulls() { # <ref>... — the open PRs as geectl's search answers them
  { printf '{"pull_requests": ['; local first=1 r
    for r in "$@"; do
      [ $first = 1 ] || printf ','
      first=0
      printf '{"reference": "gitea:%s", "title": "t", "author": "gtester", "status": "open", "source": {"repository": "", "branch": "", "commit": null}, "target": {"repository": "", "branch": "", "commit": null}, "action_count": 1}' "$r"
    done
    printf '], "count": %s, "skipped": []}\n' "$#"; } > "$FIX/gitea.json"
}
pulls

PRS=(--no-prs)
run() { # <expected rc> <expected text> [args...]
  local rc=$1 msg=$2 got; shift 2
  : > "$FIX/calls"
  LAST="$(PATH="$work/bin:$PATH" bash "$W" "${PRS[@]}" --state-dir "$work/state" "$@" 2>&1)"; got=$?
  CALLS=$(cat "$FIX/calls")
  [ "$got" = "$rc" ] && grep -qF -- "$msg" <<<"$LAST" && pass "$msg (rc=$rc)" || {
    fail "expected rc=$rc and '$msg', got rc=$got"; printf '%s\n' "$LAST" | sed 's/^/    /'; }
}

outgoing 101 102 103 104
run 0 BASELINE-INIT
grep -qF 'request search --creator tester --state new --state review' <<<"$CALLS" && ! grep -qF -- '--limit' <<<"$CALLS" \
  && pass "the outgoing query carries no limit" || fail "outgoing query: $CALLS"
run 0 NOCHANGE

# 101 and 102 left; without --resolve the line asks the caller to look.
outgoing 103 104
run 0 "RESOLVE SR 101 pkg101 (left review; fetch final state"

# With --resolve each one names its final state. Third-party text is
# sanitized (C1, bidi and zero-width characters are legal in JSON), and a long
# reason is cut with an ellipsis.
CSI=$'\xc2\x9b'; RLO=$'\xe2\x80\xae'; ZWSP=$'\xe2\x80\x8b'  # UTF-8 bytes: \u needs a UTF-8 locale
outgoing 104
final 103 declined dimstar "nothing provides ${CSI}31mgroup(owntone)${RLO} needed by owntone${ZWSP}, and then a very long explanation that runs well past the hundred characters kept"
run 0 'RESOLVE SR 103 pkg103: declined by dimstar: "nothing provides group(owntone) needed by owntone, and then a very long explanation that runs well…"' --resolve
[ "$(grep -c 'request search --format json --request-id' <<<"$CALLS")" = 1 ] && pass "--resolve: one search call" || fail "--resolve calls: $CALLS"
! grep -qF -e "$CSI" -e "$RLO" -e "$ZWSP" <<<"$LAST" && pass "--resolve: control characters stripped" || fail "--resolve: raw controls: $LAST"

outgoing 105 106 107
run 0 "NEW SR 105 pkg105 [review]"
outgoing
final 105 accepted maint; final 106 superseded tester 190; final 107 revoked tester
run 0 "RESOLVE SR 105 pkg105: accepted by maint" --resolve --allow-empty
for want in "RESOLVE SR 106 pkg106: superseded by #190" "RESOLVE SR 107 pkg107: revoked by tester"; do
  grep -qF "$want" <<<"$LAST" && pass "$want" || fail "missing '$want': $LAST"
done

# Past 50 gone ids the second call is made too, and a failure in it is said.
# shellcheck disable=SC2046  # the id list is meant to split
outgoing $(seq 300 360)
run 0 "NEW SR 300 pkg300" --allow-empty
outgoing
for i in $(seq 300 360); do final "$i" accepted maint; done
run 0 "RESOLVE SR 360 pkg360: accepted by maint" --resolve --allow-empty
[ "$(grep -c 'request search --format json --request-id' <<<"$CALLS")" = 2 ] && ! grep -q 'fetch final state' <<<"$LAST" \
  && pass "--resolve: 61 ids in two calls, every final state named" || fail "--resolve chunks: $CALLS"
# shellcheck disable=SC2046
outgoing $(seq 400 460)
run 0 "NEW SR 400 pkg400" --allow-empty
outgoing
for i in $(seq 400 460); do final "$i" accepted maint; done
echo @NET > "$FIX/req/460"   # the second chunk's call fails
run 0 "! --resolve lookup failed this run" --resolve --allow-empty
grep -qF "RESOLVE SR 400 pkg400 (left review; fetch final state" <<<"$LAST" \
  && pass "failed second chunk: no final state is guessed" || fail "failed second chunk: $LAST"

# A failed lookup keeps the plain line and says it failed.
outgoing 108
run 0 NEW --resolve --allow-empty
outgoing
echo @NET > "$FIX/req/108"
run 0 "! --resolve lookup failed this run" --resolve --allow-empty
grep -qF "RESOLVE SR 108 pkg108 (left review; fetch final state" <<<"$LAST" \
  && pass "failed lookup: the plain RESOLVE line stays" || fail "failed lookup: $LAST"

# The incoming leg: one request awaiting review shows as NEW INCOMING, then
# nothing changes. (The incoming search carries no page limit, so there is no
# full-page case here as there is for the PR leg below.)
outgoing 109
{ printf '%s' '{"requests":['; req 900 inpkg someone; printf '%s' ']}'; } > "$FIX/incoming.json"
run 0 "NEW INCOMING SR 900 inpkg from someone [review]"
run 0 NOCHANGE

# The PR leg: geectl reads the whole open set, so a list past 50 is diffed in
# full; the account is the token owner unless --login names one.
PRS=()
pulls g/r#1
run 0 "NEW PR g/r#1"
grep -qF 'gitea whoami' <<<"$CALLS" && ! grep -q '^tea ' <<<"$CALLS" \
  && pass "PR leg: through geectl, no tea" || fail "PR leg calls: $CALLS"
# shellcheck disable=SC2046  # the refs are meant to split
pulls $(printf 'g/r#%s ' $(seq 2 60))
run 0 "RESOLVE PR g/r#1 't' (no longer open"
grep -qF "NEW PR g/r#60" <<<"$LAST" && ! grep -q 'limit\|unavailable' <<<"$LAST" \
  && pass "PR leg: 59 open PRs diffed in full" || fail "PR leg past 50: $LAST"
run 0 NOCHANGE --login GTester
grep -qF -- '--creator gtester' <<<"$CALLS" && pass "--login of the token owner, in any case: searched" || fail "--login: $CALLS"
# Another name would read as an empty set and resolve every PR.
run 0 "! gitea leg unavailable this run" --login other
! grep -q "RESOLVE PR" <<<"$LAST" && ! grep -qF -- '--creator other' <<<"$CALLS" \
  && pass "--login of another account: no search, baseline kept" || fail "--login other: $LAST"
run 0 NOCHANGE
pass_skipped() { # the open set with one more entry geectl could not read back
  python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d[sys.argv[2]]=[{"reference": "gitea:g/r#99", "kind": "not_found", "error": "x"}] if sys.argv[2] == "skipped_items" else ["gitea"]; d["pull_requests"]=[]; json.dump(d, open(sys.argv[1], "w"))' "$FIX/gitea.json" "$1"
}
cp "$FIX/gitea.json" "$FIX/gitea.keep"
for field in skipped_items skipped; do
  cp "$FIX/gitea.keep" "$FIX/gitea.json"; pass_skipped "$field"
  run 0 "! gitea leg unavailable this run"
  ! grep -q "RESOLVE PR" <<<"$LAST" && pass "a search with $field: no RESOLVE PR" || fail "$field: $LAST"
done
cp "$FIX/gitea.keep" "$FIX/gitea.json"
: > "$FIX/gitea-fails"; pulls
run 0 "! gitea leg unavailable this run"
! grep -q "RESOLVE PR" <<<"$LAST" && pass "failed PR leg: no RESOLVE PR" || fail "failed PR leg: $LAST"
rm "$FIX/gitea-fails"
: > "$FIX/whoami-fails"
run 0 "! gitea leg unavailable this run" --login gtester
! grep -q "RESOLVE PR" <<<"$LAST" && ! grep -qF 'pull-request search' <<<"$CALLS" \
  && pass "whoami fails: no search, even with --login" || fail "whoami fails: $LAST"
rm "$FIX/whoami-fails"
echo '{"pull_requests": [{"reference": 5}]}' > "$FIX/gitea.json"
run 0 "! gitea leg unavailable this run"
! grep -q "RESOLVE PR" <<<"$LAST" && pass "odd PR entry: no RESOLVE PR" || fail "odd PR entry: $LAST"
echo '{"pull_requests": {}}' > "$FIX/gitea.json"
run 0 "! gitea leg unavailable this run"
! grep -q "RESOLVE PR" <<<"$LAST" && pass "pull_requests not a list: no RESOLVE PR" || fail "pull_requests not a list: $LAST"

echo "---"; [ "$fails" = 0 ] && echo "all watch-submissions checks passed" || echo "$fails FAILED"
exit $((fails > 0))
