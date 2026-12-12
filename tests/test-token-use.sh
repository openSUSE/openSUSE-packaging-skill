#!/bin/bash
# test-token-use.sh — proves scripts/token-use.py sums the container's token use
# honestly, against a stub podman: every page of the directory's sessions is
# read; a top-level session's row is the sum of its tree; a `<phase> <package>`
# title (not a bare version or a word like "my"), the agent field and a
# top-level session each attribute as documented;
# packages join to the batches of status/*.json; --since drops earlier days;
# --messages splits by the message's day; --session reads one tree; the five
# token kinds stay apart; the report lands beside status/, where batch-status.py
# open still reads its batches; and an HTTP error, bad JSON, a dead container,
# an empty directory, a missing or bad count, a listing that keeps changing
# or a corrupt status file is a non-zero exit
# with nothing written, never a zero.
# Exit 0 = all assertions hold. Run from anywhere; paths are self-relative.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TU="$HERE/../skills/opensuse-packaging/scripts/token-use.py"
BS="$HERE/../skills/opensuse-packaging/scripts/batch-status.py"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }

[ -x "$TU" ] || { echo "FAIL: $TU missing or not executable"; exit 1; }

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" TMPDIR="$W" STUB="$W/stub"
mkdir -p "$HOME" "$STUB" "$W/bin" "$W/wd/status"

D1=1796119200000 D2=1796205600000 D3=1796292000000 # 2026-12-01, -02, -03 10:00 UTC
tok() { printf '{"input":%s,"output":%s,"reasoning":%s,"cache":{"read":%s,"write":%s}}' "$@"; }
ses() { # id parent title agent created tokens
  local p=null; [ "$2" != - ] && p="\"$2\""
  printf '{"id":"%s","parentID":%s,"title":"%s","agent":"%s","model":{"id":"m1","providerID":"p"},"time":{"created":%s},"cost":99,"tokens":%s}' \
    "$1" "$p" "$3" "$4" "$5" "$6"
}
TOP1=$(ses ses_top1 - Factory build $D1 "$(tok 1000 10 1 5000 7)")
UB=$(ses ses_ub ses_top1 "update-build gdal" geectl-update-build $D2 "$(tok 200 20 2 2000 0)")
RV=$(ses ses_rv ses_ub "changes-review gdal" changes-review $D2 "$(tok 30 3 3 300 0)")
GEN=$(ses ses_gen ses_top1 "look around" general $D3 "$(tok 4 4 4 40 4)")
TOP2=$(ses ses_top2 - Leap build $D3 "$(tok 50000 500 5 0 0)")
ZED=$(ses ses_zed ses_top2 "update-build zed 1.2" geectl-update-build $D3 "$(tok 6 6 6 60 0)")
printf '{"data":[%s,%s],"cursor":{"next":"pg2"}}' "$TOP1" "$UB" > "$STUB/page1"
printf '{"data":[%s,%s,%s,%s],"cursor":{"next":null}}' "$RV" "$GEN" "$TOP2" "$ZED" > "$STUB/page2"
printf '{"data":%s}' "$UB" > "$STUB/ses_ub"
printf '{"data":[%s]}' "$RV" > "$STUB/kids_ub"
printf '{"data":[{"id":"msg_3","type":"idle","time":{"created":%s}},{"id":"msg_2","type":"assistant","model":{"id":"m3","providerID":"p"},"time":{"created":%s},"tokens":%s},{"id":"msg_1","type":"assistant","time":{"created":%s},"tokens":%s}]}' \
  $D3 $D3 "$(tok 50 5 0 500 0)" $D1 "$(tok 150 15 2 1500 0)" > "$STUB/msgs_ub"

