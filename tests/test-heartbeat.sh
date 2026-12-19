#!/bin/bash
# test-heartbeat.sh — proves scripts/heartbeat.py drives the container's
# opencode server the way the automations API wants it, against a stub podman:
# create reads the session's directory and POSTs the automation there, the
# checklist prompt in the body on stdin (never on the command line), with the
# trigger, the target session and, for --mode finish, a 24-hour expiry; list
# names each target session's state (busy through a sub-agent session, idle,
# FORM while a question form waits); delete removes one by id; a 403 is exit 3
# with the line to add to the settings file, a missing automation exit 1, a
# malformed id exit 2 before any call, a dead container exit 2.
# Exit 0 = all assertions hold. Run from anywhere; paths are self-relative.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
HB="$HERE/../skills/opensuse-packaging/scripts/heartbeat.py"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }

[ -x "$HB" ] || { echo "FAIL: $HB missing or not executable"; exit 1; }

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" TMPDIR="$W" STUB="$W/stub"
mkdir -p "$HOME" "$STUB" "$W/bin"
# The stub answers `podman exec [-i] CTR sh -c 'opencode api M "$0" ...' PATH`
# like opencode api does: the JSON body on stdout and, on an error, "HTTP <code> ..."
# on stderr with exit 1.
cat > "$W/bin/podman" <<'EOF'
#!/bin/bash
[ "$1" = exec ] || exit 125
shift; stdin=0; [ "$1" = -i ] && { stdin=1; shift; }
ctr=$1; script=$4; path=$5
[ "$ctr" = dead ] && { echo "Error: no container with name or ID \"dead\" found" >&2; exit 125; }
# heartbeat-check.json, read with cat: absent unless the test writes it
[ "$2" = cat ] && { [ -f "$STUB/checkcfg" ] && cat "$STUB/checkcfg" && exit 0; echo "cat: $3: No such file or directory" >&2; exit 1; }
method=$(sed -n 's/^opencode api \([A-Z]*\) .*/\1/p' <<<"$script")
printf '%s %s %s\n' "$method" "$path" "$script" >> "$STUB/calls"
[ "$stdin" = 1 ] && cat > "$STUB/body"
case "$method $path" in
"GET /api/session/ses_main") echo '{"data":{"id":"ses_main","title":"Factory","time":{"busy":5,"idle":9},"location":{"directory":"/work/dir"}}}' ;;
"GET /api/session/ses_kid") echo '{"data":{"id":"ses_kid","time":{"busy":9,"idle":5}}}' ;;
"GET /api/session/ses_idle") echo '{"data":{"id":"ses_idle","time":{"busy":1,"idle":2},"location":{"directory":"/w"}}}' ;;
"GET /api/session/ses_deep") echo '{"data":{"id":"ses_deep","time":{"busy":1,"idle":2}}}' ;;
"GET /api/session/ses_many") echo '{"data":{"id":"ses_many","time":{"busy":1,"idle":2}}}' ;;
"GET /api/session/ses_broken") echo '{"data":{"id":"ses_broken","time":{"busy":1,"idle":2}}}' ;;
"GET /api/session?parentID=ses_deep&"*) echo '{"data":[{"id":"ses_pkg","time":{"busy":1,"idle":2}}]}' ;;
"GET /api/session?parentID=ses_pkg&"*) echo '{"data":[{"id":"ses_rev","time":{"busy":9,"idle":2}}]}' ;;
"GET /api/session?parentID=ses_many&"*"cursor=pg2"*) echo '{"data":[{"id":"ses_p2","time":{"busy":9,"idle":2}}],"cursor":{"next":null}}' ;;
"GET /api/session?parentID=ses_many&"*) echo '{"data":[{"id":"ses_p1","time":{"busy":1,"idle":2}}],"cursor":{"next":"pg2"}}' ;;
"GET /api/session?parentID=ses_broken&"*) echo '{"_tag":"Boom"}'; echo "HTTP 500 Internal Server Error" >&2; exit 1 ;;
"GET /api/session/ses_"*) echo '{"_tag":"SessionNotFoundError"}'; echo "HTTP 404 Not Found" >&2; exit 1 ;;
"GET /api/session?parentID=ses_main"*) echo '{"data":[{"id":"ses_kid","time":{"busy":9,"idle":5}}]}' ;;
"GET /api/session?parentID="*) echo '{"data":[]}' ;;
"POST /api/experimental/automation")
  [ -f "$STUB/off" ] && { echo '{"_tag":"Forbidden","message":"experimental automations are not enabled"}'; echo "HTTP 403 Forbidden" >&2; exit 1; }
  echo '{"data":{"id":"aut_new1"}}' ;;
