#!/bin/bash
# test-heartbeat-check.sh — proves `heartbeat.py check` wakes a batch session
# only for a reason and never on a failed read, against a stub podman (or a
# stub opencode with --local) serving fixture JSON and stub queue scripts:
# a busy session is left alone; an uncollected sub-agent, a stalled item (its
# package named by no running sub-agent, as a whole word), a restart, new
# queue work while a slot is free and a long silence each wake it, all in one
# prompt; a reason is not sent again within --repeat; a missing status/
# directory or a queue row it cannot read is a failure; a state it cannot
# write sends nothing; a dry run leaves the real state alone; the queue
# scripts get no server password; the real sr-status.py --brief output parses;
# --config picks the entries of this work directory; the image's entrypoint
# runs its command and the check beside the server, and a failing check
# stops neither.
# Exit 0 = all assertions hold. Run from anywhere; paths are self-relative.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REAL="$HERE/../skills/opensuse-packaging/scripts"
START="$HERE/../contrib/container/agent-start"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" TMPDIR="$W" STUB="$W/stub"
unset XDG_STATE_HOME
mkdir -p "$HOME" "$STUB" "$W/bin" "$W/scripts"
# The check runs the queue scripts beside itself: a copy of it, with stubs for them.
for f in heartbeat.py _opencode.py _sanitize.py batch-status.py; do cp "$REAL/$f" "$W/scripts/"; done
for q in sr-status incoming-requests; do
  cat > "$W/scripts/$q.py" <<'EOF'
import os, sys
stub = os.environ["STUB"]
name = os.path.basename(sys.argv[0])[:-3]
pw = any(k in os.environ for k in ("OPENCODE_PASSWORD", "OPENCODE_SERVER_PASSWORD"))
with open(os.path.join(stub, "calls"), "a") as f:
    f.write(f"queue {name} {' '.join(sys.argv[1:])} password={pw}\n")
out = os.path.join(stub, name + ".out")
if os.path.exists(out):
    sys.stdout.write(open(out).read())
sys.exit(int(open(out + ".rc").read()) if os.path.exists(out + ".rc") else 0)
EOF
done
HB="$W/scripts/heartbeat.py"

# `podman exec [-i] CTR sh -c 'opencode api M "$0" ...' PATH` answers from
# $STUB: active.json (active-N.json for the Nth read when there is one),
# session.json, children.json, sess-<id>.json for any other session,
# forms.json and perms.json; a prompt's body lands in prompt.json.
cat > "$W/bin/podman" <<'EOF'
#!/bin/bash
case $1 in
inspect) [ -f "$STUB/started" ] && { cat "$STUB/started"; exit 0; }; echo "no such container" >&2; exit 125 ;;
exec) shift ;;
*) exit 125 ;;
esac
[ "$1" = -i ] && shift
script=$4; path=$5
method=$(sed -n 's/^opencode api \([A-Z]*\) .*/\1/p' <<<"$script")
exec "$(dirname "$0")/answer" "$method" "$path"
EOF
cat > "$W/bin/answer" <<'EOF'
#!/bin/bash
echo "$1 $2" >> "$STUB/calls"
case "$1 $2" in
"GET /api/session/active")
  n=$(grep -c '^GET /api/session/active$' "$STUB/calls")
  if [ -f "$STUB/active-$n.json" ]; then cat "$STUB/active-$n.json"; else cat "$STUB/active.json"; fi ;;
"GET /api/session/ses_main") cat "$STUB/session.json" ;;
"GET /api/session?parentID=ses_main&"*) cat "$STUB/children.json" ;;
"GET /api/session?parentID="*) echo '{"data":[]}' ;;
"GET /api/form?location[directory]="*) if [ -f "$STUB/forms.json" ]; then cat "$STUB/forms.json"; else echo '{"data":[]}'; fi ;;
"GET /api/permission/request?location[directory]="*) if [ -f "$STUB/perms.json" ]; then cat "$STUB/perms.json"; else echo '{"data":[]}'; fi ;;
"GET /api/session/ses_"*) f="$STUB/sess-${2#/api/session/}.json"; if [ -f "$f" ]; then cat "$f"; else echo '{"_tag":"SessionNotFoundError"}'; echo "HTTP 404 Not Found" >&2; exit 1; fi ;;
"GET /api/experimental/automation") if [ -f "$STUB/auts.json" ]; then cat "$STUB/auts.json"; else echo '{"data":[]}'; fi ;;
"POST /api/session/ses_main/prompt")
  [ -f "$STUB/prompt-fails" ] && { echo '{"_tag":"Boom"}'; echo "HTTP 500 Internal Server Error" >&2; exit 1; }
  cat > "$STUB/prompt.json"; echo '{"data":true}' ;;
*) echo "unexpected $1 $2" >&2; exit 99 ;;
esac
EOF
# --local: opencode api METHOD PATH --server URL [-d BODY]
cat > "$W/bin/opencode" <<'EOF'
#!/bin/bash
[ "$1" = api ] || exit 99
if [ "${6:-}" = -d ]; then printf '%s' "$7" | "$(dirname "$0")/answer" "$2" "$3"; else "$(dirname "$0")/answer" "$2" "$3" </dev/null; fi
EOF
chmod +x "$W/bin/"*
export PATH="$W/bin:$PATH"

