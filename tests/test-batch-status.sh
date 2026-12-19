#!/bin/bash
# test-batch-status.sh — proves scripts/batch-status.py keeps a batch's status
# honest: an event starts an item only in phase queued and advances it after,
# printing its progress line; the state goes to <workdir>/status/<batch>.json
# (schema version 1), a .md table and an append-only .events.jsonl; bad input
# is exit 2 and an unknown item or decision exit 1, writing nothing; a corrupt
# file or another schema version is exit 3 and the file is left as it was;
# every write replaces the JSON whole (no temp file left) under a lock, so
# parallel writers lose nothing; show prints a verdict line and a fixed table,
# --json the document; control characters never reach the terminal; and it
# runs under python3 -I from a directory holding a hostile json.py.
# Exit 0 = all assertions hold. Run from anywhere; paths are self-relative.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom, not a broken if/then/else: pass and fail both return 0 (verified), so exactly
# one verdict is ever printed, including at the inverted `&& fail || pass` sites.
# shellcheck disable=SC2181  # rc is captured once with rc=$? and then asserted on
# several times; `if cmd; then` cannot express that.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
BS="$HERE/../skills/opensuse-packaging/scripts/batch-status.py"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }

[ -f "$BS" ] || { echo "FAIL: $BS missing"; exit 1; }
[ -x "$BS" ] || fail "batch-status.py is not executable"

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" TMPDIR="$W"
mkdir -p "$HOME"
B=sweep-20261208
F="$W/status/$B.json"; M="$W/status/$B.md"; E="$W/status/$B.events.jsonl"
out="$W/out"; err="$W/err"
run() { "$BS" "$@" > "$out" 2> "$err"; }
ev() { run event --workdir "$W" --batch "$B" "$@"; }
valid_json() { python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$1" 2>/dev/null; }
jget() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {"d": d}))' "$F" "$1"; }
phase_of() { jget "[i['phase'] for i in d['items'] if i['id']=='$1'][0]"; }
nevents() { [ -f "$E" ] && wc -l < "$E" || echo 0; }

# 1. --help exits 0 and declares its exit codes.
run --help; rc=$?
[ $rc -eq 0 ] && grep -q '^Exit:' "$out" && pass "--help: exit 0 with an Exit: line" \
  || fail "--help: rc=$rc, Exit line $(grep -c '^Exit:' "$out")"

# 2. show of a batch with no file is exit 3, never an empty batch.
run show --workdir "$W" --batch "$B"; rc=$?
[ $rc -eq 3 ] && [ ! -s "$out" ] && pass "show, no file: exit 3, no table" || fail "show no file: rc=$rc"

# 3. an item starts only in phase queued: a typo never starts a second item.
ev --item python-foo --phase updating --event "x"; rc=$?
[ $rc -eq 1 ] && [ ! -e "$F" ] && pass "first event not queued: exit 1, nothing written" \
  || fail "first event not queued: rc=$rc"

# 4. the first event writes version 1, the batch, the item, and its progress line.
ev --item python-foo --phase queued --event "candidate 1.2.0" --next update-build; rc=$?
[ $rc -eq 0 ] && grep -qxF 'python-foo new→queued: candidate 1.2.0' "$out" \
  && [ "$(jget 'd["version"]')" = 1 ] && [ "$(jget 'd["batch"]')" = "$B" ] \
  && jget 'd["updated"]' | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
  && [ "$(phase_of python-foo)" = queued ] \
  && pass "first event: schema 1, batch, queued item, line '$(cat "$out")'" \
  || fail "first event: rc=$rc out=$(cat "$out") err=$(cat "$err")"
[ -f "$M" ] && grep -q '^| ITEM | PHASE' "$M" && [ "$(nevents)" = 1 ] \
  && pass "the .md table and one event line written" || fail ".md/.events: md=$( [ -f "$M" ] && echo yes) events=$(nevents)"

