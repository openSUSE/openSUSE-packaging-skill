#!/bin/bash
# test-bug-guard.sh — proves bug-guard.py lets through only the proven security
# hand-back and asks for everything else. Offline: a fake `geectl` on PATH serves
# `request show`, `remote list-files` and `remote cat` from fixtures keyed by the
# command line, a command with no fixture answering 404 as geectl does. Every
# refusal check is then broken in a copy of the guard, and the case it exists
# for must flip to allow: a check never seen to fail is not one.
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/skills/opensuse-packaging/scripts/bug-guard.py"
PY="${PYTHON:-python3}"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
FIX="$work/fix"; export FIX
mkdir -p "$work/bin" "$FIX"

cat > "$work/bin/geectl" <<'EOF'
#!/bin/bash
[ -f "$FIX/slow" ] && exec sleep 30
# A 404 renders by --format: JSON by default, plain text with --format text.
notfound() {
  case "$*" in
    *--format\ text*)
      skip=""; pos=()
      for a in "$@"; do
        if [ -n "$skip" ]; then skip=""; continue; fi
        case "$a" in
          --format|--rev|--limit|--range) skip=1 ;;
          *) pos+=("$a") ;;
        esac
      done
      printf 'error: https://api.opensuse.org/public/source/%s/%s/%s returned 404\nremediation: check the project, package, or request name and retry\n' "${pos[2]:-?}" "${pos[3]:-?}" "${pos[4]:-?}" >&2
      exit 3 ;;
  esac
  printf '%s' '{"error":{"code":"not_found","context":"fake 404"}}' >&2
  exit 3
}
# Every read names its format: a configured default must not change what the guard parses.
case " $* " in *" --format json "*|*" --format text "*) ;; *) echo "fake geectl: no --format: $*" >&2; exit 9 ;; esac
n=0; for a in "$@"; do [ "$a" != --format ] || n=$((n+1)); done
[ "$n" = 1 ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }
key="$*"; key="${key/ --format json/}"
f="$FIX/$(printf '%s' "$key" | tr -c 'A-Za-z0-9' '_')"
[ -f "$f" ] || notfound "$@"
[ "$(cat "$f")" = @ERR6 ] && { printf 'error: server error\nremediation: retry\n' >&2; exit 6; }
cat "$f"
EOF
chmod +x "$work/bin/geectl"
export PATH="$work/bin:$PATH"
export GEECTL_OBS_USERNAME=maintainer1
put() { printf '%s' "$2" > "$FIX/$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')"; }

OLD=$'-------------------------------------------------------------------\nMon Jan  5 10:00:00 UTC 2026 - A Maintainer <maintainer@example.org>\n\n- Update to 1:\n  * Fix an old bug (boo#1200002)\n  * Drop a stale workaround (boo#1200003)\n'
NEW=$'-------------------------------------------------------------------\nMon Feb  2 10:00:00 UTC 2026 - A Maintainer <maintainer@example.org>\n\n- Update to 2:\n  * Fix CVE-2026-0001 (boo#1200001, bsc#1200005)\n\n-------------------------------------------------------------------\nMon Jan  5 10:00:00 UTC 2026 - A Maintainer <maintainer@example.org>\n\n- Update to 1:\n  * Fix an old bug (boo#1200002)\n'
SPEC=$'Name: pkga\n# boo#1200004 is only in the spec\n'

# request N: creator, action type, target project, state, factory-auto review, acceptinfo
req() {
  local n=$1 creator=$2 type=$3 tprj=$4 state=$5 fa=$6 accept=${7:-"{}"} id=${8:-$1}
  put "request show $n" "{\"id\": $id, \"creator\": \"$creator\", \"actions\": [{\"type\": \"$type\", \"source_project\": \"devel:tools\", \"source_package\": \"pkga\", \"source_rev\": \"rev$n\", \"target_project\": \"$tprj\", \"target_package\": \"pkga\", \"acceptinfo\": $accept}], \"state\": {\"name\": \"$state\"}, \"reviews\": [{\"by_user\": \"factory-auto\", \"state\": \"$fa\"}, {\"by_group\": \"factory-staging\", \"state\": \"new\"}]}"
  put "remote list-files devel:tools pkga --rev rev$n" '{"files": [{"name": "pkga.spec", "size": 1, "mtime": 1, "md5": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}, {"name": "pkga.changes", "size": 1, "mtime": 1, "md5": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]}'
  put "remote cat --rev rev$n --format text devel:tools pkga pkga.changes" "$NEW"
  put "remote cat --rev rev$n --format text devel:tools pkga pkga.spec" "$SPEC"
}
req 1000001 maintainer1 submit openSUSE:Factory review accepted
req 1000003 someoneelse submit openSUSE:Factory review accepted
req 1000004 maintainer1 submit devel:languages:python review accepted
req 1000005 maintainer1 delete openSUSE:Factory review accepted
req 1000006 maintainer1 submit openSUSE:Factory declined accepted
req 1000007 maintainer1 submit openSUSE:Factory review new
req 1000009 maintainer1 submit openSUSE:Factory accepted accepted '{"rev": "3", "srcmd5": "x", "osrcmd5": "old9"}'
req 1000010 maintainer1 submit openSUSE:Factory accepted accepted '{"rev": "1", "srcmd5": "y"}'
req 1000011 maintainer1 submit openSUSE:Factory review accepted '{}' 1000001
put "remote cat --format text openSUSE:Factory pkga pkga.changes" "$OLD"
put "remote cat --rev old9 --format text openSUSE:Factory pkga pkga.changes" "$OLD"