"GET /api/experimental/automation")
  echo '{"data":[{"id":"aut_a","name":"hb main","directory":"/d1","status":"active","lastOutcome":"fired","trigger":{"type":"every","every":"15 minutes"},"action":{"type":"prompt","to":{"session":"ses_main"}}},{"id":"aut_b","name":"hb idle","directory":"/d1","status":"active","trigger":{"type":"cron","cron":"0 7 * * *"},"action":{"type":"prompt","to":{"session":"ses_idle"}}},{"id":"aut_c","name":"hb form","directory":"/d2","status":"paused","trigger":{"type":"every","every":"1 hour"},"action":{"type":"prompt","to":{"session":"ses_form"}}},{"id":"aut_d","name":"hb deep","directory":"/d1","status":"active","trigger":{"type":"every","every":"15 minutes"},"action":{"type":"prompt","to":{"session":"ses_deep"}}},{"id":"aut_e","name":"hb many","directory":"/d1","status":"active","trigger":{"type":"every","every":"15 minutes"},"action":{"type":"prompt","to":{"session":"ses_many"}}},{"id":"aut_f","name":"hb broken","directory":"/d1","status":"active","trigger":{"type":"every","every":"15 minutes"},"action":{"type":"prompt","to":{"session":"ses_broken"}}},{"id":"aut_g","name":"hb bad","directory":"/d1","status":"active","trigger":{"type":"every","every":"15 minutes"},"action":{"type":"prompt","to":{"session":"../x"}}}]}' ;;
"GET /api/form?location[directory]=/d2") echo '{"data":[{"id":"frm_1","sessionID":"ses_form"}]}' ;;
"GET /api/form?location[directory]="*) echo '{"data":[]}' ;;
"DELETE /api/experimental/automation/aut_a") echo '{"data":true}' ;;
"DELETE /api/experimental/automation/"*) echo '{"_tag":"AutomationNotFoundError"}'; echo "HTTP 404 Not Found" >&2; exit 1 ;;
*) echo "unexpected $method $path" >&2; exit 99 ;;
esac
EOF
chmod +x "$W/bin/podman"
export PATH="$W/bin:$PATH"
out="$W/out"; err="$W/err"
run() { rm -f "$STUB/calls" "$STUB/body"; "$HB" --container ctr "$@" > "$out" 2> "$err"; }
body() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {"d": d}))' "$STUB/body" "$1"; }

run create --session ses_main --mode drain; rc=$?
[ "$rc" = 0 ] && grep -q '^created aut_new1 ' "$out" && pass "create drain exits 0 and names the new automation" || fail "create drain: rc=$rc $(cat "$out" "$err")"
[ "$(body 'd["directory"]')" = /work/dir ] && pass "the automation runs in the session's directory" || fail "directory: $(body 'd.get("directory")')"
[ "$(body 'd["action"]["to"]["session"]')" = ses_main ] && [ "$(body 'd["trigger"]')" = "{'type': 'every', 'every': '15 minutes'}" ] \
  && pass "it prompts the session every 15 minutes by default" || fail "trigger/target: $(cat "$STUB/body")"
p=$(body 'd["action"]["prompt"]')
grep -q 'never use the question tool' <<<"$p" && grep -q 'ONE line `HEARTBEAT' <<<"$p" && grep -q 'QUEUE-EMPTY' <<<"$p" \
  && grep -q 'batch-status.py open --workdir /work/dir/reports' <<<"$p" \
  && pass "the drain prompt carries the unattended rule, the HEARTBEAT line, QUEUE-EMPTY and the work directory" || fail "drain prompt: $p"
[ "$(body '"expires" in d')" = False ] && pass "a drain heartbeat does not expire by default" || fail "drain expires"
grep -q 'Heartbeat\|HEARTBEAT' "$STUB/calls" && fail "the prompt went on the command line" || pass "the prompt goes on stdin, not the command line"

run create --session ses_main --mode finish --every "30 minutes" --workdir /r; rc=$?
p=$(body 'd["action"]["prompt"]')
[ "$rc" = 0 ] && [ "$(body 'd["expires"]')" = "in 24 hours" ] && grep -q 'DONE <batch>' <<<"$p" && grep -q 'Start no new item' <<<"$p" \
  && grep -q 'every 30 minutes' <<<"$p" && grep -q -- '--workdir /r\b' <<<"$p" \
  && pass "finish starts nothing new, replies DONE and expires in 24 hours" || fail "finish: rc=$rc $(cat "$STUB/body")"
run create --session ses_main --mode drain --expires "in 2 hours"
[ "$(body 'd["expires"]')" = "in 2 hours" ] && pass "--expires is passed through" || fail "--expires"