# 5. advancing with an agent: in flight; a new agent replaces it; --no-agent clears it.
ev --item python-foo --phase updating --agent ub-python-foo --event "preflight PROCEED"; rc=$?
[ $rc -eq 0 ] && grep -qxF 'python-foo queued→updating: preflight PROCEED' "$out" \
  && [ "$(jget '[(f["agent"], f["item"]) for f in d["in_flight"]]')" = "[('ub-python-foo', 'python-foo')]" ] \
  && pass "event --agent: phase advanced, agent in flight" || fail "agent: rc=$rc out=$(cat "$out")"
ev --item python-foo --phase reviewing --agent cr-python-foo --event "REVIEW-PENDING, gate GREEN tree 0123456789ab"
[ "$(jget '[f["agent"] for f in d["in_flight"]]')" = "['cr-python-foo']" ] \
  && pass "another agent replaces the first in flight" || fail "agent swap: $(jget 'd["in_flight"]')"
ev --item python-foo --phase ready-to-file --no-agent --event "review PASS"
[ "$(jget 'd["in_flight"]')" = "[]" ] && pass "--no-agent: nothing in flight" || fail "no-agent: $(jget 'd["in_flight"]')"

# 6. bad input is exit 2 and writes nothing: phase, name, control characters, length.
cp "$F" "$W/before"; n0=$(nevents)
ev --item python-foo --phase 'done' --event x; r1=$?
ev --item 'bad name' --phase queued --event x; r2=$?
ev --item python-foo --phase fixing --event $'esc\033[2J'; r3=$?
ev --item python-foo --phase fixing --event "$(printf 'x%.0s' $(seq 301))"; r4=$?
ev --item python-foo --phase fixing; r5=$?
run event --workdir "$W/nowhere" --batch "$B" --item python-foo --phase fixing --event x; r6=$?
[ "$r1$r2$r3$r4$r5$r6" = 222222 ] && cmp -s "$F" "$W/before" && [ "$(nevents)" = "$n0" ] && [ ! -e "$W/nowhere" ] \
  && pass "bad input (phase, name, escape, length, no event, no workdir): exit 2, nothing written" \
  || fail "bad input: rc=$r1$r2$r3$r4$r5$r6"

# 7. an unknown item past queued: exit 1, nothing written.
ev --item python-typo --phase updating --event x; rc=$?
[ $rc -eq 1 ] && cmp -s "$F" "$W/before" && [ "$(nevents)" = "$n0" ] \
  && pass "unknown item: exit 1, nothing written" || fail "unknown item: rc=$rc"

# 8. blocker set and cleared.
ev --item python-foo --phase blocked --blocker "new dep python-bar not in Factory" --event "review BLOCK"
[ "$(jget '[i["blocker"] for i in d["items"]][0]')" = "new dep python-bar not in Factory" ] \
  && pass "--blocker recorded" || fail "--blocker: $(jget 'd["items"]')"
ev --item python-foo --phase fixing --no-blocker --event "python-bar filed"
[ "$(jget '[i["blocker"] for i in d["items"]][0]')" = None ] && pass "--no-blocker clears it" \
  || fail "--no-blocker: $(jget 'd["items"]')"

# 9. a decision: asked (item waiting-user), shown, answered by the event that resolves it.
ev --item python-foo --phase fixing --event "contributor sr#1 open" --ask "accept sr#1 before the update?"; rc=$?
id=$(grep -oE '\bd[0-9]+\b' "$out" | head -1)
[ $rc -eq 0 ] && [ -n "$id" ] && [ "$(phase_of python-foo)" = waiting-user ] \
  && grep -qF 'python-foo fixing→waiting-user' "$out" \
  && pass "--ask: decision $id, item waiting-user" || fail "ask: rc=$rc out=$(cat "$out")"
run show --workdir "$W" --batch "$B"
grep -qE "^DECISION $id \[python-foo\]" "$out" && pass "show lists the open decision" \
  || fail "show: no DECISION line: $(cat "$out")"
ev --item python-foo --phase updating --event "user: yes, accepted" --resolve "$id"; rc=$?
[ $rc -eq 0 ] && [ "$(jget '[x["answer"] for x in d["decisions"]][0]')" = "user: yes, accepted" ] \
  && pass "--resolve records the event as the answer" || fail "resolve: rc=$rc err=$(cat "$err")"