# Requests from a branch: the source at rev2000N is a _link to devel:tools/pkgb.
LINK='<link project="devel:tools" package="pkgb"%s>
<patches>
  <!-- <apply name="patch" /> apply a patch on the source directory  -->%s
</patches>
</link>'
F_SPEC='{"name": "pkgb.spec", "size": 1, "mtime": 1, "md5": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'
F_CHG='{"name": "pkgb.changes", "size": 1, "mtime": 1, "md5": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}'
F_LINK='{"name": "_link", "size": 1, "mtime": 1, "md5": "cccccccccccccccccccccccccccccccc"}'
linkreq() { # id link-attrs link-extra branch-files-json
  local n=$1
  put "request show $n" "{\"id\": $n, \"creator\": \"maintainer1\", \"actions\": [{\"type\": \"submit\", \"source_project\": \"devel:tools:branch\", \"source_package\": \"pkgb\", \"source_rev\": \"rev$n\", \"target_project\": \"openSUSE:Factory\", \"target_package\": \"pkgb\", \"acceptinfo\": {}}], \"state\": {\"name\": \"review\"}, \"reviews\": [{\"by_user\": \"factory-auto\", \"state\": \"accepted\"}]}"
  # shellcheck disable=SC2059  # LINK is the format
  put "remote cat --rev rev$n --format text devel:tools:branch pkgb _link" "$(printf "$LINK" "$2" "$3")"
  put "remote list-files devel:tools:branch pkgb --rev rev$n" "{\"files\": [$4]}"
}
put "remote cat --format text openSUSE:Factory pkgb pkgb.changes" "$OLD"
put "remote list-files devel:tools pkgb" "{\"files\": [$F_SPEC, $F_CHG]}"
put "remote cat --format text devel:tools pkgb pkgb.changes" "$OLD"
put "remote list-files devel:tools pkgb --rev 7" "{\"files\": [$F_SPEC, $F_CHG]}"
put "remote cat --rev 7 --format text devel:tools pkgb pkgb.changes" "$NEW"
# 2000021: the branch carries its own .changes, which holds the fix.
linkreq 2000021 "" "" "$F_LINK, $F_CHG"
put "remote cat --rev rev2000021 --format text devel:tools:branch pkgb pkgb.changes" "$NEW"
# 2000022: no own .changes; the link pins the target at rev 7, which has it.
linkreq 2000022 ' rev="7"' "" "$F_LINK"
# 2000023: an unpinned link whose target (latest) lacks the fix.
linkreq 2000023 "" "" "$F_LINK"
# 2000027: an unpinned link to devel:tools/pkge, whose latest has the fix.
put "request show 2000027" "{\"id\": 2000027, \"creator\": \"maintainer1\", \"actions\": [{\"type\": \"submit\", \"source_project\": \"devel:tools:branch\", \"source_package\": \"pkge\", \"source_rev\": \"rev2000027\", \"target_project\": \"openSUSE:Factory\", \"target_package\": \"pkge\", \"acceptinfo\": {}}], \"state\": {\"name\": \"review\"}, \"reviews\": [{\"by_user\": \"factory-auto\", \"state\": \"accepted\"}]}"
put "remote list-files devel:tools:branch pkge --rev rev2000027" "{\"files\": [$F_LINK]}"
put "remote cat --rev rev2000027 --format text devel:tools:branch pkge _link" '<link project="devel:tools" package="pkge"/>'
put "remote list-files devel:tools pkge" '{"files": [{"name": "pkge.changes", "size": 1, "mtime": 1, "md5": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]}'
put "remote cat --format text devel:tools pkge pkge.changes" "$NEW"
put "remote cat --format text openSUSE:Factory pkge pkge.changes" "$OLD"
# 2000024: the link applies a patch: only the server could expand it.
linkreq 2000024 "" $'\n<apply name="fix.diff"/>' "$F_LINK, $F_CHG"
put "remote cat --rev rev2000024 --format text devel:tools:branch pkgb pkgb.changes" "$NEW"
# A branch of devel:tools/pkge made at base1 (a <branch/> patch and that
# baserev), which OBS merges three ways. 2000031 removed pkge.changes, so the
# target's, which has the fix, is not in it; 2000032 changed it; 2000033 is
# 2000032 with a baserev whose listing cannot be read.
brreq() { # id baserev branch-files-json
  put "request show $1" "{\"id\": $1, \"creator\": \"maintainer1\", \"actions\": [{\"type\": \"submit\", \"source_project\": \"devel:tools:branch\", \"source_package\": \"pkge\", \"source_rev\": \"rev$1\", \"target_project\": \"openSUSE:Factory\", \"target_package\": \"pkge\", \"acceptinfo\": {}}], \"state\": {\"name\": \"review\"}, \"reviews\": [{\"by_user\": \"factory-auto\", \"state\": \"accepted\"}]}"
  put "remote cat --rev rev$1 --format text devel:tools:branch pkge _link" "<link project=\"devel:tools\" package=\"pkge\" baserev=\"$2\"><patches><branch/></patches></link>"
  put "remote list-files devel:tools:branch pkge --rev rev$1" "{\"files\": [$3]}"
  put "remote cat --rev rev$1 --format text devel:tools:branch pkge pkge.changes" "$NEW"
}
E_CHG='{"name": "pkge.changes", "size": 1, "mtime": 1, "md5": "dddddddddddddddddddddddddddddddd"}'
put "remote list-files devel:tools pkge --rev base1" '{"files": [{"name": "pkge.changes", "size": 1, "mtime": 1, "md5": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]}'
brreq 2000031 base1 "$F_LINK"
brreq 2000032 base1 "$F_LINK, $E_CHG"
brreq 2000033 base2 "$F_LINK, $E_CHG"