# A heartbeat that read `open | head -3` answered QUEUE-EMPTY over 50 idle items:
# both prompts read open whole and leave no STALE or agentless queued item untouched.
for mode in drain finish; do
  run create --session ses_main --mode $mode
  p=$(body 'd["action"]["prompt"]')
  grep -q 'open --workdir [^ ]* --json and read all of it; never cut it with head or tail' <<<"$p" && ! grep -qE '\| *(head|tail)' <<<"$p" \
    && pass "$mode: open is read whole as JSON (untruncated ids), never through head or tail" || fail "$mode reads open whole: $p"
  # The prompt names the JSON field: STALE only appears in open's text table.
  # shellcheck disable=SC2016  # the backticks are prompt text, not shell
  grep -qF 'Each other stale item (`"stale": true`; the JSON has no STALE text) and each queued item with `"agent": null`:' <<<"$p" \
    && pass "$mode: stale items are named by open --json's own field" || fail "$mode stale field: $p"
  grep -q 'Each other stale item .* and each queued item with .*: .*spawn a sub-agent for it (or leave it queued while the work lane is full), close it as superseded, or block it' <<<"$p" \
    && pass "$mode: every stale or agentless queued item is restarted, left for a full lane, closed or blocked" || fail "$mode stale: $p"
  # A filed item waits weeks on a devel maintainer: checked, never re-dispatched or blocked.
  grep -q 'A filed item: check its SR or PR .*; it stays filed with no event unless its state changed\.' <<<"$p" \
    && grep -q 'Any other item outside filed and waiting-user with no sub-agent running' <<<"$p" \
    && pass "$mode: a filed item is only checked, never re-dispatched or blocked" || fail "$mode filed: $p"
done
run create --session ses_main --mode drain
p=$(body 'd["action"]["prompt"]')
grep -q '.QUEUE-EMPTY <batch>. only when open lists no item outside waiting-user and filed, nothing is in flight' <<<"$p" \
  && pass "drain: QUEUE-EMPTY with only waiting-user or filed items open and nothing in flight" || fail "drain QUEUE-EMPTY: $p"
A0="$HERE/../contrib/container/automations/package-update-check.json"
fa=$(jq -r '.action.prompt' "$A0" | grep -o "start ONE agent named '[^']*'" | cut -d"'" -f2)
[ -n "$fa" ] && "$HERE/../skills/opensuse-packaging/scripts/batch-status.py" event --workdir "$W" --batch b --item sweep-find-b --phase queued --agent "$fa" --event q > /dev/null 2>&1 \
  && pass "the update check's find agent name '$fa' is one batch-status.py accepts" || fail "find agent name '$fa' refused"

# A session the heartbeat check drives gets no model heartbeat on top.
printf '{"checks": [{"session": "ses_main", "workdir": "/work/dir"}]}' > "$STUB/checkcfg"
run create --session ses_main --mode drain; rc=$?
[ "$rc" = 2 ] && grep -q 'heartbeat check already drives ses_main' "$err" && ! grep -q '^POST' "$STUB/calls" 2>/dev/null \
  && pass "create refuses a session heartbeat-check.json names, before any POST" || fail "create on a checked session: rc=$rc $(cat "$err")"
printf '{"checks": [{"session": "ses_other"}]}' > "$STUB/checkcfg"
run create --session ses_main --mode drain; rc=$?
[ "$rc" = 0 ] && pass "create goes on when heartbeat-check.json names other sessions" || fail "create beside another check: rc=$rc $(cat "$err")"
printf 'not json' > "$STUB/checkcfg"
run create --session ses_main --mode drain; rc=$?
[ "$rc" = 0 ] && pass "create goes on over an unreadable heartbeat-check.json" || fail "create, bad check config: rc=$rc $(cat "$err")"
rm -f "$STUB/checkcfg"

touch "$STUB/off"
run create --session ses_main --mode drain; rc=$?
[ "$rc" = 3 ] && grep -q '"automations": true at the top level' "$err" && grep -q 'opencode.json' "$err" \
  && pass "automations switched off: exit 3 naming the settings line to add" || fail "off: rc=$rc $(cat "$err")"
rm -f "$STUB/off"

run create --session ses_gone --mode drain; rc=$?
[ "$rc" = 1 ] && grep -q 'HTTP 404' "$err" && pass "an unknown session is exit 1" || fail "unknown session: rc=$rc $(cat "$err")"
run create --session 'ses_x;rm' --mode drain; rc=$?
[ "$rc" = 2 ] && [ ! -e "$STUB/calls" ] && pass "a malformed session id is exit 2 before any call" || fail "bad session id: rc=$rc"
run create --session ses_main --mode sprint; rc=$?
[ "$rc" = 2 ] && pass "an unknown mode is a usage error" || fail "bad mode: rc=$rc"

