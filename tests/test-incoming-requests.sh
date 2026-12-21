#!/bin/bash
# test-incoming-requests.sh — incoming-requests.py offline: fake `geectl` on
# PATH answers from a per-case fixture tree (a missing fixture is a 404; one
# holding @HANG answers nothing for 20s), and HOME is empty unless a case
# plants something there. Each case mutates the base fixtures and expects
# an exit code plus a line. Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/.." && pwd)"
IR="$REPO/skills/opensuse-packaging/scripts/incoming-requests.py"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin"
cat > "$work/bin/geectl" <<'EOF'
#!/bin/bash
echo "geectl $*" >> "$FIX/calls"
# Every read names its format: a configured default must not change what the script parses.
_a=(); _f=""; while [ $# -gt 0 ]; do case $1 in --format) [ -z "$_f" ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }; _f=$2; [ "$2" = json ] || _a+=("$1" "$2"); shift 2 ;; *) _a+=("$1"); shift ;; esac; done
[ -n "$_f" ] || { echo "fake geectl: no --format: ${_a[*]}" >&2; exit 99; }
set -- "${_a[@]}"
case "$*" in
  "remote search-projects-by-person tester") f=projects-by-person ;;
  "remote search-packages-by-person tester") f=packages-by-person ;;
  "remote project-meta "*) f="meta-$(printf %s "$3" | tr '/' '_')_project" ;;
  "remote package-meta "*) f="meta-$(printf %s "$3" | tr '/' '_')_$(printf %s "$4" | tr '/' '_')" ;;
  "request search --state new --state review") f=requests ;;
  "gitea whoami") f=whoami ;;
  "remote whois") f=whois ;;
  "pull-request search "*) f="prsearch-$(printf %s "$*" | tr -c 'A-Za-z0-9._:-' '_')" ;;
  "pull-request show "*) f="show-$(printf %s "$3" | tr -c 'A-Za-z0-9._:-' '_')" ;;
  *) echo "fake geectl: unexpected $*" >&2; exit 99 ;;
esac
[ -f "$FIX/geectl/$f" ] || { printf '{"error":{"code":"not_found","context":"no such thing"}}\n' >&2; exit 3; }
[ "$(cat "$FIX/geectl/$f")" = @HANG ] && exec sleep 20
# A fixture whose first line is @SLOW answers the rest after a second.
[ "$(head -n1 "$FIX/geectl/$f")" = @SLOW ] && { sleep 1; tail -n +2 "$FIX/geectl/$f"; exit 0; }
cat "$FIX/geectl/$f"
EOF
chmod +x "$work/bin/"*