run show --workdir "$W" --batch "$B"
grep -q '^DECISION' "$out" && fail "an answered decision is still shown open" || pass "answered decision leaves the open list"
cp "$F" "$W/before"
ev --item python-foo --phase updating --event again --resolve "$id"; r1=$?
ev --item python-foo --phase updating --event again --resolve d99; r2=$?
[ "$r1$r2" = 11 ] && cmp -s "$F" "$W/before" && pass "resolve answered or unknown decision: exit 1, nothing written" \
  || fail "resolve again/unknown: rc=$r1$r2"

# 10. show: a verdict line first, then a fixed header; --json is the document.
run show --workdir "$W" --batch "$B"; rc=$?
head -1 "$out" | grep -qE "^BATCH $B updated [0-9T:-]+Z: 1 item" \
  && grep -qE '^ITEM +PHASE +AGENT +LAST EVENT +NEXT +BLOCKER' "$out" && [ $rc -eq 0 ] \
  && pass "show: verdict line + table header" || fail "show: rc=$rc $(head -3 "$out")"
run show --workdir "$W" --batch "$B" --json
python3 -I -c 'import json,sys; a=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[2])); sys.exit(a!=b)' "$out" "$F" \
  && pass "show --json equals the file" || fail "show --json differs from the file"

# 11. the event log only grows, one JSON object per event.
python3 -I -c '
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
sys.exit(not (len(rows) == 8 and all({"time", "item", "from", "to", "event"} <= r.keys() for r in rows)))' "$E" \
  && pass "events.jsonl: 8 events, each with time/item/from/to/event" || fail "events.jsonl: $(nevents) lines"

# 12. control characters in a hand-edited file never reach the terminal.
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["items"][0]["event"]="pwned\u001b]52;c;Zm9v\u0007\u001b[2J"; json.dump(d, open(sys.argv[1],"w"))' "$F"
run show --workdir "$W" --batch "$B"
if LC_ALL=C grep -q $'\033' "$out" || LC_ALL=C grep -q $'\007' "$out"; then
  fail "show passes an escape sequence through"
else pass "show neutralises control characters"; fi

# 13. corrupt or foreign files: exit 3, untouched, named.
mkdir -p "$W/c/status"
printf '{"version": 1, "batch": ' > "$W/c/status/$B.json"; cp "$W/c/status/$B.json" "$W/c0"
run event --workdir "$W/c" --batch "$B" --item x --phase queued --event x; rc=$?
[ $rc -eq 3 ] && cmp -s "$W/c/status/$B.json" "$W/c0" && grep -qi 'corrupt' "$err" && [ ! -e "$W/c/status/$B.events.jsonl" ] \
  && pass "corrupt file: exit 3, untouched, says corrupt" || fail "corrupt: rc=$rc err=$(cat "$err")"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["version"]=2; json.dump(d, open(sys.argv[2],"w"))' "$F" "$W/c/status/$B.json"
run show --workdir "$W/c" --batch "$B"; rc=$?
[ $rc -eq 3 ] && grep -q 'version' "$err" && pass "schema version 2: exit 3, names the version" \
  || fail "version 2: rc=$rc err=$(cat "$err")"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["items"][0]["phase"]="done"; json.dump(d, open(sys.argv[2],"w"))' "$F" "$W/c/status/$B.json"
run show --workdir "$W/c" --batch "$B"; rc=$?
[ $rc -eq 3 ] && pass "an item in an unknown phase: exit 3" || fail "bad phase in file: rc=$rc"
cp "$F" "$W/c/status/other.json"
run show --workdir "$W/c" --batch other; rc=$?
[ $rc -eq 3 ] && grep -q "holds batch" "$err" && pass "a file of another batch: exit 3" || fail "other batch: rc=$rc"

# 14. atomic replace: no temp file left, JSON valid, new inode on each write.
left=$(find "$W/status" -maxdepth 1 -name ".$B.*" | wc -l)
[ "$left" = 0 ] && valid_json "$F" && pass "no temp file left, file valid JSON" || fail "leftover temp files: $left"
ino1=$(stat -c %i "$F"); ev --item python-foo --phase updating --event again; ino2=$(stat -c %i "$F")
[ "$ino1" != "$ino2" ] && pass "a write replaces the file (new inode), never edits it in place" \
  || fail "the file was rewritten in place (inode $ino1 kept)"