# The stub answers `podman exec CTR sh -c 'opencode api M "$0" --server "$1"' PATH SERVER`
# like opencode api does: the JSON body on stdout and, on an error, "HTTP <code> ..."
# on stderr with exit 1.
cat > "$W/bin/podman" <<'EOF'
#!/bin/bash
[ "$1" = exec ] || exit 125
shift; [ "$1" = -i ] && shift
ctr=$1; script=$4; path=$5
[ "$ctr" = dead ] && { echo "Error: no container with name or ID \"dead\" found" >&2; exit 125; }
method=$(sed -n 's/^opencode api \([A-Z]*\) .*/\1/p' <<<"$script")
printf '%s %s %s\n' "$method" "$path" "$6" >> "$STUB/calls"
[ -f "$STUB/fail" ] && { echo '{"_tag":"Boom"}'; echo "HTTP 500 Internal Server Error" >&2; exit 1; }
[ -f "$STUB/badjson" ] && { echo '<html>oops'; exit 0; }
case "$method $path" in
"GET /api/session?location%5Bdirectory%5D=/w&limit=200&cursor=pg2") cat "$STUB/page2" ;;
"GET /api/session?location%5Bdirectory%5D=/w&limit=200")
  if [ -f "$STUB/drift" ]; then n=$(( $(cat "$STUB/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB/n"; sed "s/ses_top1/ses_d$n/g" "$STUB/page1"
  else cat "$STUB/page1"; fi ;;
"GET /api/session?location%5Bdirectory%5D=/empty&limit=200") echo '{"data":[]}' ;;
"GET /api/session/ses_ub/message?limit=200") cat "$STUB/msgs_ub" ;;
"GET /api/session/"*"/message?limit=200") echo '{"data":[]}' ;;
"GET /api/session/ses_ub") cat "$STUB/ses_ub" ;;
"GET /api/session/ses_"*) echo '{"_tag":"SessionNotFoundError"}'; echo "HTTP 404 Not Found" >&2; exit 1 ;;
"GET /api/session?parentID=ses_ub&limit=200") cat "$STUB/kids_ub" ;;
"GET /api/session?parentID="*) echo '{"data":[]}' ;;
*) echo "unexpected $method $path" >&2; exit 99 ;;
esac
EOF
chmod +x "$W/bin/podman"
export PATH="$W/bin:$PATH"
ev() { "$BS" event --workdir "$W/wd" --event x "$@" > /dev/null || { echo "FAIL: batch-status.py event $*"; exit 1; }; }
ev --batch b1 --item gdal --package gdal --phase queued
ev --batch b1 --item gdal --phase landed
ev --batch b2 --item zed-item --package zed --phase queued
ev --batch b2 --item gdal --package gdal --phase queued

out="$W/out"; err="$W/err"; J="$W/wd/token-use.json"
run() { rm -f "$STUB/calls" "$J" "$W/wd/token-use.md"; "$TU" --container ctr --workdir "$W/wd" "$@" > "$out" 2> "$err"; }
q() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {"d": d}))' "$J" "$1"; }
row() { q "[{k: r[k] for k in ('tokens_input','tokens_cache_read','tokens_cache_write','tokens_out','tokens_reasoning')} for r in d['$1'] if r['$2'] == '$3'][0]"; }
T() { printf "{'tokens_input': %s, 'tokens_cache_read': %s, 'tokens_cache_write': %s, 'tokens_out': %s, 'tokens_reasoning': %s}" "$@"; }

run --directory /w; rc=$?
[ "$rc" = 0 ] && [ -f "$J" ] && [ -f "$W/wd/token-use.md" ] && pass "a run exits 0 and writes token-use.json and token-use.md" || fail "run: rc=$rc $(cat "$out" "$err")"
[ "$(grep -c 'cursor=pg2' "$STUB/calls")" = 2 ] && [ "$(q "d['total']['sessions']")" = 6 ] \
  && pass "every page of the directory's sessions is read, twice to see it settled" || fail "paging: $(cat "$STUB/calls") sessions=$(q "d['total']['sessions']")"
grep -q ' http://127.0.0.1:4096$' "$STUB/calls" && pass "the default server goes to opencode api" || fail "server: $(cat "$STUB/calls")"
[ "$(row by_top session ses_top1)" = "$(T 1234 7340 11 37 10)" ] && [ "$(row by_top session ses_top2)" = "$(T 50006 60 0 506 11)" ] \
  && pass "a top-level row is the sum of its whole tree, grandchildren included" || fail "tree: $(q "d['by_top']")"
[ "$(q "d['total']['tokens_input'], d['total']['tokens_cache_read'], d['total']['tokens_cache_write'], d['total']['tokens_out'], d['total']['tokens_reasoning']")" = "(51240, 7400, 11, 543, 21)" ] \
  && pass "the total keeps fresh input, cache read, cache write, output and reasoning apart" || fail "total: $(q "d['total']")"