# ---------------------------------------------------------------- fixtures
B="$work/base"
put() { mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1"; }
REQ100='{"id": 100, "creator": "someone-else", "state": {"name": "new", "when": "2026-09-20T10:00:00"}, "description": "update foo", "actions": [{"type": "submit", "source_project": "devel:other", "source_package": "foo", "target_project": "devel:example", "target_package": "foo"}], "reviews": []}'
# shellcheck disable=SC2034  # expanded by the case_ mutations, through eval
SR101='{"id": 101, "creator": "tester", "state": {"name": "new", "when": "2026-09-22T10:00:00"}, "description": "my update", "actions": [{"type": "submit", "source_project": "devel:other", "source_package": "foo", "target_project": "devel:example", "target_package": "foo"}], "reviews": []}'
# shellcheck disable=SC2034  # expanded by the case_ mutations, through eval
REQ104='{"id": 104, "creator": "x", "state": {"name": "new", "when": "2026-09-22T10:00:00"}, "actions": [{"type": "submit", "source_project": "a", "source_package": "newpkg", "target_project": "devel:example", "target_package": "newpkg"}], "reviews": []}'
# shellcheck disable=SC2034  # expanded by the case_ mutations, through eval
REQ105='{"id": 105, "creator": "x", "state": {"name": "review", "when": "2026-09-22T10:00:00"}, "actions": [{"type": "submit", "source_project": "a", "source_package": "bar", "target_project": "devel:example", "target_package": "bar"}], "reviews": [{"state": "new", "by_user": "tester"}]}'
# shellcheck disable=SC2034  # expanded by the case_ mutations, through eval
REQ106='{"id": 106, "creator": "x", "state": {"name": "new", "when": "2026-09-22T10:00:00"}, "actions": [{"type": "add_role", "target_project": "devel:example", "person": {"name": "x", "role": "maintainer"}}], "reviews": []}'
# putreqs <req-json>... — write the request-search fixture from request dicts.
putreqs() { local out='{"requests": [' sep=""; for r in "$@"; do out+="$sep$r"; sep=", "; done; put "$B/geectl/requests" "$out]}"; }
put "$B/geectl/projects-by-person" '{"login": "tester", "projects": [{"name": "devel:example"}]}'
put "$B/geectl/packages-by-person" '{"packages": []}'
# package-meta answers for a maintainer lookup, which the list must not make
put "$B/geectl/meta-devel:example_project" '{"name": "devel:example", "persons": [{"name": "tester", "role": "maintainer"}], "groups": [], "scmsync": null}'
put "$B/geectl/meta-devel:example_foo" '{"name": "foo", "project": "devel:example", "persons": []}'
putreqs "$REQ100"
# prspath <query> — the pull-request search fixture path, relative to $B
prspath() { printf 'geectl/prsearch-%s' "$(printf %s "pull-request search $1" | tr -c 'A-Za-z0-9._:-' '_')"; }
PRS="$(prspath "--backend gitea --reviewer tester --state open")"
put "$B/geectl/whoami" '{"login": "tester", "full_name": "Tester", "email": "tester@example.org"}'
put "$B/$PRS" \
  '{"pull_requests": [{"reference": "gitea:pool/bar#7", "title": "Update bar", "author": "someone-else", "status": "open", "source": {"repository": "", "branch": null, "commit": null}, "target": {"repository": "", "branch": null, "commit": null}}], "count": 1}'
put "$B/geectl/show-gitea:pool_bar_7" '{"reference": "gitea:pool/bar#7", "title": "Update bar", "author": "someone-else", "status": "open", "merged": false, "source": {"repository": "someone-else/bar", "branch": "x", "commit": "7777777777777777777777777777777777777777"}, "target": {"repository": "pool/bar", "branch": "main", "commit": null}, "reviews": [{"reviewer": "tester", "state": "asked", "comment": "", "when": null}]}'

# case_ <name> <expected rc> <expected message> <mutation> [incoming-requests args...]
# XENV holds extra environment for the run; SHORT=("$work/short.py") runs the
# script with a 3s call timeout.
XENV=(); SHORT=()
case_() {
  local name=$1 rc=$2 msg=$3 mut=$4 dir="$work/$1" out got; shift 4
  cp -a "$B" "$dir" && mkdir -p "$dir/home"
  (B=$dir; cd "$dir" && eval "$mut") || { fail "$name: mutation did not apply"; return; }
  out="$(cd "$dir" && FIX=$dir HOME=$dir/home GEECTL_OBS_USERNAME=tester PATH="$work/bin:$PATH" \
    env ${XENV[@]+"${XENV[@]}"} python3 ${SHORT[@]+"${SHORT[@]}"} "$IR" "$@" 2>&1)"; got=$?
  LAST=$out
  [ "$got" = "$rc" ] && grep -qF -- "$msg" <<<"$out" && pass "$name (rc=$rc)" || {
    fail "$name: expected rc=$rc and '$msg', got rc=$got"
    printf '%s\n' "$out" | sed 's/^/    /'
  }
}

case_ both-buckets 0 "pool/bar#7	PR	pool/bar	open" ":" --format plain
grep -qF "100	submit	devel:example/foo	new" <<<"$LAST" && pass "both-buckets: the SR row" || fail "both-buckets: SR row: $LAST"

# src.opensuse.org is read through geectl's typed leaves, which keep their
# own login: a tea token on disk is never loaded. yaml.py stands in for
# pyyaml (JSON is YAML) and leaves a mark when anything parses the tea
# config; the proxy refuses on the loopback, so a direct fetch would show
# as a warning too.
mkdir -p "$work/pylib"
printf 'import json\nimport os\n\n\ndef safe_load(f):\n    open(os.environ["FIX"] + "/tea-read", "w").close()\n    return json.load(f)\n' > "$work/pylib/yaml.py"
XENV=(PYTHONPATH="$work/pylib" https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 no_proxy= NO_PROXY=)
case_ tea-token-ignored 0 "pool/bar#7	PR	pool/bar	open" \
  "put home/.config/tea/config.yml '{\"logins\": [{\"name\": \"src.opensuse.org\", \"token\": \"t\", \"user\": \"tester\"}]}'" \
  --format plain
XENV=()
[ ! -e "$work/tea-token-ignored/tea-read" ] && ! grep -qF "direct src.opensuse.org fetch" <<<"$LAST" \
  && pass "tea-token-ignored: the tea config is never read" || fail "tea-token-ignored: the tea config was read: $LAST"

# geectl has hung for good in the field. A call that does not answer
# times out and is reported like any other failure, never as an empty result.
cat > "$work/short.py" <<'EOF'
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("under_test", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
mod.TIMEOUT = 3
sys.argv = sys.argv[1:]
sys.exit(mod.main())
EOF
SHORT=("$work/short.py")
case_ hang-request-search 2 "geectl timed out after 3s" "put \$B/geectl/requests @HANG"
case_ hang-project-search 2 "geectl timed out after 3s" "put \$B/geectl/projects-by-person @HANG"
case_ hang-package-search 2 "geectl timed out after 3s" "put \$B/geectl/packages-by-person @HANG"
case_ hang-pr-search 0 "100	submit	devel:example/foo	new" \
  "put \$B/$PRS @HANG" --format plain
grep -qF "geectl timed out after 3s" <<<"$LAST" && grep -qF "PR leg skipped" <<<"$LAST" \
  && pass "hang-pr-search: the skipped PR leg is reported" || fail "hang-pr-search: $LAST"
grep -qxF "src.opensuse.org PRs: UNKNOWN (see stderr)" <<<"$LAST" \
  && pass "hang-pr-search: stdout says the PRs are unknown" || fail "hang-pr-search: no UNKNOWN line: $LAST"
# With no OBS request either, "nothing needs you" would be a guess.
case_ hang-pr-search-no-srs 0 "src.opensuse.org PRs UNKNOWN" \
  "put \$B/geectl/requests '{\"requests\": []}' &&
   put \$B/$PRS @HANG"
! grep -qF "no requests or PRs need" <<<"$LAST" && pass "hang-pr-search-no-srs: no all-clear" \
  || fail "hang-pr-search-no-srs: claims nothing is pending: $LAST"
grep -qxF "src.opensuse.org PRs: UNKNOWN (see stderr)" <<<"$LAST" \
  && pass "hang-pr-search-no-srs: stdout says the PRs are unknown, even with no row" || fail "hang-pr-search-no-srs: no UNKNOWN line: $LAST"
python3 -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("m", sys.argv[1]); m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m); sys.exit(0 if m.TIMEOUT < 120 else 1)' "$IR" \
  && pass "TIMEOUT is under the 2-minute tool limit" || fail "TIMEOUT is not under 120s"
SHORT=()
# No user set is a failed query (exit 2), not a traceback.
XENV=(GEECTL_OBS_USERNAME=)
case_ no-user 2 "no user" ":"
# Without the variable the OBS login comes from geectl remote whois.
case_ whois-user 0 "100	submit	devel:example/foo	new" \
  "put \$B/geectl/whois '{\"login\": \"tester\", \"email\": null, \"realname\": null, \"state\": \"confirmed\"}'" --format plain
XENV=()
# A missing geectl is a failed query (exit 2), not a traceback.
mkdir -p "$work/py-only" && ln -sf "$(command -v python3)" "$work/py-only/python3"
out="$(GEECTL_OBS_USERNAME=tester PATH="$work/py-only" HOME="$work" python3 "$IR" 2>&1)"; rc=$?
[ "$rc" = 2 ] && grep -qF "geectl: command not found" <<<"$out" && ! grep -q Traceback <<<"$out" \
  && pass "missing geectl: a failed query (rc=2)" || { fail "missing geectl: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
case_ nothing-pending 0 "no requests or PRs need 'tester' personally right now" \
  "put \$B/geectl/requests '{\"requests\": []}' &&
   put \$B/$PRS '{\"pull_requests\": [], \"count\": 0}'"

# Your own SR or PR is not incoming, whoever is asked to review it.
case_ drops-own-sr 0 "100	submit	devel:example/foo	new" \
  "putreqs \"\$REQ100\" \"\$SR101\"" --format plain
! grep -q "^101	" <<<"$LAST" && pass "drops-own-sr: your own SR is not listed" || fail "drops-own-sr: $LAST"
case_ drops-own-pr 0 "pool/bar#7	PR" \
  "put \$B/$PRS '{\"pull_requests\": [{\"reference\": \"gitea:pool/bar#7\", \"title\": \"Update bar\", \"author\": \"someone-else\", \"status\": \"open\", \"source\": {\"repository\": \"\", \"branch\": null, \"commit\": null}, \"target\": {\"repository\": \"\", \"branch\": null, \"commit\": null}},
    {\"reference\": \"gitea:pool/baz#8\", \"title\": \"Update baz\", \"author\": \"tester\", \"status\": \"open\", \"source\": {\"repository\": \"\", \"branch\": null, \"commit\": null}, \"target\": {\"repository\": \"\", \"branch\": null, \"commit\": null}}], \"count\": 2}'" --format plain
! grep -qF "pool/baz#8" <<<"$LAST" && pass "drops-own-pr: your own PR is not listed" || fail "drops-own-pr: $LAST"
# The reviewer flag takes the forge login from gitea whoami, never the OBS user.
case_ reviewer-is-gitea-login 0 "pool/bar#7	PR	pool/bar	open" \
  "put \$B/geectl/whoami '{\"login\": \"gitea-user\", \"full_name\": \"Gitea User\", \"email\": \"g@example.org\"}' &&
   put \$B/\$(prspath \"--backend gitea --reviewer gitea-user --state open\") '{\"pull_requests\": [{\"reference\": \"gitea:pool/bar#7\", \"title\": \"Update bar\", \"author\": \"someone-else\", \"status\": \"open\", \"source\": {\"repository\": \"\", \"branch\": null, \"commit\": null}, \"target\": {\"repository\": \"\", \"branch\": null, \"commit\": null}}], \"count\": 1}' &&
   put \$B/geectl/show-gitea:pool_bar_7 '{\"reference\": \"gitea:pool/bar#7\", \"title\": \"Update bar\", \"author\": \"someone-else\", \"status\": \"open\", \"merged\": false, \"source\": {\"repository\": \"someone-else/bar\", \"branch\": \"x\", \"commit\": \"7777777777777777777777777777777777777777\"}, \"target\": {\"repository\": \"pool/bar\", \"branch\": \"main\", \"commit\": null}, \"reviews\": [{\"reviewer\": \"gitea-user\", \"state\": \"asked\", \"comment\": \"\", \"when\": null}]}'" --format plain
grep -qF "pull-request search --backend gitea --reviewer gitea-user --state open" "$work/reviewer-is-gitea-login/calls" \
  && ! grep -qF "pull-request search --backend gitea --reviewer tester" "$work/reviewer-is-gitea-login/calls" \
  && pass "reviewer-is-gitea-login: the search uses the whoami login, not --user" || fail "reviewer-is-gitea-login: $(cat "$work/reviewer-is-gitea-login/calls" 2>/dev/null)" 
# A description or title is third-party text: an escape sequence (ESC or C1)
# and a bidi override are stripped, the words kept.
case_ sanitizes-desc 0 "update foo evil" \
  "printf '{\"requests\": [{\"id\": 100, \"creator\": \"someone-else\", \"state\": {\"name\": \"new\", \"when\": \"2026-09-20T10:00:00\"}, \"description\": \"update \\xc2\\x9b31mfoo \\xe2\\x80\\xaeevil\", \"actions\": [{\"type\": \"submit\", \"source_project\": \"devel:other\", \"source_package\": \"foo\", \"target_project\": \"devel:example\", \"target_package\": \"foo\"}], \"reviews\": []}]}' > \$B/geectl/requests &&
   put \$B/$PRS '{\"pull_requests\": [{\"reference\": \"gitea:pool/bar#7\", \"title\": \"Update \\u001b[31mbar\\u202e\", \"author\": \"someone-else\", \"status\": \"open\", \"source\": {\"repository\": \"\", \"branch\": null, \"commit\": null}, \"target\": {\"repository\": \"\", \"branch\": null, \"commit\": null}}], \"count\": 1}'" \
  --format plain
python3 -I -c 'import sys; t = sys.stdin.read(); sys.exit(any(c in t for c in "\x1b\x9b" + chr(0x202E)) or "Update bar" not in t)' <<<"$LAST" \
  && pass "sanitizes-desc: no escape or bidi character survives" || fail "sanitizes-desc: $(printf '%s' "$LAST" | od -c | head -20)"

# The list is who should look at a request, not who may accept it (pr-guard's
# stricter check): a new package in your project, a review assigned to you on
# another maintainer's package there, and a project-level request are listed,
# and no package meta is read for it.
case_ lists-new-package 0 "104	submit	devel:example/newpkg	new" \
  "putreqs \"\$REQ100\" \"\$REQ104\"" \
  --format plain
case_ lists-assigned-review 0 "105	submit	devel:example/bar	review" \
  "put \$B/geectl/meta-devel:example_bar '{\"name\": \"bar\", \"project\": \"devel:example\", \"persons\": [{\"name\": \"someone\", \"role\": \"maintainer\"}]}' &&
   putreqs \"\$REQ100\" \"\$REQ105\"" \
  --format plain
! grep -q "remote package-meta" "$work/lists-assigned-review/calls" && pass "lists-assigned-review: no package meta read" \
  || fail "lists-assigned-review: a package meta was read"
case_ lists-project-request 0 "106	add_role	devel:example	new" \
  "putreqs \"\$REQ100\" \"\$REQ106\"" \
  --format plain

# Maintainership: a package in a project you maintain needs no package meta
# read (that read is ~10 s against OBS, and the person search has hundreds of
# hits); only packages in other projects have their meta read, in parallel.
case_ maintained-project-no-package-meta 0 "1 directly-maintained package(s)" \
  "put \$B/geectl/packages-by-person '{\"packages\": [{\"project\": \"devel:example\", \"name\": \"foo\"}]}'" \
  --verbose --format plain
! grep -q "remote package-meta" "$work/maintained-project-no-package-meta/calls" \
  && pass "maintained-project-no-package-meta: no package meta read" \
  || fail "maintained-project-no-package-meta: $(grep 'package-meta' "$work/maintained-project-no-package-meta/calls")"
# devel:other is not yours: baz names you, qux does not, so only baz counts
# and the request to baz is listed.
# shellcheck disable=SC2034  # expanded by the case_ mutations, through eval
REQ107='{"id": 107, "creator": "x", "state": {"name": "new", "when": "2026-09-22T10:00:00"}, "actions": [{"type": "submit", "source_project": "a", "source_package": "baz", "target_project": "devel:other", "target_package": "baz"}], "reviews": []}'
# shellcheck disable=SC2034  # expanded by the case_ mutations, through eval
REQ108='{"id": 108, "creator": "x", "state": {"name": "new", "when": "2026-09-22T10:00:00"}, "actions": [{"type": "submit", "source_project": "a", "source_package": "qux", "target_project": "devel:other", "target_package": "qux"}], "reviews": []}'
OTHER="put \$B/geectl/packages-by-person '{\"packages\": [{\"project\": \"devel:example\", \"name\": \"foo\"}, {\"project\": \"devel:other\", \"name\": \"baz\"}, {\"project\": \"devel:other\", \"name\": \"qux\"}]}' &&
   put \$B/geectl/meta-devel:other_project '{\"name\": \"devel:other\", \"persons\": [{\"name\": \"someone\", \"role\": \"maintainer\"}]}' &&
   put \$B/geectl/meta-devel:other_baz '{\"name\": \"baz\", \"project\": \"devel:other\", \"persons\": [{\"name\": \"tester\", \"role\": \"maintainer\"}]}' &&
   put \$B/geectl/meta-devel:other_qux '{\"name\": \"qux\", \"project\": \"devel:other\", \"persons\": [{\"name\": \"tester\", \"role\": \"bugowner\"}]}' &&
   putreqs \"\$REQ100\" \"\$REQ107\" \"\$REQ108\""
case_ other-project-package-meta 0 "107	submit	devel:other/baz	new" "$OTHER" --format plain
! grep -q "^108	" <<<"$LAST" && pass "other-project-package-meta: a bugowner is not listed" || fail "other-project-package-meta: $LAST"
grep -qF "remote package-meta devel:other baz" "$work/other-project-package-meta/calls" \
  && ! grep -qF "remote package-meta devel:example" "$work/other-project-package-meta/calls" \
  && pass "other-project-package-meta: only the other project's packages are read" \
  || fail "other-project-package-meta: $(cat "$work/other-project-package-meta/calls")"
# A failed package meta read is a failed query, never "not maintained".
case_ package-meta-fails 2 "geectl remote package-meta devel:other qux failed" \
  "$OTHER && rm \$B/geectl/meta-devel:other_qux"
case_ project-meta-fails 2 "geectl remote project-meta devel:other failed" \
  "$OTHER && rm \$B/geectl/meta-devel:other_project"
# Many slow reads run in parallel and give the serial run's answer: 16
# packages in a project not yours, each meta read taking a second.
SLOW="put \$B/geectl/meta-devel:other_project '{\"name\": \"devel:other\", \"persons\": []}' && pk='' && reqs=() &&
   for i in \$(seq 1 16); do
     put \$B/geectl/meta-devel:other_p\$i \"@SLOW
{\\\"name\\\": \\\"p\$i\\\", \\\"persons\\\": [{\\\"name\\\": \\\"\$( [ \$((i % 2)) = 0 ] && echo tester || echo someone)\\\", \\\"role\\\": \\\"maintainer\\\"}]}\" &&
     pk=\"\$pk\${pk:+, }{\\\"project\\\": \\\"devel:other\\\", \\\"name\\\": \\\"p\$i\\\"}\" &&
     reqs+=(\"{\\\"id\\\": \$((200 + i)), \\\"creator\\\": \\\"x\\\", \\\"state\\\": {\\\"name\\\": \\\"new\\\", \\\"when\\\": \\\"2026-09-22T10:00:00\\\"}, \\\"actions\\\": [{\\\"type\\\": \\\"submit\\\", \\\"source_project\\\": \\\"a\\\", \\\"source_package\\\": \\\"p\$i\\\", \\\"target_project\\\": \\\"devel:other\\\", \\\"target_package\\\": \\\"p\$i\\\"}], \\\"reviews\\\": []}\") || exit 1
   done &&
   put \$B/geectl/packages-by-person \"{\\\"packages\\\": [\$pk]}\" && putreqs \"\${reqs[@]}\""
t0=$(date +%s)
case_ parallel-meta 0 "8 directly-maintained package(s)" "$SLOW" --verbose --format plain --no-prs
elapsed=$(( $(date +%s) - t0 ))
par=$(grep -E '^2[0-9]{2}	' <<<"$LAST" | sort)
[ "$elapsed" -lt 10 ] && pass "parallel-meta: 16 one-second reads took ${elapsed}s" || fail "parallel-meta: took ${elapsed}s"
cat > "$work/serial.py" <<'PYEOF'
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("under_test", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
mod.WORKERS = 1
sys.argv = sys.argv[1:]
sys.exit(mod.main())
PYEOF
SHORT=("$work/serial.py")
case_ serial-meta 0 "8 directly-maintained package(s)" "$SLOW" --verbose --format plain --no-prs
SHORT=()
ser=$(grep -E '^2[0-9]{2}	' <<<"$LAST" | sort)
[ -n "$par" ] && [ "$par" = "$ser" ] && [ "$(wc -l <<<"$par")" = 8 ] \
  && pass "parallel-meta: same rows as the serial run" || fail "parallel-meta: parallel [$par] serial [$ser]"

echo "---"; [ "$fails" = 0 ] && echo "all incoming-requests checks passed" || echo "$fails FAILED"
exit $((fails > 0))