# 15. parallel writers: the lock keeps every event.
n0=$(nevents)
for n in $(seq 1 24); do "$BS" event --workdir "$W" --batch "$B" --item "pkg-$n" --phase queued --event "q$n" >/dev/null 2>&1 & done
wait
got=$(jget 'len([i for i in d["items"] if i["id"].startswith("pkg-")])')
[ "$got" = 24 ] && valid_json "$F" && [ "$(nevents)" = $((n0 + 24)) ] \
  && pass "24 parallel events: all 24 items and log lines kept" || fail "parallel: $got of 24 items, $(nevents) log lines"

# 16. python3 -I from a cwd holding a hostile json.py still works.
mkdir -p "$W/hostile"; printf 'raise SystemExit("hostile json.py imported")\n' > "$W/hostile/json.py"
(cd "$W/hostile" && python3 -I "$BS" show --workdir "$W" --batch "$B" > "$out" 2> "$err"); rc=$?
[ $rc -eq 0 ] && head -1 "$out" | grep -q '^BATCH ' && pass "python3 -I from a hostile cwd" \
  || fail "hostile cwd: rc=$rc err=$(cat "$err")"

# 17. --no-agent and --no-blocker are in the event log as nulls.
ev --item pkg-1 --phase updating --agent ub-1 --blocker "x" --event a
ev --item pkg-1 --phase gating --no-agent --no-blocker --event b
tail -1 "$E" | python3 -I -c 'import json,sys; r=json.loads(sys.stdin.read()); sys.exit(not ("agent" in r and r["agent"] is None and "blocker" in r and r["blocker"] is None))' \
  && pass "events.jsonl records --no-agent/--no-blocker as null" || fail "events.jsonl: $(tail -1 "$E")"

# 18. show --json passes no C1 or bidi character from a hand-edited file.
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["items"][0]["event"]="a\u009b2Jb‮c"; json.dump(d, open(sys.argv[1],"w"), ensure_ascii=False)' "$F"
run show --workdir "$W" --batch "$B" --json
if LC_ALL=C grep -qP '\xc2\x9b|\xe2\x80\xae' "$out"; then fail "show --json passes C1/bidi characters raw"
else pass "show --json escapes C1/bidi characters"; fi

# 19. a field of the wrong type is exit 3, not a traceback.
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["items"][0]["event_time"]=5; json.dump(d, open(sys.argv[2],"w"))' "$F" "$W/c/status/$B.json"
run show --workdir "$W/c" --batch "$B"; rc=$?
[ $rc -eq 3 ] && ! grep -q Traceback "$err" && pass "event_time: 5 is exit 3" || fail "wrong type: rc=$rc $(tail -1 "$err")"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["decisions"].append({"id": "d9", "ask": ["x"]}); json.dump(d, open(sys.argv[2],"w"))' "$F" "$W/c/status/$B.json"
run show --workdir "$W/c" --batch "$B"; rc=$?
[ $rc -eq 3 ] && pass "a decision's ask as a list is exit 3" || fail "decision wrong type: rc=$rc"

# 20. the .md table escapes backslash, pipe and <.
ev --item pkg-2 --phase updating --event 'a\|b <script> c|d'
row=$(grep '^| pkg-2 ' "$M")
python3 -I -c 'import re, sys; r=sys.argv[1]; sys.exit(not ("a\\\\\\|b &lt;script> c\\|d" in r and len(re.findall(r"(?<!\\)\|", r.replace("\\\\", ""))) == 7))' "$row" \
  && pass ".md escapes \\, | and <" || fail ".md row: $row"

# 21. every file the script writes is 0600.
modes=$(stat -c %a "$F" "$M" "$E" | sort -u | paste -sd,)
[ "$modes" = 600 ] && pass "json, md and events.jsonl are 0600" || fail "modes: $modes"