WD="$W/work/reports"
mkdir -p "$WD"
NOW=$(date +%s)
ms() { echo "$(( (NOW - $1) * 1000 ))"; }
session() { printf '{"data":{"id":"ses_main","title":"batch","time":{"busy":%s,"idle":%s},"location":{"directory":"%s"}}}\n' "$(ms $(($1 + 60)))" "$(ms "$1")" "$W/work" > "$STUB/session.json"; }
# kids '<id> <idle seconds ago> <title>' ...
kids() {
  local out='' id ago title
  for k in "$@"; do
    read -r id ago title <<<"$k"
    out="$out${out:+,}{\"id\":\"$id\",\"title\":\"$title\",\"time\":{\"busy\":$(ms $((ago + 60))),\"idle\":$(ms "$ago")}}"
  done
  printf '{"data":[%s]}\n' "$out" > "$STUB/children.json"
}
active() { local out='' s; for s in "$@"; do out="$out${out:+,}\"$s\":{\"type\":\"busy\"}"; done; printf '{"data":{%s}}\n' "$out" > "$STUB/active.json"; }
BS="$W/scripts/batch-status.py"
item() { "$BS" event --workdir "$WD" --batch b1 --item "$1" --package "$1" --phase queued --event queued > /dev/null || fail "event $1 queued"
         [ "$2" = queued ] || "$BS" event --workdir "$WD" --batch b1 --item "$1" --phase "$2" --agent "update-build" --event "$2" > /dev/null || fail "event $1 $2"; }
# age ITEM MINUTES: its last event that long ago
age() { python3 -I -c '
import json, sys, time
p = sys.argv[1]; d = json.load(open(p))
for i in d["items"]:
    if i["id"] == sys.argv[2]:
        i["event_time"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 60 * int(sys.argv[3])))