[ "$(row by_package package gdal)" = "$(T 230 2300 0 23 5)" ] && [ "$(row by_phase phase update-build)" = "$(T 206 2060 0 26 8)" ] \
  && [ "$(row by_phase phase changes-review)" = "$(T 30 300 0 3 3)" ] \
  && [ "$(q "[(r['phase'], r['package']) for r in d['sessions'] if r['session']=='ses_zed'][0]")" = "('update-build', 'zed')" ] \
  && pass "a '<phase> <package>' title gives phase and package" || fail "title route: $(q "d['by_package']") $(q "d['by_phase']")"
[ "$(q "[(r['phase'], r['package']) for r in d['sessions'] if r['session']=='ses_gen'][0]")" = "('general', 'unattributed')" ] \
  && pass "any other sub-agent counts under its agent, package unattributed" || fail "agent route: $(q "d['sessions']")"
[ "$(row by_phase phase orchestration)" = "$(T 51000 5000 7 510 6)" ] \
  && [ "$(q "[(r['phase'], r['package']) for r in d['sessions'] if r['session']=='ses_top2'][0]")" = "('orchestration', 'orchestration')" ] \
  && [ "$(q "[r['title'] for r in d['by_top'] if r['session']=='ses_top2'][0]")" = Leap ] \
  && pass "a top-level session counts as orchestration under its own title" || fail "top route: $(q "d['by_phase']")"
[ "$(row by_batch batch b1)" = "$(T 230 2300 0 23 5)" ] && [ "$(row by_batch batch b2)" = "$(T 236 2360 0 29 11)" ] \
  && [ "$(row by_batch batch '(no batch)')" = "$(T 51004 5040 11 514 10)" ] \
  && pass "packages join to the batches of status/*.json, one package in both of its batches" || fail "batch: $(q "d['by_batch']")"
[ "$(row by_day day 2026-12-01)" = "$(T 1000 5000 7 10 1)" ] && [ "$(q "[r['day'] for r in d['by_day']]")" = "['2026-12-01', '2026-12-02', '2026-12-03']" ] \
  && pass "by day is by the session's creation day" || fail "day: $(q "d['by_day']")"
[ "$(q "sorted(d['sessions'][0])")" = "['agent', 'model', 'package', 'parent', 'phase', 'session', 'title', 'tokens_cache_read', 'tokens_cache_write', 'tokens_input', 'tokens_out', 'tokens_reasoning', 'top']" ] \
  && ! grep -q '"cost"' "$J" && pass "a session record carries the named fields and no cost" || fail "fields: $(q "d['sessions'][0]")"
"$BS" open --workdir "$W/wd" > /dev/null 2>&1 && pass "batch-status.py open still reads the work directory after a report" || fail "batch-status.py open fails beside the report"

run --directory /w --text; rc=$?
[ "$rc" = 0 ] && grep -q '^## By batch' "$out" && grep -Eq '^\| all +\| +51,240 \| +7,400 \| +11 \| +543 \| +21 \| +6 \|$' "$out" \
  && pass "--text prints the tables" || fail "--text: rc=$rc $(cat "$out")"

run --directory /w --since 2026-12-02; rc=$?
[ "$rc" = 0 ] && [ "$(q "d['total']['tokens_input']")" = 50240 ] && [ "$(q "[r['day'] for r in d['by_day']]")" = "['2026-12-02', '2026-12-03']" ] \
  && pass "--since drops what falls before that day" || fail "--since: rc=$rc $(q "d['total']")"

run --directory /w --messages; rc=$?
[ "$rc" = 0 ] && [ "$(row by_day day 2026-12-01)" = "$(T 150 1500 0 15 2)" ] && [ "$(row by_day day 2026-12-03)" = "$(T 50 500 0 5 0)" ] \
  && [ "$(q "len(d['by_day'])")" = 2 ] && [ "$(row by_model model p/m3)" = "$(T 50 500 0 5 0)" ] \
  && pass "--messages splits by the message's day and model" || fail "--messages: rc=$rc $(q "d['by_day']") $(q "d['by_model']")"

run --session ses_ub; rc=$?
[ "$rc" = 0 ] && [ "$(q "d['total']['tokens_input']")" = 230 ] && [ "$(q "[r['session'] for r in d['by_top']]")" = "['ses_ub']" ] \
  && pass "--session reads that session's tree only" || fail "--session: rc=$rc $(cat "$err") $(q "d['by_top']")"
run --session ses_gone; rc=$?
[ "$rc" = 1 ] && [ ! -f "$J" ] && pass "an unknown session is exit 1" || fail "unknown session: rc=$rc"