run list; rc=$?
[ "$rc" = 0 ] && grep -q '^aut_a .* ses_main busy ' "$out" && pass "list: busy through a sub-agent session" || fail "list busy: $(cat "$out" "$err")"
grep -q '^aut_b .* ses_idle idle ' "$out" && pass "list: idle when neither the session nor a child runs" || fail "list idle: $(cat "$out")"
grep -q '^aut_c .* ses_form FORM ' "$out" && grep -q '^FORM frm_1 waits in ses_form' "$out" \
  && pass "list: a waiting question form is named, with the hint that a heartbeat cannot answer it" || fail "list form: $(cat "$out")"
grep -q '^aut_d .* ses_deep busy ' "$out" && pass "list: busy when an idle sub-agent's own review agent runs (a grandchild)" || fail "list grandchild: $(cat "$out")"
grep -q '^aut_e .* ses_many busy ' "$out" && pass "list: the children's later pages are read too" || fail "list paging: $(cat "$out")"
grep -q '^aut_f .* ses_broken unknown ' "$out" && pass "list: a failed child lookup is unknown, and the rest of the list still prints" || fail "list broken: $(cat "$out")"
grep -q '^aut_g .* - ' "$out" && ! grep -q 'parentID=\.\./x' "$STUB/calls" && pass "list: a target that is no session id is never looked up" || fail "list bad id: $(cat "$out")"
[ "$(grep -c '^GET /api/form?location\[directory\]=' "$STUB/calls")" = 2 ] && ! grep -q '^GET /api/form ' "$STUB/calls" \
  && pass "list: forms are read once per automation directory" || fail "form queries: $(grep form "$STUB/calls")"
run list --json; rc=$?
[ "$rc" = 0 ] && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert [r["state"] for r in d]==["busy","idle","FORM","busy","busy","unknown",None]' "$out" \
  && pass "list --json carries the same states" || fail "list --json: $(cat "$out" "$err")"

run delete --id aut_a; rc=$?
[ "$rc" = 0 ] && grep -q '^DELETE /api/experimental/automation/aut_a ' "$STUB/calls" && pass "delete removes one by id" || fail "delete: rc=$rc"
run delete --id aut_zz; rc=$?
[ "$rc" = 1 ] && pass "deleting a missing automation is exit 1" || fail "delete missing: rc=$rc"
run delete --id '../session'; rc=$?
[ "$rc" = 2 ] && [ ! -e "$STUB/calls" ] && pass "a malformed automation id is exit 2 before any call" || fail "bad aut id: rc=$rc"

rm -f "$STUB/calls"; "$HB" --container dead list > "$out" 2> "$err"; rc=$?
[ "$rc" = 2 ] && grep -q 'no answer from the server in dead' "$err" && pass "a container that is not there is exit 2" || fail "dead: rc=$rc $(cat "$err")"

"$HB" --help > "$out" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q 'Exit codes:' "$out" && pass "--help exits 0 and declares the exit codes" || fail "--help rc=$rc"

# The example automations ship off: each is a create body with placeholders
# for the session and its directory, no real id, and the image switches
# nothing on (it leaves experimental to the instance's settings file).
A="$HERE/../contrib/container/automations"
n=0
for f in "$A"/*.json; do
  n=$((n+1))
  python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert set(d) <= {"directory", "name", "trigger", "action", "expires"}, set(d)
assert d["directory"] == "<DIR>" and d["action"]["to"] == {"session": "<SESSION>"}
assert d["action"]["type"] == "prompt" and d["action"]["prompt"].strip() and d["name"]
assert d["trigger"]["type"] in ("every", "cron")
' "$f" 2>"$err" && pass "example $(basename "$f") is a create body with the placeholders" || fail "example $(basename "$f"): $(cat "$err")"
done
[ "$n" -ge 5 ] && pass "$n example automations ship" || fail "only $n example automations"
grep -lE 'ses_[A-Za-z0-9]{6,}|aut_[A-Za-z0-9]{6,}|/home/[a-z]|home:[a-z]+:' "$A"/*.json && fail "an example names a real session, home path or home project" \
  || pass "no example names a real session, automation, home path or home project"
grep -q 'automations/' "$HERE/../contrib/container/README.md" && grep -q 'heartbeat.py' "$A/README.md" \
  && pass "the container README points at the examples, and they at heartbeat.py" || fail "examples not mentioned"
jq -e 'has("experimental") | not' "$HERE/../contrib/container/opencode.json" > /dev/null \
  && pass "the image's opencode.json leaves experimental (automations) to the settings file" || fail "the image sets experimental"

[ "$fails" = 0 ] && echo "ALL PASS" || echo "$fails FAILED"
[ "$fails" = 0 ]