json.dump(d, open(p, "w"))' "$WD/status/b1.json" "$1" "$2"; }
reset() { rm -rf "$HOME/.local/state" "${STUB:?}"/*; mkdir -p "$STUB"; echo "2026-12-01 10:00:00 +0000 UTC" > "$STUB/started"; session 600; kids; active; }
out="$W/out"; err="$W/err"
check() { rm -f "$STUB/calls" "$STUB/prompt.json"; "$HB" --container ctr check --session ses_main "$@" > "$out" 2> "$err"; }
prompt() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["text"])' "$STUB/prompt.json"; }
posted() { grep -q '^POST /api/session/ses_main/prompt$' "$STUB/calls" 2>/dev/null; }

item gdal updating; item foo updating; item waits queued; item filedpkg filed; item idle1 queued
"$BS" event --workdir "$WD" --batch b1 --item waits --phase waiting-user --event ask --ask "which one?" > /dev/null || fail "event waits waiting-user"
for i in gdal foo waits filedpkg idle1; do age "$i" 120; done

# busy: nothing read beyond the sessions, nothing sent
reset; active ses_main; check --queue incoming; rc=$?
[ "$rc" = 0 ] && grep -q 'busy, left alone' "$out" && ! posted && ! grep -q '^queue ' "$STUB/calls" \
  && pass "a busy session is left alone: no queue read, no prompt" || fail "busy: rc=$rc $(cat "$out" "$err")"
# busy again after the slow queue read: still no prompt
reset; printf '{"data":{"ses_main":{}}}\n' > "$STUB/active-2.json"; check --queue incoming; rc=$?
[ "$rc" = 0 ] && grep -q 'busy, left alone' "$out" && ! posted && grep -q '^queue incoming' "$STUB/calls" \
  && pass "a session that turned busy during the queue read is left alone" || fail "busy after queue: rc=$rc $(cat "$out" "$err")"
rm -f "$STUB/active-2.json"; check --queue incoming
grep -q '^queue incoming' "$STUB/calls" && pass "a queue read thrown away for a busy session is not counted: the next check reads again" || fail "looked advanced: $(cat "$STUB/calls")"

# the order: the queue first, then the sessions and the board again
reset; check --queue incoming
awk '/^queue /{q=NR} /^GET \/api\/session\/active$/{a[++n]=NR} END{exit !(n==2 && a[1]<q && q<a[2])}' "$STUB/calls" \
  && pass "the slow queue read comes between two reads of the sessions" || fail "order: $(cat "$STUB/calls")"

# uncollected sub-agent; stalled items; whole-word names
reset; kids "ses_k1 60 update-build x" "ses_k2 3600 update-build gdal" "ses_k6 60 update-build foo-bar"; active ses_k6; check; rc=$?
p=$(prompt 2>/dev/null)
[ "$rc" = 0 ] && grep -q 'woke' "$out" && posted && grep -q 'sub-agent ses_k1 (update-build x) ended after the session did' <<<"$p" \
  && pass "an idle sub-agent that ended after the session wakes it" || fail "handback: rc=$rc $(cat "$out" "$err")"
grep -q 'sub-agent ses_k2' <<<"$p" && fail "a sub-agent that ended before the session's last turn counts" || pass "a sub-agent collected before the session's last turn is no reason"
grep -q 'b1/foo is updating, no event since' <<<"$p" && pass "a stalled item named by no running sub-agent wakes it; foo-bar does not name foo" || fail "stalled foo: $p"
reset; kids "ses_k1 60 update-build gdal" "ses_k3 60 update-build foo"; active ses_k1 ses_k3; check
! grep -q 'b1/gdal\|b1/foo' "$out" && pass "an item a running sub-agent names as a whole word is not stalled" || fail "named: $(cat "$out")"
grep -q 'waits\|filedpkg' "$out" && fail "a waiting-user or filed item counted as stalled" || pass "waiting-user and filed items are never stalled"
grep -q 'queued on the board: b1/idle1' "$out" && pass "a queued item with no agent is offered while a slot is free" || fail "queued: $(cat "$out")"
check --slots 2
grep -q 'idle1' "$out" && fail "queued work offered with no slot free" || pass "no slot free: queued work waits"
reset; age gdal 10; kids; check
! grep -q 'b1/gdal' "$out" && grep -q 'b1/foo' "$out" && pass "an item with an event within --stale is not stalled" || fail "fresh: $(cat "$out")"
age gdal 120
# A recorded blocker with no agent: no "re-checked, unchanged" events needed.
"$BS" event --workdir "$WD" --batch b1 --item foo --phase ready-to-file --no-agent --blocker "OBS reads time out" --event "filing refused" > /dev/null || fail "event foo blocked"
age foo 120; reset; kids; check
! grep -q 'b1/foo' "$out" && grep -q 'b1/gdal' "$out" && pass "an item with a recorded blocker and no agent is not stalled" || fail "blocker: $(cat "$out")"
"$BS" event --workdir "$WD" --batch b1 --item foo --phase updating --blocker "OBS reads time out" --event "blocker kept" > /dev/null || fail "event foo updating"
age foo 120; reset; kids; check
grep -q 'b1/foo' "$out" && pass "a kept blocker does not hide an idle updating item" || fail "updating blocker: $(cat "$out")"
"$BS" event --workdir "$WD" --batch b1 --item foo --phase updating --agent update-build --no-blocker --event "retry" > /dev/null || fail "event foo unblocked"
age foo 120
# A timer automation on the same session: the check's line says so.
reset; kids; printf '{"data":[{"id":"aut_x","trigger":{"type":"every","every":"15 minutes"},"action":{"type":"prompt","to":{"session":"ses_main"}}},{"id":"aut_y","trigger":{"type":"every","every":"15 minutes"},"action":{"type":"prompt","to":{"session":"ses_other"}}}]}' > "$STUB/auts.json"; check
grep -q 'NOTE: automation aut_x prompts it too' "$out" && ! grep -q aut_y "$out" && pass "a timer automation on the checked session is named in the line" || fail "twin note: $(cat "$out")"

# one prompt for all reasons, after the checklist
reset; kids "ses_k1 60 update-build x"; check
p=$(prompt)
[ "$(grep -c '^POST ' "$STUB/calls")" = 1 ] && grep -q '^HEARTBEAT (automated every few minutes, sent only when the heartbeat check finds work' <<<"$p" \
  && grep -q "batch-status.py open --workdir $WD --json" <<<"$p" && [ "$(grep -c '^- ' <<<"$p")" -ge 3 ] \
  && pass "every reason goes in one prompt after the drain checklist" || fail "one prompt: $(cat "$STUB/calls") $p"

# repeat suppression
check; rc=$?
[ "$rc" = 0 ] && ! posted && grep -q 'nothing to do' "$out" && pass "the same reasons are not sent again within --repeat" || fail "repeat: rc=$rc $(cat "$out")"
check --repeat 0
posted && pass "after --repeat they are sent again" || fail "repeat 0: $(cat "$out")"
kids "ses_k1 60 update-build x" "ses_k4 30 update-build y"; check
p=$(prompt 2>/dev/null)
posted && grep -q 'ses_k4' <<<"$p" && ! grep -q 'ses_k1\|b1/foo' <<<"$p" && pass "a new reason is sent alone, the suppressed ones not again" || fail "new reason: $(cat "$out")"
touch "$STUB/prompt-fails"; kids "ses_k5 30 update-build z"; check; rc=$?
[ "$rc" = 1 ] && grep -q 'FAILED prompt: POST /api/session/ses_main/prompt: HTTP 500' "$out" && pass "a prompt the server refuses is a failure" || fail "prompt refused: rc=$rc $(cat "$out")"
rm -f "$STUB/prompt-fails"; check
posted && grep -q 'ses_k5' <<<"$(prompt)" && pass "a prompt that failed is sent again at the next check" || fail "prompt failure: $(cat "$out")"

# restart
reset; check; check
! posted && pass "the first check only records the start" || fail "first start: $(cat "$out")"
echo "2026-12-02 08:00:00 +0000 UTC" > "$STUB/started"; check
posted && grep -q 'the container restarted since the last check' <<<"$(prompt)" && pass "a new start time wakes the session" || fail "restart: $(cat "$out")"
reset; rm "$STUB/started"; check; rc=$?
[ "$rc" = 1 ] && grep -q 'FAILED start time: podman inspect ctr' "$out" && pass "a start time it cannot read is a failure" || fail "no start: rc=$rc $(cat "$out")"

# missing status/: a failed read, never "nothing to do"
reset; check --workdir "$W/nowhere"; rc=$?
[ "$rc" = 1 ] && grep -q "FAILED board: no $W/nowhere/status directory" "$out" && ! grep -q 'nothing to do' "$out" \
  && pass "a missing status/ directory is a failed read" || fail "no status: rc=$rc $(cat "$out")"
mkdir -p "$W/emptyboard/status"; reset; check --workdir "$W/emptyboard"; rc=$?
[ "$rc" = 0 ] && grep -q 'nothing to do' "$out" && pass "an empty status/ directory is an empty board" || fail "empty board: rc=$rc $(cat "$out")"

# queue: unreadable row, failed script, new work, offered once, declines baseline
reset; printf '123\tsubmit\tdevel:x/foo\tnew\t2026-12-01\tmaintainer\tdesc\nsomething else\n' > "$STUB/incoming-requests.out"
check --workdir "$W/emptyboard" --queue incoming; rc=$?
[ "$rc" = 1 ] && grep -q "FAILED queue incoming: incoming-requests.py: a row it cannot read: 'something else'" "$out" && ! grep -q 'new:' "$out" \
  && pass "a queue row it cannot read is a failed read, nothing offered" || fail "bad row: rc=$rc $(cat "$out")"
reset; echo "ERROR: OBS query failed" > "$STUB/incoming-requests.out"; echo 2 > "$STUB/incoming-requests.out.rc"
check --workdir "$W/emptyboard" --queue incoming; rc=$?
[ "$rc" = 1 ] && grep -q 'FAILED queue incoming: incoming-requests.py exit 2' "$out" && pass "a queue script that fails is a failed read" || fail "queue exit: rc=$rc $(cat "$out")"
reset; printf '123\tsubmit\tdevel:x/foo\tnew\t2026-12-01\tmaintainer\tdesc\tmore\n' > "$STUB/incoming-requests.out"
OPENCODE_PASSWORD=secret OPENCODE_SERVER_PASSWORD=secret check --workdir "$W/emptyboard" --queue incoming; rc=$?
[ "$rc" = 0 ] && posted && grep -q 'new: 123 submit -> devel:x/foo (new)' <<<"$(prompt)" && pass "new incoming work wakes a session with a free slot" || fail "incoming: rc=$rc $(cat "$out" "$err")"
grep -q 'password=False' "$STUB/calls" && ! grep -q 'password=True' "$STUB/calls" && pass "the queue scripts start without the server password" || fail "password: $(grep queue "$STUB/calls")"
check --workdir "$W/emptyboard" --queue incoming --queue-every 0 --repeat 0
! posted && grep -q '^queue ' "$STUB/calls" && pass "queue work is offered once" || fail "offered twice: $(cat "$out")"
check --workdir "$W/emptyboard" --queue incoming
! grep -q '^queue ' "$STUB/calls" && pass "the queue is read at most every --queue-every minutes" || fail "queue every: $(cat "$STUB/calls")"
reset; printf '9\tsubmit\tdevel:x/bar\tnew\t2026-12-01\tmaintainer\td\n' > "$STUB/incoming-requests.out"
kids "ses_r1 60 update-build a"; active ses_r1; check --workdir "$W/emptyboard" --queue incoming --slots 1
! posted && pass "no slot free: queue work is not offered" || fail "slots: $(cat "$out")"
active; kids; check --workdir "$W/emptyboard" --queue incoming --slots 1
posted && grep -q 'new: 9 submit' <<<"$(prompt)" && pass "once a slot is free the queue is read again and the work offered" || fail "slot freed: $(cat "$out" "$STUB/calls")"
reset
# shellcheck disable=SC2016  # the backticks are sr-status.py's own text
printf '### Submissions for `me` — 1 shown (OBS SRs + src.opensuse.org PRs)\n\n  SR 1001  [declined ]   branches:x/foo -> devel:x/foo\n' > "$STUB/sr-status.out"
check --workdir "$W/emptyboard" --queue declines
! posted && grep -q 'nothing to do' "$out" && pass "the first declines read only records what is there" || fail "baseline: $(cat "$out")"
printf '  PR #7  [closed   ]   pool/foo\n' >> "$STUB/sr-status.out"
check --workdir "$W/emptyboard" --queue declines --queue-every 0
p=$(prompt 2>/dev/null)
posted && grep -q 'new: PR pool/foo#7 closed' <<<"$p" && ! grep -q 'SR 1001' <<<"$p" && pass "a later decline is offered" || fail "decline: $(cat "$out")"
# shellcheck disable=SC2016  # the backticks are sr-status.py's own text
printf '### Submissions for `me` — 1 shown (OBS SRs; src.opensuse.org PRs UNKNOWN: the created leg failed, see stderr)\n' > "$STUB/sr-status.out"
check --workdir "$W/emptyboard" --queue declines --queue-every 0; rc=$?
[ "$rc" = 1 ] && grep -q 'FAILED queue declines: sr-status.py: part of it UNKNOWN' "$out" && pass "a declines read with an UNKNOWN part is a failed read" || fail "unknown: rc=$rc $(cat "$out")"

# quiet
reset; session 20000; check --workdir "$W/emptyboard"
posted && grep -q 'no turn for 33[0-9] minutes' <<<"$(prompt)" && pass "a long silence wakes it anyway" || fail "quiet: $(cat "$out")"
# low free space: a floor above any disk wakes it; host side only the work directory counts; 0 turns it off
reset; check --workdir "$W/emptyboard" --min-free 999999
p=$(prompt 2>/dev/null)
posted && grep -q "GiB free on $W/emptyboard (floor 999999 GiB)" <<<"$p" && ! grep -q 'GiB free on /var/tmp (' <<<"$p" \
  && pass "a disk below --min-free wakes it to clean up" || fail "low disk: $(cat "$out")"
reset; check --workdir "$W/emptyboard" --min-free 0
! posted && grep -q 'nothing to do' "$out" && pass "--min-free 0 never wakes it for space" || fail "min-free 0: $(cat "$out")"

# state: unwritable means nothing sent; a dry run keeps its own
if [ "$(id -u)" != 0 ]; then
  reset; kids "ses_k1 60 update-build x"; mkdir -p "$W/ro"; echo '{}' > "$W/ro/s.json"; chmod 555 "$W/ro"
  check --state "$W/ro/s.json"; rc=$?; chmod 755 "$W/ro"
  [ "$rc" = 1 ] && grep -q 'not writable.*nothing sent$' "$out" && ! posted && pass "a state in a directory it cannot write sends nothing" || fail "ro state: rc=$rc $(cat "$out")"
fi
reset; kids "ses_k1 60 update-build x"; : > "$W/afile"; check --state "$W/afile/state.json"; rc=$?
[ "$rc" = 1 ] && grep -q 'ses_main: state .*; nothing sent$' "$out" && ! posted && ! grep -q '^GET ' "$STUB/calls" 2>/dev/null \
  && pass "a state it cannot write sends nothing" || fail "unwritable: rc=$rc $(cat "$out")"
reset; kids "ses_k1 60 update-build x"; check --dry-run; rc=$?
[ "$rc" = 0 ] && grep -q 'dry run, would wake: .*ses_k1' "$out" && ! posted \
  && [ -f "$HOME/.local/state/heartbeat-check/ses_main.json.dry-run" ] && [ ! -e "$HOME/.local/state/heartbeat-check/ses_main.json" ] \
  && pass "a dry run sends nothing and keeps a state of its own" || fail "dry run: rc=$rc $(cat "$out") $(ls "$HOME/.local/state/heartbeat-check" 2>&1)"
check
posted && grep -q 'ses_k1' <<<"$(prompt)" && pass "the real check still sends what the dry run found" || fail "after dry run: $(cat "$out")"

# --mode finish offers no work
reset; check --mode finish
p=$(prompt)
grep -q 'HEARTBEAT, FINISH' <<<"$p" && ! grep -q 'idle1' <<<"$p" && pass "finish: the finish checklist, and no queued work" || fail "finish: $p"

# A sub-agent whose own sub-agent runs is running: no hand-back, not stalled, a slot taken.
reset; kids "ses_k7 60 update-build foo"; active ses_g1 ses_x1
echo '{"data":{"id":"ses_g1","parentID":"ses_k7","title":"changes-review foo"}}' > "$STUB/sess-ses_g1.json"
echo '{"data":{"id":"ses_x1","title":"another tree"}}' > "$STUB/sess-ses_x1.json"
check --slots 1; rc=$?
[ "$rc" = 0 ] && ! grep -q 'ses_k7' "$out" && ! grep -q 'b1/foo' "$out" && ! grep -q 'idle1' "$out" && grep -q 'b1/gdal' "$out" \
  && pass "a grandchild that runs keeps its sub-agent running: no hand-back, its package not stalled, the slot full" || fail "grandchild: rc=$rc $(cat "$out" "$err")"
echo '{"data":{"id":"ses_g1","parentID":"ses_g0"}}' > "$STUB/sess-ses_g1.json"
echo '{"data":{"id":"ses_g0","parentID":"ses_k7"}}' > "$STUB/sess-ses_g0.json"
check --slots 1
! grep -q 'ses_k7\|b1/foo' "$out" && pass "a running great-grandchild counts too" || fail "great-grandchild: $(cat "$out")"

# A question form or permission request holds it: a failure, not "busy" forever.
reset; printf '{"data":[{"id":"frm_1","sessionID":"ses_main"}]}\n' > "$STUB/forms.json"; check; rc=$?
[ "$rc" = 1 ] && grep -q 'FAILED a question form holds ses_main' "$out" && ! posted && pass "a form holding the session is a failure line" || fail "form: rc=$rc $(cat "$out")"
reset; kids "ses_k8 60 update-build y"; active ses_k8
printf '{"data":[{"id":"per_1","sessionID":"ses_k8"}]}\n' > "$STUB/perms.json"; check; rc=$?
[ "$rc" = 1 ] && grep -q 'FAILED a permission request holds ses_k8' "$out" && pass "a permission request holding a running sub-agent is a failure line" || fail "perm: rc=$rc $(cat "$out")"

# Each queued or new item is its own key: a new one does not resend the others.
reset; check --workdir "$WD"
grep -q 'idle1' <<<"$(prompt)" || fail "idle1 not offered first"
printf '5\tsubmit\tdevel:x/new\tnew\t2026-12-01\tmaintainer\td\n' > "$STUB/incoming-requests.out"
check --queue incoming
p=$(prompt 2>/dev/null)
posted && grep -q 'new: 5 submit' <<<"$p" && ! grep -q 'idle1' <<<"$p" && pass "a new queue item is sent without the queued item already sent" || fail "per-item keys: $(cat "$out")"

# A state the agent's user wrote: values of a wrong type or from the future are dropped.
reset; session 20000; mkdir -p "$HOME/.local/state/heartbeat-check"
printf '{"looked":"x","sent":{"quiet":%s,"bad":"y"},"offered":{"incoming":"z"},"started":5}\n' "$((NOW + 99999))" > "$HOME/.local/state/heartbeat-check/ses_main.json"
check; rc=$?
[ "$rc" = 0 ] && posted && grep -q 'no turn for' <<<"$(prompt)" && pass "a sent time in the future does not suppress, bad values are dropped" || fail "sane state: rc=$rc $(cat "$out" "$err")"

# One entry that breaks does not stop the others.
reset; printf '{"data":[{"id":"ses_k9","title":"x","time":{"idle":"abc"}}]}\n' > "$STUB/children.json"
echo '{"data":{"id":"ses_two","time":{"idle":1},"location":{"directory":"/x"}}}' > "$STUB/sess-ses_two.json"
printf '{"checks": [{"session": "ses_main", "workdir": "%s"}, {"session": "ses_two", "workdir": "%s", "dry-run": true}]}\n' "$WD" "$WD" > "$W/hc2.json"
(cd "$W/work" && "$HB" --container ctr check --config "$W/hc2.json") > "$out" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q '^ses_main: FAILED ValueError' "$out" && grep -q '^ses_two: ' "$out" && pass "an entry that raises is a failure line, and the next entry still runs" || fail "per entry: rc=$rc $(cat "$out")"

# A malformed entry is a failure line; the good one still runs.
reset; kids "ses_k1 60 update-build x"
printf '{"checks": [{"session": "ses_main", "workdir": "rel"}, {"session": "ses_main", "workdir": "%s", "Bad": 1}, {"session": "ses_main", "workdir": "%s", "dry-run": true}]}\n' "$WD" "$WD" > "$W/hc3.json"
(cd "$W/work" && "$HB" --container ctr check --config "$W/hc3.json") > "$out" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q 'entry 1 has no absolute workdir' "$out" && grep -q "entry 2: not an option: 'Bad'" "$out" && grep -q '^ses_main: dry run, would wake' "$out" \
  && pass "a malformed config entry is a failure line and the others still run" || fail "malformed entry: rc=$rc $(cat "$out")"

# --local: opencode api here, no podman
reset; active ses_main; rm -f "$STUB/calls"; "$HB" --local check --session ses_main > "$out" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q 'busy, left alone' "$out" && grep -q '^GET /api/session/active$' "$STUB/calls" \
  && pass "--local calls opencode api directly" || fail "local: rc=$rc $(cat "$out")"
reset; kids "ses_k1 60 update-build x"; rm -f "$STUB/calls"; "$HB" --local check --session ses_main --workdir "$W/emptyboard" > "$out" 2>&1; rc=$?
[ "$rc" = 0 ] && posted && grep -q 'ses_k1' <<<"$(prompt)" && pass "--local prompts through opencode api, the restart mark read here" || fail "local prompt: rc=$rc $(cat "$out")"
reset; rm -f "$STUB/calls"; "$HB" --local check --session ses_main --workdir "$W/emptyboard" --min-free 999999 > "$out" 2>&1
if [ "$(stat -c %d "$W/emptyboard")" != "$(stat -c %d /var/tmp)" ]; then
  grep -q 'GiB free on /var/tmp (floor 999999 GiB)' <<<"$(prompt)" && pass "--local also counts /var/tmp, the container's scratch" || fail "local disk: $(cat "$out")"
else
  grep -q "GiB free on $W/emptyboard" <<<"$(prompt)" && pass "--local: /var/tmp shares the work directory's file system, counted once" || fail "local disk: $(cat "$out")"
fi

# --config: the entries of this work directory
reset; kids "ses_k1 60 update-build x"
printf '{"checks": [{"session": "ses_main", "workdir": "%s", "queue": ["incoming"], "dry-run": true}, {"session": "ses_other", "workdir": "/elsewhere/reports"}]}\n' "$WD" > "$W/hc.json"
rm -f "$STUB/calls"; (cd "$W/work" && "$HB" --container ctr check --config "$W/hc.json") > "$out" 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(wc -l < "$out")" = 1 ] && grep -q '^ses_main: dry run, would wake' "$out" && ! grep -q ses_other "$STUB/calls" \
  && pass "--config runs the entries whose workdir lies here, one line each" || fail "config: rc=$rc $(cat "$out")"
(cd "$W" && mkdir -p other && cd other && "$HB" --container ctr check --config "$W/hc.json") > "$out" 2>&1; rc=$?
[ "$rc" = 0 ] && [ ! -s "$out" ] && pass "--config with no entry for this work directory checks nothing, silently" || fail "config none: rc=$rc $(cat "$out")"
printf '{"checks": [{"session": "ses_main", "workdir": "%s", "bogus": 1}]}\n' "$WD" > "$W/hc.json"
(cd "$W/work" && "$HB" --container ctr check --config "$W/hc.json") > "$out" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q 'an entry it refuses' "$out" && pass "an entry with an unknown option is refused" || fail "config bogus: rc=$rc $(cat "$out")"
"$HB" check > "$out" 2>&1; rc=$?
[ "$rc" = 2 ] && pass "check without --session or --config is a usage error" || fail "check bare: rc=$rc"

# The real sr-status.py --brief output parses: a stub geectl serves one decline, then two.
mkdir -p "$W/geectl"
cat > "$W/bin/geectl" <<'EOF'
#!/bin/bash
case "$*" in
"request search --creator me --type submit --with-history --state declined --format json") cat "$GFIX/requests" ;;
"gitea whoami --format json") echo '{"login":"me"}' ;;
"pull-request search --backend gitea --creator me --state closed --format json") echo '{"pull_requests":[{"reference":"gitea:pool/foo#7","status":"closed"}]}' ;;
"pull-request search --backend gitea --reviewer me --state closed --format json") echo '{"pull_requests":[]}' ;;
*) echo "fake geectl: unexpected $*" >&2; exit 99 ;;
esac
EOF
chmod +x "$W/bin/geectl"
export GFIX="$W/geectl" GEECTL_OBS_USERNAME=me
req() { printf '{"id":"%s","state":{"name":"declined"},"actions":[{"type":"submit","source_project":"branches:x","source_package":"%s","target_project":"devel:x","target_package":"%s"}],"reviews":[]}' "$1" "$2" "$2"; }
printf '{"requests":[%s]}\n' "$(req 2001 foo)" > "$GFIX/requests"
reset; rm -f "$STUB/calls"; "$REAL/heartbeat.py" --container ctr check --session ses_main --workdir "$W/emptyboard" --queue declines > "$out" 2> "$err"; rc=$?
[ "$rc" = 0 ] && grep -q 'nothing to do' "$out" && pass "the real sr-status.py --brief output parses" || fail "real sr-status: rc=$rc $(cat "$out" "$err")"
printf '{"requests":[%s,%s]}\n' "$(req 2001 foo)" "$(req 2002 bar)" > "$GFIX/requests"
rm -f "$STUB/calls"; "$REAL/heartbeat.py" --container ctr check --session ses_main --workdir "$W/emptyboard" --queue declines --queue-every 0 > "$out" 2> "$err"; rc=$?
p=$(prompt 2>/dev/null)
[ "$rc" = 0 ] && grep -q 'new: SR 2002 declined -> devel:x/bar' <<<"$p" && ! grep -q 'SR 2001\|pool/foo' <<<"$p" \
  && pass "a new decline in the real sr-status.py output is offered" || fail "real decline: rc=$rc $(cat "$out" "$err")"

# The real incoming-requests.py with no OBS request and a failing PR leg: a failed read.
mkdir -p "$W/gi"
cat > "$W/gi/geectl" <<'EOF'
#!/bin/bash
case "$*" in
"remote search-projects-by-person me --format json") echo '{"login":"me","projects":[]}' ;;
"remote search-packages-by-person me --format json") echo '{"packages":[]}' ;;
"request search --state new --state review --format json") echo '{"requests":[]}' ;;
"gitea whoami --format json") echo "error: no token" >&2; exit 1 ;;
*) echo "fake geectl: unexpected $*" >&2; exit 99 ;;
esac
EOF
chmod +x "$W/gi/geectl"
reset; rm -f "$STUB/calls"; PATH="$W/gi:$PATH" "$REAL/heartbeat.py" --container ctr check --session ses_main --workdir "$W/emptyboard" --queue incoming > "$out" 2> "$err"; rc=$?
[ "$rc" = 1 ] && grep -q 'FAILED queue incoming: incoming-requests.py: a row it cannot read: .src.opensuse.org PRs: UNKNOWN' "$out" && ! posted \
  && pass "the real incoming-requests.py with a failed PR leg and no row is a failed read" || fail "real incoming: rc=$rc $(cat "$out" "$err")"

# ...and with a working PR leg an empty queue is empty, whatever it warns on stderr.
cat > "$W/gi/geectl" <<'EOF'
#!/bin/bash
case "$*" in
"remote search-projects-by-person me --format json") echo '{"login":"me","projects":[]}' ;;
"remote search-packages-by-person me --format json") echo '{"packages":[]}' ;;
"request search --state new --state review --format json") echo '{"requests":[]}' ;;
"gitea whoami --format json") echo '{"login":"me"}' ;;
"pull-request search "*) echo '{"pull_requests":[]}' ;;
*) echo "fake geectl: unexpected $*" >&2; exit 99 ;;
esac
EOF
reset; rm -f "$STUB/calls"; PATH="$W/gi:$PATH" "$REAL/heartbeat.py" --container ctr check --session ses_main --workdir "$W/emptyboard" --queue incoming > "$out" 2> "$err"; rc=$?
[ "$rc" = 0 ] && grep -q 'nothing to do' "$out" && pass "the real incoming-requests.py on an empty queue reads as empty" || fail "real empty incoming: rc=$rc $(cat "$out" "$err")"

"$HB" --help > "$out" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q 'check --config FILE' "$out" && grep -q 'Exit codes:' "$out" && pass "--help names check and its exit codes" || fail "--help rc=$rc"

# The entrypoint: runs its command; beside `opencode serve` the check loop,
# which a failing check does not stop, and which ends with the server.
[ -x "$START" ] && [ "$("$START" echo started)" = started ] && pass "the entrypoint runs the command it is given" || fail "entrypoint echo"
mkdir -p "$W/ep/bin" "$W/ep/work"
cat > "$W/ep/bin/opencode" <<'EOF'
#!/bin/sh
[ "$1" = serve ] || exit 99
sleep 4
exit 7
EOF
cat > "$W/ep/check.py" <<'EOF'
import os, sys
n = os.path.join(os.environ["EPDIR"], "n")
k = int(open(n).read()) + 1 if os.path.exists(n) else 1
open(n, "w").write(str(k))
print(f"run {k} {' '.join(sys.argv[1:])}")
if k % 2:
    print("failed", file=sys.stderr)
    sys.exit(1)
EOF
chmod +x "$W/ep/bin/opencode"
echo '{}' > "$W/ep/hc.json"
(cd "$W/ep/work" && EPDIR="$W/ep" PATH="$W/ep/bin:$PATH" HEARTBEAT_CHECK_EVERY=1 HEARTBEAT_CHECK_CONFIG="$W/ep/hc.json" \
  HEARTBEAT_CHECK_SCRIPT="$W/ep/check.py" "$START" opencode serve --hostname 127.0.0.1 --port 4096); rc=$?
sleep 2
log="$W/ep/work/reports/heartbeat-check.log"
[ "$rc" = 7 ] && pass "the server is the entrypoint's process: its exit status is the container's" || fail "server rc=$rc"
grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z run 2 --local check --config '"$W/ep/hc.json"'$' "$log" 2>/dev/null \
  && grep -q 'Z failed$' "$log" && pass "the loop logs a timestamped line per result and outlives a failing check" || fail "loop log: $(cat "$log" 2>&1)"
n=$(cat "$W/ep/n" 2>/dev/null); sleep 2
[ "$(cat "$W/ep/n" 2>/dev/null)" = "$n" ] && pass "the loop ends with the server" || fail "the loop outlived the server"
rm -f "$W/ep/hc.json" "$W/ep/n"
(cd "$W/ep/work" && EPDIR="$W/ep" PATH="$W/ep/bin:$PATH" HEARTBEAT_CHECK_EVERY=1 HEARTBEAT_CHECK_CONFIG="$W/ep/hc.json" \
  HEARTBEAT_CHECK_SCRIPT="$W/ep/check.py" "$START" opencode serve)
[ ! -e "$W/ep/n" ] && pass "without the config file nothing is checked" || fail "checked without a config"
grep -q '^ENTRYPOINT \["/usr/local/bin/agent-start"\]$' "$HERE/../contrib/container/Dockerfile" \
  && grep -q '^CMD \["opencode", "serve", "--hostname", "127.0.0.1", "--port", "4096"\]$' "$HERE/../contrib/container/Dockerfile" \
  && grep -q '^Exec=opencode serve --hostname 127.0.0.1 --port 4096$' "$HERE/../contrib/container/systemd/opensuse-packaging-agent@.container" \
  && pass "the image's entrypoint wraps the unchanged server command" || fail "Dockerfile entrypoint"

[ "$fails" = 0 ] && echo "ALL PASS" || echo "$fails FAILED"
[ "$fails" = 0 ]