# 22. open lists the open items of every batch; an empty work directory is none.
O="$W/o"; mkdir -p "$O"; A=update-20261209T03; A2=update-20261209T06
FA="$O/status/$A.json"; FA2="$O/status/$A2.json"
evo() { local b=$1; shift; run event --workdir "$O" --batch "$b" "$@"; }
run open --workdir "$O"; rc=$?
[ $rc -eq 0 ] && head -1 "$out" | grep -q '^OPEN 0 items in 0 batches' && pass "open, no status dir: exit 0, none" \
  || fail "open empty: rc=$rc $(cat "$out" "$err")"
evo $A --item foo --phase queued --event q; evo $A --item foo --phase gating --agent ob-foo --event "rev 3, build pending"
evo $A --item bar --phase queued --event q; evo $A --item bar --phase filed --event "sr#1"
evo $A --item baz --phase queued --event q; evo $A --item baz --phase fixing --event "sr#2 open" --ask "accept sr#2 first?"
evo $A --item qux --phase queued --event q; evo $A --item qux --phase blocked --event "review cap"
run open --workdir "$O"; rc=$?
[ $rc -eq 0 ] && head -1 "$out" | grep -q '^OPEN 3 items in 1 batch;' && grep -qE "^$A +foo +gating +ob-foo " "$out" \
  && grep -qE "^$A +bar +filed " "$out" && grep -qE "^$A +baz +waiting-user .*d1: accept sr#2 first\?" "$out" \
  && ! grep -q ' qux ' "$out" && pass "open: open items with agent and ask, filed included, blocked left out" || fail "open: rc=$rc $(cat "$out" "$err")"
run open --workdir "$O" --json
python3 -I -c '
import json, sys
r = json.load(open(sys.argv[1]))
want = {"batch", "item", "phase", "agent", "stale", "event_time", "blocker", "ask"}
sys.exit(not ([x["item"] for x in r] == ["foo", "bar", "baz"] and all(want <= x.keys() for x in r)
              and r[0]["agent"] == "ob-foo" and r[0]["stale"] is False and r[2]["ask"] == "accept sr#2 first?"))' "$out" \
  && pass "open --json: one object per open item" || fail "open --json: $(cat "$out" "$err")"

# 23. a new item open in another batch is refused, naming that batch; an ended one is not.
evo $A2 --item foo --phase queued --event "mirror"; rc=$?
[ $rc -eq 2 ] && grep -qF "$A" "$err" && [ ! -e "$FA2" ] \
  && pass "new item open in an earlier batch: exit 2, names $A, nothing written" || fail "dedupe: rc=$rc err=$(cat "$err")"
evo $A2 --item bar --phase queued --event "mirror"; rc=$?
[ $rc -eq 2 ] && grep -qF "$A" "$err" && [ ! -e "$FA2" ] \
  && pass "new item filed in an earlier batch: exit 2, nothing written" || fail "filed re-add: rc=$rc err=$(cat "$err")"