touch "$STUB/fail"; run --directory /w; rc=$?; rm -f "$STUB/fail"
[ "$rc" = 1 ] && [ ! -f "$J" ] && grep -q 'HTTP 500' "$err" && pass "an HTTP error is exit 1, nothing written" || fail "HTTP error: rc=$rc $(cat "$out" "$err")"
touch "$STUB/badjson"; run --directory /w; rc=$?; rm -f "$STUB/badjson"
[ "$rc" = 2 ] && [ ! -f "$J" ] && grep -q 'not JSON' "$err" && pass "an answer that is not JSON is exit 2, nothing written" || fail "bad JSON: rc=$rc $(cat "$out" "$err")"
rm -f "$J"; "$TU" --container dead --workdir "$W/wd" --directory /w > "$out" 2> "$err"; rc=$?
[ "$rc" = 2 ] && [ ! -f "$J" ] && pass "a container that is not there is exit 2" || fail "dead: rc=$rc $(cat "$err")"
run --directory /empty; rc=$?
[ "$rc" = 1 ] && [ ! -f "$J" ] && grep -q 'no session in directory /empty' "$err" && pass "a directory with no session is exit 1, never a zero report" || fail "empty: rc=$rc $(cat "$out" "$err")"
cp "$STUB/page2" "$STUB/page2.ok"; sed -i 's/"input":30,/"input":"30",/' "$STUB/page2"; run --directory /w; rc=$?; mv "$STUB/page2.ok" "$STUB/page2"
[ "$rc" = 2 ] && [ ! -f "$J" ] && grep -q 'tokens_input is not a count' "$err" && pass "a count that is not a number is exit 2" || fail "bad count: rc=$rc $(cat "$err")"
cp "$STUB/page2" "$STUB/page2.ok"; sed -i 's/"input":30,//' "$STUB/page2"; run --directory /w; rc=$?; mv "$STUB/page2.ok" "$STUB/page2"
[ "$rc" = 2 ] && [ ! -f "$J" ] && grep -q 'tokens_input is not a count: None' "$err" && pass "a missing count is exit 2, never a zero" || fail "missing count: rc=$rc $(cat "$err")"
cp "$STUB/page2" "$STUB/page2.ok"; sed -i 's/"tokens":{"input":4,/"tokenz":{"input":4,/' "$STUB/page2"; run --directory /w; rc=$?; mv "$STUB/page2.ok" "$STUB/page2"
[ "$rc" = 2 ] && [ ! -f "$J" ] && grep -q 'session ses_gen: no tokens object' "$err" && pass "a session with no tokens object is exit 2" || fail "missing tokens: rc=$rc $(cat "$err")"
touch "$STUB/drift"; run --directory /w; rc=$?; rm -f "$STUB/drift"
[ "$rc" = 2 ] && [ ! -f "$J" ] && grep -q 'did not settle' "$err" && pass "a listing that changes on every read is exit 2" || fail "drift: rc=$rc $(cat "$err")"
cp "$STUB/page2" "$STUB/page2.ok"; sed -i 's/"update-build zed 1.2"/"update-build 1.2"/; s/"look around"/"triage my packages"/' "$STUB/page2"; run --directory /w; rc=$?; mv "$STUB/page2.ok" "$STUB/page2"
[ "$rc" = 0 ] && [ "$(q "[(r['phase'], r['package']) for r in d['sessions'] if r['session'] in ('ses_zed', 'ses_gen')]")" = "[('geectl-update-build', 'unattributed'), ('general', 'unattributed')]" ] \
  && pass "a bare version or a word like 'my' is no package: the agent fallback applies" || fail "title words: rc=$rc $(q "d['sessions']")"
echo '{"items": 3' > "$W/wd/status/b3.json"; run --directory /w; rc=$?; rm -f "$W/wd/status/b3.json"
[ "$rc" = 3 ] && [ ! -f "$J" ] && grep -q 'b3.json' "$err" && pass "a corrupt batch status file is exit 3" || fail "corrupt status: rc=$rc $(cat "$err")"
run --directory /w --since 2026-13-01; rc=$?
[ "$rc" = 2 ] && [ ! -f "$STUB/calls" ] && pass "a bad --since is exit 2 before any call" || fail "bad --since: rc=$rc"
"$TU" --help > "$out" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q '^Exit: ' "$out" && pass "--help exits 0 with an Exit: line" || fail "--help: rc=$rc"

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