# 2000025: openSUSE:Factory has no pkgc.changes (404); 2000026: reading
# pkgd.changes there fails with a server error, which is not "absent".
for p in 2000025:pkgc 2000026:pkgd; do
  n=${p%%:*} k=${p#*:}
  put "request show $n" "{\"id\": $n, \"creator\": \"maintainer1\", \"actions\": [{\"type\": \"submit\", \"source_project\": \"devel:tools\", \"source_package\": \"$k\", \"source_rev\": \"rev$n\", \"target_project\": \"openSUSE:Factory\", \"target_package\": \"$k\", \"acceptinfo\": {}}], \"state\": {\"name\": \"review\"}, \"reviews\": [{\"by_user\": \"factory-auto\", \"state\": \"accepted\"}]}"
  put "remote list-files devel:tools $k --rev rev$n" "{\"files\": [{\"name\": \"$k.changes\", \"size\": 1, \"mtime\": 1, \"md5\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}]}"
  put "remote cat --rev rev$n --format text devel:tools $k $k.changes" "$NEW"
done
put "remote cat --format text openSUSE:Factory pkgd pkgd.changes" "@ERR6"

COMMENT='Fixed in pkga 2: carried the upstream fix. Submitted as SR 1000001 (devel:tools → openSUSE:Factory). Reassigning to the security team for verification/tracking; status left open.'
ev() { # tool bug assignee comment
  "$PY" -c 'import json,sys; t,b,a,c=sys.argv[1:5]; b=int(b) if b.isdigit() else json.loads(b); print(json.dumps({"tool_name":t,"tool_input":{"bug_id":b,"assignee":a,"comment":c}}))' "$@"
}
decision() { # GUARD < EVENT -> allow | ask | none | error:<rc>
  local out rc
  out="$("$PY" "$1")"; rc=$?
  [ "$rc" -eq 0 ] || { echo "error:$rc"; return; }
  [ -n "$out" ] || { echo none; return; }
  printf '%s' "$out" | "$PY" -c 'import json,sys; o=json.load(sys.stdin)["hookSpecificOutput"]; assert o["hookEventName"]=="PreToolUse"; print(o["permissionDecision"])' 2>/dev/null || echo "bad-json"
}
expect() { # label want GUARD EVENT...
  local label=$1 want=$2 guard=$3 got; shift 3
  got="$(ev "$@" | decision "$guard")"
  [ "$got" = "$want" ] && pass "$label: $want" || fail "$label: want $want, got $got"
}
A=mcp__bugzilla__assign_bug S=security-team@suse.de

# The proven hand-back, in each form it legitimately takes.
expect "own SR past factory-auto, bug added to .changes" allow "$SCRIPT" $A 1200001 $S "$COMMENT"
expect "opencode's tool name" allow "$SCRIPT" bugzilla_assign_bug 1200001 $S "$COMMENT"
expect "bsc# citation" allow "$SCRIPT" $A 1200005 $S "$COMMENT"
expect "bug id as a string" allow "$SCRIPT" $A '"1200001"' $S "$COMMENT"
expect "accepted, read against the old target revision" allow "$SCRIPT" $A 1200001 $S "Fixed. Submitted as sr#1000009."
expect "branch link: its own .changes" allow "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000021."
expect "branch link: the target at the link's pin" allow "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000022."
expect "branch link: the unpinned target at its latest" allow "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000027."
expect "branch link with a baserev: the .changes it changed" allow "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000032."
expect "target has no .changes yet (404)" allow "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000025."
expect "accepted as a new package" allow "$SCRIPT" $A 1200001 $S "Fixed. Submitted as request 1000010."
expect "cited as SR#N" allow "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR#1000001."
BUG_GUARD_OBS_USER=maintainer1 expect "account from BUG_GUARD_OBS_USER" allow "$SCRIPT" $A 1200001 $S "$COMMENT"
BUG_GUARD_OBS_USER=other expect "BUG_GUARD_OBS_USER names someone else" ask "$SCRIPT" $A 1200001 $S "$COMMENT"

# Each condition broken alone.
expect "assignee other than security" ask "$SCRIPT" $A 1200001 someone@example.org "$COMMENT"
expect "no comment" ask "$SCRIPT" $A 1200001 $S ""
LONG="$COMMENT $(printf 'x%.0s' $(seq 1 450))"
expect "comment over 600 characters" ask "$SCRIPT" $A 1200001 $S "$LONG"
expect "comment cites no request" ask "$SCRIPT" $A 1200001 $S "Fixed in pkga 2. Reassigning to the security team."
expect "comment cites two requests" ask "$SCRIPT" $A 1200001 $S "Submitted as SR 1000001 and SR 1000009."
expect "someone else's request" ask "$SCRIPT" $A 1200001 $S "Submitted as SR 1000003."
expect "not a Factory submit" ask "$SCRIPT" $A 1200001 $S "Submitted as SR 1000004."
expect "not a submit" ask "$SCRIPT" $A 1200001 $S "Submitted as SR 1000005."
expect "declined request" ask "$SCRIPT" $A 1200001 $S "Submitted as SR 1000006."
expect "factory-auto not passed yet" ask "$SCRIPT" $A 1200001 $S "Submitted as SR 1000007."
expect "geectl answers for another request" ask "$SCRIPT" $A 1200001 $S "Submitted as SR 1000011."
expect "request lookup fails (404)" ask "$SCRIPT" $A 1200001 $S "Submitted as SR 1000099."
expect "bug nowhere in the request" ask "$SCRIPT" $A 1200009 $S "$COMMENT"
expect "bug cited only in an entry the target already had" ask "$SCRIPT" $A 1200002 $S "$COMMENT"
expect "bug only in a line the request removes" ask "$SCRIPT" $A 1200003 $S "$COMMENT"
expect "bug only in the spec, not a .changes" ask "$SCRIPT" $A 1200004 $S "$COMMENT"
expect "branch link: the unpinned target lacks the fix" ask "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000023."
expect "branch link that patches its target" ask "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000024."
expect "branch link with a baserev: the .changes it removed is not the target's" ask "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000031."
expect "branch link whose baserev listing cannot be read" ask "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000033."
expect "target .changes read fails (not a 404)" ask "$SCRIPT" $A 1200001 $S "Fixed. Submitted as SR 2000026."
expect "boolean bug id" ask "$SCRIPT" $A true $S "$COMMENT"
unset GEECTL_OBS_USERNAME
expect "no user set, whois fails" ask "$SCRIPT" $A 1200001 $S "$COMMENT"
put "remote whois" '{"login": "maintainer1", "email": null, "realname": null, "state": "confirmed"}'
expect "no user set: account from geectl remote whois" allow "$SCRIPT" $A 1200001 $S "$COMMENT"
put "remote whois" '{"login": "someoneelse", "email": null, "realname": null, "state": "confirmed"}'
expect "whois names someone else" ask "$SCRIPT" $A 1200001 $S "$COMMENT"
rm -f "$FIX/remote_whois"
export GEECTL_OBS_USERNAME=maintainer1

# Other tools and malformed input.
for t in add_comment update_bug_status update_bug_fields create_bug mark_as_duplicate add_cc_to_bug some_future_tool; do
  expect "write tool $t" ask "$SCRIPT" "mcp__bugzilla__$t" 1200001 $S "$COMMENT"
done
for t in bugs_quicksearch bug_info bug_comments bug_history; do
  expect "read tool $t gets no decision" none "$SCRIPT" "mcp__bugzilla__$t" 1200001 $S ""
done
expect "a tool of another server gets no decision" none "$SCRIPT" mcp__other__assign_bug 1200001 $S "$COMMENT"
got="$(printf 'not json' | decision "$SCRIPT")"
[ "$got" = ask ] && pass "malformed event: ask" || fail "malformed event: want ask, got $got"
got="$(printf '{"tool_name":"mcp__bugzilla__assign_bug","tool_input":"x"}' | decision "$SCRIPT")"
[ "$got" = ask ] && pass "input not an object: ask" || fail "input not an object: want ask, got $got"

# The deadline: a copy that waits 2 s, against a geectl that hangs.
sed 's/^DEADLINE = 40$/DEADLINE = 2/' "$SCRIPT" > "$work/fast.py"
grep -q '^DEADLINE = 2$' "$work/fast.py" || fail "deadline: DEADLINE line not found"
touch "$FIX/slow"; start=$SECONDS
expect "geectl hangs past the deadline" ask "$work/fast.py" $A 1200001 $S "$COMMENT"
[ $((SECONDS - start)) -lt 15 ] && pass "deadline holds" || fail "deadline: took $((SECONDS - start)) s"
rm -f "$FIX/slow"

# Usage.
"$PY" "$SCRIPT" --help | grep -q '^Exit:' && pass "--help has an Exit: line" || fail "--help has no Exit: line"
"$PY" "$SCRIPT" extra </dev/null 2>/dev/null; rc=$?
[ "$rc" -eq 2 ] && pass "an argument is a usage error" || fail "argument: want exit 2, got $rc"

# Break each check in a copy: the case it guards must flip to allow.
mutant() { # label old new -> path of a copy with old replaced once
  "$PY" - "$SCRIPT" "$work/m.py" "$2" "$3" <<'PY' || { fail "mutant $1: pattern not found exactly once"; return 1; }
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src, encoding="utf-8").read()
if s.count(old) != 1:
    sys.exit(1)
open(dst, "w", encoding="utf-8").write(s.replace(old, new))
PY
}
broken() { # label old new EVENT...
  local label=$1 old=$2 new=$3 got; shift 3
  mutant "$label" "$old" "$new" || return
  got="$(ev "$@" | decision "$work/m.py")"
  [ "$got" = allow ] && pass "without the $label check the case passes (so the check is live)" \
    || fail "without the $label check: want allow, got $got — the case does not exercise it"
}
broken assignee 'if assignee != SECURITY:' 'if False:' $A 1200001 someone@example.org "$COMMENT"
broken length 'if len(comment) > MAX_COMMENT:' 'if False:' $A 1200001 $S "$LONG"
broken "one-request" 'if len(cited) != 1:' 'if not cited:' $A 1200001 $S "Submitted as SR 1000001 and SR 1000009."
broken creator 'if req.get("creator") != user:' 'if False:' $A 1200001 $S "Submitted as SR 1000003."
broken target 'or a.get("target_project") != TARGET' 'or False' $A 1200001 $S "Submitted as SR 1000004."
broken "submit-type" 'a.get("type") != "submit"' 'False' $A 1200001 $S "Submitted as SR 1000005."
broken state 'if state not in ("new", "review", "accepted"):' 'if False:' $A 1200001 $S "Submitted as SR 1000006."
broken factory-auto 'if state != "accepted" and not passed:' 'if False:' $A 1200001 $S "Submitted as SR 1000007."
broken "request-id" 'if str(req.get("id")) != n:' 'if False:' $A 1200001 $S "Submitted as SR 1000011."
broken "added-line" 'if have[line]:' 'if False:' $A 1200002 $S "$COMMENT"
broken "link-patches" 'if not m or re.search(r"<(apply|add|delete|topadd)\b", data):' 'if not m:' $A 1200001 $S "Fixed. Submitted as SR 2000024."
broken ".changes-only" 'if not name.endswith(".changes"):' 'if False:' $A 1200004 $S "$COMMENT"

[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; }
echo "$fails FAILED"; exit 1