evo $A2 --item qux --phase queued --event "1.3.0"; rc=$?
[ $rc -eq 0 ] && pass "an item blocked in an earlier batch may start again" || fail "blocked re-add: rc=$rc err=$(cat "$err")"
evo $A --item bar --phase landed --event "sr#1 accepted by the devel maintainer"; r1=$?
evo $A2 --item bar --phase queued --event "1.4.0"; r2=$?
[ "$r1$r2" = 00 ] && pass "filed→landed ends the item: a new batch may add it" || fail "landed: rc=$r1$r2 err=$(cat "$err")"
P="$W/p"; mkdir -p "$P"
got=
for r in 1 2 3; do
  for n in $(seq 1 24); do "$BS" event --workdir "$P" --batch "b-$n" --item "same-$r" --phase queued --event q >/dev/null 2>&1 & done
  wait
  got="$got$(python3 -I -c 'import glob, json, sys; print(sum(any(i["id"] == sys.argv[2] for i in json.load(open(f))["items"]) for f in glob.glob(sys.argv[1] + "/status/*.json")))' "$P" "same-$r")"
done
[ "$got" = 111 ] && pass "24 batches adding one item at once, 3 rounds: exactly one gets it each time" \
  || fail "parallel new item: batches holding it per round: $got"

# 24. waiting-user needs an open decision: an --ask now or an unanswered one before.
cp "$FA" "$W/before"
evo $A --item foo --phase waiting-user --event "unclear"; rc=$?
[ $rc -eq 2 ] && cmp -s "$FA" "$W/before" && pass "waiting-user without an ask: exit 2, nothing written" \
  || fail "waiting-user no ask: rc=$rc"
evo $A --item baz --phase waiting-user --event "still asked"; rc=$?
[ $rc -eq 0 ] && pass "waiting-user with an open decision: allowed" || fail "waiting-user open ask: rc=$rc err=$(cat "$err")"
cp "$FA" "$W/before"
evo $A --item baz --phase waiting-user --event "user: yes" --resolve d1; rc=$?
[ $rc -eq 2 ] && cmp -s "$FA" "$W/before" && pass "waiting-user resolving its last decision: exit 2, nothing written" \
  || fail "waiting-user resolve: rc=$rc"

# 25. an agent with no event past --stale-hours is STALE in show and open.
run show --workdir "$O" --batch $A
grep -q STALE "$out" && fail "a fresh agent shown STALE" || pass "a fresh agent is not STALE"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["items"][0]["event_time"]="2020-01-01T00:00:00Z"; json.dump(d, open(sys.argv[1],"w"))' "$FA"
run show --workdir "$O" --batch $A; rc=$?
[ $rc -eq 0 ] && head -1 "$out" | grep -q '1 in flight; 1 STALE;' && grep -qE '^foo +gating +STALE ob-foo ' "$out" \
  && grep -qE '^IN-FLIGHT ob-foo \[foo\] since .* STALE$' "$out" \
  && pass "show: STALE agent in the verdict, row and IN-FLIGHT line" || fail "show stale: rc=$rc $(cat "$out")"
run open --workdir "$O"
grep -qE "^$A +foo +gating +STALE ob-foo " "$out" && head -1 "$out" | grep -q '; 1 STALE' \
  && pass "open: STALE agent marked" || fail "open stale: $(cat "$out")"
run show --workdir "$O" --batch $A --stale-hours 1000000
grep -q STALE "$out" && fail "--stale-hours not honoured" || pass "--stale-hours raises the threshold"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["items"][0]["event_time"]="yesterday"; json.dump(d, open(sys.argv[1],"w"))' "$FA"
run show --workdir "$O" --batch $A --stale-hours 1000000
grep -qE '^foo +gating +STALE ob-foo ' "$out" && pass "an unreadable event_time counts as STALE" || fail "unreadable time: $(cat "$out")"
run open --workdir "$O" --stale-hours 0; r1=$?; run show --workdir "$O" --batch $A --stale-hours x; r2=$?
[ "$r1$r2" = 22 ] && pass "--stale-hours 0 or not a number: exit 2" || fail "--stale-hours bad: rc=$r1$r2"

# 25b. an item nobody works on goes STALE too: no agent in queued, updating, gating,
# reviewing, fixing or ready-to-file past --stale-hours; filed and waiting-user wait on others.
Q="$W/q"; mkdir -p "$Q"; C=update-20261208T09; FC="$Q/status/$C.json"
for it in q1 r1 g1 f1 w1 n1; do run event --workdir "$Q" --batch $C --item $it --phase queued --event q; done
run event --workdir "$Q" --batch $C --item r1 --phase ready-to-file --event "review PASS"
run event --workdir "$Q" --batch $C --item g1 --phase gating --event "build pending"
run event --workdir "$Q" --batch $C --item f1 --phase filed --event "sr#3"
run event --workdir "$Q" --batch $C --item w1 --phase waiting-user --event "x" --ask "go?"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
for i in d["items"]:
    if i["id"] != "n1": i["event_time"] = "2020-01-01T00:00:00Z"
json.dump(d, open(sys.argv[1], "w"))' "$FC"
run open --workdir "$Q"; rc=$?
[ $rc -eq 0 ] && head -1 "$out" | grep -q '; 3 STALE$' && grep -qE "^$C +q1 +queued +STALE - " "$out" \
  && grep -qE "^$C +r1 +ready-to-file +STALE - " "$out" && grep -qE "^$C +g1 +gating +STALE - " "$out" \
  && ! grep -qE " (f1|w1|n1) .*STALE" "$out" \
  && pass "open: an idle queued, ready-to-file or gating item past the threshold is STALE; filed, waiting-user and fresh are not" \
  || fail "open idle stale: rc=$rc $(cat "$out" "$err")"
run show --workdir "$Q" --batch $C
head -1 "$out" | grep -q '0 in flight; 3 STALE;' && grep -qE '^q1 +queued +STALE - ' "$out" \
  && pass "show: idle STALE items counted and marked" || fail "show idle stale: $(cat "$out")"
run open --workdir "$Q" --stale-hours 1000000
grep -q 'STALE [-a-z]' "$out" && fail "--stale-hours not honoured for idle items" || pass "--stale-hours applies to idle items"
# A recorded blocker: the item waits on something outside, so it is not STALE.
run event --workdir "$Q" --batch $C --item r1 --phase ready-to-file --blocker "OBS reads time out" --event "filing refused"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
for i in d["items"]:
    if i["id"] == "r1": i["event_time"] = "2020-01-01T00:00:00Z"
json.dump(d, open(sys.argv[1], "w"))' "$FC"
run open --workdir "$Q"
! grep -qE "^$C +r1 .*STALE" "$out" && grep -qE "^$C +q1 +queued +STALE - " "$out" \
  && pass "open: an idle item with a recorded blocker is not STALE" || fail "blocker stale: $(cat "$out")"
run event --workdir "$Q" --batch $C --item g1 --phase gating --blocker "old blocker" --event "x"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
for i in d["items"]:
    if i["id"] == "g1": i["event_time"] = "2020-01-01T00:00:00Z"
json.dump(d, open(sys.argv[1], "w"))' "$FC"
run open --workdir "$Q"
grep -qE "^$C +g1 +gating +STALE - " "$out" && pass "open: a blocker on an idle item outside ready-to-file does not hide it" || fail "gating blocker: $(cat "$out")"
# A phase change drops the old phase's blocker: it cannot hide the item later.
run event --workdir "$Q" --batch $C --item g1 --phase ready-to-file --no-agent --event "gate GREEN"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
for i in d["items"]:
    if i["id"] == "g1": i["event_time"] = "2020-01-01T00:00:00Z"
json.dump(d, open(sys.argv[1], "w"))' "$FC"
run open --workdir "$Q"
grep -qE "^$C +g1 +ready-to-file +STALE - " "$out" \
  && pass "open: a blocker from an earlier phase is cleared and does not hide the item" || fail "sticky blocker: $(cat "$out")"

# 25c. a filed item with a blocker is HELD: its request is filed, a later step is not.
run event --workdir "$Q" --batch $C --item f1 --phase filed --event "forward refused" --blocker "Factory forward refused"
run open --workdir "$Q"; rc=$?
[ $rc -eq 0 ] && head -1 "$out" | grep -q '; 1 filed HELD$' && grep -qE "^$C +f1 +filed HELD " "$out" \
  && ! grep -qE " (q1|w1) .*HELD" "$out" \
  && pass "open: a filed item with a blocker is filed HELD" || fail "open held: rc=$rc $(cat "$out" "$err")"
run open --workdir "$Q" --json
python3 -I -c 'import json,sys; r={x["item"]: x["held"] for x in json.load(open(sys.argv[1]))}; sys.exit(0 if r["f1"] and not r["w1"] and not r["q1"] else 1)' "$out" \
  && pass "open --json: held true only on the filed item with a blocker" || fail "open json held: $(cat "$out")"
run event --workdir "$Q" --batch $C --item f1 --phase filed --event "forwarded" --no-blocker
run open --workdir "$Q"
! grep -q HELD "$out" && pass "--no-blocker clears HELD" || fail "held after --no-blocker: $(cat "$out")"

# 26. open on a corrupt status file is exit 3, never a shorter list.
printf '{' > "$O/status/update-20261209T09.json"
run open --workdir "$O"; rc=$?
[ $rc -eq 3 ] && [ ! -s "$out" ] && pass "open, a corrupt file: exit 3" || fail "open corrupt: rc=$rc"

[ $fails -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
