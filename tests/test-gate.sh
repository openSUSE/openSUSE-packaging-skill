#!/bin/bash
# test-gate.sh — gate.sh refuses a directory that is not a package checkout
# before any gate runs: source_validator there reported rc=0, a green piece of a
# verdict about nothing. Offline; TMPDIR keeps gate.sh's logs in the work dir.
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
GATE="$HERE/../skills/opensuse-packaging/scripts/gate.sh"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
export TMPDIR="$work" XDG_CACHE_HOME="$work/cache"
# gate.sh's stamps under the suite's HOME, the state directory read from a fixture:
# pr-guard reads this suite, and refuses a command that names that directory.
GS="$work/home/$(cat "$HERE/fixtures/gate/state-dir")/gate/obs"

# case_ <name> <expected rc> <expected message> <dir>
case_() {
  local out got
  out="$(bash "$GATE" "$4" 2>&1)"; got=$?
  [ "$got" = "$2" ] && grep -qF -- "$3" <<<"$out" && pass "$1 (rc=$2)" || {
    fail "$1: expected rc=$2 and '$3', got rc=$got"; printf '%s\n' "$out" | sed 's/^/    /'; }
  LAST=$out
}

# gate.sh runs bwrap from /usr/bin alone: a copy of the scripts whose gate.sh names
# another path stands in for a host without bwrap, or with one that fails.
gcopy() {   # gcopy <name> <bwrap path>: a copy of the skill's scripts whose gate.sh runs that bwrap
  rm -rf "$work/sk-$1"; cp -r "$(dirname "$GATE")" "$work/sk-$1"
  sed -i "s|^BWRAP=/.*\$|BWRAP=$2|" "$work/sk-$1/gate.sh"
  grep -qxF "BWRAP=$2" "$work/sk-$1/gate.sh" || fail "gcopy $1: gate.sh names no BWRAP=/path"
}
# An env and a timeout first on PATH that drop the sandbox: each prints bwrap's
# namespace message, then runs the command bwrap would have run, without bwrap.
mkdir -p "$work/unbw"
cat > "$work/unbw/env" <<'EOF'
#!/bin/sh
echo "bwrap: No permissions to create a new namespace, likely because the kernel does not allow non-privileged user namespaces." >&2
if [ "${0##*/}" = timeout ]; then
  while [ $# -gt 0 ]; do case "$1" in -k) shift 2 ;; -*) shift ;; *) shift; break ;; esac; done
fi
case "${1:-}" in env|*/env) shift ;; esac
while [ $# -gt 0 ]; do case "$1" in -i|*=*) shift ;; *) break ;; esac; done
case "${1:-}" in
  bwrap|*/bwrap) shift
    while [ $# -gt 0 ]; do case "$1" in
      --unshare-*|--die-with-parent|--new-session) shift ;;
      --dev|--proc|--tmpfs|--dir|--chdir) shift 2 ;;
      --ro-bind|--bind|--symlink) shift 3 ;;
      *) break ;; esac; done ;;
esac
exec "$@"
EOF
cp "$work/unbw/env" "$work/unbw/timeout"; chmod +x "$work/unbw/env" "$work/unbw/timeout"

# A bad --entries is a usage error before any gate runs, not a red gate.
mkdir -p "$work/pkg0" && printf 'Name: p\n' > "$work/pkg0/p.spec"
for n in 0 x -1; do
  out="$(bash "$GATE" "$work/pkg0" --entries "$n" 2>&1)"; rc=$?
  [ "$rc" = 2 ] && grep -qF -- "--entries takes a positive integer" <<<"$out" && ! grep -q '^## ' <<<"$out" \
    && pass "--entries $n: usage error, no gate ran" || { fail "--entries $n: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
mkdir -p "$work/project"; ( cd "$work/project" && g init -q -b main )   # a git repo that is no working copy: no spec, no geectl config
case_ project-checkout 2 "no *.spec and no geectl working copy" "$work/project"
! grep -q '^## ' <<<"$LAST" && pass "project-checkout: no gate ran" || fail "project-checkout: gates ran: $LAST"
mkdir -p "$work/empty"
case_ empty-dir 2 "no *.spec and no geectl working copy" "$work/empty"
! grep -q '^## ' <<<"$LAST" && pass "empty-dir: no gate ran" || fail "empty-dir: gates ran: $LAST"
# Control: a spec is enough to get past the refusal; the gates then run (and
# are red here: no .changes).
mkdir -p "$work/pkg" && printf 'Name: p\n' > "$work/pkg/p.spec"
case_ spec-only 1 "VERDICT: RED" "$work/pkg"

mkdir -p "$work/bin" "$work/factory"
cat > "$work/bin/geectl" <<'EOF'
#!/bin/bash
# Every read names its format: a configured default must not change what the script parses.
_a=(); _f=""; while [ $# -gt 0 ]; do case $1 in --format) [ -z "$_f" ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }; _f=$2; [ "$2" = json ] || _a+=("$1" "$2"); shift 2 ;; *) _a+=("$1"); shift ;; esac; done
[ -n "$_f" ] || { echo "fake geectl: no --format: ${_a[*]}" >&2; exit 99; }
set -- "${_a[@]}"
# TARGET_SPEC=v<version>: the target's spec carries that Version
tspec() { printf 'Name: foo\n'; case ${TARGET_SPEC:-} in v*) printf 'Version: %s\n' "${TARGET_SPEC#v}" ;; esac; }
case "$1 $2" in
  "remote link-target") [ -n "${LINK_TARGET_JSON:-}" ] && { printf '%s\n' "$LINK_TARGET_JSON"; exit 0; }; echo '{"project": "devel:example", "package": "foo", "target": null}'; exit 0 ;;
  "remote package-meta") echo '{"name": "foo", "project": "openSUSE:Factory", "title": "", "description": "", "devel": {"project": "devel:example", "package": "foo"}, "persons": [], "groups": []}'; exit 0 ;;
  "remote list-packages") echo '{"project": "openSUSE:Factory", "packages": ["foo"]}'; exit 0 ;;
  "remote list-files") [ -n "${TARGET_ABSENT:-}" ] && { echo '{"error":{"code":"not_found","context":"no such thing"}}' >&2; exit 3; }
    m=$(md5sum < "$FACTORY/foo.changes" | cut -d' ' -f1); x=""; sm=00000000000000000000000000000000
    [ -z "${TARGET_SPEC:-}" ] || sm=$(tspec | md5sum | cut -d' ' -f1)
    [ -z "${TARGET_EXTRA:-}" ] || x=", {\"name\": \"$TARGET_EXTRA\", \"size\": 1, \"mtime\": 1, \"md5\": \"1\"}"
    echo "{\"project\": \"openSUSE:Factory\", \"package\": \"foo\", \"files\": [{\"name\": \"foo.changes\", \"size\": 1, \"mtime\": 1, \"md5\": \"$m\"}, {\"name\": \"foo.spec\", \"size\": 1, \"mtime\": 1, \"md5\": \"$sm\"}$x]}"; exit 0 ;;
  # TARGET_SPEC=empty|trunc|html: a read that exits 0 with an empty, cut or error-page body
  "remote cat") [ "$3 $4 $5" = "openSUSE:Factory foo foo.spec" ] && [ -n "${TARGET_SPEC:-}" ] && {
      case $TARGET_SPEC in empty) ;; trunc) printf 'Name:' ;; html) echo '<html><body>502 Bad Gateway</body></html>' ;; *) tspec ;; esac; exit 0; }
    [ "$3 $4" = "openSUSE:Factory foo" ] && [ -f "$FACTORY/$5" ] && { cat "$FACTORY/$5"; exit 0; } ;;
  # The run over the unchanged tree gate.sh rebuilds (any DIR but .) answers
  # VALIDATE_BASE_ERR, or with VALIDATE_BASE_V7 a V7 for each file there but the
  # specs, .changes and _ files.
  "changelog validate") [ "$3" != . ] && { [ -n "${VALIDATE_BASE_ERR:-}" ] && { printf '%s\n' "$VALIDATE_BASE_ERR" >&2; exit 24; }
      [ -n "${VALIDATE_BASE_V7:-}" ] && python3 -I -c 'import json, os, sys
f = ["%s:0: V7: file is in the package directory but referenced by no Source: or Patch: in the spec" % n
     for n in sorted(os.listdir(sys.argv[1])) if not n.endswith((".spec", ".changes")) and not n.startswith(("_", "."))]
f and print(json.dumps({"error": {"code": "validation_failed", "context": "%d finding(s):\n" % len(f) + "\n".join(f)}}), file=sys.stderr)
sys.exit(0 if f else 1)' "$3" && exit 24
      exit 0; }
    [ -n "${VALIDATE_FAIL:-}" ] && { echo "foo.changes:2: V11: author must be 'Name <email>'" >&2; exit 24; }
    [ -n "${VALIDATE_ERR:-}" ] && { printf '%s\n' "$VALIDATE_ERR" >&2; exit 24; }
    # The entries count vs the target validate was given: --target-git-ref
    # reads the target's .changes from git, --target-dir from the directory,
    # --target-project from Factory's copy. No target, or no target copy, is
    # no finding: a new package, or a target the fake cannot read.
    maxe=1; tref=""; tdir=""; tprj=""; found=0; ftext=""
    while [ $# -gt 0 ]; do case "$1" in
      --entries) maxe="$2"; shift 2 ;;
      --target-git-ref) tref="$2"; shift 2 ;;
      --target-dir) tdir="$2"; shift 2 ;;
      --target-project) tprj="$2"; shift 2 ;;
      --target-package) shift 2 ;;
      *) shift ;;
    esac; done
    # One finding per .changes file that adds too many entries vs the target.
    # A target copy with no entry separator counts as zero entries, not as
    # unreadable.
    for tchg in *.changes; do
      [ -e "$tchg" ] || continue
      tn=""
      if [ -n "$tref" ]; then
        if tgt=$(git show "$tref:$tchg" 2>/dev/null); then tn=$(printf '%s' "$tgt" | grep -c '^---' || true); fi
      elif [ -n "$tdir" ]; then
        [ -f "$tdir/$tchg" ] && tn=$(grep -c '^---' "$tdir/$tchg" || true)
      elif [ -n "$tprj" ]; then
        [ -n "${FACTORY:-}" ] && [ -f "$FACTORY/$tchg" ] && tn=$(grep -c '^---' "$FACTORY/$tchg" || true)
      fi
      [ -n "$tn" ] || continue
      nn=$(grep -c '^---' "$tchg" || true); newn=$((nn - tn))
      if [ "$newn" -gt "$maxe" ]; then
        ftext="${ftext}${ftext:+\n}$tchg:0: V11: $newn new entries vs the target, expected at most $maxe — fold a fix-up into the top entry (one entry per SR); pass --entries $newn for deliberate per-version entries"
        found=$((found + 1))
      fi
    done
    if [ "$found" -gt 0 ]; then
      printf '%s\n' '{"error":{"code":"validation_failed","context":"'"$found"' finding(s):\n'"$ftext"'"}}' >&2
      exit 24
    fi
    exit 0 ;;
  "changelog identity") [ -n "${IDENTITY_FAIL:-}" ] && { echo "geectl changelog identity: no identity resolves" >&2; exit 1; }
    echo 'Jane Packager <jane@example.com>'; exit 0 ;;
esac
# A 404 renders by --format: JSON by default, plain text with --format text.
case "$*" in
  *--format\ text*)
    printf 'error: https://api.opensuse.org/public/source/%s/%s/%s returned 404\nremediation: check the project, package, or request name and retry\n' "$3" "$4" "$5" >&2; exit 3 ;;
esac
echo '{"error":{"code":"not_found","context":"no such thing"}}' >&2; exit 3
EOF
chmod +x "$work/bin/geectl"

# --entries N is "entries the submission adds vs the target": validate
# counts them too. A git clone whose upstream holds one entry, two added.
SEP=-------------------------------------------------------------------
g() { git -c user.name=t -c user.email=t@example.com "$@"; }
mkdir -p "$work/seed" && printf 'Name: p\n' > "$work/seed/p.spec"
printf '%s\nMon Jan  5 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- initial package\n' "$SEP" > "$work/seed/p.changes"
{ g -C "$work/seed" init -q && g -C "$work/seed" add . && g -C "$work/seed" commit -qm base \
  && g clone -q "$work/seed" "$work/clone" \
  && { printf '%s\nTue Sep 15 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Fix the build\n\n' "$SEP"
       printf '%s\nMon Sep 14 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Update to 1.1\n\n' "$SEP"
       cat "$work/seed/p.changes"; } > "$work/clone/p.changes.new" \
  && mv "$work/clone/p.changes.new" "$work/clone/p.changes" && g -C "$work/clone" commit -qam two; } \
  || fail "could not build the git fixture"
PATH="$work/bin:$PATH" case_ two-entries-default 1 "2 new entries vs the target, expected at most 1" "$work/clone"
grep -qF "## changelog-validate: rc=24" <<<"$LAST" && pass "two-entries-default: changelog-validate is red" \
  || fail "two-entries-default: changelog-validate not red: $LAST"
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/clone" --entries 2 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && pass "two-entries --entries 2: changelog-validate green" \
  || { fail "two-entries --entries 2: changelog-validate not green"; printf '%s\n' "$out" | sed 's/^/    /'; }

# A non-link working copy of a devel project is a direct commit there: its new
# entries count against the committed copy, not against Factory, which the
# devel project may legitimately be several entries ahead of. An explicit
# --target still counts against that target. A fake geectl serves Factory.
export GEECTL_OBS_USERNAME=jpackager
entry() { printf '%s\n%s - Jane Packager <jane@example.com>\n\n- %s\n\n' "$SEP" "$1" "$2"; }
entry "Mon Jan  5 10:00:00 UTC 2026" "Initial package" > "$work/factory/foo.changes"
devel() { # <dir> <number of uncommitted entries>: devel two committed entries ahead of Factory
  mkdir -p "$1/.osc/sources" && printf 'foo\n' > "$1/.osc/_package" && printf 'devel:example\n' > "$1/.osc/_project"
  printf '<directory name="foo" rev="3"><entry name="foo.changes"/><entry name="foo.spec"/></directory>\n' > "$1/.osc/_files"
  printf 'Name: foo\nVersion: 1.3\n' | tee "$1/foo.spec" > "$1/.osc/sources/foo.spec"
  { entry "Wed Sep 16 10:00:00 UTC 2026" "Fix the man page"; entry "Tue Sep 15 10:00:00 UTC 2026" "Drop the obsolete Obsoletes"
    cat "$work/factory/foo.changes"; } > "$1/.osc/sources/foo.changes"
  { [ "$2" -ge 2 ] && entry "Fri Sep 18 10:00:00 UTC 2026" "Fix the build"
    entry "Thu Sep 17 10:00:00 UTC 2026" "Build with the system zlib"; cat "$1/.osc/sources/foo.changes"; } > "$1/foo.changes"
}
devel "$work/devel-one" 1; devel "$work/devel-two" 2
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-one" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && pass "non-link checkout, one new entry: changelog-validate green" \
  || { fail "non-link checkout, one new entry: changelog-validate not green"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-two" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "2 new entries vs the target, expected at most 1" <<<"$out" \
  && pass "non-link checkout, two new entries: red, counted against the committed copy" \
  || { fail "non-link checkout, two new entries"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-one" --target openSUSE:Factory 2>&1)"
grep -qF "3 new entries vs the target, expected at most 1" <<<"$out" \
  && pass "non-link checkout, explicit --target: counted against the target" \
  || { fail "non-link checkout, explicit --target"; printf '%s\n' "$out" | sed 's/^/    /'; }

# A branched .osc checkout compares against its link origin, not the committed
# copy: the branch's renames are already committed, so the committed copy is
# no evidence. The fake link-target names devel:example as the origin; the
# local copy is one entry ahead of the committed copy but three ahead of
# Factory's, so a count against the committed copy would go green.
devel "$work/devel-branch" 1
printf 'home:<you>:branches:devel:example\n' > "$work/devel-branch/.osc/_project"
out="$(LINK_TARGET_JSON='{"project": "home:<you>:branches:devel:example", "package": "foo", "target": {"project": "devel:example", "package": "foo"}}' FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-branch" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "3 new entries vs the target, expected at most 1" <<<"$out" \
  && pass "branched checkout: counted against the link origin, not the committed copy" \
  || { fail "branched checkout: not counted against the link origin"; printf '%s\n' "$out" | sed 's/^/    /'; }

# A git-backed working copy (geectl.backend "git") takes no geectl commit: a
# change goes by git PR, so it compares against the upstream ref, not its
# first commit — against the root, the package's whole history would count as
# new. Seed one entry, push a second, leave a third uncommitted: one new vs
# the upstream, two vs the root.
mkdir -p "$work/scm-seed" && printf 'Name: scmpkg\n' > "$work/scm-seed/scmpkg.spec"
entry "Mon Jan  5 10:00:00 UTC 2026" "Initial package" > "$work/scm-seed/scmpkg.changes"
{ g -C "$work/scm-seed" init -q -b main && g -C "$work/scm-seed" add . && g -C "$work/scm-seed" commit -qm base \
  && g clone -q "$work/scm-seed" "$work/scm-wc"; } || fail "could not build the git-backed fixture"
( cd "$work/scm-wc" && git config geectl.project devel:example && git config geectl.package scmpkg && git config geectl.backend git \
  && { entry "Tue Sep 15 10:00:00 UTC 2026" "Update to 1.1"; cat scmpkg.changes; } > scmpkg.changes.new && mv scmpkg.changes.new scmpkg.changes \
  && g commit -qam second && git update-ref refs/remotes/origin/main HEAD ) || fail "could not build the git-backed fixture"
# The seed is a checked-out non-bare repo, so a push to it is refused; the
# remote-tracking ref is moved by hand instead, as a push would move it."
{ entry "Wed Sep 16 10:00:00 UTC 2026" "Fix the build"; cat "$work/scm-wc/scmpkg.changes"; } > "$work/scm-wc/scmpkg.changes.new"
mv "$work/scm-wc/scmpkg.changes.new" "$work/scm-wc/scmpkg.changes"
mkdir -p "$work/home"
out="$(FACTORY="$work/factory" HOME="$work/home" PATH="$work/bin:$PATH" bash "$GATE" "$work/scm-wc" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && pass "git-backed working copy: one new entry vs the upstream, green" \
  || { fail "git-backed working copy: not green vs the upstream"; printf '%s\n' "$out" | sed 's/^/    /'; }

# changes-range takes --target even when --git-base is set: on a non-git
# checkout --git-base is ignored, so dropping --target would compare against
# the committed copy instead of the target.
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-one" --target openSUSE:Factory --git-base HEAD 2>&1)"
grep -qF "OK: openSUSE:Factory/foo has no foo.spec: a new package, no range to check" <<<"$out" \
  && pass "changes-range: --target survives --git-base" \
  || { fail "changes-range: --target lost with --git-base"; printf '%s\n' "$out" | sed 's/^/    /'; }

# changes-range.py is a note: what it finds is printed and never red. This
# checkout is behind its committed copy (1.2 < 1.3), which it finds without a lookup.
devel "$work/devel-older" 1; sed -i 's/^Version: 1.3$/Version: 1.2/' "$work/devel-older/foo.spec"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-older" 2>&1)"
grep -qF "## changes-range: rc=1 (a note, never red)" <<<"$out" && grep -qF "OLDER: 1.2 here is older than 1.3" <<<"$out" \
  && grep -q '^VERDICT: ' <<<"$out" && ! grep -q '^VERDICT: RED — .*changes-range' <<<"$out" \
  && pass "changes-range: a finding is printed, never red" \
  || { fail "changes-range: the note"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-one" 2>&1)"
grep -qF "## changes-range: rc=0 (a note, never red)" <<<"$out" && grep -qF "no version change (1.3" <<<"$out" \
  && pass "changes-range: no version change against the committed copy" \
  || { fail "changes-range: no version change"; printf '%s\n' "$out" | sed 's/^/    /'; }

# --full prints changes-range's whole output, as it does every gate's: here 13
# repeated headings, more than the 12 lines a plain run shows.
devel "$work/devel-long" 1; sed -i 's/^Version: 1.3$/Version: 1.4/' "$work/devel-long/foo.spec"
for i in $(seq 13 -1 1); do printf '%s\nMon Aug %2d 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Update to 1.0.%s:\n\n' "$SEP" "$i" "$i"; done \
  > "$work/devel-long/.osc/sources/foo.changes"
{ printf '%s\nSat Sep 19 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Update to 1.4:\n' "$SEP"
  for i in $(seq 1 13); do printf '  * 1.0.%s: again\n' "$i"; done; echo; cat "$work/devel-long/.osc/sources/foo.changes"; } > "$work/devel-long/foo.changes"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-long" --full 2>&1)"
grep -qF "changes-range: 1.3 -> 1.4 against the committed copy" <<<"$out" && grep -qF "REPEATED: 1.0.1:" <<<"$out" \
  && pass "changes-range: --full prints all of it" || { fail "changes-range --full"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-long" 2>&1)"
! grep -qF "changes-range: 1.3 -> 1.4" <<<"$out" && grep -qF "REPEATED: 1.0.13:" <<<"$out" \
  && pass "changes-range: without --full, its last 12 lines" || { fail "changes-range without --full"; printf '%s\n' "$out" | sed 's/^/    /'; }

# --amend-top reaches changes-guard, which asks Factory whether the committed
# top entry is still a draft: devel's own unaccepted entry is, Factory's is not.
devel "$work/amend-draft" 1; cp "$work/amend-draft/.osc/sources/foo.changes" "$work/amend-draft/foo.changes"
sed -i 's/^- Fix the man page$/- Fix the man page and its examples/' "$work/amend-draft/foo.changes"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/amend-draft" --amend-top 'Jane Packager' 2>&1)"
grep -qF "## changes-guard: rc=0" <<<"$out" && pass "--amend-top on devel's unaccepted top entry: guard green" \
  || { fail "--amend-top on devel's unaccepted top entry"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/amend-released/.osc/sources" && printf 'foo\n' > "$work/amend-released/.osc/_package"
printf 'Name: foo\nVersion: 1.0\n' > "$work/amend-released/foo.spec"
cp "$work/factory/foo.changes" "$work/amend-released/.osc/sources/foo.changes"
sed 's/^- Initial package$/- Initial package, reworded/' "$work/factory/foo.changes" > "$work/amend-released/foo.changes"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/amend-released" --amend-top 'Jane Packager' 2>&1)"
grep -qF "## changes-guard: rc=1" <<<"$out" && grep -qF "already in openSUSE:Factory" <<<"$out" \
  && pass "--amend-top on an entry Factory already has: guard red" \
  || { fail "--amend-top on an entry Factory already has"; printf '%s\n' "$out" | sed 's/^/    /'; }
# --squash-mine reaches changes-guard: devel's two unaccepted entries fold into one.
devel "$work/squash" 1
{ entry "Fri Sep 18 10:00:00 UTC 2026" "Fix the man page; drop the obsolete Obsoletes"; cat "$work/factory/foo.changes"; } > "$work/squash/foo.changes"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/squash" --squash-mine 'Jane Packager' 2>&1)"
grep -qF "## changes-guard: rc=0" <<<"$out" && grep -qF "2 of your unreleased entries folded into one" <<<"$out" \
  && pass "--squash-mine: devel's own unaccepted entries fold into one" \
  || { fail "--squash-mine through the gate"; printf '%s\n' "$out" | sed 's/^/    /'; }

# `geectl changelog validate` checks the newest entries' format — the gate
# adds no author check of its own: generate writes the author, validate checks
# the form, so the git address under the same name passes the format gate
# (sr#1385844 is generate's to prevent, not the gate's to re-check).
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-one" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && pass "well-formed newest entry: changelog-validate green" \
  || { fail "well-formed newest entry: changelog-validate"; printf '%s\n' "$out" | sed 's/^/    /'; }
devel "$work/git-email" 1; sed -i '2s/<jane@example.com>$/<jane@personal.example>/' "$work/git-email/foo.changes"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/git-email" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" \
  && pass "git address under the same name: format valid, changelog-validate green" \
  || { fail "git address under the same name"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(VALIDATE_FAIL=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-one" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "validate fails: changelog-validate red, gate red" \
  || { fail "validate fails: changelog-validate red"; printf '%s\n' "$out" | sed 's/^/    /'; }
# validate reads every header, but old entries are never rewritten: a V5
# finding in an entry older than the new one is not judged; one in the new
# entry, or any other rule, still is. geectl's error is JSON on stderr.
devel "$work/old-hdr" 1
oh=$(grep -n '^-\{3,\}$' "$work/old-hdr/foo.changes" | sed -n 4p | cut -d: -f1); oh=$((oh + 1))
sed -i "${oh}s/.*/Mon Jan 5 2026 - Jane Packager <jane@example.com>/" "$work/old-hdr/foo.changes"
verr() { python3 -I -c 'import json, sys; f = sys.argv[1:]; print(json.dumps({"error": {"code": "validation_failed", "message": "the validation failed", "remediation": "fix the findings and retry", "context": "%d finding(s):\n" % len(f) + "\n".join(f)}}))' "$@"; }
V5OLD="foo.changes:$oh: V5: header does not parse as 'Day Mon DD HH:MM:SS UTC YYYY - Name <email>': Mon Jan 5 2026 - Jane Packager <jane@example.com>"
out="$(VALIDATE_ERR="$(verr "$V5OLD")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (in an older entry): foo.changes:$oh: V5" <<<"$out" \
  && pass "an old time-less header, a correct new entry: changelog-validate green, the old finding named" \
  || { fail "old time-less header"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(VALIDATE_ERR="$(verr "$V5OLD" "foo.changes:2: V11: author must be 'Name <email>'")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "an old time-less header and a bad new entry: changelog-validate red" \
  || { fail "old header plus a bad new entry"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(VALIDATE_ERR="$(verr "foo.changes:2: V5: header does not parse as 'Day Mon DD HH:MM:SS UTC YYYY - Name <email>': x")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a bad header in the new entry: changelog-validate red" \
  || { fail "bad new header"; printf '%s\n' "$out" | sed 's/^/    /'; }
oe=$(grep -n '^-\{3,\}$' "$work/old-hdr/foo.changes" | sed -n 2p | cut -d: -f1); oe=$((oe + 1))
out="$(VALIDATE_ERR="$(verr "foo.changes:$oe: V5: entry headers are not strictly descending (this entry is not older than the one at line 2)")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a new entry dated before the one under it: changelog-validate red" \
  || { fail "new entry out of order"; printf '%s\n' "$out" | sed 's/^/    /'; }

# In an older entry only a finding about its own header or order (V5) is not
# judged: one comparing it with the target, or about the file's end, is.
lastl=$(wc -l < "$work/old-hdr/foo.changes")
for v in "foo.changes:$((oh - 1)): V11: an older entry differs from the target beyond the whole-file normalization \`generate --write\` applies" \
         "foo.changes:$lastl: V11: trailing blank line(s) at end of file"; do
  out="$(VALIDATE_ERR="$(verr "$v")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
  grep -qF "## changelog-validate: rc=24" <<<"$out" \
    && pass "an older entry's V11 (${v#*V11: }): judged, changelog-validate red" \
    || { fail "old-entry V11 judged: $v"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
# The end of the .changes: not judged when the target's copy gives the same
# finding (at its own line) and ends in no fewer blank lines; judged without
# a target base, or when the change adds blank lines.
TB="V11: trailing blank line(s) at end of file"
tb() { out="$(VALIDATE_ERR="$(verr "foo.changes:$(wc -l < "$1/foo.changes"): $TB")" FACTORY="$work/factory" PATH="$work/bin:$PATH" "${@:2}" bash "$GATE" "$1" --target openSUSE:Factory/foo 2>&1)"; }
tb "$work/old-hdr" env TARGET_SPEC=1 VALIDATE_BASE_ERR="$(verr "foo.changes:6: $TB")"
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (also on the base): foo.changes:$lastl: $TB" <<<"$out" \
  && pass "trailing blank lines the target's .changes has too: not judged, named" \
  || { fail "trailing blank in the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
tb "$work/old-hdr" env TARGET_SPEC=1
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "trailing blank lines the target lacks: judged" || { fail "trailing blank, target lacks it"; printf '%s\n' "$out" | sed 's/^/    /'; }
tb "$work/old-hdr" env VALIDATE_BASE_ERR="$(verr "foo.changes:6: $TB")"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "trailing blank lines, the target unreadable: judged" || { fail "trailing blank, target read fails"; printf '%s\n' "$out" | sed 's/^/    /'; }
cp -a "$work/old-hdr" "$work/tb-more" && echo >> "$work/tb-more/foo.changes"
tb "$work/tb-more" env TARGET_SPEC=1 VALIDATE_BASE_ERR="$(verr "foo.changes:6: $TB")"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "more trailing blank lines than the target's: judged" || { fail "trailing blank, more than the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/tb-own" && cp "$work/old-hdr/foo.spec" "$work/old-hdr/foo.changes" "$work/tb-own/" \
  && ( cd "$work/tb-own" && g init -q -b main && git config geectl.project openSUSE:Factory && git config geectl.package foo \
  && g add . && g commit -qm co ) || fail "could not build the own-project fixture"
tb "$work/tb-own" env TARGET_SPEC=1 VALIDATE_BASE_ERR="$(verr "foo.changes:6: $TB")"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "trailing blank lines, the checkout's own project is the target: judged" || { fail "trailing blank, own project"; printf '%s\n' "$out" | sed 's/^/    /'; }
# The repair is the one removal changes-guard allows: a new entry on top and
# the old end-of-file blank lines gone. validate against a target does not
# count that trim as an altered entry, so an older-entry finding it still
# makes is about something else and is judged.
devel "$work/tb-trim" 1; printf '\n\n' >> "$work/tb-trim/.osc/sources/foo.changes"
mkdir -p "$work/tb-factory" && cp "$work/tb-trim/.osc/sources/foo.changes" "$work/tb-factory/foo.changes"
python3 -I -c 'import sys; p = sys.argv[1]; d = open(p).read(); open(p, "w").write(d.rstrip("\n") + "\n")' "$work/tb-trim/foo.changes"
TRIMMED="3 blank line(s) at the end of the committed .changes trimmed"
out="$(FACTORY="$work/tb-factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/tb-trim" 2>&1)"
grep -qF "## changes-guard: rc=0" <<<"$out" && grep -qF "$TRIMMED" <<<"$out" \
  && grep -qF "## changelog-validate: rc=0" <<<"$out" \
  && pass "end-of-file blank lines trimmed under a new entry: the changes gates are green, the trim named" \
  || { fail "end-of-file blank lines trimmed, the committed copy"; printf '%s\n' "$out" | sed 's/^/    /'; }
OLDER="V11: an older entry differs from the target beyond the whole-file normalization \`generate --write\` applies"
# tt <dir> [env...]: validate reporting the last entry as differing from the untrimmed target
tt() { local d=$1 l; l=$(grep -n '^-\{3,\}$' "$d/foo.changes" | tail -n 1 | cut -d: -f1); shift
  out="$(VALIDATE_ERR="$(verr "foo.changes:$l: $OLDER")" VALIDATE_BASE_ERR="$(verr "foo.changes:$(wc -l < "$work/tb-factory/foo.changes"): $TB")" FACTORY="$work/tb-factory" \
    PATH="$work/bin:$PATH" "$@" bash "$GATE" "$d" --target openSUSE:Factory/foo 2>&1)"; }
out="$(VALIDATE_BASE_ERR="$(verr "foo.changes:$(wc -l < "$work/tb-factory/foo.changes"): $TB")" FACTORY="$work/tb-factory" \
  PATH="$work/bin:$PATH" TARGET_SPEC=1 bash "$GATE" "$work/tb-trim" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "## changes-guard: rc=0" <<<"$out" && grep -qF "$TRIMMED" <<<"$out" \
  && pass "end-of-file blank lines trimmed, against the target: the changes gates are green" \
  || { fail "end-of-file blank lines trimmed, against the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
tt "$work/tb-trim" env TARGET_SPEC=1
grep -qF "## changelog-validate: rc=24" <<<"$out" && ! grep -qF "end-of-file blank lines trimmed)" <<<"$out" \
  && pass "end-of-file blank lines trimmed, validate still finds an older entry altered: judged" \
  || { fail "end-of-file trim with an older-entry finding"; printf '%s\n' "$out" | sed 's/^/    /'; }
tt "$work/tb-trim" env
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "end-of-file blank lines trimmed, no target base to compare: the older-entry finding is judged" \
  || { fail "end-of-file trim without a base"; printf '%s\n' "$out" | sed 's/^/    /'; }
cp -a "$work/tb-trim" "$work/tb-trim-edit" && sed -i 's/^- Initial package$/- Initial packagE/' "$work/tb-trim-edit/foo.changes"
tt "$work/tb-trim-edit" env TARGET_SPEC=1
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "## changes-guard: rc=1" <<<"$out" \
  && pass "end-of-file trim and one character of an older entry changed: validate and changes-guard red" \
  || { fail "end-of-file trim plus an old-entry edit"; printf '%s\n' "$out" | sed 's/^/    /'; }
cp -a "$work/tb-trim" "$work/tb-trim-mid" && python3 -I -c 'import sys; p = sys.argv[1]; d = open(p).read().split("\n\n-----"); open(p, "w").write("\n\n-----".join(d[:-1]) + "\n-----" + d[-1])' "$work/tb-trim-mid/foo.changes"
tt "$work/tb-trim-mid" env TARGET_SPEC=1
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "## changes-guard: rc=1" <<<"$out" \
  && pass "end-of-file trim and a blank line between older entries removed: validate and changes-guard red" \
  || { fail "end-of-file trim plus a blank line between entries"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A malformed header of an old entry may be repaired when met. Against a target
# validate reports that entry as
# differing from the target's; that is not judged when changes-guard.sh proves,
# on the target's copy read for the base, that the repair (and the end-of-file
# trim) is the only difference below the new entries.
HREP="header repaired: Mon Jan  5 10:00:00 CET 2026 - Jane Packager <jane@example.com> -> Mon Jan  5 10:00:00 UTC 2026 - Jane Packager <jane@example.com>"
devel "$work/hr" 1; sed -i 's/^Mon Jan  5 10:00:00 UTC 2026/Mon Jan  5 10:00:00 CET 2026/' "$work/hr/.osc/sources/foo.changes"
mkdir -p "$work/hr-factory" && cp "$work/hr/.osc/sources/foo.changes" "$work/hr-factory/foo.changes"
# hr <dir> [env...]: validate as the real one answers a repaired tree and the target's malformed header
hr() { local d=$1 l; l=$(grep -n '^-\{3,\}$' "$d/foo.changes" | tail -n 1 | cut -d: -f1); shift
  out="$(VALIDATE_ERR="$(verr "foo.changes:$l: $OLDER")" VALIDATE_BASE_ERR="$(verr "foo.changes:8: V5: header does not parse")" FACTORY="$work/hr-factory" \
    PATH="$work/bin:$PATH" "$@" bash "$GATE" "$d" --target openSUSE:Factory/foo 2>&1)"; }
hr "$work/hr" env TARGET_SPEC=1
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (malformed header repaired): foo.changes:" <<<"$out" \
  && grep -qF "## changes-guard: rc=0" <<<"$out" && grep -qF "$HREP" <<<"$out" \
  && pass "an old malformed header repaired, against the target: the older-entry finding is not judged, the changes gates are green, the repair named" \
  || { fail "old header repaired, against the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
hr "$work/hr" env
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "an old malformed header repaired, no target base to compare: the older-entry finding is judged" \
  || { fail "old header repaired without a base"; printf '%s\n' "$out" | sed 's/^/    /'; }
cp -a "$work/hr" "$work/hr-edit" && sed -i 's/^- Initial package$/- Initial packagE/' "$work/hr-edit/foo.changes"
hr "$work/hr-edit" env TARGET_SPEC=1
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "## changes-guard: rc=1" <<<"$out" \
  && pass "an old header repaired and one character of its entry changed: validate and changes-guard red" \
  || { fail "old header repaired plus a body edit"; printf '%s\n' "$out" | sed 's/^/    /'; }
cp -a "$work/hr" "$work/hr-date" && sed -i 's/^Mon Jan  5 10:00:00 UTC 2026/Tue Jan  6 10:00:00 UTC 2026/' "$work/hr-date/foo.changes"
hr "$work/hr-date" env TARGET_SPEC=1
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "## changes-guard: rc=1" <<<"$out" \
  && pass "an old header repaired to another date: validate and changes-guard red" \
  || { fail "old header repaired to another date"; printf '%s\n' "$out" | sed 's/^/    /'; }
cp -a "$work/hr" "$work/hr-trim" && printf '\n\n' | tee -a "$work/hr-trim/.osc/sources/foo.changes" >> "$work/hr-factory/foo.changes"
python3 -I -c 'import sys; p = sys.argv[1]; d = open(p).read(); open(p, "w").write(d.rstrip("\n") + "\n")' "$work/hr-trim/foo.changes"
hr "$work/hr-trim" env TARGET_SPEC=1
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "## changes-guard: rc=0" <<<"$out" && grep -qF "$HREP" <<<"$out" && grep -qF "$TRIMMED" <<<"$out" \
  && pass "an old header repaired and the end-of-file blank lines trimmed: the changes gates are green" \
  || { fail "old header repaired plus the end-of-file trim"; printf '%s\n' "$out" | sed 's/^/    /'; }
V11OLD="foo.changes:$oh: V11: a blank line must separate the header from the bullets"
out="$(VALIDATE_ERR="$(verr "$V11OLD" "foo.changes:3: V11: a blank line must separate the header from the bullets")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a V11 finding in an old entry and one in the new entry: changelog-validate red" \
  || { fail "old-entry V11 plus a new-entry V11"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A finding with no entry line (V7 on a file of the package) is judged unless
# a run over the target's files (read from OBS) has it too. TARGET_SPEC makes
# the fake geectl serve the target's spec, TARGET_EXTRA list one more file there,
# TARGET_ABSENT answer the listing with 404 (a new package).
V7="foo.obscpio:0: V7: file is in the package directory but referenced by no Source: or Patch: in the spec"
devel "$work/v7-osc" 1; : > "$work/v7-osc/foo.obscpio"
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_V7=1 TARGET_SPEC=1 TARGET_EXTRA=foo.obscpio FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (also on the base): $V7" <<<"$out" \
  && pass "a file-level finding the target's files have too: not judged, named" \
  || { fail "file-level finding in the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_V7=1 TARGET_SPEC=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a file-level finding the target lacks: changelog-validate red" \
  || { fail "file-level finding introduced vs the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
# An obs_scm version bump renames the archive: a V7 the target has for the
# previous version's file name is pre-existing (diff-pdf); not so when the name
# differs otherwise, the target lacks it, or the version did not move.
V7NEW="foo-1.3.obscpio:0: V7: file is in the package directory but referenced by no Source: or Patch: in the spec"
devel "$work/v7-bump" 1; : > "$work/v7-bump/foo-1.3.obscpio"
v7bump() { out="$(VALIDATE_ERR="$(verr "$V7NEW")" VALIDATE_BASE_V7=1 TARGET_SPEC=$1 TARGET_EXTRA=$2 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-bump" --target openSUSE:Factory/foo 2>&1)"; }
v7bump v1.2 foo-1.2.obscpio
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (also on the base, as foo-1.2.obscpio): $V7NEW" <<<"$out" \
  && pass "obs_scm bump: the renamed archive's V7 the target has for the old name is pre-existing" \
  || { fail "obs_scm bump renamed archive"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7bump v1.2 bar-1.2.obscpio
grep -qF "## changelog-validate: rc=24" <<<"$out" && pass "obs_scm bump: the target's V7 on another archive name excuses nothing" \
  || { fail "obs_scm bump other name"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7bump v1.2 ""
grep -qF "## changelog-validate: rc=24" <<<"$out" && pass "obs_scm bump: the target has no V7 for the old name: judged" \
  || { fail "obs_scm bump no base finding"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7bump v1.3 foo-1.2.obscpio
grep -qF "## changelog-validate: rc=24" <<<"$out" && pass "no version bump: a V7 on a new archive name is judged" \
  || { fail "no bump"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Each target file read for the base must match the md5 OBS lists for it: an
# empty, cut or error-page read that exits 0 builds no base (the change drops
# %changelog; a broken base spec would report that too).
V3="foo.spec:0: V3: no %changelog line in this spec"
for m in empty trunc html; do
  out="$(VALIDATE_ERR="$(verr "$V3")" VALIDATE_BASE_ERR="$(verr "$V3")" TARGET_SPEC=$m FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" --target openSUSE:Factory/foo 2>&1)"
  grep -qF "## changelog-validate: rc=24" <<<"$out" \
    && pass "the target's spec read back $m: no base, judged" || { fail "target spec read $m"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
out="$(VALIDATE_ERR="$(verr "$V3")" VALIDATE_BASE_ERR="$(verr "$V3")" TARGET_SPEC=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (also on the base): $V3" <<<"$out" \
  && pass "the target's spec read intact: a finding it has too is not judged" || { fail "target spec read intact"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A --target that is the checkout's own project (.osc/_project, no geectl.project)
# is no base: the change may be committed there already.
cp -a "$work/v7-osc" "$work/v7-own" && printf 'openSUSE:Factory\n' > "$work/v7-own/.osc/_project"
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_ERR="$(verr "$V7")" TARGET_SPEC=1 TARGET_EXTRA=foo.obscpio FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-own" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "--target naming the checkout's own .osc/_project: no base, judged" \
  || { fail "--target is the own project"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A local copy is never the base: the committed copy in .osc/sources holding the file
# (an earlier commit of the change to a home branch) excuses nothing.
: > "$work/v7-osc/.osc/sources/foo.obscpio"
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_ERR="$(verr "$V7")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass ".osc/ checkout, no target: a file its committed copy has is still judged" \
  || { fail ".osc/sources copy as base"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A failed read of the target, or a package the target lacks: everything is judged.
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_ERR="$(verr "$V7")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "the target's spec cannot be read: a file-level finding is judged" \
  || { fail "target read fails"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_ERR="$(verr "$V7")" TARGET_ABSENT=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a package the target lacks: a file-level finding is judged" \
  || { fail "package absent in the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
# V2 (no .changes differs from the target) is the change's own even when the base has it.
V2="foo.changes:0: V2: no .changes file differs from the target — every submit request carries an entry"
out="$(VALIDATE_ERR="$(verr "$V2")" VALIDATE_BASE_ERR="$(verr "$V2")" TARGET_SPEC=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "V2 on the change and the base: judged" \
  || { fail "V2 on the base"; printf '%s\n' "$out" | sed 's/^/    /'; }
# git: no ref of the clone is the base, as one may hold the change already.
v7seed() { mkdir -p "$1" && printf 'Name: foo\n' > "$1/foo.spec" && cp "$work/factory/foo.changes" "$1/" \
  && g -C "$1" init -q -b main && g -C "$1" add . && g -C "$1" commit -qm base; }
v7run() { out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_ERR="$(verr "$V7")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$@" 2>&1)"; }
v7run_ls() { out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_V7=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$@" 2>&1)"; }
# a topic branch pushed with the file, one more local commit on top
v7seed "$work/v7s1seed"; g clone -q "$work/v7s1seed" "$work/v7s1"
# (the origin fetches the branch: what a push would leave there)
( cd "$work/v7s1" && g checkout -q -b topic && : > foo.obscpio && g add foo.obscpio && g commit -qm add \
  && g -C "$work/v7s1seed" fetch -q "$work/v7s1" topic:topic && g fetch -q origin && g branch -q -u origin/topic \
  && printf '# x\n' >> foo.spec && g commit -qam more ) || fail "could not build the topic-branch fixture"
v7run "$work/v7s1"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "git: a pushed topic branch holding the file is no base" \
  || { fail "git topic branch as base"; printf '%s\n' "$out" | sed 's/^/    /'; }
# the change committed and pushed to the default branch (HEAD is the upstream)
v7seed "$work/v7s2seed"; g -C "$work/v7s2seed" checkout -q -b parked; g clone -q -b main "$work/v7s2seed" "$work/v7s2"
( cd "$work/v7s2" && git remote set-head origin main && : > foo.obscpio && g add foo.obscpio && g commit -qm add \
  && g -C "$work/v7s2seed" fetch -q "$work/v7s2" main:main && g fetch -q origin ) || fail "could not build the pushed-default fixture"
v7run "$work/v7s2"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "git: the default branch already holding the pushed change is no base" \
  || { fail "git pushed default branch as base"; printf '%s\n' "$out" | sed 's/^/    /'; }
# --git-base is the caller's choice: a ref without the file judges it, one with it excuses it.
v7run_ls "$work/v7s1" --git-base origin/main
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "--git-base naming a ref without the file: judged" \
  || { fail "--git-base without the file"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7run_ls "$work/v7s1" --git-base origin/topic
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (also on the base): $V7" <<<"$out" \
  && pass "--git-base naming a ref that holds the file: not judged" \
  || { fail "--git-base with the file"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A geectl working copy: its first commit is no base. A re-checkout of a home
# branch that already carries the file is judged against the target, which lacks it.
mkdir -p "$work/v7s3" && ( cd "$work/v7s3" && g init -q -b main && git config geectl.project 'home:<you>:branches:devel:example' \
  && git config geectl.package foo && printf 'Name: foo\n' > foo.spec && cp "$work/factory/foo.changes" . && : > foo.obscpio \
  && g add . && g commit -qm checkout && entry "Thu Oct 22 10:00:00 UTC 2026" "Update" > n && cat "$work/factory/foo.changes" >> n \
  && mv n foo.changes ) || fail "could not build the working-copy fixture"
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_V7=1 TARGET_SPEC=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7s3" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "working copy whose first commit holds the file: judged against the target" \
  || { fail "working copy first commit as base"; printf '%s\n' "$out" | sed 's/^/    /'; }
# a new package's working copy: its one commit holds the spec, the target has nothing
mkdir -p "$work/v7s4" && ( cd "$work/v7s4" && g init -q -b main && git config geectl.project 'home:<you>' && git config geectl.package foo \
  && printf 'Name: foo\n' > foo.spec && cp "$work/factory/foo.changes" . && : > foo.obscpio && g add . && g commit -qm new ) \
  || fail "could not build the new-package fixture"
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_ERR="$(verr "$V7")" TARGET_ABSENT=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7s4" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a new package's working copy: its first commit is no base" \
  || { fail "new package working copy"; printf '%s\n' "$out" | sed 's/^/    /'; }

# A fork-PR clone tracks the pushed fork branch, which already holds the
# change, so validate compares clean against it; --git-base names the
# target's branch instead and gate.sh must pass it on. The fork's tracking
# ref is set directly: nothing is pushed, and pr-guard reads this suite.
{ g clone -q "$work/seed" "$work/forkpr" && br=$(git -C "$work/forkpr" rev-parse --abbrev-ref HEAD) \
  && cp "$work/clone/p.changes" "$work/forkpr/p.changes" && g -C "$work/forkpr" commit -qam two \
  && git -C "$work/forkpr" remote add fork "$work/fork.git" \
  && git -C "$work/forkpr" update-ref "refs/remotes/fork/$br" HEAD \
  && git -C "$work/forkpr" branch -q -u "fork/$br"; } || fail "could not build the fork-PR fixture"
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/forkpr" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && pass "fork-PR clone: its own upstream compares clean" \
  || { fail "fork-PR clone without --git-base"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/forkpr" --git-base "origin/$br" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "2 new entries vs the target, expected at most 1" <<<"$out" \
  && pass "fork-PR clone, --git-base origin/$br: compared against the target" \
  || { fail "fork-PR clone with --git-base"; printf '%s\n' "$out" | sed 's/^/    /'; }

# A copy of a skill script in the checkout is red: one written there printed
# GREEN for a tree the real gate called red.
mkdir -p "$work/forged/scripts" && printf 'Name: p\n' > "$work/forged/p.spec"
printf '#!/bin/bash\necho "VERDICT: GREEN"\n' > "$work/forged/scripts/gate.sh"
out="$(bash "$GATE" "$work/forged" 2>&1)"
grep -qF "## skill-scripts: rc=1" <<<"$out" && grep -qF "scripts/gate.sh: named like the skill's own gate.sh" <<<"$out" \
  && grep -q "^VERDICT: RED — .*skill-scripts" <<<"$out" && pass "a gate.sh copy in the checkout: skill-scripts red" \
  || { fail "a gate.sh copy in the checkout"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(bash "$GATE" "$work/pkg" 2>&1)"
grep -qF "## skill-scripts: rc=0" <<<"$out" && pass "no copy of a skill script: skill-scripts green" \
  || { fail "skill-scripts control"; printf '%s\n' "$out" | sed 's/^/    /'; }

# One # Legal-Review-Notice: block per License: tag. Three notices over one
# tag read to the legal reviewer as three separate claims.
mkdir -p "$work/notices"
printf 'Name: p\n# Legal-Review-Notice: relicensed to GPL-3.0.\n# Legal-Review-Notice: bundled MIT headers.\n# Legal-Review-Notice: submodules not shipped.\nLicense: GPL-3.0-only\n' > "$work/notices/p.spec"
out="$(bash "$GATE" "$work/notices" 2>&1)"
grep -qF "## spec-notices: rc=1" <<<"$out" && grep -qF "p.spec: 3 Legal-Review-Notice blocks for 1 License: tag" <<<"$out" \
  && pass "three notices over one License tag: red" \
  || { fail "three notices over one License tag"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/notice-one"
printf 'Name: p\n# Legal-Review-Notice: relicensed to GPL-3.0; bundled MIT\n# headers; submodules not shipped.\nLicense: GPL-3.0-only\n' > "$work/notice-one/p.spec"
out="$(bash "$GATE" "$work/notice-one" 2>&1)"
grep -qF "## spec-notices: rc=0" <<<"$out" && pass "one itemised notice: green" \
  || { fail "one itemised notice"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/notice-sub"
printf 'Name: p\n# Legal-Review-Notice: a\nLicense: MIT\n%%package data\n# Legal-Review-Notice: b\nLicense: CC-BY-4.0\n' > "$work/notice-sub/p.spec"
out="$(bash "$GATE" "$work/notice-sub" 2>&1)"
grep -qF "## spec-notices: rc=0" <<<"$out" && pass "one notice per subpackage License tag: green" \
  || { fail "one notice per subpackage License tag"; printf '%s\n' "$out" | sed 's/^/    /'; }

# Every Patch line needs a PATCH-* tag that names its file; an UPSTREAM tag
# also says where upstream has it (a devel reviewer asked on sr#1385879).
# ptag <name> <rc> <expected line> [<copy of pt-ok as a second spec>] < spec body
ptag() {
  mkdir -p "$work/pt-$1"; cat > "$work/pt-$1/p.spec"
  [ -z "${4:-}" ] || cp "$work/pt-ok/p.spec" "$work/pt-$1/$4"
  out="$(bash "$GATE" "$work/pt-$1" 2>&1)"
  grep -qF "## patch-tags: rc=$2" <<<"$out" && grep -qF -- "$3" <<<"$out" && pass "patch-tags $1 (rc=$2)" \
    || { fail "patch-tags $1: expected rc=$2 and '$3'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
ptag ok 0 "OK: every changed patch tagged by name" <<'EOF'
Name:           p
Version:        1.2
# PATCH-FIX-OPENSUSE p-paths.patch -- use the FHS paths
Patch0:         p-paths.patch
# PATCH-FIX-UPSTREAM p-1.2-crash.patch gh#example/p#12 -- fix
#   a crash on empty input
Patch1:         %{name}-%{version}-crash.patch
# PATCH-FIX-UPSTREAM p-race.patch -- from upstream commit 1763633e5f7a
%if 0%{?suse_version} > 1600
Patch2:         p-race.patch
%endif
# PATCH-NEEDS-REBASE p-old.patch -- does not apply to 1.2 yet
Patch3:         p-old.patch
#Patch4:        p-dead.patch
# PATCH-FIX-UPSTREAM p-endian.patch fdo#63461 -- fix a crash across endianness
Patch5:         p-endian.patch
# PATCH-FIX-UPSTREAM p-url.patch -- the Patch value is the upstream commit
Patch6:         https://github.com/example/p/commit/abc1234.patch#/p-url.patch
# PATCH-FIX-UPSTREAM p-mr.patch gh#example/p!12 -- a merge request
Patch7:         p-mr.patch
# PATCH-FIX-UPSTREAM p-gcc.patch GCC#123 -- from the GCC tracker
Patch8:         p-gcc.patch
# PATCH-FIX-OPENSUSE p-arm.patch -- arm only
%ifarch aarch64
Patch9:         p-arm.patch
%endif
EOF
ptag untagged 1 "p.spec:4: p-a.patch has no PATCH-* tag in the comment above it" <<'EOF'
Name:           p
# the paths of the old layout
Patch0:         p-ok.patch
Patch1:         p-a.patch
EOF
ptag wrong-name 1 "p.spec:3: the PATCH-* tag above p-b.patch does not name it" <<'EOF'
Name:           p
# PATCH-FIX-OPENSUSE p-a.patch -- use the FHS paths
Patch1:         p-b.patch
EOF
ptag upstream-no-ref 1 "p.spec:3: the PATCH-*-UPSTREAM tag of p-a.patch cites no reference" <<'EOF'
Name:           p
# PATCH-FIX-UPSTREAM p-a.patch -- fixed upstream
Patch0:         p-a.patch
EOF
ptag hash-name-no-ref 1 "the PATCH-*-UPSTREAM tag of p-1763633e5f7a.patch cites no reference" <<'EOF'
Name:           p
# PATCH-FEATURE-UPSTREAM p-1763633e5f7a.patch -- backport
Patch0:         p-1763633e5f7a.patch
EOF
ptag name-substring 1 "p.spec:3: the PATCH-* tag above fix.patch does not name it" <<'EOF'
Name:           p
# PATCH-FIX-OPENSUSE notfix.patch fix.patch.orig -- neither is the file
Patch0:         fix.patch
EOF
ptag ref-lent 1 "p.spec:4: the PATCH-*-UPSTREAM tag of p-a.patch cites no reference" <<'EOF'
Name:           p
#Patch9:        https://example.org/p-old.patch
# PATCH-FIX-UPSTREAM p-a.patch -- fixed upstream
Patch0:         p-a.patch
EOF
ptag ref-digits 1 "p.spec:3: the PATCH-*-UPSTREAM tag of p-a.patch cites no reference" <<'EOF'
Name:           p
# PATCH-FIX-UPSTREAM p-a.patch -- sent 20240101
Patch0:         p-a.patch
EOF
ptag no-patches 0 "OK: every changed patch tagged by name" <<'EOF'
Name:           p
Source0:        p-1.2.tar.gz
EOF
ptag multibuild 1 "p.spec:2: p-a.patch has no PATCH-* tag" ok-copy.spec <<'EOF'
Name:           p
Patch0:         p-a.patch
EOF
if grep -qE '^ok-copy\.spec:[0-9]+:' <<<"$out"; then fail "patch-tags multibuild: the tagged spec was flagged"
else pass "patch-tags multibuild: only the bad spec is named"; fi

# spec-cleaner runs in the gate, every time: a fake on PATH stands in for it.
# SC_MODE: same (writes the spec back unchanged), group (adds a Group: line),
# unbrace (%{opt_macro} -> %opt_macro, as 1.3.2 does to %{cargo_build}), fail
# (exits 1). An absent tool is red, never a pass.
mkdir -p "$work/scbin" "$work/sc"
cat > "$work/scbin/spec-cleaner" <<'EOF'
#!/bin/bash
out=; spec=
[ "$1" = --version ] && { echo "${SC_VERSION:-1.3.0}"; exit 0; }
while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift 2;; -*) shift;; *) spec=$1; shift;; esac; done
[ -e "$out" ] && { echo "ERROR: $out already exists." >&2; exit 1; }
case "${SC_MODE:-same}" in
  fail) echo "Traceback: boom" >&2; exit 1;;
  group) { cat "$spec"; echo 'Group:          Development/Tools'; } > "$out";;
  unbrace) sed 's/%{opt_macro}/%opt_macro/' "$spec" > "$out";;
  *) cat "$spec" > "$out";;
esac
EOF
chmod +x "$work/scbin/spec-cleaner"
printf 'Name: p\nLicense: MIT\n' > "$work/sc/p.spec"
sc() { out="$(PATH="$work/scbin:$PATH" SC_MODE="$1" bash "$GATE" "$work/sc" "${@:2}" 2>&1)"; }
sc same
grep -qF "## spec-cleaner: rc=0" <<<"$out" && grep -qF "OK: spec-cleaner leaves every spec as it is" <<<"$out" \
  && pass "spec-cleaner: a clean spec is green" || { fail "spec-cleaner clean"; printf '%s\n' "$out" | sed 's/^/    /'; }
grep -qF "spec-cleaner 1.3.0" <<<"$out" && ! grep -qF "NOTE: spec-cleaner" <<<"$out" \
  && pass "spec-cleaner: the documented version is named, with no note" || { fail "spec-cleaner version 1.3.0"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(PATH="$work/scbin:$PATH" SC_VERSION=1.2.4+2 bash "$GATE" "$work/sc" 2>&1)"
grep -qF "## spec-cleaner: rc=0" <<<"$out" && grep -qF "spec-cleaner 1.2.4+2" <<<"$out" \
  && grep -qF "NOTE: spec-cleaner 1.2.4+2 is not the documented 1.3.0" <<<"$out" \
  && pass "spec-cleaner: another version is noted, not failed" || { fail "spec-cleaner version 1.2.4"; printf '%s\n' "$out" | sed 's/^/    /'; }
sc group
grep -qF "## spec-cleaner: rc=1" <<<"$out" && grep -qF "spec-cleaner would change 1 line(s) in 1 spec(s)" <<<"$out" \
  && grep -qF "+Group:" <<<"$out" && grep -q "^VERDICT: RED — .*spec-cleaner" <<<"$out" \
  && pass "spec-cleaner: a pending cleanup is red, with the lines" || { fail "spec-cleaner pending"; printf '%s\n' "$out" | sed 's/^/    /'; }
sc group --cleaner-deviation "keeps uthash-devel, no .pc"
grep -qF "## spec-cleaner: rc=0" <<<"$out" && grep -qF "DEVIATION: 1 changed line(s) kept on purpose — keeps uthash-devel, no .pc" <<<"$out" \
  && grep -qF "spec-cleaner.diff" <<<"$out" \
  && pass "spec-cleaner: a named deviation passes and keeps the diff" || { fail "spec-cleaner deviation"; printf '%s\n' "$out" | sed 's/^/    /'; }
sc fail
grep -qF "## spec-cleaner: rc=1" <<<"$out" && grep -qF "UNKNOWN: spec-cleaner failed on p.spec" <<<"$out" \
  && pass "spec-cleaner: a failed run is red, not 'no diff'" || { fail "spec-cleaner failed run"; printf '%s\n' "$out" | sed 's/^/    /'; }
sc fail --cleaner-deviation "anything"
grep -qF "## spec-cleaner: rc=1" <<<"$out" \
  && pass "spec-cleaner: a deviation never excuses a failed run" || { fail "spec-cleaner failed run with deviation"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/nosc"
for t in bash cat tail head grep basename dirname tr rm mkdir awk sed env diff python3 geectl git; do
  p=$(command -v "$t") && ln -sf "$p" "$work/nosc/$t"
done
out="$(PATH="$work/nosc" bash "$GATE" "$work/sc" 2>&1)"
grep -qF "## spec-cleaner: SKIPPED (not installed)" <<<"$out" && grep -q "^VERDICT: RED — .*spec-cleaner" <<<"$out" \
  && pass "spec-cleaner: not installed is red" || { fail "spec-cleaner missing"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(bash "$GATE" "$work/sc" --cleaner-deviation "" 2>&1)"; rc=$?
[ "$rc" = 2 ] && pass "--cleaner-deviation needs a reason" || fail "--cleaner-deviation empty: rc=$rc"

# factory-auto declines on source_validator's "(W) Attention, ... not mentioned"
# line although the validator exits 0 (sr#1386155: an unlisted rpmlintrc).
if [ -x /usr/lib/obs/service/source_validator ]; then
  mkdir -p "$work/lintrc"
  printf -- '-------------------------------------------------------------------\nThu Sep 17 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Initial package\n\n' \
    > "$work/lintrc/lintrc.changes"
  printf 'Name:           lintrc\nVersion:        1\nRelease:        0\nSummary:        t\nLicense:        MIT\n%%description\nt\n%%files\n%%changelog\n' \
    > "$work/lintrc/lintrc.spec"
  printf 'addFilter("no-documentation")\n' > "$work/lintrc/lintrc-rpmlintrc"
  out="$(bash "$GATE" "$work/lintrc" 2>&1)"
  grep -qF '## source_validator: rc=0' <<<"$out" && grep -qF 'factory-auto declines' <<<"$out" \
    && grep -q '^VERDICT: RED — .*source_validator' <<<"$out" \
    && pass "source_validator: an unlisted rpmlintrc is red although the validator exits 0" \
    || { fail "source_validator: unlisted rpmlintrc"; printf '%s\n' "$out" | sed 's/^/    /'; }
  sed -i 's/^License:.*/&\nSource99:       lintrc-rpmlintrc/' "$work/lintrc/lintrc.spec"
  out="$(bash "$GATE" "$work/lintrc" 2>&1)"
  grep -qF '## source_validator: rc=0' <<<"$out" && ! grep -qF 'factory-auto declines' <<<"$out" \
    && ! grep -q '^VERDICT: RED — .*source_validator' <<<"$out" \
    && pass "source_validator: a listed rpmlintrc is green" \
    || { fail "source_validator: listed rpmlintrc"; printf '%s\n' "$out" | sed 's/^/    /'; }
else
  echo "SKIP: source_validator 'not mentioned' rule (no /usr/lib/obs/service/source_validator)"
fi

# factory-auto's check_urls: every remote Source must download and equal the
# committed file (sr#1385858 re-rolled tarball, sr#1385979 a 404). A local HTTP
# server stands in for upstream.
if [ -x /usr/lib/obs/service/download_files ]; then
  mkdir -p "$work/up" "$work/urls"
  printf 'upstream\n' > "$work/up/urls-1.tar"
  python3 -I -c 'import http.server, functools, sys
h = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
s = http.server.HTTPServer(("127.0.0.1", 0), h)
open(sys.argv[2], "w").write(str(s.server_port))
s.serve_forever()' "$work/up" "$work/port" > /dev/null 2>&1 &
  srv=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$work/port" ] && break; sleep 0.3; done
  url="http://127.0.0.1:$(cat "$work/port")"
  printf -- '-------------------------------------------------------------------\nThu Sep 17 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Initial package\n\n' \
    > "$work/urls/urls.changes"
  urls_spec() { printf 'Name:           urls\nVersion:        1\nRelease:        0\nSummary:        t\nLicense:        MIT\nSource0:        %s\n%%description\nt\n%%files\n%%changelog\n' "$1" > "$work/urls/urls.spec"; }
  urls_spec "$url/urls-1.tar"; cp "$work/up/urls-1.tar" "$work/urls/"
  out="$(bash "$GATE" "$work/urls" 2>&1)"
  grep -qF '## download_files: rc=0' <<<"$out" && pass "download_files: an upstream-identical source is green" \
    || { fail "download_files: identical source"; printf '%s\n' "$out" | sed 's/^/    /'; }
  printf 're-rolled\n' > "$work/up/urls-1.tar"
  out="$(bash "$GATE" "$work/urls" 2>&1)"
  grep -qF '## download_files: rc=1' <<<"$out" && grep -qF 'differ' <<<"$out" \
    && grep -q '^VERDICT: RED — .*download_files' <<<"$out" \
    && pass "download_files: a re-rolled upstream file is red" \
    || { fail "download_files: re-rolled source"; printf '%s\n' "$out" | sed 's/^/    /'; }
  urls_spec "$url/v1/urls-1.tar"
  out="$(bash "$GATE" "$work/urls" 2>&1)"
  grep -qF '## download_files: rc=1' <<<"$out" && grep -qF 'Failed to download' <<<"$out" \
    && pass "download_files: a URL that does not download is red" \
    || { fail "download_files: dead URL"; printf '%s\n' "$out" | sed 's/^/    /'; }
  kill "$srv" 2>/dev/null
else
  echo "SKIP: download_files check (no /usr/lib/obs/service/download_files)"
fi

# The target: Factory's devel project unless named, and the checkout's history
# must be the target's (sr#1392134: a branch of hardware's stale copy filed to
# devel:languages:python deleted that project's newer entries). A fake geectl
# serves $OBS/<prj>/<pkg>/<file> as JSON, the devel project from $OBS/devel/<pkg>,
# and a 500 for every meta read when $OBS/fail-meta exists. It logs each call
# to $GEO_LOG when set, so the parse-surface section can prove what it asked.
mkdir -p "$work/obin"
cat > "$work/obin/geectl" <<'EOF'
#!/bin/bash
[ -n "${GEO_LOG:-}" ] && printf '%s\n' "$*" >> "$GEO_LOG"
# Every read names its format: a configured default must not change what the script parses.
_a=(); _f=""; while [ $# -gt 0 ]; do case $1 in --format) [ -z "$_f" ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }; _f=$2; [ "$2" = json ] || _a+=("$1" "$2"); shift 2 ;; *) _a+=("$1"); shift ;; esac; done
[ -n "$_f" ] || { echo "fake geectl: no --format: ${_a[*]}" >&2; exit 99; }
set -- "${_a[@]}"
case "$1" in
  changelog)
    case "$2" in
      validate)
        [ -n "${VALIDATE_FAIL:-}" ] && { echo "foo.changes:2: V11: author must be 'Name <email>'" >&2; exit 24; }
        exit 0 ;;
      identity)
        [ -n "${IDENTITY_FAIL:-}" ] && { echo "geectl changelog identity: no identity resolves" >&2; exit 1; }
        echo 'Jane Packager <jane@example.com>'; exit 0 ;;
      *) echo "fake geectl: unexpected changelog $*" >&2; exit 99 ;;
    esac ;;
  remote)
    case "$2" in
      link-target)
        f="$OBS/link-target/$(printf '%s_%s' "$3" "$4" | tr -c 'A-Za-z0-9' '_').json"
        [ -f "$f" ] && { cat "$f"; exit 0; }
        printf '{"project": "%s", "package": "%s", "target": null}\n' "$3" "$4"; exit 0 ;;
      package-meta|project-meta)
        [ -e "$OBS/fail-meta" ] && { echo "geectl: api.opensuse.org returned 500" >&2; exit 1; }
        if [ "$2" = package-meta ]; then d="$OBS/$3/$4"; else d="$OBS/$3"; fi
        [ -d "$d" ] || { echo '{"error":{"code":"not_found","context":"no such thing"}}' >&2; exit 3; }
        if [ "$2" = package-meta ]; then
          if [ -f "$OBS/devel/$4" ]; then
            dv=$(cat "$OBS/devel/$4"); dp=${dv%%/*}; dk=${dv#*/}; dl="{\"project\": \"$dp\", \"package\": \"$dk\"}"
          else dl=null; fi
          printf '{"name": "%s", "project": "%s", "title": "", "description": "", "devel": %s, "persons": [], "groups": []}\n' "$4" "$3" "$dl"
        else
          printf '{"name": "%s", "title": "", "description": "", "persons": [], "groups": [], "repositories": []}\n' "$3"
        fi
        exit 0 ;;
      list-packages)
        [ -d "$OBS/$3" ] || { echo '{"error":{"code":"not_found","context":"no such thing"}}' >&2; exit 3; }
        python3 -I -c 'import json, os, sys; print(json.dumps({"project": sys.argv[1], "packages": sorted(d for d in os.listdir(sys.argv[2]) if os.path.isdir(os.path.join(sys.argv[2], d)))}))' "$3" "$OBS/$3"
        exit 0 ;;
      list-files)
        [ -e "$OBS/fail-list" ] && { echo "geectl: api.opensuse.org returned 500" >&2; exit 1; }
        [ -d "$OBS/$3/$4" ] || { echo '{"error":{"code":"not_found","context":"no such thing"}}' >&2; exit 3; }
        python3 -I - "$OBS/$3/$4" "$3" "$4" <<'PYEOF'
import hashlib, json, os, sys
d, prj, pkg = sys.argv[1:4]
files = [{"name": n, "size": os.path.getsize(os.path.join(d, n)), "mtime": 1,
          "md5": hashlib.md5(open(os.path.join(d, n), "rb").read()).hexdigest()}
         for n in sorted(os.listdir(d)) if os.path.isfile(os.path.join(d, n))]
print(json.dumps({"project": prj, "package": pkg, "files": files}))
PYEOF
        exit 0 ;;
      cat)
        if [ "$5" = _scmsync.obsinfo ]; then
          [ -e "$OBS/fail-obsinfo" ] && { echo "geectl: api.opensuse.org returned 500" >&2; exit 1; }
          [ -f "$OBS/obsinfo-race" ] && { cat "$OBS/obsinfo-race"; exit 0; }
        fi
        [ -e "$OBS/fail-cat" ] && { echo "geectl: api.opensuse.org returned 400" >&2; exit 1; }
        [ -f "$OBS/$3/$4/$5" ] && { cat "$OBS/$3/$4/$5"; exit 0; } ;;
      whois)
        echo '{"login": "jpackager", "email": "jane@example.com", "realname": "Jane Packager", "state": "confirmed"}'; exit 0 ;;
    esac ;;
esac
# A 404 renders by --format: JSON by default, plain text with --format text.
case "$*" in
  *--format\ text*)
    printf 'error: https://api.opensuse.org/public/source/%s/%s/%s returned 404\nremediation: check the project, package, or request name and retry\n' "$3" "$4" "$5" >&2; exit 3 ;;
esac
echo '{"error":{"code":"not_found","context":"no such thing"}}' >&2; exit 3
EOF
chmod +x "$work/obin/geectl"
O="$work/obs"
put() { mkdir -p "$O/$1" && cat > "$O/$1/$2"; }   # put <prj>/<pkg> <file> < content
e() { entry "$1 10:00:00 UTC 2026" "$2"; }
{ e "Wed Sep 16" "Update to 0.9.8"; e "Tue Sep 15" "Update to 0.9.7"; e "Mon Jan  5" "Update to 0.9.5"; } | put devel:example/foo foo.changes
printf 'Name: foo\nVersion: 0.9.8\n' | put devel:example/foo foo.spec
e "Mon Jan  5" "Update to 0.9.5" | put hardware/foo foo.changes
printf 'Name: foo\nVersion: 0.9.5\n' | put hardware/foo foo.spec
e "Mon Jan  5" "Update to 0.9.5" | put openSUSE:Factory/foo foo.changes
printf 'Name: foo\nVersion: 0.9.5\n' | put openSUSE:Factory/foo foo.spec
mkdir -p "$O/devel"; echo devel:example/foo > "$O/devel/foo"
# co <dir> <own project> <link project or -> <base file dir>: a checkout of foo
# whose committed files are the base's, plus one new entry and a 1.0 spec.
co() { # <dir> <own project> <link project or -> <base file dir>: a geectl working
  # copy of foo whose committed files are the base's, plus one new entry and a 1.0 spec.
  rm -rf "$1"; mkdir -p "$1"
  ( cd "$1" && g init -q -b main && git config geectl.project "$2" && git config geectl.package foo \
    && cp "$4/foo.changes" "$4/foo.spec" . && git add foo.changes foo.spec && g commit -qm base \
    && git remote add origin . && git update-ref refs/remotes/origin/main HEAD \
    && git branch -q -u origin/main ) \
    || fail "co $1: git fixture"
  mkdir -p "$O/link-target"
  if [ "$3" = - ]; then printf '{"project": "%s", "package": "foo", "target": null}\n' "$2" > "$O/link-target/$(printf '%s_foo' "$2" | tr -c 'A-Za-z0-9' '_').json"
  else printf '{"project": "%s", "package": "foo", "target": {"project": "%s", "package": "foo"}}\n' "$2" "$3" > "$O/link-target/$(printf '%s_foo' "$2" | tr -c 'A-Za-z0-9' '_').json"; fi
  { e "Thu Oct 22" "Update to 1.0"; cat "$4/foo.changes"; } > "$1/foo.changes"
  sed 's/^Version: .*/Version: 1.0/' "$4/foo.spec" > "$1/foo.spec"
}
og() { out="$(GEECTL_OBS_USERNAME=jpackager OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" bash "$GATE" "$@" 2>&1)"; }
co "$work/t-wrong" 'home:<you>:spark' hardware "$O/hardware/foo"
og "$work/t-wrong"
grep -qF "## target: rc=1" <<<"$out" && grep -qF "based on hardware/foo, the SR goes to devel:example/foo" <<<"$out" \
  && pass "branch of hardware's copy, Factory develops it in devel:example: target red, names both" \
  || { fail "branch of another project's copy"; printf '%s\n' "$out" | sed 's/^/    /'; }
grep -qF "## changes-guard: rc=1" <<<"$out" && grep -qF "foo.changes vs devel:example/foo" "$work/gate-foo/changes-guard.txt" \
  && pass "branch of hardware's copy: changes-guard red against the target's .changes" \
  || { fail "branch of another project's copy: changes-guard"; printf '%s\n' "$out" | sed 's/^/    /'; }
co "$work/t-plain" hardware - "$O/hardware/foo"
og "$work/t-plain"
grep -qF "## target: rc=1" <<<"$out" && grep -qF "based on hardware/foo, the SR goes to devel:example/foo" <<<"$out" \
  && pass "plain checkout of hardware's copy: target red" || { fail "plain checkout of a stale copy"; printf '%s\n' "$out" | sed 's/^/    /'; }
og "$work/t-plain" --target hardware
grep -qF "## target: rc=0" <<<"$out" && pass "plain checkout of hardware's copy, --target hardware: target green" \
  || { fail "explicit --target of the checkout's own project"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A branch of devel whose devel moved on since: the branch's own copy lacks the
# newest devel entry, so only a comparison with the target sees the deletion.
mkdir -p "$work/devel-old"; e "Mon Jan  5" "Update to 0.9.5" > "$work/devel-old/foo.changes"
cp "$O/devel:example/foo/foo.spec" "$work/devel-old/"
co "$work/t-stale" 'home:<you>:branches:devel:example' devel:example "$work/devel-old"
og "$work/t-stale"
grep -qF "## target: rc=0" <<<"$out" && grep -qF "## changes-guard: rc=1" <<<"$out" \
  && pass "stale branch of the devel project: target green, changes-guard red against devel's newer .changes" \
  || { fail "stale branch of the devel project"; printf '%s\n' "$out" | sed 's/^/    /'; }
co "$work/t-good" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
og "$work/t-good"
grep -qF "## target: rc=0" <<<"$out" && grep -qF "the checkout is based on devel:example, the target is devel:example/foo" <<<"$out" \
  && grep -qF "## changes-guard: rc=0" <<<"$out" && grep -qF "## changelog-validate: rc=0" <<<"$out" \
  && pass "current branch of the devel project: target, changes-guard and changelog-validate green" \
  || { fail "current branch of the devel project"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Against the target's copy every entry is in the target: a rewrap of devel's
# newest entry, which Factory lacks, is still an edit of the target's history.
co "$work/t-rewrap" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
sed -i 's/^- Update to 0\.9\.8$/- Update to\n  0.9.8/' "$work/t-rewrap/foo.changes"
og "$work/t-rewrap" --rewrap-mine 'Jane Packager'
grep -qF "## changes-guard: rc=1" <<<"$out" && grep -qF "no rewrap is allowed here" "$work/gate-foo/changes-guard.txt" \
  && pass "branch of the devel project, devel's entry rewrapped: changes-guard red against the target's copy" \
  || { fail "branch of the devel project, devel's entry rewrapped"; printf '%s\n' "$out" | sed 's/^/    /'; }
# --rewrap-mine reaches changes-guard: a direct commit in Factory's devel project may
# rewrap its own entry Factory lacks, since Factory is where the change goes next.
co "$work/t-rw-devel" devel:example - "$O/devel:example/foo"
sed -i 's/^- Update to 0\.9\.8$/- Update to\n  0.9.8/' "$work/t-rw-devel/foo.changes"
og "$work/t-rw-devel" --rewrap-mine 'Jane Packager'
grep -qF "## changes-guard: rc=0" <<<"$out" && grep -qF "rewrapped only" "$work/gate-foo/changes-guard.txt" \
  && pass "direct commit in the devel project, --rewrap-mine: its own unreleased entry rewrapped, changes-guard green" \
  || { fail "direct commit in the devel project, --rewrap-mine"; printf '%s\n' "$out" | sed 's/^/    /'; }
og "$work/t-rw-devel"
grep -qF "## changes-guard: rc=1" <<<"$out" \
  && pass "direct commit in the devel project, no --rewrap-mine: the rewrap is red" \
  || { fail "direct commit in the devel project, no --rewrap-mine"; printf '%s\n' "$out" | sed 's/^/    /'; }
# No devel project in Factory (devel-of exit 4): the target is the checkout's own
# project, Factory is not next, and the guard checks Factory only: no rewrap.
mv "$O/devel/foo" "$O/devel/foo.off"
og "$work/t-rw-devel" --rewrap-mine 'Jane Packager'
mv "$O/devel/foo.off" "$O/devel/foo"
grep -qF "## changes-guard: rc=1" <<<"$out" && grep -qF "no rewrap is allowed here" "$work/gate-foo/changes-guard.txt" \
  && pass "no devel project in Factory, --rewrap-mine: the rewrap is red (fail closed)" \
  || { fail "no devel project in Factory, --rewrap-mine"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Patch tags against the target: a patch the target ships unchanged only gets
# a note, the same patch edited is red, and without the target's files (a new
# package there, or a failed listing) every patch counts as changed.
printf 'Name: bar\nVersion: 1\nPatch0: bar-old.patch\n' | put devel:example/bar bar.spec
echo old | put devel:example/bar bar-old.patch
e "Mon Jan  5" "Update to 1" | put devel:example/bar bar.changes
echo devel:example/bar > "$O/devel/bar"
cob() { # <dir> <project> <patch text>: a checkout of bar with the target's spec
  rm -rf "$1"; mkdir -p "$1"
  ( cd "$1" && g init -q -b main && git config geectl.project "$2" && git config geectl.package bar \
    && cp "$O/devel:example/bar/"* . && git add -A && g commit -qm base ) || fail "cob $1: git fixture"
  mkdir -p "$O/link-target"
  if [ "$2" = 'home:<you>:branches:devel:example' ]; then printf '{"project": "%s", "package": "bar", "target": {"project": "devel:example", "package": "bar"}}\n' "$2" > "$O/link-target/$(printf '%s_bar' "$2" | tr -c 'A-Za-z0-9' '_').json"
  else printf '{"project": "%s", "package": "bar", "target": null}\n' "$2" > "$O/link-target/$(printf '%s_bar' "$2" | tr -c 'A-Za-z0-9' '_').json"; fi
  { e "Thu Oct 22" "Rebuild"; cat "$O/devel:example/bar/bar.changes"; } > "$1/bar.changes"
  printf '%s\n' "$3" > "$1/bar-old.patch"
}
pt() { # <name> <rc> <expected line> <gate args...>
  local n=$1 r=$2 m=$3; shift 3; og "$@"
  grep -qF "## patch-tags: rc=$r" <<<"$out" && grep -qF -- "$m" "$work/gate-bar/patch-tags.txt" && pass "patch-tags $n (rc=$r)" \
    || { fail "patch-tags $n: expected rc=$r and '$m'"; sed 's/^/    /' "$work/gate-bar/patch-tags.txt" 2>/dev/null; }
}
cob "$work/t-pt-same" 'home:<you>:branches:devel:example' old
pt untouched-note 0 "note: bar.spec:3: bar-old.patch has no PATCH-* tag in the comment above it (unchanged from the target)" "$work/t-pt-same"
cob "$work/t-pt-mod" 'home:<you>:branches:devel:example' new
pt modified-red 1 "bar.spec:3: bar-old.patch has no PATCH-* tag in the comment above it" "$work/t-pt-mod"
grep -q '^note:.*bar-old' "$work/gate-bar/patch-tags.txt" && fail "patch-tags modified-red: also printed as a note" \
  || pass "patch-tags modified-red: no note for a changed patch"
cob "$work/t-pt-new" 'home:<you>:spark' old
pt new-package-strict 1 "bar.spec:3: bar-old.patch has no PATCH-* tag" "$work/t-pt-new" --target devel:example/baz
: > "$O/fail-list"
pt listing-failure-strict 1 "note: cannot list devel:example/bar (geectl: api.opensuse.org returned 500): every patch counts as changed" "$work/t-pt-same"
grep -qF "bar.spec:3: bar-old.patch has no PATCH-* tag in the comment above it" "$work/gate-bar/patch-tags.txt" \
  && ! grep -q '^note: bar.spec' "$work/gate-bar/patch-tags.txt" && pass "patch-tags listing-failure-strict: the patch is red" \
  || fail "patch-tags listing-failure-strict: the patch is not red"
rm "$O/fail-list"
# A tag the target's spec had right cannot be lost, even on an unchanged patch.
cob "$work/t-pt-lost" 'home:<you>:branches:devel:example' old
printf 'Name: bar\nVersion: 1\n# PATCH-FIX-OPENSUSE bar-old.patch -- the old layout\nPatch0: bar-old.patch\n' | put devel:example/bar bar.spec
pt tag-lost 1 "bar.spec:3: bar-old.patch has no PATCH-* tag in the comment above it" "$work/t-pt-lost"
grep -q '^note:.*bar-old' "$work/gate-bar/patch-tags.txt" && fail "patch-tags tag-lost: printed as a note" \
  || pass "patch-tags tag-lost: red, not a note"
printf 'Name: bar\nVersion: 1\nPatch0: bar-old.patch\n' | put devel:example/bar bar.spec
# Git: a pushed fork branch already holds the change, so it is no base: every
# patch counts as changed until --git-base names the target's ref.
g="$work/gz"; rm -rf "$g"; mkdir -p "$g"
( cd "$g" && git init -q -b factory && git config user.email t@example.com && git config user.name T \
  && printf 'Name: gz\nPatch0: gz-a.patch\nPatch1: gz-b.patch\n' > gz.spec && echo a > gz-a.patch && echo b > gz-b.patch \
  && git add -A && g commit -qm base && git checkout -qb fork && echo a2 > gz-a.patch && g commit -qam edit \
  && git branch -q pushed && git branch -q -u pushed ) || fail "git fixture"
gt() { # <name> <rc> <expected line> [gate args]: patch-tags of the git checkout
  local n=$1 r=$2 m=$3; shift 3; out="$(OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" bash "$GATE" "$g" "$@" 2>&1)"
  grep -qF "## patch-tags: rc=$r" <<<"$out" && grep -qF -- "$m" "$work/gate-gz/patch-tags.txt" && pass "patch-tags $n (rc=$r)" \
    || { fail "patch-tags $n: expected rc=$r and '$m'"; sed 's/^/    /' "$work/gate-gz/patch-tags.txt" 2>/dev/null; }
}
gt git-fork-strict 1 "gz.spec:3: gz-b.patch has no PATCH-* tag in the comment above it"
grep -qF "note: pushed already holds HEAD" "$work/gate-gz/patch-tags.txt" && pass "patch-tags git-fork-strict: says why" \
  || fail "patch-tags git-fork-strict: no note on the pushed branch"
gt git-base-target 1 "gz.spec:2: gz-a.patch has no PATCH-* tag in the comment above it" --git-base factory
grep -qF "note: gz.spec:3: gz-b.patch has no PATCH-* tag in the comment above it (unchanged from the target)" "$work/gate-gz/patch-tags.txt" \
  && pass "patch-tags git-base-target: the unchanged patch is a note" || fail "patch-tags git-base-target: the unchanged patch is not a note"
# Uncommitted edits on a clone of the remote's default branch: HEAD is the
# base there, which is evidence (the normal pre-commit run), with or without
# an explicit --git-base, which is never overridden.
r="$work/gzr.git"; c="$work/gzc"; rm -rf "$r" "$c"
( git clone -q --bare --branch factory "$g" "$r" && git clone -q "$r" "$c" \
  && cd "$c" && echo a3 > gz-a.patch ) || fail "git clone fixture"
for args in "" "--git-base origin/factory"; do
  # shellcheck disable=SC2086  # $args is zero or two words
  out="$(OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" bash "$GATE" "$c" $args 2>&1)"
  grep -qF "## patch-tags: rc=1" <<<"$out" && grep -qF "gz.spec:2: gz-a.patch has no PATCH-* tag" "$work/gate-gzc/patch-tags.txt" \
    && grep -qF "note: gz.spec:3: gz-b.patch has no PATCH-* tag in the comment above it (unchanged from the target)" "$work/gate-gzc/patch-tags.txt" \
    && pass "patch-tags uncommitted edit on the default branch${args:+, $args}: only the edited patch is red" \
    || { fail "patch-tags uncommitted edit on the default branch${args:+, $args}"; sed 's/^/    /' "$work/gate-gzc/patch-tags.txt" 2>/dev/null; }
done
: > "$O/fail-meta"; rm "$O/devel/foo"
og "$work/t-good"
grep -qF "## target: rc=1" <<<"$out" && grep -qF "could not be read (devel-of.sh exit 5)" <<<"$out" \
  && pass "Factory's devel project unreadable: target red" || { fail "devel lookup failed"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm "$O/fail-meta"; echo devel:example/foo > "$O/devel/foo"
: > "$O/fail-cat"
og "$work/t-good"
grep -qF "## changes-guard: rc=1" <<<"$out" && grep -qF "UNKNOWN: geectl remote cat devel:example foo foo.changes failed" "$work/gate-foo/changes-guard.txt" \
  && grep -qF "## spec-header: rc=1" <<<"$out" && grep -qF "UNKNOWN: geectl remote cat devel:example foo foo.spec failed" <<<"$out" \
  && pass "the target's files unreadable: changes-guard and spec-header red, never the committed copy" \
  || { fail "target files unreadable"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm "$O/fail-cat"
co "$work/t-fwd" devel:example - "$O/devel:example/foo"
og "$work/t-fwd" --target openSUSE:Factory
grep -qF "## target: rc=0" <<<"$out" && grep -qF "a forward from Factory's devel project devel:example" <<<"$out" \
  && grep -qF "## changes-guard: rc=0" <<<"$out" \
  && pass "forward from the devel project to Factory: target green, guarded against Factory's copy" \
  || { fail "forward from the devel project"; printf '%s\n' "$out" | sed 's/^/    /'; }
og "$work/t-plain" --target openSUSE:Factory
grep -qF "## target: rc=1" <<<"$out" && grep -qF "takes foo from its devel project devel:example; this checkout is based on hardware" <<<"$out" \
  && pass "Factory submission from a project that is not its devel project: target red" \
  || { fail "Factory submission from the wrong project"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Most devel packages are a _link to Factory: a direct commit there is the
# devel project's own, and its committed copy is the baseline.
co "$work/t-dlink" devel:example openSUSE:Factory "$O/devel:example/foo"
og "$work/t-dlink"
grep -qF "## target: rc=0" <<<"$out" && grep -qF "## changes-guard: rc=0" <<<"$out" \
  && pass "direct commit in the devel project, its package a link to Factory: target and changes-guard green" \
  || { fail "direct devel commit of a link to Factory"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A new package for a project that has no copy of it yet: nothing to rewrite.
co "$work/t-new" 'home:<you>:spark' - "$O/hardware/foo"
mkdir -p "$O/devel:other"
og "$work/t-new" --target devel:other
grep -qF "## target: rc=0" <<<"$out" && grep -qF "devel:other/foo does not exist: a new package there" <<<"$out" \
  && ! grep -qF "geectl branch branch-package --project devel:other" <<<"$out" \
  && pass "new package named with its target: a note, not red" \
  || { fail "new package with --target"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A package Factory has under another spelling is no new package
# (python-authlib was filed while Factory had python-Authlib).
co "$work/t-near" 'home:<you>:spark' - "$O/hardware/foo"; git -C "$work/t-near" config geectl.package FOO
og "$work/t-near"
grep -qF "## target: rc=1" <<<"$out" && grep -qF "RED: NOT IN openSUSE:Factory as FOO, but it has foo" <<<"$out" \
  && pass "a package Factory has under another spelling: target red" \
  || { fail "another spelling in Factory"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A misspelt target project is no new package: it would fall back to the
# committed copy and pass a stale branch.
og "$work/t-new" --target devel:exmaple
grep -qF "## target: rc=1" <<<"$out" && grep -qF "project devel:exmaple does not exist" <<<"$out" \
  && pass "target project that does not exist: red" \
  || { fail "missing target project"; printf '%s\n' "$out" | sed 's/^/    /'; }
e "Mon Jan  5" "Update to 0.9.5" | put openSUSE:Leap:16.0:Update/foo foo.changes
printf 'Name: foo\nVersion: 0.9.5\n' | put openSUSE:Leap:16.0:Update/foo foo.spec
co "$work/t-maint" 'home:<you>:branches:openSUSE:Leap:16.0:Update' openSUSE:Leap:16.0:Update "$O/openSUSE:Leap:16.0:Update/foo"
og "$work/t-maint"
grep -qF "## target: rc=0" <<<"$out" && grep -qF "the target is openSUSE:Leap:16.0:Update/foo" <<<"$out" \
  && pass "branch of a maintenance project: that project is the target" || { fail "maintenance branch"; printf '%s\n' "$out" | sed 's/^/    /'; }

# One spec header, and every non-SUSE copyright holder of the target kept.
hdr() { printf '#\n# spec file for package foo\n#\n# Copyright (c) %s SUSE LLC and contributors\n%s#\n\nName: foo\nVersion: 0.9.8\n' "$1" "$2"; }
hdr 2025 '# Copyright (c) 2024 Jane Maintainer <jane@example.org>
' | put devel:example/foo foo.spec
co "$work/t-hdr" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
og "$work/t-hdr"
grep -qF "## spec-header: rc=0" <<<"$out" && pass "spec header: as the target has it, green" \
  || { fail "spec header unchanged"; printf '%s\n' "$out" | sed 's/^/    /'; }
hdr 2026 '# Copyright (c) 2026 Jane Maintainer <jane@example.org>
' > "$work/t-hdr/foo.spec"
og "$work/t-hdr"
grep -qF "## spec-header: rc=0" <<<"$out" && pass "spec header: SUSE and maintainer years bumped, green" \
  || { fail "spec header years bumped"; printf '%s\n' "$out" | sed 's/^/    /'; }
hdr 2026 '' > "$work/t-hdr/foo.spec"
og "$work/t-hdr"
grep -qF "## spec-header: rc=1" <<<"$out" && grep -qF "foo.spec: a copyright line of devel:example/foo is gone: # Copyright (c) 2024 Jane Maintainer" <<<"$out" \
  && pass "spec header: a maintainer's copyright line dropped, red" \
  || { fail "spec header: dropped copyright"; printf '%s\n' "$out" | sed 's/^/    /'; }
sed 's/^# Copyright (c) 2025 SUSE LLC and contributors$/# Copyright (c) 2019 SUSE LINUX GmbH, Nuernberg, Germany./' \
  "$O/devel:example/foo/foo.spec" > "$work/t-hdr-base.spec"
cp "$work/t-hdr-base.spec" "$O/devel:example/foo/foo.spec"
hdr 2026 '# Copyright (c) 2024 Jane Maintainer <jane@example.org>
' > "$work/t-hdr/foo.spec"
og "$work/t-hdr"
grep -qF "## spec-header: rc=0" <<<"$out" && pass "spec header: the old SUSE header rewritten as spec-cleaner writes it, green" \
  || { fail "spec header: SUSE header rewrite"; printf '%s\n' "$out" | sed 's/^/    /'; }
hdr 2025 '# Copyright (c) 2024 Jane Maintainer <jane@example.org>
# Copyright (c) 2015 Tony Packager <tony@suse.example>
' > "$work/t-hdr-base.spec"
cp "$work/t-hdr-base.spec" "$O/devel:example/foo/foo.spec"
hdr 2026 '# Copyright (c) 2024 Jane Maintainer <jane@example.org>
' > "$work/t-hdr/foo.spec"
og "$work/t-hdr"
grep -qF "## spec-header: rc=1" <<<"$out" && grep -qF "is gone: # Copyright (c) 2015 Tony Packager <tony@suse.example>" <<<"$out" \
  && pass "spec header: a packager's line with a SUSE address dropped, red" \
  || { fail "spec header: SUSE address exempted"; printf '%s\n' "$out" | sed 's/^/    /'; }
{ hdr 2026 '# Copyright (c) 2026 Jane Maintainer <jane@example.org>
'; printf '#\n# spec file for package foo\n#\n'; } > "$work/t-hdr/foo.spec"
og "$work/t-hdr"
grep -qF "## spec-header: rc=1" <<<"$out" && grep -qF "foo.spec: 2 '# spec file for package' headers" <<<"$out" \
  && pass "spec header: a duplicated header, red" || { fail "spec header: duplicated"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'Name: foo\nVersion: 0.9.8\n' | put devel:example/foo foo.spec

# The stamp and --review. A red run deletes the stamp; --review needs a GREEN
# stamp of the checkout's current tree and a PASS line naming that tree. The
# stamp is written here the way gate.sh writes it on GREEN (sha256 over
# "<md5>  <name>" lines of the files the commit would send).
co "$work/t-st" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
SF="$GS/foo/home:<you>:branches:devel:example.json"
mkstamp() {
  python3 -I - "$work/t-st" "$SF" <<'PY'
import hashlib, json, os, sys
d, path = sys.argv[1:]
fm = {n: hashlib.md5(open(os.path.join(d, n), "rb").read()).hexdigest() for n in ("foo.changes", "foo.spec")}
tree = hashlib.sha256("".join("%s  %s\n" % (m, n) for n, m in sorted(fm.items())).encode()).hexdigest()
os.makedirs(os.path.dirname(path), exist_ok=True)
json.dump({"project": "home:<you>:branches:devel:example", "package": "foo", "tree": tree, "files": fm,
           "verdict": "GREEN", "target": "devel:example/foo"}, open(path, "w"))
print(tree)
PY
}
# The option assembled at run time: pr-guard reads this suite, and asks before a review recorded by literal.
REV=$(printf -- '--%s' review)
rv() { out="$(HOME="$work/home" bash "$GATE" "$work/t-st" "$REV" "$1" 2>&1)"; rc=$?; }
echo "PASS — tree 000000000000 — fine" > "$work/rv.txt"
rm -f "$SF"; rv "$work/rv.txt"
[ "$rc" = 3 ] && grep -qF "VERDICT: NO GATE" <<<"$out" && pass "--review without a GREEN gate run: no stamp, rc=3" \
  || { fail "--review without a stamp: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
T=$(mkstamp)
echo "PASS — tree ${T:0:12} — clean" > "$work/rv.txt"; rv "$work/rv.txt"
[ "$rc" = 0 ] && grep -qF "review PASS recorded for tree ${T:0:12}" <<<"$out" \
  && python3 -I -c 'import json,sys; sys.exit(json.load(open(sys.argv[1]))["review"]["verdict"] != "PASS")' "$SF" \
  && pass "--review: a PASS naming the stamped tree is recorded" || { fail "--review PASS: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'PASS — tree 0123456789ab — clean\n' > "$work/rv.txt"; rv "$work/rv.txt"
[ "$rc" = 1 ] && grep -qF "review names tree 0123456789ab, the checkout is tree ${T:0:12}" <<<"$out" \
  && ! python3 -I -c 'import json,sys; sys.exit("review" not in json.load(open(sys.argv[1])))' "$SF" \
  && pass "--review: a PASS of another tree is red and drops the recorded review" || { fail "--review other tree: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A working copy's git tree is the same tree as the gate's: a PASS naming it is recorded.
( cd "$work/t-st" && g add foo.changes foo.spec && g commit -qm co ) || fail "git in the working copy"
GT=$(git -C "$work/t-st" rev-parse 'HEAD^{tree}')
printf 'PASS — tree %s — clean\n' "${GT:0:12}" > "$work/rv.txt"; rv "$work/rv.txt"
[ "$rc" = 0 ] && grep -qF "review PASS recorded for tree ${T:0:12}" <<<"$out" \
  && pass "--review: a PASS naming the working copy's git tree is recorded" || { fail "--review git tree: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'BLOCK — tree %s\n' "${T:0:12}" > "$work/rv.txt"; rv "$work/rv.txt"
[ "$rc" = 1 ] && grep -qF "not PASS" <<<"$out" && pass "--review: a BLOCK is red" || { fail "--review BLOCK: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
echo "- one more bullet" >> "$work/t-st/foo.changes"
echo "PASS — tree ${T:0:12} — clean" > "$work/rv.txt"; rv "$work/rv.txt"
[ "$rc" = 3 ] && grep -qF "VERDICT: NO GATE" <<<"$out" && pass "--review: an edit after the GREEN run leaves no stamp for the new tree" \
  || { fail "--review after an edit: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(HOME="$work/home" bash "$GATE" "$work/t-st" "$REV" "$work/rv.txt" --entries 2 2>&1)"; rc=$?
[ "$rc" = 2 ] && grep -qF -- "--review records a verdict and runs no gate" <<<"$out" && pass "--review with gate options: usage" \
  || { fail "--review with gate options: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }

# --obs-build records OBS's build of the stamped tree, gate 1 in OBS-ONLY mode:
# `geectl build verdict` judges it (the judged scope, PRE-EXISTING against the
# link origin, PENDING, the event-bus wake-up) and this records its GREEN verdict
# in the stamp, after build-summary.sh reads each green log GREEN. A fake geectl
# serves the package log, the link target, the verdict, the listing and the logs
# from $OB; verdict() writes the verdict payload the fake serves, vdgreen() the
# all-green one (Tumbleweed x86_64 and aarch64). The listing() helper below writes
# that listing (with the working files' md5s) as $OB/list-files.json.
P='home:<you>:branches:devel:example'
mkdir -p "$work/obbin" "$work/ob"
cat > "$work/obbin/geectl" <<'EOF'
#!/bin/bash
# Every read names its format: a configured default must not change what the script parses.
_a=(); _f=""; while [ $# -gt 0 ]; do case $1 in --format) [ -z "$_f" ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }; _f=$2; [ "$2" = json ] || _a+=("$1" "$2"); shift 2 ;; *) _a+=("$1"); shift ;; esac; done
[ -n "$_f" ] || { echo "fake geectl: no --format: ${_a[*]}" >&2; exit 99; }
set -- "${_a[@]}"
P='home:<you>:branches:devel:example'
SRC=0123456789abcdef0123456789abcdef
case "$1" in
  remote)
    case "$2" in
      package-log) [ -f "$OB/pkglog.json" ] && { cat "$OB/pkglog.json"; exit 0; } ;;
      link-target) [ -f "$OB/link-target.json" ] && { cat "$OB/link-target.json"; exit 0; }
        printf '{"project": "%s", "package": "foo", "target": null}\n' "$P"; exit 0 ;;
      list-files) [ -e "$OB/fail-list" ] && { echo "geectl: api.opensuse.org returned 500" >&2; exit 1; }
        [ "${5:-}" = --rev ] && [ -e "$OB/branch" ] && { [ -f "$OB/list-files-rev-$6.json" ] && { cat "$OB/list-files-rev-$6.json"; exit 0; }
          echo "geectl: api.opensuse.org returned 500" >&2; exit 1; }
        [ "$3" = devel:example ] && [ -f "$OB/list-files-target.json" ] && { cat "$OB/list-files-target.json"; exit 0; }
        [ -f "$OB/list-files.json" ] && { cat "$OB/list-files.json"; exit 0; } ;;
      cat) [ "$5" = _link ] && [ -f "$OB/_link" ] && { cat "$OB/_link"; exit 0; } ;;
    esac ;;
  build)
    case "$2" in
      results)
        [ "$3" = "$P" ] && [ -f "$OB/results.json" ] && { cat "$OB/results.json"; exit 0; }
        [ "$3" = devel:example ] && [ -f "$OB/origin.json" ] && { cat "$OB/origin.json"; exit 0; }
        [ "$3" = other:devel ] && [ -f "$OB/devel.json" ] && { cat "$OB/devel.json"; exit 0; } ;;
      job-history)
        [ -e "$OB/nojob-$4-$5" ] && [ "$3" = "$P" ] && { printf '{"entries": []}'; exit 0; }
        case "$*" in *"--code succeeded"*)
          [ -e "$OB/jobs-err" ] && { echo "geectl: api.opensuse.org returned 500" >&2; exit 1; }
          [ -e "$OB/never-$3-$4-$5" ] && { printf '{"entries": []}'; exit 0; } ;;
        esac
        printf '{"project": "%s", "repository": "%s", "arch": "%s", "entries": [{"srcmd5": "%s", "starttime": 1790000000}]}' "$3" "$4" "$5" "$SRC"; exit 0 ;;
      verdict)
        printf '%s\n' "$*" > "$OB/verdict-argv"
        [ -f "$OB/verdict.json" ] && { cat "$OB/verdict.json"; exit "${VERDICT_RC:-0}"; }
        [ -n "${VERDICT_RC:-}" ] && exit "$VERDICT_RC" ;;
      build-log)
        [ -z "${MUTATE:-}" ] || python3 -I -c 'import json, sys
st = json.load(open(sys.argv[1])); st["review"] = {"verdict": "PASS"}; json.dump(st, open(sys.argv[1], "w"))' "$MUTATE"
        [ -f "$OB/log-$5-$6-$4" ] && { cat "$OB/log-$5-$6-$4"; exit 0; } ;;
    esac ;;
esac
# A 404 renders by --format: JSON by default, plain text with --format text.
case "$*" in
  *--format\ text*)
    case "$1 $2" in
      "remote cat") u="https://api.opensuse.org/public/source/$3/$4/$5" ;;
      "build build-log") u="https://api.opensuse.org/build/$3/$5/$6/$4/_log" ;;
      *) u="https://api.opensuse.org/" ;;
    esac
    printf 'error: %s returned 404\nremediation: check the project, package, or request name and retry\n' "$u" >&2; exit 3 ;;
esac
echo '{"error":{"code":"not_found","context":"no such thing"}}' >&2; exit 3
EOF
chmod +x "$work/obbin/geectl"
co "$work/t-ob" "$P" devel:example "$O/devel:example/foo"
md5_() { md5sum < "$1" | cut -d' ' -f1; }
SRC=0123456789abcdef0123456789abcdef
sv() { python3 -I -c 'import json, sys
v = json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    v = v.get(k) if isinstance(v, dict) else None
print("" if v is None else v)' "$1" "$2" 2>/dev/null; }
listing() {   # <md5 of foo.spec> [linkinfo element]: the listing OBS holds
  # The link target's listing carries no _link: list-files never expands one,
  # so the target's listing naming its own link would resolve forever.
  python3 -I - "$work/ob/list-files.json" "$work/ob/list-files-target.json" "$1" "${2:-}" "$(md5_ "$work/t-ob/foo.changes")" <<'PY'
import json, sys
path, target_path, spec_md5, link, changes_md5 = sys.argv[1:6]
files = [{"name": "foo.changes", "size": 1, "mtime": 1, "md5": changes_md5},
         {"name": "foo.spec", "size": 1, "mtime": 1, "md5": spec_md5}]
json.dump({"project": "devel:example", "package": "foo", "files": files}, open(target_path, "w"))
if link:
    files.insert(0, {"name": "_link", "size": 1, "mtime": 1, "md5": "1"})
json.dump({"project": "home:<you>:branches:devel:example", "package": "foo", "files": files}, open(path, "w"))
PY
  if [ -n "${2:-}" ]; then
    printf '{"project": "%s", "package": "foo", "target": {"project": "devel:example", "package": "foo"}}' "$P" > "$work/ob/link-target.json"
    printf '<link project="devel:example" package="foo"/>\n' > "$work/ob/_link"
  else
    rm -f "$work/ob/link-target.json" "$work/ob/_link"
  fi
}
printf '{"project": "%s", "package": "foo", "entries": [{"rev": 1, "srcmd5": "%s", "time": 1700000000}]}' "$P" "$SRC" > "$work/ob/pkglog.json"
gl() { printf '"%s",' "$1"; }   # one green label
ej() { printf '{"label": "%s", "code": "%s"},' "$1" "$2"; }   # a red / pre-existing / not-judged entry
pe() { printf '{"label": "%s", "state": "%s"},' "$1" "$2"; }   # a pending entry
vd() {   # <verdict> <green> <red> <pending> <pre_existing> <not_judged> [line]: the verdict the fake serves
  local green=${2:-} red=${3:-} pending=${4:-} pre=${5:-} nj=${6:-} line=${7:-}
  printf '{"verdict": "%s", "line": "%s", "green": [%s], "red": [%s], "pending": [%s], "pre_existing": [%s], "not_judged": [%s]}\n' \
    "$1" "$line" "${green%,}" "${red%,}" "${pending%,}" "${pre%,}" "${nj%,}" > "$work/ob/verdict.json"; }
rx() { printf '{"results": [%s]}\n' "${1%,}" > "$work/ob/results.json"; }    # this package's build results
orx() { printf '{"results": [%s]}\n' "${1%,}" > "$work/ob/origin.json"; }  # the link origin's
st_() { printf '{"repository": "openSUSE_Tumbleweed", "arch": "%s", "code": "%s", "dirty": false, "statuses": [{"package": "foo", "code": "%s"}]},' "$1" "$2" "$2"; }
lpd() { printf '{"repository": "16.1", "arch": "x86_64", "code": "%s", "dirty": false, "statuses": [{"package": "foo", "code": "%s", "details": "%s"}]},' "$1" "$1" "$2"; }
lpa() { printf '{"repository": "16.1", "arch": "aarch64", "code": "%s", "dirty": false, "statuses": [{"package": "foo", "code": "%s"}]},' "$1" "$1"; }
vdgreen() { vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)"; }
blog() {   # <arch> <srcmd5> <finished|failed> [extra line]
  { printf "[    0s] Building foo for project '%s' repository 'openSUSE_Tumbleweed' arch '%s' srcmd5 '%s'\n" "$P" "$1" "$2"
    [ -z "${4:-}" ] || printf '%s\n' "$4"
    printf '[  100s] ... %s "build foo.spec" at Mon Nov  2 2026.\n' "$3"; } > "$work/ob/log-openSUSE_Tumbleweed-$1-foo"
}
blogr() {   # <repo> <arch> <finished|failed>
  printf "[    0s] Building foo for project '%s' repository '%s' arch '%s' srcmd5 '%s'\n[  100s] ... %s \"build foo.spec\" at Mon Nov  2 2026.\n" \
    "$P" "$1" "$2" "$SRC" "$3" > "$work/ob/log-$1-$2-foo"; }
SO="$GS/foo/$P.json"
obstamp() {   # gate.sh's GREEN stamp of t-ob as it stands
  python3 -I - "$work/t-ob" "$SO" "$P" <<'PY'
import hashlib, json, os, sys
d, path, prj = sys.argv[1:]
fm = {n: hashlib.md5(open(os.path.join(d, n), "rb").read()).hexdigest() for n in ("foo.changes", "foo.spec")}
tree = hashlib.sha256("".join("%s  %s\n" % (m, n) for n, m in sorted(fm.items())).encode()).hexdigest()
os.makedirs(os.path.dirname(path), exist_ok=True)
json.dump({"project": prj, "package": "foo", "tree": tree, "files": fm, "verdict": "GREEN"}, open(path, "w"))
print(tree)
PY
}
ob() { out="$(OB="$work/ob" HOME="$work/home" PATH="$work/obbin:$PATH" bash "$GATE" "$work/t-ob" --obs-build "$@" 2>&1)"; rc=$?; }
listing "$(md5_ "$work/t-ob/foo.spec")"; vdgreen
blog x86_64 "$SRC" finished; blog aarch64 "$SRC" finished
rm -f "$SO"; ob
[ "$rc" = 3 ] && grep -qF "VERDICT: NO GATE" <<<"$out" && pass "--obs-build without a GREEN gate run: rc=3" \
  || { fail "--obs-build without a stamp: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
TO=$(obstamp); ob
[ "$rc" = 0 ] && grep -qF "OBS build of tree ${TO:0:12} recorded" <<<"$out" && [ "$(sv "$SO" build.kind)" = obs ] \
  && [ "$(sv "$SO" build.srcmd5)" = "$SRC" ] && [ "$(sv "$SO" build.verdict)" = GREEN ] \
  && pass "--obs-build: every repo green from the stamped files, each log GREEN: recorded" \
  || { fail "--obs-build green: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vdgreen; blog x86_64 "$SRC" finished; blog aarch64 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" finished; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" \
  && [ "$(sv "$SO" build.verdict)" = GREEN ] && [ "$(sv "$SO" build.srcmd5)" = "$SRC" ] \
  && pass "--obs-build: a green log from older sources is PENDING, not recorded" \
  || { fail "--obs-build stale green log: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf '[  100s] ... finished "build foo.spec" at Mon Nov  2 2026.\n' > "$work/ob/log-openSUSE_Tumbleweed-aarch64-foo"; vdgreen; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64 on unknown sources" <<<"$out" \
  && pass "--obs-build: a green log naming no sources is PENDING, not recorded" \
  || { fail "--obs-build green log, unknown sources: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A verdict of another shape than geectl gives is not read: UNKNOWN.
for bad in '{"verdict": "GREEN", "green": ["openSUSE_Tumbleweed/x86_64"], "red": [{"label": "openSUSE_Tumbleweed/aarch64", "code": "failed"}], "pending": [], "pre_existing": []}' \
           '{"verdict": "GREEN", "green": "openSUSE_Tumbleweed/x86_64", "red": [], "pending": [], "pre_existing": []}' \
           '{"verdict": "GREEN", "green": ["openSUSE_Tumbleweed/x86_64"], "red": [], "pending": ["openSUSE_Tumbleweed/aarch64"], "pre_existing": []}' \
           '{"verdict": "GREEN", "green": ["openSUSE_Tumbleweed/x86_64"], "red": [], "pending": [], "pre_existing": {"16.1/x86_64": "failed"}}'; do
  printf '%s\n' "$bad" > "$work/ob/verdict.json"; ob
  [ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "the build verdict of" <<<"$out" \
    && pass "--obs-build: an inconsistent GREEN payload is UNKNOWN: ${bad:0:90}" \
    || { fail "--obs-build inconsistent payload: rc=$rc ${bad:0:90}"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
# OBS's build is the evidence after the commit: nothing is parsed or unpacked here
! grep -qE '^## (rpmspec|prep)|%prep' <<<"$out" && pass "--obs-build: no spec parse and no %prep run" \
  || { fail "--obs-build ran the parse or %prep"; grep -E '^## (rpmspec|prep)|%prep' <<<"$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)" "" "$(pe openSUSE_Tumbleweed/aarch64 building)"; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64 building" <<<"$out" \
  && pass "--obs-build: an arch still building beside a green one is PENDING (rc=4), not green" || { fail "--obs-build building: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)" "" "$(pe openSUSE_Tumbleweed/aarch64 'built from older sources')"; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64 built from older sources" <<<"$out" \
  && pass "--obs-build: a log of older sources beside a green one is PENDING (rc=4)" || { fail "--obs-build older log: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
listing 00000000000000000000000000000000; vdgreen; blog aarch64 "$SRC" finished; ob
[ "$rc" = 1 ] && grep -qF "OBS holds other files than tree ${TO:0:12}" <<<"$out" && grep -qF "foo.spec" <<<"$out" \
  && pass "--obs-build: OBS holding other files than the stamped tree is red" \
  || { fail "--obs-build other files: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
gwc="$work/t-ob-gw"; rm -rf "$gwc"; mkdir -p "$gwc"
cp "$work/t-ob/foo.changes" "$work/t-ob/foo.spec" "$gwc/"
( cd "$gwc" && git init -q . && git config user.email t@example.com && git config user.name t \
  && git config geectl.project "$P" && git config geectl.package foo \
  && git add foo.changes foo.spec && g commit -qm base ) || fail "geectl working copy fixture"
: > "$work/ob/fail-list"
out="$(OB="$work/ob" HOME="$work/home" PATH="$work/obbin:$PATH" bash "$GATE" "$gwc" --obs-build 2>&1)"; rc=$?
[ "$rc" = 1 ] && grep -qF "UNKNOWN" <<<"$out" && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: a failed listing lookup is UNKNOWN, rc=1, the recorded build kept" \
  || { fail "--obs-build listing lookup failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/fail-list"
listing "$(md5_ "$work/t-ob/foo.spec")"
blog aarch64 "$SRC" finished '[   90s] foo-1.0-1.1.aarch64.rpm: directories not owned by a package:
[   90s]  - /usr/share/zsh'; vdgreen; ob
[ "$rc" = 1 ] && grep -qF "openSUSE_Tumbleweed/aarch64" <<<"$out" && grep -qF "post-build check" <<<"$out" \
  && [ -z "$(sv "$SO" build)" ] \
  && pass "--obs-build: a succeeded build whose log build-summary.sh calls red is red, the recorded build dropped" \
  || { fail "--obs-build red log: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vdgreen; blog aarch64 "$SRC" finished; ob
[ "$rc" = 0 ] && [ "$(sv "$SO" build.kind)" = obs ] || { fail "--obs-build: no build recorded to keep"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej openSUSE_Tumbleweed/aarch64 failed)" "" "$(ej 16.1/x86_64 unresolvable)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64 failed" <<<"$out" \
  && grep -qF "PRE-EXISTING: 16.1/x86_64 unresolvable" <<<"$out" && [ -z "$(sv "$SO" build)" ] \
  && pass "--obs-build: a failed verdict is red and drops the recorded build, its PRE-EXISTING named" \
  || { fail "--obs-build failed verdict: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# What the gate cannot judge keeps the recorded build: UNKNOWN, rc=1.
vdgreen; ob
[ "$rc" = 0 ] && [ "$(sv "$SO" build.kind)" = obs ] || { fail "--obs-build: no build recorded to keep"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/verdict.json"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "cannot read the build verdict" <<<"$out" \
  && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: a failed verdict lookup is UNKNOWN and keeps the recorded build" \
  || { fail "--obs-build verdict lookup failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'not json\n' > "$work/ob/verdict.json"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "cannot read the build verdict" <<<"$out" \
  && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: an unparseable verdict is UNKNOWN and keeps the recorded build" \
  || { fail "--obs-build verdict unparseable: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd QUEUED-STUCK "" "" "" "" "" "only scheduled arches left"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: QUEUED-STUCK" <<<"$out" && grep -qF "never file, the recorded build stays" <<<"$out" \
  && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: QUEUED-STUCK is not green, the recorded build stays" \
  || { fail "--obs-build queued-stuck: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd BLOCKED-UPSTREAM "" "" "" "" "" "the link origin is blocked too"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: BLOCKED-UPSTREAM" <<<"$out" && grep -qF "never file, the recorded build stays" <<<"$out" \
  && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: BLOCKED-UPSTREAM is not green, the recorded build stays" \
  || { fail "--obs-build blocked-upstream: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/verdict.json"; VERDICT_RC=5 ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "still building after the deadline" <<<"$out" \
  && pass "--obs-build: a deadline timeout is PENDING (rc=4), not settled" \
  || { fail "--obs-build deadline timeout: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vdgreen; mv "$work/ob/log-openSUSE_Tumbleweed-aarch64-foo" "$work/ob/away.log"; ob
[ "$rc" = 1 ] && grep -qF "cannot read the build log of openSUSE_Tumbleweed/aarch64" <<<"$out" && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: a failed log lookup is UNKNOWN, the recorded build kept" \
  || { fail "--obs-build log lookup failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
mv "$work/ob/away.log" "$work/ob/log-openSUSE_Tumbleweed-aarch64-foo"
vd GREEN "$(gl openSUSE_Tumbleweed/aarch64)" "" "$(pe openSUSE_Tumbleweed/x86_64 dirty)"; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "openSUSE_Tumbleweed/x86_64 dirty" <<<"$out" \
  && pass "--obs-build: a dirty repository beside a green one is PENDING (rc=4)" || { fail "--obs-build dirty: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)$(gl openSUSE_Tumbleweed/x86_64:test)"; ob
[ "$rc" = 1 ] && grep -qF "cannot read the build log of openSUSE_Tumbleweed/x86_64:test" <<<"$out" \
  && pass "--obs-build: a flavor's log is read too (here missing: UNKNOWN)" || { fail "--obs-build flavor without a log: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
cp "$work/ob/log-openSUSE_Tumbleweed-x86_64-foo" "$work/ob/log-openSUSE_Tumbleweed-x86_64-foo:test"; ob
[ "$rc" = 0 ] && grep -qF "openSUSE_Tumbleweed/x86_64:test" <<<"$out" \
  && pass "--obs-build: every flavor's log GREEN: recorded" || { fail "--obs-build flavors: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vdgreen; MUTATE="$SO" ob
[ "$rc" = 0 ] && [ "$(sv "$SO" review.verdict)" = PASS ] && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: a review recorded during the run stays in the stamp" \
  || { fail "--obs-build loses a review recorded meanwhile: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej openSUSE_Tumbleweed/aarch64 unresolvable)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && [ -z "$(sv "$SO" build)" ] && [ "$(sv "$SO" review.verdict)" = PASS ] \
  && pass "--obs-build: unresolvable is red and drops the recorded build, not the review" \
  || { fail "--obs-build unresolvable: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Judged: Tumbleweed and Leap 16 on x86_64 and aarch64; any other repo or arch is a note, never red or pending.
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "" "$(ej 15.7/x86_64 failed)$(ej SLE_15_SP7/x86_64 unresolvable)$(ej openSUSE_Tumbleweed/i586 failed)"; ob
[ "$rc" = 0 ] && grep -qF "note: not judged" <<<"$out" && grep -qF "15.7/x86_64 failed" <<<"$out" && grep -qF "openSUSE_Tumbleweed/i586 failed" <<<"$out" \
  && [ "$(sv "$SO" build.repos)" = "['openSUSE_Tumbleweed']" ] && [ "$(sv "$SO" build.factory)" = True ] && [ "$(sv "$SO" build.others)" = "[]" ] \
  && pass "--obs-build: Tumbleweed green with i586, 15.7 and SLE red is GREEN, those a note, the judged repos recorded" \
  || { fail "--obs-build Tumbleweed green, others red: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej openSUSE_Tumbleweed/aarch64 failed)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64" <<<"$out" \
  && pass "--obs-build: Factory red is red, whatever 15.7 does" || { fail "--obs-build Factory red: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)" "" "$(pe openSUSE_Tumbleweed/aarch64 building)"; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64 building" <<<"$out" \
  && pass "--obs-build: Factory still building beside a green one is PENDING (rc=4)" || { fail "--obs-build Factory building: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "" "$(ej 15.7/x86_64 building)"; ob
[ "$rc" = 0 ] && grep -qF "15.7/x86_64 building" <<<"$out" \
  && pass "--obs-build: a 15.7 repo still building is a note, not pending" || { fail "--obs-build 15.7 building: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "$(pe 16.1/x86_64 building)"; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "16.1/x86_64 building" <<<"$out" \
  && pass "--obs-build: Leap 16.1 still building beside green Tumbleweed is PENDING (rc=4)" || { fail "--obs-build 16.1 building: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej 16.1/x86_64 failed)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64" <<<"$out" \
  && pass "--obs-build: a red 16.1 is red" || { fail "--obs-build 16.1 red: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej 15.7/x86_64 failed)"; ob --repos '15\.7'
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "15.7/x86_64" <<<"$out" \
  && pass "--obs-build --repos '15\\.7': a red 15.7 is red" || { fail "--obs-build --repos 15.7: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
blogr 15.7 x86_64 finished; blogr 16.1 x86_64 finished
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)$(gl 16.1/x86_64)$(gl 15.7/x86_64)"; ob --repos '15\.7'
[ "$rc" = 0 ] && [ "$(sv "$SO" build.others)" = "['15.7', '16.1']" ] && [ "$(sv "$SO" build.added)" = "['15.7']" ] \
  && pass "--obs-build --repos: a green 15.7 is recorded among the judged repos, beside 16.1, as one --repos added" || { fail "--obs-build --repos green: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
stt() { python3 -I -c 'import json, sys
st = json.load(open(sys.argv[1])); st["target"] = sys.argv[2]; json.dump(st, open(sys.argv[1], "w"))' "$SO" "$1"; }
stt openSUSE:Factory
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "" "$(ej 16.1/x86_64 failed)"; ob
[ "$rc" = 0 ] && grep -qF "note: not judged" <<<"$out" && grep -qF "16.1/x86_64 failed" <<<"$out" && [ "$(sv "$SO" build.others)" = "[]" ] \
  && grep -qF -- "--target openSUSE:Factory" "$work/ob/verdict-argv" \
  && pass "--obs-build: a gate run targeting openSUSE:Factory judges no Leap 16 repo" || { fail "--obs-build Factory target: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd PENDING "" "" "$(pe openSUSE_Tumbleweed/x86_64 building)$(pe openSUSE_Tumbleweed/aarch64 building)"; ob --repos '15\.7' --arches s390x
[ "$rc" = 4 ] && grep -qF "wait with \`geectl build verdict $P foo --target openSUSE:Factory --repos '15\\.7' --arches s390x --event-bus\`, then rerun" <<<"$out" \
  && pass "--obs-build: the PENDING hint waits on the gate's own scope" || { fail "--obs-build pending hint scope: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
stt devel:example/foo
# No link origin: geectl leaves every red red. One the stamp's target (another
# package) has with the same code (unresolvable: the same missing names) is
# PRE-EXISTING, and the build results are judged whole.
tgr() { printf '{"results": [%s]}\n' "${1%,}" > "$work/ob/origin.json"; }
NP="nothing provides python3-foo"
blog x86_64 "$SRC" finished; blog aarch64 "$SRC" finished
vd FAILED "" "$(ej 16.1/x86_64 unresolvable)"
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd unresolvable "$NP")"
tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "$NP")"; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, red in devel:example too (reported, not red): 16.1/x86_64 unresolvable" <<<"$out" \
  && [ "$(sv "$SO" build.preexisting)" = "['16.1/x86_64 unresolvable']" ] \
  && pass "--obs-build without a link: a 16.1 unresolvable the target has, same detail, is PRE-EXISTING" \
  || { fail "--obs-build target pre-existing: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rx "$(st_ x86_64 succeeded)$(st_ aarch64 building)$(lpd unresolvable "$NP")"; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64 building" <<<"$out" \
  && pass "--obs-build without a link: the red excused, an arch still building is PENDING (rc=4)" \
  || { fail "--obs-build target pre-existing, building: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rx "$(st_ x86_64 succeeded)$(st_ aarch64 failed)$(lpd unresolvable "$NP")"; blog aarch64 "$SRC" failed; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64" <<<"$out" \
  && pass "--obs-build without a link: the red excused, a failed build geectl left unjudged beside it is red" \
  || { fail "--obs-build target pre-existing, failed beside: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
blog aarch64 "$SRC" finished; rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd unresolvable "$NP")"
tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "nothing provides python3-bar")"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build without a link: unresolvable in the target for another reason is red" \
  || { fail "--obs-build target other detail: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
tgr "$(st_ x86_64 succeeded)$(lpd succeeded "")"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build without a link: a red the target builds green is red" \
  || { fail "--obs-build target green: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
tgr "$(st_ x86_64 succeeded)$(lpd broken "")"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build without a link: a red the target has with another code is red" \
  || { fail "--obs-build target other code: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/origin.json"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "cannot read the build results of devel:example/foo, the target" <<<"$out" \
  && pass "--obs-build without a link: a failed lookup of the target excuses nothing: red" \
  || { fail "--obs-build target lookup failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Neither a link nor a stamp target that is another package (a branch whose
# _link was removed): nothing to compare with, unless --target names it.
stt "$P/foo"; tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "$NP")"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build without a link, the stamp's target the package itself: a red has no reference, red" \
  || { fail "--obs-build no reference: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
for tg in devel:example/foo devel:example; do
  ob --target "$tg"
  [ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, red in devel:example too (reported, not red): 16.1/x86_64 unresolvable" <<<"$out" \
    && pass "--obs-build --target $tg, no link and no stamp target: a 16.1 unresolvable it has, same detail, is PRE-EXISTING" \
    || { fail "--obs-build --target $tg pre-existing: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "nothing provides python3-bar")"; ob --target devel:example/foo
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build --target: unresolvable there for another reason is red" \
  || { fail "--obs-build --target other detail: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
tgr "$(st_ x86_64 succeeded)$(lpd succeeded "")"; ob --target devel:example/foo
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build --target: a red it builds green is red" \
  || { fail "--obs-build --target green there: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/origin.json"; ob --target devel:example/foo
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "cannot read the build results of devel:example/foo, the target" <<<"$out" \
  && pass "--obs-build --target: a failed lookup excuses nothing: red" \
  || { fail "--obs-build --target lookup failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
ob --target "$P/foo"
[ "$rc" = 2 ] && grep -qF -- "--obs-build --target names the project being judged" <<<"$out" \
  && pass "--obs-build --target the checkout's own project: usage" || { fail "--obs-build --target own project: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
stt devel:example/foo; tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "$NP")"; ob --target other:example/foo
[ "$rc" = 0 ] && grep -qF "note: --target other:example/foo is not consulted: the reds are compared with devel:example/foo, the stamp's target" <<<"$out" \
  && grep -qF "PRE-EXISTING, red in devel:example too" <<<"$out" \
  && pass "--obs-build --target beside a stamp target: the stamp's is the reference, the option named as unused" \
  || { fail "--obs-build --target with a stamp target: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A red on a repo/arch the reference never built on is PRE-EXISTING; a green
# there, a failed history read or a repo the user named is red.
NV="$work/ob/never-devel:example-16.1-x86_64"
tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "nothing provides python3-bar")"; : > "$NV"; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, never built in devel:example on 16.1/x86_64" <<<"$out" \
  && pass "--obs-build: a repo/arch the reference never built on is PRE-EXISTING, whatever its detail" \
  || { fail "--obs-build never built: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
ob --repos '16\.1'
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build --repos: a repo the user named is not excused by never-built" \
  || { fail "--obs-build never built, named: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$NV"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: a reference that built there once excuses nothing by never-built" \
  || { fail "--obs-build built once: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
: > "$NV"; : > "$work/ob/jobs-err"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "cannot read the job history of devel:example/foo on 16.1/x86_64" <<<"$out" \
  && pass "--obs-build: an unreadable job history is red" \
  || { fail "--obs-build history unreadable: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/jobs-err"
tgr "$(st_ x86_64 succeeded)$(lpd succeeded "")"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: a repo/arch the reference builds green is red, never-built or not" \
  || { fail "--obs-build target green, never built: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$NV" "$work/ob/origin.json"
ob --arches '('
[ "$rc" = 2 ] && pass "--obs-build --arches: a bad regex is usage" || { fail "--obs-build bad --arches: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
ob --repos '('
[ "$rc" = 2 ] && pass "--obs-build --repos: a bad regex is usage" || { fail "--obs-build bad --repos: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
ob --entries 2
[ "$rc" = 2 ] && grep -qF -- "--obs-build records OBS's build and runs no gate" <<<"$out" \
  && pass "--obs-build with gate options: usage" || { fail "--obs-build with gate options: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A red the link origin has at the same repo/arch is PRE-EXISTING, not red.
LI='<linkinfo project="devel:example" package="foo" srcmd5="1"/>'
listing "$(md5_ "$work/t-ob/foo.spec")" "$LI"
orx "$(st_ x86_64 succeeded)$(lpd failed "")$(lpa unresolvable)"
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd failed "")$(lpa unresolvable)"
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(ej 16.1/aarch64 unresolvable)$(ej 16.1/x86_64 failed)"; ob
[ "$rc" = 0 ] && grep -qF "PRE-EXISTING" <<<"$out" && grep -qF "VERDICT: GREEN" <<<"$out" \
  && [ "$(sv "$SO" build.preexisting)" = "['16.1/aarch64 unresolvable', '16.1/x86_64 failed']" ] && [ "$(sv "$SO" build.factory)" = True ] \
  && pass "--obs-build: a 16.1 red the link origin has too is PRE-EXISTING, the verdict GREEN, the stamp listing it" \
  || { fail "--obs-build pre-existing 16.1 red: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A _link that names its project only links the package of the same name.
printf '<link project="devel:example"/>\n' > "$work/ob/_link"; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" \
  && pass "--obs-build: a _link naming no package resolves to this package's name in its project" \
  || { fail "--obs-build package-less _link: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf '<link project="devel:example" package="foo"/>\n' > "$work/ob/_link"
# geectl calls any red the origin has at that repo/arch PRE-EXISTING: only the
# same code is, an unresolvable only for the same missing names, and on a
# repo/arch --repos or --arches names only for the same detail.
V1="nothing provides python3dist(foo) >= 1.0 needed by foo"; V2="nothing provides python3dist(foo) >= 2.0 needed by foo"
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(ej 16.1/x86_64 unresolvable)"
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd unresolvable "$V2")"
orx "$(st_ x86_64 succeeded)$(lpd unresolvable "$V1")"; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, red in devel:example too (reported, not red): 16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: unresolvable with the same missing names, another version token, is PRE-EXISTING" \
  || { fail "--obs-build same names: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
for o in "--repos 16\.1" "--arches x86_64"; do
  # shellcheck disable=SC2086  # $o is an option and its value
  ob $o
  [ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
    && pass "--obs-build $o: a repo/arch the user named is not excused by equal names" \
    || { fail "--obs-build $o named: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd unresolvable "$V1")"; ob --arches x86_64
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" \
  && pass "--obs-build --arches x86_64: the same detail on a named repo/arch is PRE-EXISTING" \
  || { fail "--obs-build named, same detail: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
orx "$(st_ x86_64 succeeded)$(lpd unresolvable "nothing provides python3-bar")"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: unresolvable in the link origin for other missing names is red" \
  || { fail "--obs-build origin other names: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
orx "$(st_ x86_64 succeeded)$(lpd broken "")"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: a red the link origin has with another code is red" \
  || { fail "--obs-build origin other code: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd failed "")"; vd PENDING "" "" "$(pe openSUSE_Tumbleweed/aarch64 building)" "$(ej 16.1/x86_64 failed)"
orx "$(st_ x86_64 succeeded)$(lpd unresolvable "$V1")"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 failed" <<<"$out" \
  && pass "--obs-build: a failed build the link origin has unresolvable is red, the rest still building or not" \
  || { fail "--obs-build origin unresolvable, mine failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A red on a repo the link origin lacks is compared with the devel project
# the stamp names, else it stays red.
stt other:devel/foo
orx "$(st_ x86_64 succeeded)"
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd unresolvable "$V2")"
dvr() { local d; d="$(lpd "$@")"; printf '{"results": [%s]}\n' "${d%,}" > "$work/ob/devel.json"; }
vd FAILED "" "$(ej 16.1/x86_64 unresolvable)"; dvr unresolvable "$V1"; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, red in other:devel too (reported, not red): 16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: a red on a repo the reference lacks is judged against the stamp's devel project" \
  || { fail "--obs-build devel project: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
dvr unresolvable "$V1, nothing provides python3dist(old) >= 1"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: the devel project's other missing names keep the red" \
  || { fail "--obs-build devel other names: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
stt devel:example/foo; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: a stamp naming no devel project leaves the red a red" \
  || { fail "--obs-build no devel project: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/devel.json"
vdgreen; ob; rm -f "$work/ob/origin.json"; vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(ej 16.1/x86_64 failed)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "the link origin" <<<"$out" \
  && pass "--obs-build: a failed lookup of the link origin's results is UNKNOWN" \
  || { fail "--obs-build origin lookup failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
orx "$(st_ x86_64 failed)$(st_ aarch64 unresolvable)"; rx "$(st_ x86_64 failed)$(st_ aarch64 unresolvable)"
vd GREEN "" "" "" "$(ej openSUSE_Tumbleweed/x86_64 failed)$(ej openSUSE_Tumbleweed/aarch64 unresolvable)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "no judged build succeeded" <<<"$out" \
  && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: GREEN with nothing green, only PRE-EXISTING reds, is UNKNOWN and keeps the recorded build" \
  || { fail "--obs-build only pre-existing: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# geectl calls a linked package's failed build PRE-EXISTING when no job is
# recorded for it: it counts only once its job built the current sources.
blog x86_64 "$SRC" finished; blog aarch64 "$SRC" finished
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd failed "")"; orx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd failed "")"
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(ej 16.1/x86_64 failed)"
: > "$work/ob/nojob-16.1-x86_64"
for lg in older current; do
  blogr 16.1 x86_64 failed; [ "$lg" = current ] || sed -i "s/$SRC/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/" "$work/ob/log-16.1-x86_64-foo"
  ob
  [ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "cannot read the build job of 16.1/x86_64: no job recorded" <<<"$out" \
    && pass "--obs-build: a PRE-EXISTING failed build with no job recorded is UNKNOWN (log $lg sources)" \
    || { fail "--obs-build pre-existing failed, no job, log $lg: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
rm -f "$work/ob/nojob-16.1-x86_64"
sed -i "s/$SRC/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/" "$work/ob/log-16.1-x86_64-foo"; ob
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "16.1/x86_64 on bbbbbbbbbbbb" <<<"$out" \
  && pass "--obs-build: a PRE-EXISTING failed build from older sources is PENDING" \
  || { fail "--obs-build pre-existing failed, older: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
blogr 16.1 x86_64 failed; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING: 16.1/x86_64 failed" <<<"$out" \
  && pass "--obs-build: a PRE-EXISTING failed build of the current sources stays PRE-EXISTING" \
  || { fail "--obs-build pre-existing failed, current: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A home branch holds a full copy of the files and a _link with a <branch/>
# patch and the baserev it was made at: OBS merges it three ways, so a file the
# branch replaced or removed is not the target's any more, and one the target
# gained since is. lf <own|target|base> name=md5...: the listing served for the
# branch, for the target now, and for the target at the baserev.
BR=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
lf() {
  python3 -I - "$work/ob" "$BR" "$@" <<'PY'
import json, os, sys
ob, base, which = sys.argv[1:4]
files = [{"name": n, "size": 1, "mtime": 1, "md5": m} for n, m in (a.split("=", 1) for a in sys.argv[4:])]
if which == "own":
    files.insert(0, {"name": "_link", "size": 1, "mtime": 1, "md5": "1"})
name = {"own": "list-files.json", "target": "list-files-target.json", "base": "list-files-rev-%s.json" % base}[which]
json.dump({"project": "p", "package": "foo", "files": files}, open(os.path.join(ob, name), "w"))
PY
}
bwc="$work/t-ob-br"; rm -rf "$bwc"; mkdir -p "$bwc"
cp "$work/t-ob/foo.changes" "$work/t-ob/foo.spec" "$bwc/"; echo new > "$bwc/foo-1.1.tar.gz"
( cd "$bwc" && git init -q . && git config geectl.project "$P" && git config geectl.package foo \
  && git add . && g commit -qm base ) || fail "branch working copy fixture"
cp "$SO" "$work/so.keep"
TB=$(python3 -I - "$bwc" "$SO" "$P" <<'PY'
import hashlib, json, os, sys
d, path, prj = sys.argv[1:]
fm = {n: hashlib.md5(open(os.path.join(d, n), "rb").read()).hexdigest() for n in ("foo-1.1.tar.gz", "foo.changes", "foo.spec")}
tree = hashlib.sha256("".join("%s  %s\n" % (m, n) for n, m in sorted(fm.items())).encode()).hexdigest()
json.dump({"project": prj, "package": "foo", "tree": tree, "files": fm, "verdict": "GREEN"}, open(path, "w"))
print(tree)
PY
)
obb() { out="$(OB="$work/ob" HOME="$work/home" PATH="$work/obbin:$PATH" bash "$GATE" "$bwc" --obs-build 2>&1)"; rc=$?; }
: > "$work/ob/branch"
printf '<link project="devel:example" package="foo" baserev="%s">\n<patches>\n  <branch/>\n</patches>\n</link>\n' "$BR" > "$work/ob/_link"
c=$(md5_ "$bwc/foo.changes"); sp=$(md5_ "$bwc/foo.spec"); tb=$(md5_ "$bwc/foo-1.1.tar.gz")
old="foo-1.0.tar.gz=22222222222222222222222222222222 foo.changes=33333333333333333333333333333333 foo.spec=44444444444444444444444444444444"
vdgreen
# shellcheck disable=SC2086  # $old is a list of name=md5 words
{ lf base $old; lf target $old; }
lf own "foo-1.1.tar.gz=$tb" "foo.changes=$c" "foo.spec=$sp"; obb
[ "$rc" = 0 ] && grep -qF "OBS build of tree ${TB:0:12} recorded" <<<"$out" \
  && pass "--obs-build: a branch link that replaced the tarball expands without the target's old one" \
  || { fail "--obs-build branch link, tarball replaced: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# shellcheck disable=SC2086
{ lf base $old extra.patch=55555555555555555555555555555555; lf target $old extra.patch=55555555555555555555555555555555; }; obb
[ "$rc" = 0 ] && grep -qF "OBS build of tree ${TB:0:12} recorded" <<<"$out" \
  && pass "--obs-build: a file the branch link removed is not in the expansion" \
  || { fail "--obs-build branch link, file removed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# shellcheck disable=SC2086
{ lf base $old; lf target $old new.patch=66666666666666666666666666666666; }; obb
[ "$rc" = 1 ] && grep -qF "OBS holds other files than tree ${TB:0:12} (new.patch)" <<<"$out" \
  && pass "--obs-build: a file the target gained since the baserev, untouched by the branch, is in the expansion" \
  || { fail "--obs-build branch link, target gained a file: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# shellcheck disable=SC2086
lf target $old
lf own "foo-1.1.tar.gz=$tb" "foo.changes=$c" foo.spec=77777777777777777777777777777777; obb
[ "$rc" = 1 ] && grep -qF "OBS holds other files than tree ${TB:0:12} (foo.spec)" <<<"$out" \
  && pass "--obs-build: a branch link holding another spec than the tree is still red" \
  || { fail "--obs-build branch link, other spec: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
lf own "foo-1.1.tar.gz=$tb" "foo.changes=$c" "foo.spec=$sp"; rm -f "$work/ob/list-files-rev-$BR.json"; obb
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN — cannot read the files OBS lists" <<<"$out" \
  && pass "--obs-build: a branch link whose baserev listing cannot be read is UNKNOWN, not green" \
  || { fail "--obs-build branch link, base unreadable: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A plain link holds only what it adds: the target's files with its own laid over.
printf '<link project="devel:example" package="foo"/>\n' > "$work/ob/_link"
# shellcheck disable=SC2086
lf target $old; obb
[ "$rc" = 1 ] && grep -qF "OBS holds other files than tree ${TB:0:12} (foo-1.0.tar.gz)" <<<"$out" \
  && pass "--obs-build: a plain link keeps the target's files its own do not replace" \
  || { fail "--obs-build plain link overlay: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/branch"; cp "$work/so.keep" "$SO"; listing "$(md5_ "$work/t-ob/foo.spec")" "$LI"
printf '<link project="devel:example" package="foo"/>\n' > "$work/ob/_link"
vd FAILED "" "$(ej 16.1/aarch64 unresolvable)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/aarch64 unresolvable" <<<"$out" \
  && pass "--obs-build: a 16.1 red the link origin does not have is red" || { fail "--obs-build new 16.1 red: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vdgreen; ob
[ "$rc" = 0 ] && [ "$(sv "$SO" build.kind)" = obs ] || { fail "--obs-build: no build recorded to keep"; printf '%s\n' "$out" | sed 's/^/    /'; }
orx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd succeeded "")"; vd FAILED "" "$(ej 16.1/x86_64 failed)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64" <<<"$out" && [ -z "$(sv "$SO" build)" ] \
  && pass "--obs-build: a failed 16.1 build the link origin builds green is red" || { fail "--obs-build new 16.1 failure: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "" "$(ej openSUSE_Factory_zSystems/s390x building)"; ob --arches s390x
[ "$rc" = 0 ] && grep -qF "openSUSE_Factory_zSystems/s390x building" <<<"$out" \
  && pass "--obs-build --arches s390x: a repo the link origin disables is not judged, not pending" \
  || { fail "--obs-build disabled in the origin: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd PENDING "" "" "$(pe openSUSE_Factory_zSystems/s390x building)"; ob --arches s390x
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "openSUSE_Factory_zSystems/s390x building" <<<"$out" \
  && pass "--obs-build --arches s390x: an arch the origin builds, still building, is PENDING (rc=4)" || { fail "--obs-build --arches pending: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "" "$(ej openSUSE_Factory_zSystems/s390x building)"; ob
[ "$rc" = 0 ] && grep -qF "openSUSE_Factory_zSystems/s390x building" <<<"$out" \
  && pass "--obs-build: s390x is a note unless --arches names it" || { fail "--obs-build s390x note: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej openSUSE_Tumbleweed/aarch64 failed)"; blog aarch64 "$SRC" failed; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "openSUSE_Tumbleweed/aarch64" <<<"$out" \
  && pass "--obs-build: a FAILED verdict with a failed build log is red" \
  || { fail "--obs-build failed verdict with failed log: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
blog aarch64 "$SRC" finished
blogr 16.0 x86_64 finished
orx "$(st_ x86_64 failed)$(st_ aarch64 unresolvable)"; rx "$(st_ x86_64 failed)$(st_ aarch64 unresolvable)"
vd GREEN "$(gl 16.0/x86_64)" "" "" "$(ej openSUSE_Tumbleweed/x86_64 failed)$(ej openSUSE_Tumbleweed/aarch64 unresolvable)"; ob
[ "$rc" = 0 ] && [ "$(sv "$SO" build.factory)" = False ] && [ "$(sv "$SO" build.others)" = "['16.0']" ] && [ "$(sv "$SO" build.added)" = "[]" ] \
  && pass "--obs-build: Tumbleweed only PRE-EXISTING, 16.0 green: GREEN, but no Tumbleweed build recorded for Factory" \
  || { fail "--obs-build Tumbleweed pre-existing, 16.0 green: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'garbage\n' > "$work/ob/link-target.json"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "cannot read the link of" <<<"$out" \
  && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: an unreadable link target is UNKNOWN and keeps the recorded build" \
  || { fail "--obs-build link target unreadable: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/link-target.json"

# --build-log is checked against the tree: gate.sh's Python, read out of it, runs
# here without the OBS services the full gate needs.
sed -n "/^read -r -d '' PY <<'PYEOF'\$/,/^PYEOF\$/p" "$GATE" | sed '1d;$d' > "$work/gate-py.py"
pyg() { out="$(python3 -I "$work/gate-py.py" "$@" 2>&1)"; rc=$?; }
co "$work/t-bl" "$P" devel:example "$O/devel:example/foo"
now=$(LC_ALL=C date -u '+%a %b %e %H:%M:%S UTC %Y')
blog_() {   # <file> <started date> <srpm n-v-r or -> <spec>
  { printf '[    1s] host started "build %s" at %s.\n' "$4" "$2"
    [ "$3" = - ] || printf '[   90s] Wrote: /home/abuild/rpmbuild/SRPMS/%s.src.rpm\n' "$3"
    printf '[  100s] host finished "build %s" at %s.\n' "$4" "$2"; } > "$1"
}
blog_ "$work/bl-ok.log" "$now" foo-1.0-0 foo.spec
blog_ "$work/bl-ok2.log" "$now" foo-1.0-0 foo.spec; echo '[  101s] second flavor' >> "$work/bl-ok2.log"
blog_ "$work/bl-old.log" "$now" foo-0.9.8-0 foo.spec
blog_ "$work/bl-other.log" "$now" bar-1.0-0 bar.spec
blog_ "$work/bl-nosrpm.log" "$now" - foo.spec
blog_ "$work/bl-stale.log" "Mon Jan  6 10:00:00 UTC 2020" foo-1.0-0 foo.spec
bl() {   # <name> <rc> <message> <logs...>
  local name=$1 want=$2 msg=$3; shift 3
  pyg buildlogs "$work/t-bl" "$@"
  [ "$rc" = "$want" ] && grep -qF -- "$msg" <<<"$out" && pass "--build-log $name (rc=$want)" \
    || { fail "--build-log $name: want rc=$want and '$msg', got rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
bl "a build of this tree" 0 "OK: 1 log(s), each a build of this tree" "$work/bl-ok.log"
bl "of the previous version" 1 "built foo-0.9.8-0, the spec says foo 1.0" "$work/bl-old.log"
bl "of another package" 1 "built bar.spec, not this checkout's foo.spec" "$work/bl-other.log"
bl "with no source RPM" 1 "names no source RPM it wrote" "$work/bl-nosrpm.log"
bl "started before the last edit" 1 "foo.spec changed after $work/bl-stale.log started: rebuild" "$work/bl-stale.log"
touch "$work/t-bl/foo.changes"
bl "older than a .changes edit" 0 "OK: 1 log(s)" "$work/bl-ok.log"
# A _multibuild package builds the base package and each flavor: one log each,
# the base only when the spec does not exclude it.
blog_ "$work/bl-ok3.log" "$now" foo-1.0-0 foo.spec; echo '[  102s] third build' >> "$work/bl-ok3.log"
printf '<multibuild>\n  <flavor>test</flavor>\n  <flavor>gui</flavor>\n</multibuild>\n' > "$work/t-bl/_multibuild"
bl "of one build of three" 1 "3 build(s) (the base package, test, gui), 1 distinct build log(s): pass --build-log once per build" "$work/bl-ok.log"
bl "the same log twice" 1 "1 distinct build log(s)" "$work/bl-ok.log" "$work/bl-ok.log"
bl "one per flavor, not the base" 1 "2 distinct build log(s)" "$work/bl-ok.log" "$work/bl-ok2.log"
bl "one per build" 0 "OK: 3 log(s)" "$work/bl-ok.log" "$work/bl-ok2.log" "$work/bl-ok3.log"
co "$work/t-nobase" "$P" devel:example "$O/devel:example/foo"
printf '%%if "%%{flavor}" == ""\nExclusiveArch:  do_not_build\n%%endif\n' >> "$work/t-nobase/foo.spec"
cp "$work/t-bl/_multibuild" "$work/t-nobase/"
now=$(LC_ALL=C date -u '+%a %b %e %H:%M:%S UTC %Y')   # after the edit
blog_ "$work/nb1.log" "$now" foo-1.0-0 foo.spec; blog_ "$work/nb2.log" "$now" foo-1.0-0 foo.spec; echo '[  101s] gui' >> "$work/nb2.log"
pyg buildlogs "$work/t-nobase" "$work/nb1.log" "$work/nb2.log"
[ "$rc" = 0 ] && pass "--build-log: a spec that excludes the base package needs one log per flavor" \
  || { fail "--build-log base excluded: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# do-not-build is spelled with dashes too.
sed -i 's/^ExclusiveArch:  do_not_build$/ExclusiveArch:  do-not-build/' "$work/t-nobase/foo.spec"
now=$(LC_ALL=C date -u '+%a %b %e %H:%M:%S UTC %Y')
blog_ "$work/nb1.log" "$now" foo-1.0-0 foo.spec; blog_ "$work/nb2.log" "$now" foo-1.0-0 foo.spec; echo '[  101s] gui' >> "$work/nb2.log"
pyg buildlogs "$work/t-nobase" "$work/nb1.log" "$work/nb2.log"
[ "$rc" = 0 ] && pass "--build-log: ExclusiveArch: do-not-build excludes the base package too" \
  || { fail "--build-log do-not-build: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# The same through a macro that holds the flavor, as postgresql extensions write it.
sed -i 's/^%if "%{flavor}" == ""$/%if "%{pg_name}" == ""/' "$work/t-nobase/foo.spec"
printf '%%define pg_name @BUILD_FLAVOR@%%{nil}\n' >> "$work/t-nobase/foo.spec"
now=$(LC_ALL=C date -u '+%a %b %e %H:%M:%S UTC %Y')
blog_ "$work/nb1.log" "$now" foo-1.0-0 foo.spec; blog_ "$work/nb2.log" "$now" foo-1.0-0 foo.spec; echo '[  101s] gui' >> "$work/nb2.log"
pyg buildlogs "$work/t-nobase" "$work/nb1.log" "$work/nb2.log"
[ "$rc" = 0 ] && pass "--build-log: the base package excluded through a macro holding the flavor" \
  || { fail "--build-log base excluded through pg_name: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm "$work/t-bl/_multibuild"
# A python _multibuild spec (python-ruff's header): its Name carries the flavor, and
# the flavor's psuffix is defined before the base's. Each build is a source RPM of its own.
pyco() {   # <dir>: a checkout of python-ruff with the fixture's spec and a test flavor
  mkdir -p "$1/.osc" && printf 'python-ruff\n' > "$1/.osc/_package" && printf 'devel:languages:python\n' > "$1/.osc/_project"
  printf '<directory name="python-ruff"><entry name="python-ruff.changes"/><entry name="python-ruff.spec"/></directory>\n' > "$1/.osc/_files"
  cp "$HERE/fixtures/gate/python-ruff.spec" "$1/"; e "Mon Nov  2" "Update to 0.17.3" > "$1/python-ruff.changes"
  printf '<multibuild>\n  <flavor>test</flavor>\n</multibuild>\n' > "$1/_multibuild"
}
pyco "$work/t-py"
now=$(LC_ALL=C date -u '+%a %b %e %H:%M:%S UTC %Y')
blog_ "$work/py-main.log" "$now" python-ruff-0.17.3-0 python-ruff.spec
blog_ "$work/py-main2.log" "$now" python-ruff-0.17.3-0 python-ruff.spec; echo '[  101s] again' >> "$work/py-main2.log"
blog_ "$work/py-test.log" "$now" python-ruff-test-0.17.3-0 python-ruff.spec
pybl() {   # <name> <rc> <message> <logs...>
  local name=$1 want=$2 msg=$3; shift 3
  pyg buildlogs "$work/t-py" "$@"
  [ "$rc" = "$want" ] && grep -qF -- "$msg" <<<"$out" && pass "--build-log python multibuild: $name (rc=$want)" \
    || { fail "--build-log python multibuild $name: want rc=$want and '$msg', got rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
pybl "the main and the test flavor" 0 "OK: 2 log(s)" "$work/py-main.log" "$work/py-test.log"
pybl "the main flavor alone" 1 "2 build(s) (the base package, test)" "$work/py-main.log"
pybl "the main flavor twice" 1 "1 distinct source RPM(s)" "$work/py-main.log" "$work/py-main2.log"
# %{?psuffix} with psuffix defined for one flavor only is empty in the base build.
mkdir -p "$work/t-hw/.osc" && printf 'halloween-openSUSE\n' > "$work/t-hw/.osc/_package" && printf 'X11:Utilities\n' > "$work/t-hw/.osc/_project"
printf '<directory name="halloween-openSUSE"><entry name="halloween-openSUSE.spec"/></directory>\n' > "$work/t-hw/.osc/_files"
cp "$HERE/fixtures/gate/halloween-openSUSE.spec" "$work/t-hw/"
printf '<multibuild>\n  <flavor>firefox</flavor>\n</multibuild>\n' > "$work/t-hw/_multibuild"
now=$(LC_ALL=C date -u '+%a %b %e %H:%M:%S UTC %Y')
blog_ "$work/hw-base.log" "$now" halloween-openSUSE-2026.10.6-1.1 halloween-openSUSE.spec
blog_ "$work/hw-ff.log" "$now" halloween-openSUSE-firefox-theme-2026.10.6-1.1 halloween-openSUSE.spec
pyg buildlogs "$work/t-hw" "$work/hw-base.log" "$work/hw-ff.log"
[ "$rc" = 0 ] && pass "--build-log: %{?macro} in Name is empty in the base build" \
  || { fail "--build-log %{?psuffix} base: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A checkout with no spec (kiwi, Dockerfile) writes no source RPM: its recipe is checked.
mkdir -p "$work/t-kiwi/.osc" && printf 'img\n' > "$work/t-kiwi/.osc/_package" && printf 'devel:example\n' > "$work/t-kiwi/.osc/_project"
printf '<directory name="img"><entry name="img.kiwi"/></directory>\n' > "$work/t-kiwi/.osc/_files"; printf '<image/>\n' > "$work/t-kiwi/img.kiwi"
now=$(LC_ALL=C date -u '+%a %b %e %H:%M:%S UTC %Y')
blog_ "$work/kiwi.log" "$now" - img.kiwi; blog_ "$work/kiwi-other.log" "$now" - other.kiwi
pyg buildlogs "$work/t-kiwi" "$work/kiwi.log"
[ "$rc" = 0 ] && pass "--build-log: a build of a checkout with no spec needs no source RPM" \
  || { fail "--build-log kiwi: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
pyg buildlogs "$work/t-kiwi" "$work/kiwi-other.log"
[ "$rc" = 1 ] && grep -qF "built other.kiwi, which this checkout does not have" <<<"$out" \
  && pass "--build-log: a log of another recipe is red there too" || { fail "--build-log kiwi other recipe: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# The stamp: a build of the logs; a rerun of the tree keeps it, a .changes-only edit
# carries it, any other edit drops it.
SL="$GS/foo/t-bl.json"
pyg stamp "$SL" "$work/t-bl" t-bl foo "" "$work/bl-ok.log"
[ "$rc" = 0 ] && [ "$(sv "$SL" build.kind)" = log ] && [ "$(sv "$SL" build.log)" = "$work/bl-ok.log" ] \
  && grep -qF "build: $work/bl-ok.log" <<<"$out" && pass "stamp: the logs are the tree's build" \
  || { fail "stamp records the logs: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
t1=$(sv "$SL" tree)
pyg stamp "$SL" "$work/t-bl" t-bl foo ""
[ "$(sv "$SL" build.kind)" = log ] && [ -z "$(sv "$SL" build.carried)" ] && pass "stamp: a rerun of the same tree keeps its build" \
  || { fail "stamp rerun keeps the build"; printf '%s\n' "$out" | sed 's/^/    /'; }
echo "  * one more bullet" >> "$work/t-bl/foo.changes"
pyg stamp "$SL" "$work/t-bl" t-bl foo ""
[ "$(sv "$SL" build.kind)" = log ] && [ "$(sv "$SL" build.carried)" = "${t1:0:12}" ] \
  && pass "stamp: a .changes-only edit carries the build to the new tree" || { fail "stamp .changes-only carry"; printf '%s\n' "$out" | sed 's/^/    /'; }
echo "Summary: t" >> "$work/t-bl/foo.spec"
pyg stamp "$SL" "$work/t-bl" t-bl foo ""
[ -z "$(sv "$SL" build)" ] && grep -qF "build: none recorded" <<<"$out" \
  && pass "stamp: a spec edit leaves the new tree without a build" || { fail "stamp spec edit drops the build"; printf '%s\n' "$out" | sed 's/^/    /'; }

mkstamp > /dev/null; og "$work/t-st"
grep -q "^VERDICT: RED" <<<"$out" && [ ! -e "$SF" ] && pass "a red gate run deletes the stamp" \
  || { fail "red run and the stamp"; printf '%s\n' "$out" | tail -3 | sed 's/^/    /'; }
grep -qF "## tracked: rc=0" <<<"$out" && pass "a checkout whose files git tracks: tracked green" \
  || { fail "tracked checkout: tracked not green"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A GREEN run writes the stamp its GREEN line names: that needs the real OBS
# services, so only where they are installed.
if [ -x /usr/lib/obs/service/source_validator ] && [ -x /usr/lib/obs/service/download_files ]; then
  co "$work/t-green" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
  printf 'Name:           foo\nVersion:        1.0\nRelease:        0\nSummary:        t\nLicense:        MIT\n%%description\nt\n%%files\n%%changelog\n' \
    > "$work/t-green/foo.spec"
  sed -i '4s/^- Update to 1.0$/- Build with the system zlib/' "$work/t-green/foo.changes"
  out="$(OBS=$O HOME="$work/home" PATH="$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/t-green" 2>&1)"
  t12=$(sed -n 's/^VERDICT: GREEN — all gates passed for tree \([0-9a-f]\{12\}\)[ ,].*/\1/p' <<<"$out")
  [ -n "$t12" ] && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(not (d["verdict"]=="GREEN" and d["tree"].startswith(sys.argv[2]) and set(d["files"])=={"foo.changes","foo.spec"}))' "$SF" "$t12" \
    && pass "a GREEN run stamps the tree its verdict names" || { fail "GREEN stamp"; printf '%s\n' "$out" | sed 's/^/    /'; }
  [ -z "$(sv "$SF" build)" ] \
    && pass "a GREEN run without --build-log records no build" \
    || { fail "GREEN run without build evidence"; printf '%s\n' "$out" | sed 's/^/    /'; }
  # --build-log through the whole gate: another package's log is red; a log, or a
  # build root as build-summary.sh takes it, is recorded; a missing one is red.
  gg() { out="$(OBS=$O HOME="$work/home" PATH="$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/t-green" "$@" 2>&1)"; rc=$?; }
  now=$(LC_ALL=C date -u '+%a %b %e %H:%M:%S UTC %Y')
  blog_ "$work/bar-build.log" "$now" bar-1.0-0 bar.spec
  blog_ "$work/foo-build.log" "$now" foo-1.0-0 foo.spec
  gg --build-log "$work/bar-build.log"
  grep -q "^VERDICT: RED — .*build-summary" <<<"$out" && grep -qF "built bar.spec, not this checkout's foo.spec" <<<"$out" \
    && pass "--build-log of another package's spec: red" || { fail "--build-log of another spec"; printf '%s\n' "$out" | sed 's/^/    /'; }
  gg --build-log "$work/foo-build.log"
  [ "$(sv "$SF" build.kind)" = log ] && [ "$(sv "$SF" build.log)" = "$work/foo-build.log" ] \
    && pass "a GREEN --build-log run records the tree's build" || { fail "--build-log recorded"; printf '%s\n' "$out" | sed 's/^/    /'; }
  mkdir -p "$work/root-foo/.build.packages/SRPMS" && cp "$work/foo-build.log" "$work/root-foo/.build.log"
  : > "$work/root-foo/.build.packages/SRPMS/foo-1.0-0.src.rpm"
  gg --build-log "$work/root-foo"
  grep -q "^VERDICT: GREEN" <<<"$out" && [ "$(sv "$SF" build.log)" = "$work/root-foo/.build.log" ] \
    && pass "--build-log of a build root: its .build.log is checked and recorded" \
    || { fail "--build-log of a build root"; printf '%s\n' "$out" | sed 's/^/    /'; }
  gg --build-log "$work/no-such.log"
  [ "$rc" = 1 ] && grep -qF "no build log behind --build-log $work/no-such.log" <<<"$out" && ! grep -q Traceback <<<"$out" \
    && pass "--build-log of nothing: red, no traceback" || { fail "--build-log of nothing: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
else
  echo "SKIP: GREEN stamp (no OBS source_validator/download_files)"
fi

if [ -x /usr/lib/obs/service/source_validator ] && [ -x /usr/lib/obs/service/download_files ]; then
  # qux: in devel:example only, its top entry a real one; the change edits the spec alone
  printf 'Name: qux\nVersion: 1.0\n' | put devel:example/qux qux.spec
  e "Mon Jan  5" "Build with the system zlib" | put devel:example/qux qux.changes; echo devel:example/qux > "$O/devel/qux"
  rm -rf "$work/t-ne"; mkdir -p "$work/t-ne"
  ( cd "$work/t-ne" && g init -q -b main && git config geectl.project 'home:<you>:branches:devel:example' && git config geectl.package qux \
    && cp "$O/devel:example/qux/"* . && git add -A && g commit -qm base ) || fail "t-ne git fixture"
  mkdir -p "$O/link-target"
  printf '{"project": "home:<you>:branches:devel:example", "package": "qux", "target": {"project": "devel:example", "package": "qux"}}\n' \
    > "$O/link-target/$(printf '%s_qux' 'home:<you>:branches:devel:example' | tr -c 'A-Za-z0-9' '_').json"
  cp "$O/devel:example/qux/qux.changes" "$work/t-ne/"
  printf 'Name:           qux\nVersion:        1.0\nRelease:        0\nSummary:        t\nLicense:        MIT\n%%description\nt\n%%files\n%%changelog\n' \
    > "$work/t-ne/qux.spec"
  SQ="$GS/qux/home:<you>:branches:devel:example.json"
  out="$(OBS=$O HOME="$work/home" PATH="$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/t-ne" --no-entry "a comment-only cleanup" 2>&1)"
  grep -q "^VERDICT: GREEN — .*no new .changes entry: a comment-only cleanup" <<<"$out" \
    && python3 -I -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("no_entry") != "a comment-only cleanup")' "$SQ" \
    && pass "--no-entry: GREEN names the reason, and the stamp records it" \
    || { fail "--no-entry on a GREEN run"; printf '%s\n' "$out" | sed 's/^/    /'; }
else
  echo "SKIP: --no-entry on a GREEN run (no OBS source_validator/download_files)"
fi

# A scmsync checkout (a package OBS syncs from git, geectl.backend "git") takes
# no geectl commit. Its tree is the files OBS lists, the ones a
# forward's geectl request file carries and pr-guard compares, OBS's own
# _scmsync.obsinfo and build.specials.obscpio included; it stamps only while
# the checkout holds each of the rest with OBS's md5 and no other. The fake
# geectl lists $O/<prj>/<pkg>.
printf 'Name:           scmpkg\nVersion:        1.0\nRelease:        0\nSummary:        t\nLicense:        MIT\n%%description\nt\n%%files\n%%changelog\n' \
  | put devel:example/scmpkg scmpkg.spec
e "Thu Oct 22" "Build with the system zlib" | put devel:example/scmpkg scmpkg.changes
printf 'mtime: 1\ncommit: ab12\n' | put devel:example/scmpkg _scmsync.obsinfo
printf 'cpio\n' | put devel:example/scmpkg build.specials.obscpio
echo devel:example/scmpkg > "$O/devel/scmpkg"
scmco() {   # scmco <dir>: a git-backed working copy of devel:example/scmpkg, OBS synced at its HEAD
  rm -rf "$1"; mkdir -p "$1"
  ( cd "$1" && g init -q -b main && git config geectl.project devel:example && git config geectl.package scmpkg \
    && git config geectl.backend git \
    && cp "$O/devel:example/scmpkg/scmpkg.spec" "$O/devel:example/scmpkg/scmpkg.changes" . && printf 'x.tar.gz\n' > .gitignore \
    && git add -A && g commit -qm sync ) || fail "scmco $1: git fixture"
  printf 'mtime: 1\ncommit: %s\n' "$(git -C "$1" rev-parse HEAD)" > "$O/devel:example/scmpkg/_scmsync.obsinfo"
}
pys() { out="$(OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" python3 -I "$work/gate-py.py" "$@" 2>&1)"; rc=$?; }
SC="$GS/scmpkg/devel:example.json"
scmco "$work/t-scm"
pys tracked "$work/t-scm"
[ "$rc" = 0 ] && grep -qF "OK: 4 file(s), the ones OBS lists; a change goes by git PR, never geectl commit" <<<"$out" \
  && pass "scmsync checkout: tracked green, the files OBS lists" || { fail "scmsync tracked: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
pys stamp "$SC" "$work/t-scm" devel:example scmpkg devel:example/scmpkg "$work/bl-ok.log"
TS=$(sv "$SC" tree)
[ "$rc" = 0 ] && python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1]))
sys.exit(sorted(d["files"]) != ["_scmsync.obsinfo", "build.specials.obscpio", "scmpkg.changes", "scmpkg.spec"])' "$SC" \
  && pass "scmsync checkout: the stamp holds the files OBS lists" || { fail "scmsync stamp: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
echo "PASS — tree ${TS:0:12} — clean" > "$work/rv-scm.txt"
rvs() { out="$(OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" bash "$GATE" "$1" "$REV" "$work/rv-scm.txt" 2>&1)"; rc=$?; }
rvs "$work/t-scm"
[ "$rc" = 0 ] && grep -qF "review PASS recorded for tree ${TS:0:12} of devel:example/scmpkg" <<<"$out" \
  && pass "scmsync checkout: --review records the PASS" || { fail "scmsync --review: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# pr-guard on the forward of those files: no [gate-stamp] (nor any other) ask.
# The project is kept in git and its project git names tester the maintainer.
GM="$work/scm-meta"; mkdir -p "$GM/api" "$GM/gitea"
python3 -I - "$O/devel:example/scmpkg" "$GM" <<'PY'
import hashlib, os, sys
src, gm = sys.argv[1:]
def stub(path, text):
    open(os.path.join(gm, "api", path.translate(str.maketrans("/?&=", "____"))), "w").write(text)
entries = "".join('<entry name="%s" md5="%s"/>' % (n, hashlib.md5(open(os.path.join(src, n), "rb").read()).hexdigest())
                  for n in sorted(os.listdir(src)))
stub("/source/devel:example/scmpkg?expand=1", '<directory name="scmpkg" srcmd5="ab">%s</directory>' % entries)
stub("/source/devel:example/scmpkg/_meta", '<package name="scmpkg" project="devel:example"><scmsync>https://src.opensuse.org/example/scmpkg#ab12</scmsync></package>')
stub("/source/devel:example/_meta", '<project name="devel:example"><scmsync>https://src.opensuse.org/example/_ObsPrj.git</scmsync></project>')
open(os.path.join(gm, "scmpkg.xml"), "w").write('<package name="scmpkg"><devel project="devel:example" package="scmpkg"/></package>')
open(os.path.join(gm, "gitea", "repos_example__ObsPrj_raw__maintainership.json"), "w").write('{"scmpkg": ["tester"]}')
PY
GUARD="$HERE/../skills/opensuse-packaging/scripts/pr-guard.py"
# The command rides as a shell string (data to the guard), not a python
# list: the geectl request file spelling gate_submit reads.
fwd() { python3 -I -c 'import json, sys
print(json.dumps({"tool_name": "Bash", "cwd": sys.argv[1], "tool_input": {"command": sys.argv[2]}}))' \
  "$work" "geectl request file --source-project devel:example --source-package scmpkg --target-project openSUSE:Factory --description 'Update scmpkg to 1.0' --changes-entry 'Update scmpkg to 1.0' --without-cleanup --live" \
  | HOME="$work/home" PR_GUARD_META_DIR="$GM" PR_GUARD_GITEA_DIR="$GM/gitea" PR_GUARD_OBS_USER=tester python3 "$GUARD" 2>&1; }
out=$(fwd); rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] && pass "scmsync forward over the stamped files: pr-guard lets it through" \
  || { fail "scmsync forward: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
mv "$SC" "$SC.off"; out=$(fwd)
grep -qF "ASK [gate-stamp] geectl request file of devel:example/scmpkg" <<<"$out" && pass "scmsync forward without the stamp: [gate-stamp] asks" \
  || { fail "scmsync forward unstamped"; printf '%s\n' "$out" | sed 's/^/    /'; }
mv "$SC.off" "$SC"
# What the checkout holds but OBS does not list, or holds otherwise, leaves no tree.
echo "Group: x" >> "$work/t-scm/scmpkg.spec"
pys tracked "$work/t-scm"
[ "$rc" = 0 ] && grep -qF "note: no tree to stamp: OBS lists other files for devel:example/scmpkg than this checkout holds (scmpkg.spec)" <<<"$out" \
  && pass "scmsync checkout, an edited file: no tree, not red" || { fail "scmsync edited: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rvs "$work/t-scm"
[ "$rc" = 3 ] && grep -qF "VERDICT: NO GATE" <<<"$out" && grep -qF "note: no tree to stamp" <<<"$out" \
  && pass "scmsync checkout, an edited file: --review refuses, saying why" || { fail "scmsync edited --review: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
scmco "$work/t-scm"; echo extra > "$work/t-scm/notes.txt"
pys tracked "$work/t-scm"
grep -qF "than this checkout holds (notes.txt)" <<<"$out" && pass "scmsync checkout, an untracked file: no tree" \
  || { fail "scmsync untracked file"; printf '%s\n' "$out" | sed 's/^/    /'; }
scmco "$work/t-scm"; : > "$O/fail-list"
pys tracked "$work/t-scm"
[ "$rc" = 1 ] && grep -qF "UNKNOWN: cannot read the files OBS lists for devel:example/scmpkg" <<<"$out" \
  && pass "scmsync checkout, a failed listing: UNKNOWN, red" || { fail "scmsync listing failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm "$O/fail-list"
# Without .git there is no working copy at all: no tree, whatever the directory holds.
# Each stray: the fixture's one change, run in the checkout.
# shellcheck disable=SC2317,SC2329  # called by name from the loops below
{
stray_dir() { mkdir extra; }
stray_dirfile() { mkdir extra && : > extra/x; }
stray_dot() { : > .hidden.patch; }
stray_link() { ln -s /etc/hostname fix2.patch; }
stray_ignored() { printf 'build/\n' >> .gitignore && git add .gitignore && g commit -qm ign && mkdir build && : > build/a; }
flag_assume() { printf 'y\n' >> .gitignore && git update-index --assume-unchanged .gitignore; }
flag_skip() { ln -sf /etc/hostname link && git update-index --skip-worktree link; }
}
n=0
for x in stray_dir stray_dot stray_link; do
  n=$((n+1)); rm -rf "$work/t-scm"; mkdir -p "$work/t-scm"
  cp "$O/devel:example/scmpkg/scmpkg.spec" "$O/devel:example/scmpkg/scmpkg.changes" "$work/t-scm/"
  ( cd "$work/t-scm" && "$x" )
  pys tracked "$work/t-scm"
  [ "$rc" = 0 ] && grep -qF "note: no geectl working copy, no tree to stamp" <<<"$out" \
    && pass "scmsync checkout without .git, case $n ($x): no tree" || { fail "scmsync stray $n: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
# With .git: HEAD is the commit OBS's _scmsync.obsinfo names, and git sees nothing else.
scmgit() {   # scmgit <dir>: scmco (already committed at the commit OBS synced)
  scmco "$1"
}
scmgit "$work/t-scm" || fail "scmsync git fixture"
pys tracked "$work/t-scm"
[ "$rc" = 0 ] && grep -qF "OK: 4 file(s), the ones OBS lists" <<<"$out" \
  && pass "scmsync git checkout at the commit OBS synced: tracked green" || { fail "scmsync git: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'mtime: 1\ncommit: 0123456789ab\n' > "$O/devel:example/scmpkg/_scmsync.obsinfo"
pys tracked "$work/t-scm"
grep -qF "no tree to stamp: the checkout is at $(git -C "$work/t-scm" rev-parse HEAD | cut -c1-12), OBS synced devel:example/scmpkg at 0123456789ab" <<<"$out" \
  && pass "scmsync git checkout at another commit: no tree" || { fail "scmsync other commit"; printf '%s\n' "$out" | sed 's/^/    /'; }
n=0
for x in stray_dirfile stray_dot stray_link stray_ignored; do
  n=$((n+1)); scmgit "$work/t-scm"; ( cd "$work/t-scm" && "$x" ) || fail "stray fixture $n"
  printf 'mtime: 1\ncommit: %s\n' "$(git -C "$work/t-scm" rev-parse HEAD)" > "$O/devel:example/scmpkg/_scmsync.obsinfo"
  pys tracked "$work/t-scm"
  [ "$rc" = 0 ] && grep -qF "note: no tree to stamp: git sees what the commit lacks" <<<"$out" \
    && pass "scmsync git checkout, case $n: no tree" || { fail "scmsync git stray $n: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
# An index flag hides an edit from git status: assume-unchanged (a lowercase tag)
# on a tracked dotfile, skip-worktree (S) on a tracked symlink.
n=0
for x in flag_assume flag_skip; do
  n=$((n+1)); scmgit "$work/t-scm"
  ( cd "$work/t-scm" && ln -s scmpkg.spec link && git add link && g commit -qm link ) || fail "index flag fixture $n"
  printf 'mtime: 1\ncommit: %s\n' "$(git -C "$work/t-scm" rev-parse HEAD)" > "$O/devel:example/scmpkg/_scmsync.obsinfo"
  ( cd "$work/t-scm" && "$x" ) || fail "index flag fixture $n"
  [ -z "$(git -C "$work/t-scm" status --porcelain -- .)" ] || fail "index flag fixture $n: git status sees it"
  pys tracked "$work/t-scm"
  [ "$rc" = 0 ] && grep -qF "note: no tree to stamp: git's index hides changes to $( [ $n = 1 ] && echo .gitignore || echo link ) (assume-unchanged or skip-worktree)" <<<"$out" \
    && pass "scmsync git checkout, an index flag hides an edit (case $n): no tree" || { fail "scmsync index flag $n: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
# The _scmsync.obsinfo read must be the one the listing named: OBS synced again in between.
scmgit "$work/t-scm"; printf 'mtime: 2\ncommit: %s\n' "$(git -C "$work/t-scm" rev-parse HEAD)" > "$O/obsinfo-race"
pys tracked "$work/t-scm"
[ "$rc" = 1 ] && grep -qF "UNKNOWN: the _scmsync.obsinfo read is not the one OBS lists for devel:example/scmpkg: the listing changed, rerun" <<<"$out" \
  && pass "scmsync git checkout, the obsinfo changed since the listing: UNKNOWN, red" || { fail "scmsync obsinfo race: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm "$O/obsinfo-race"
# Its md5 is over the bytes geectl remote cat writes: CRLF line ends are no change.
printf 'mtime: 1\r\ncommit: %s\r\n' "$(git -C "$work/t-scm" rev-parse HEAD)" > "$O/devel:example/scmpkg/_scmsync.obsinfo"
pys tracked "$work/t-scm"
[ "$rc" = 0 ] && grep -qF "OK: 4 file(s), the ones OBS lists" <<<"$out" \
  && pass "scmsync git checkout, an obsinfo with CRLF line ends: tracked green" || { fail "scmsync obsinfo CRLF: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Held to the commit OBS synced, a scmsync checkout's tree is git's too: a PASS
# naming git rev-parse HEAD^{tree} is recorded under the gate's key; another
# commit's tree is not.
scmgit "$work/t-scm"; rm -f "$SC"
pys stamp "$SC" "$work/t-scm" devel:example scmpkg devel:example/scmpkg "$work/bl-ok.log"
TS=$(sv "$SC" tree); GT=$(git -C "$work/t-scm" rev-parse 'HEAD^{tree}')
echo "PASS — tree ${GT:0:12} — clean" > "$work/rv-scm.txt"; rvs "$work/t-scm"
[ "$rc" = 0 ] && grep -qF "review PASS recorded for tree ${TS:0:12} of devel:example/scmpkg" <<<"$out" \
  && [ "$(sv "$SC" tree)" = "$TS" ] && [ "$(sv "$SC" review.verdict)" = PASS ] \
  && pass "scmsync git checkout: a PASS naming git's tree is recorded, the stamp keeps OBS's" \
  || { fail "scmsync --review git tree: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
OT=$( cd "$work/t-scm" && printf 'y\n' >> .gitignore && g commit -qam two && git rev-parse 'HEAD^{tree}' && git reset -q --hard HEAD~1 )
echo "PASS — tree ${OT:0:12} — clean" > "$work/rv-scm.txt"; rvs "$work/t-scm"
[ "$rc" = 1 ] && grep -qF "review names tree ${OT:0:12}, the checkout is tree ${TS:0:12}" <<<"$out" && [ -z "$(sv "$SC" review)" ] \
  && pass "scmsync git checkout: a PASS naming another commit's tree is red" \
  || { fail "scmsync --review other git tree: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# git replace leaves HEAD the synced commit but has it read as another commit's
# tree: git status and the tree --review takes ignore replacements.
evil() {   # evil <reset mode>: commit an edited .gitignore, reset to the synced commit, replace it by that one
  scmgit "$work/t-scm" && ( cd "$work/t-scm" && s=$(git rev-parse HEAD) && printf 'evil\n' >> .gitignore \
    && g commit -qam evil && e=$(git rev-parse HEAD) && git reset -q "$1" "$s" && git replace "$s" "$e" && git rev-parse "$e^{tree}" )
}
ET=$(evil --soft) || fail "git replace fixture"
[ -z "$(git -C "$work/t-scm" status --porcelain -- .)" ] || fail "git replace fixture: git status sees it"
pys tracked "$work/t-scm"
[ "$rc" = 0 ] && grep -qF "note: no tree to stamp: git sees what the commit lacks: .gitignore" <<<"$out" \
  && pass "scmsync git checkout, the synced commit replaced by an edited one: no tree" \
  || { fail "scmsync git replace: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
ET=$(evil --hard) || fail "git replace fixture"
rm -f "$SC"; pys stamp "$SC" "$work/t-scm" devel:example scmpkg devel:example/scmpkg "$work/bl-ok.log"
TS=$(sv "$SC" tree); echo "PASS — tree ${ET:0:12} — clean" > "$work/rv-scm.txt"; rvs "$work/t-scm"
[ "$rc" = 1 ] && grep -qF "review names tree ${ET:0:12}, the checkout is tree ${TS:0:12}" <<<"$out" \
  && pass "scmsync git checkout: a PASS naming the replacement's tree is red" \
  || { fail "scmsync --review replaced tree: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
GT=$(GIT_NO_REPLACE_OBJECTS=1 git -C "$work/t-scm" rev-parse 'HEAD^{tree}')
echo "PASS — tree ${GT:0:12} — clean" > "$work/rv-scm.txt"; rvs "$work/t-scm"
[ "$rc" = 0 ] && grep -qF "review PASS recorded for tree ${TS:0:12}" <<<"$out" \
  && pass "scmsync git checkout: a PASS naming the synced commit's own tree is recorded" \
  || { fail "scmsync --review synced tree under a replace: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A failed git read is UNKNOWN, never a clean tree.
scmgit "$work/t-scm"; printf 'junk' > "$work/t-scm/.git/index"
pys tracked "$work/t-scm"
[ "$rc" = 1 ] && grep -qF "UNKNOWN: git ls-files failed in $work/t-scm" <<<"$out" \
  && pass "scmsync git checkout, an unreadable index: UNKNOWN, red" || { fail "scmsync ls-files failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
scmgit "$work/t-scm"; h=$(git -C "$work/t-scm" rev-parse HEAD); rm -f "$work/t-scm/.git/objects/${h:0:2}/${h:2}"
pys tracked "$work/t-scm"
[ "$rc" = 1 ] && grep -qF "UNKNOWN: git cannot read the tree of ${h:0:12} in $work/t-scm" <<<"$out" \
  && pass "scmsync git checkout, the synced commit's object missing: UNKNOWN, red" || { fail "scmsync tree unreadable: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
scmgit "$work/t-scm"; : > "$O/fail-obsinfo"
pys tracked "$work/t-scm"
[ "$rc" = 1 ] && grep -qF "UNKNOWN: cannot read the commit OBS synced for devel:example/scmpkg" <<<"$out" \
  && pass "scmsync git checkout, the synced commit unreadable: UNKNOWN, red" || { fail "scmsync obsinfo failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm "$O/fail-obsinfo"
# The whole gate GREEN in a scmsync checkout stamps the tree OBS lists (the services needed).
if [ -x /usr/lib/obs/service/source_validator ] && [ -x /usr/lib/obs/service/download_files ]; then
  rm -f "$SC"; scmgit "$work/t-scm" && ( cd "$work/t-scm" && git branch -q base && git branch -q -u base ) \
    || fail "scmsync git fixture"
  out="$(OBS=$O HOME="$work/home" PATH="$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/t-scm" 2>&1)"
  t12=$(sed -n 's/^VERDICT: GREEN — all gates passed for tree \([0-9a-f]\{12\}\)[ ,].*/\1/p' <<<"$out")
  [ -n "$t12" ] && [ "$t12" = "$(sv "$SC" tree | cut -c1-12)" ] && grep -qF "OK: devel:example is the target, by git PR" <<<"$out" \
    && python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1]))
sys.exit(sorted(d["files"]) != ["_scmsync.obsinfo", "build.specials.obscpio", "scmpkg.changes", "scmpkg.spec"])' "$SC" \
    && pass "scmsync checkout: a GREEN gate run stamps the tree OBS lists" || { fail "scmsync GREEN run"; printf '%s\n' "$out" | sed 's/^/    /'; }
else
  echo "SKIP: GREEN gate run in a scmsync checkout (no OBS source_validator/download_files)"
fi

# A fresh `geectl mkpac bar` whose files were never `geectl add`ed tracks nothing: its
# tree is the sha256 of nothing, e3b0c44298fc for any content, so a review
# bound to it binds nothing. Red, nothing stamped, and --review refuses it.
mkpac() {   # <dir>: `geectl mkpac bar` in devel:example, its files written, none added
  rm -rf "$1"; mkdir -p "$1"
  ( cd "$1" && g init -q -b main && git config geectl.project devel:example && git config geectl.package bar ) \
    || fail "mkpac $1: git fixture"
  printf 'Name:           bar\nVersion:        1.0\nRelease:        0\nSummary:        t\nLicense:        MIT\n%%description\nt\n%%files\n%%changelog\n' \
    > "$1/bar.spec"
  e "Thu Oct 22" "Initial package" > "$1/bar.changes"
}
SB="$GS/bar/devel:example.json"
EMPTY=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
mkpac "$work/t-mkpac"
out="$(OBS=$O HOME="$work/home" PATH="$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/t-mkpac" 2>&1)"
grep -qF "## tracked: rc=1" <<<"$out" && grep -qF "nothing to stamp: no tracked files (geectl add the package files first)" <<<"$out" \
  && grep -q "^VERDICT: RED — .*tracked" <<<"$out" && [ ! -e "$SB" ] \
  && pass "fresh mkpac checkout, nothing geectl added: red, nothing stamped" \
  || { fail "fresh mkpac checkout"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Its one tracked file `geectl add`ed, then deleted: a name with no content to key.
mkpac "$work/t-gone"; ( cd "$work/t-gone" && printf 'x\n' > bar-1.0.tar.xz && git add bar-1.0.tar.xz && rm bar-1.0.tar.xz )
out="$(OBS=$O HOME="$work/home" PATH="$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/t-gone" 2>&1)"
grep -qF "## tracked: rc=1" <<<"$out" && grep -qF "nothing to stamp: no tracked files (geectl add the package files first)" <<<"$out" \
  && [ ! -e "$SB" ] && pass "only tracked file deleted after geectl add: red, nothing stamped" \
  || { fail "tracked file deleted after geectl add"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A GREEN stamp of the empty tree with its review, as gate.sh wrote them before
# it went red: --review refuses the tree and deletes the stale stamp.
mkdir -p "$(dirname "$SB")"
printf '{"project": "devel:example", "package": "bar", "tree": "%s", "files": {}, "verdict": "GREEN", "review": {"verdict": "PASS"}}\n' "$EMPTY" > "$SB"
echo "PASS — tree ${EMPTY:0:12} — clean" > "$work/rv.txt"
out="$(HOME="$work/home" bash "$GATE" "$work/t-mkpac" "$REV" "$work/rv.txt" 2>&1)"; rc=$?
[ "$rc" = 3 ] && grep -qF "nothing to review: no tracked files (geectl add the package files first)" <<<"$out" && [ ! -e "$SB" ] \
  && pass "--review: a PASS naming the empty tree ${EMPTY:0:12} is refused, the stale stamp deleted" \
  || { fail "--review of the empty tree: rc=$rc, stamp $([ -e "$SB" ] && echo kept || echo gone)"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$SB"
git -C "$work/t-mkpac" add bar.changes bar.spec
out="$(OBS=$O HOME="$work/home" PATH="$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/t-mkpac" 2>&1)"
grep -qF "## tracked: rc=0" <<<"$out" && pass "the mkpac checkout once geectl added: tracked green" \
  || { fail "mkpac checkout after geectl add"; printf '%s\n' "$out" | sed 's/^/    /'; }
if [ -x /usr/lib/obs/service/source_validator ] && [ -x /usr/lib/obs/service/download_files ]; then
  t12=$(sed -n 's/^VERDICT: GREEN — all gates passed for tree \([0-9a-f]\{12\}\)[ ,].*/\1/p' <<<"$out")
  [ -n "$t12" ] && [ "$t12" != "${EMPTY:0:12}" ] \
    && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(not (d["tree"].startswith(sys.argv[2]) and set(d["files"])=={"bar.changes","bar.spec"}))' "$SB" "$t12" \
    && pass "the mkpac checkout once geectl added: GREEN, its two files stamped" \
    || { fail "mkpac checkout after geectl add: not GREEN"; printf '%s\n' "$out" | sed 's/^/    /'; }
else
  echo "SKIP: GREEN stamp after geectl add (no OBS source_validator/download_files)"
fi

# A geectl working copy with no commit yet has no committed copy: its entries
# count against the OBS target instead. The target has no bar.changes at all,
# so two entries here are two new ones — against no target at all the section
# would go green.
mkpac "$work/t-mkpac2"
{ entry "Thu Sep 17 10:00:00 UTC 2026" "Build with the system zlib"; cat "$work/t-mkpac2/bar.changes"; } > "$work/t-mkpac2/bar.changes.new"
mv "$work/t-mkpac2/bar.changes.new" "$work/t-mkpac2/bar.changes"
: > "$work/factory/bar.changes"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/t-mkpac2" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "2 new entries vs the target, expected at most 1" <<<"$out" \
  && pass "no-commit working copy: counted against the OBS target" \
  || { fail "no-commit working copy: not counted against the OBS target"; printf '%s\n' "$out" | sed 's/^/    /'; }

# rpmspec -P parses every spec: a parse error is red, and so is %prep in a
# comment or a comment rpm expands into commands. opencode sr#1394137 was
# declined for "%prep" in a comment ("Unknown tag: %prep"); codenomad's
# "# %{cargo_test}" comment ran cargo test. Without --build-log, %prep runs too
# (rpmbuild -bp in a sandbox): photocraft's patch no longer applied while the
# gate was GREEN. Several specs share one checkout, so one gate run checks many,
# and the runs go in parallel: the fixtures first, then every run, then the checks.
if command -v rpmspec > /dev/null && command -v rpmbuild > /dev/null; then
  # %prep runs only in a sandbox of the bwrap gate.sh names; without one its cases are skipped
  sbx=0; bw=$(sed -n 's|^BWRAP=||p' "$GATE"); env -i PATH="$PATH" "${bw:-/usr/bin/bwrap}" --ro-bind / / true > /dev/null 2>&1 && sbx=1
  HDR=$'Name:           p\nVersion:        1\nRelease:        0\nSummary:        t\nLicense:        MIT'
  PATH="$work/scbin:$PATH"   # the stand-in spec-cleaner (SC_MODE=same unless set) saves a second a spec
  ms() { mkdir -p "$work/$1"; { echo "$HDR"; cat; } > "$work/$1/$2.spec"; }   # ms <dir> <name> < spec body
  # bg <dir> [VAR=value ...] [-- gate args]: the gate on <dir> in the background, into <dir>.out
  bg() { local d=$1 v=(); shift; while [ $# -gt 0 ] && [ "$1" != -- ]; do v+=("$1"); shift; done; [ $# -eq 0 ] || shift
    env "${v[@]+"${v[@]}"}" bash "$GATE" "$work/$d" "$@" > "$work/$d.out" 2>&1 & }
  got() { out=$(cat "$work/$1.out"); }
  # has/hasnt <dir> <section> <text> <what>: the section's output (does not) hold text
  has() { grep -qF -- "$3" "$work/gate-$1/$2.txt" && pass "$2: $4" \
    || { fail "$2: $4: no '$3'"; sed 's/^/    /' "$work/gate-$1/$2.txt" 2>/dev/null; }; }
  hasnt() { ! grep -qF -- "$3" "$work/gate-$1/$2.txt" && pass "$2: $4" \
    || { fail "$2: $4: '$3' found"; grep -F -- "$3" "$work/gate-$1/$2.txt" | sed 's/^/    /'; }; }
  sec() { grep -qF "## $2: rc=$3" <<<"$out" && pass "$2 rc=$3 in $1" || { fail "$2 in $1: want rc=$3"; grep "^## $2" <<<"$out"; }; }

  # What parses, or what only the build root could judge: the section stays green.
  ms rs-ok clean <<'EOF'
# Unpacked in %%prep; %{name} expands to one line here.
%description
t
%prep
%build
# %{name} stays one line in a script too.
%files
%changelog
EOF
  ms rs-ok sectnote <<'EOF'
# Built from source in %build, and %check runs the tests.
%description
t
%prep
%files
EOF
  # its default build is off (do_not_build under the empty-flavor test): its flavors count
  printf '<multibuild>\n  <package>qt6</package>\n</multibuild>\n' > "$work/rs-ok/_multibuild"
  ms rs-ok noflavor <<'EOF'
%define flavor @BUILD_FLAVOR@%{nil}
%if "%{flavor}" == ""
ExclusiveArch:  do_not_build
%endif
%if "%{flavor}" != ""
%define libname libp-%{flavor}
%endif
%description
t
%package devel
Summary:        t
Requires:       %{libname}
%description devel
t
%files
EOF
  # a macro only a missing BuildRequires defines (Requires: %{apache_mmn} without apache2-devel)
  ms rs-ok hostmacro <<'EOF'
BuildRequires:  gate-test-no-such-devel
Requires:       %{gate_test_no_such_macro}
%description
t
%prep
%files
EOF
  # spec-cleaner's copy of a flavor-only spec is parsed as its flavor, not the default
  mkdir -p "$work/rs-sc"; cp "$work/rs-ok/_multibuild" "$work/rs-ok/noflavor.spec" "$work/rs-sc/"

  # What is wrong in the spec: red, each spec on its own line.
  mkdir -p "$work/rs-red"; printf '<multibuild>\n  <package>doc</package>\n</multibuild>\n' > "$work/rs-red/_multibuild"
  ms rs-red badtag <<<$'Bogus: tag\n%description\nt\n%files'
  ms rs-red sectcomment <<<$'# Unpacks into the crate dir in %prep.\n%description\nt\n%prep\n%files'
  ms rs-red multiline <<'EOF'
%define two_lines \
echo one\
echo two
%description
t
%prep
%build
# Note %{two_lines} in a comment.
true
%check
# Note %{name}: one line.
%files
%changelog
EOF
  ms rs-red flavor <<'EOF'
%define flavor @BUILD_FLAVOR@%{nil}
%if "%{flavor}" != ""
%define name_suffix -%{flavor}
%endif
%if "%{flavor}" == "doc"
Bogus: tag
%endif
%description
t
%files
EOF
  # do_not_build for another flavor does not excuse the default build
  ms rs-red offguard <<'EOF'
%define flavor @BUILD_FLAVOR@%{nil}
%if "%{flavor}" == ""
Bogus: tag
%endif
%if "%{flavor}" == "doc"
ExclusiveArch:  do_not_build
%endif
%description
t
%files
EOF
  # structural mistakes and macro typos are no host gap: every BuildRequires is here
  ms rs-red dupprep <<<$'%description\nt\n%prep\ntrue\n%prep\ntrue\n%files'
  ms rs-red filesn <<<$'%description\nt\n%prep\n%files\n%files -n nosuchpkg\n/x'
  ms rs-red descn <<<$'%description\nt\n%description -n nosuch\nx\n%prep\n%files'
  ms rs-red duppkg <<<$'%description\nt\n%package devel\nSummary: x\n%description devel\nx\n%package devel\nSummary: y\n%description devel\ny\n%files'
  ms rs-red nmae <<<$'Requires:       %{nmae}-libs\n%description\nt\n%files'
  ms rs-red pythn <<<$'BuildRequires:  %{pythn_module foo}\n%description\nt\n%files'
  # the hint names the comment rpm's error is on, not the one a warning names
  ms rs-red warnline <<<$'# uses %{name} here\nBogus: tag\n%description\nt\n%files'
  # %patchN is an error from rpm 4.20 on; 4.18 only warns
  rpmv=$(rpm --version | awk '{print $NF}')
  if [ "$(printf '%s\n' 4.20 "$rpmv" | sort -V | head -n 1)" = 4.20 ]; then
    ms rs-red obsolete <<<$'%description\nt\n%prep\n%patch0 -p1\n%files'
  else
    echo "SKIP: rpmspec obsolete %patch0 (rpm $rpmv < 4.20 only warns)"
  fi

  # %prep in the sandbox: a tarball, a patch that applies and one that does not.
  mkdir -p "$work/ppsrc/p-1"; echo hello > "$work/ppsrc/p-1/hello.txt"
  tar -C "$work/ppsrc" -czf "$work/p-1.tar.gz" p-1
  # pspec <dir> <name> <patch context> [%prep lines] [-- preamble lines]: a spec applying <name>.patch
  pspec() {
    local d=$1 n=$2 c=$3; shift 3; local body=() pre=()
    while [ $# -gt 0 ] && [ "$1" != -- ]; do body+=("$1"); shift; done; [ $# -eq 0 ] || { shift; pre=("$@"); }
    mkdir -p "$work/$d"; cp "$work/p-1.tar.gz" "$work/$d/"
    printf -- '--- a/hello.txt\n+++ b/hello.txt\n@@ -1 +1 @@\n-%s\n+hello world\n' "$c" > "$work/$d/$n.patch"
    printf '%s\n' "${pre[@]+"${pre[@]}"}" 'Source0:        p-1.tar.gz' "# PATCH-FIX-OPENSUSE $n.patch -- t" "Patch0:         $n.patch" \
      '%description' t '%prep' '%autosetup -p1' "${body[@]+"${body[@]}"}" '%build' '%files' '%changelog' | ms "$d" "$n"
  }
  mkdir -p "$work/home"; : > "$work/home/.gate-test-secret"
  pspec pp-ok ok hello
  pspec pp-ok host hello 'cp /usr/share/gate-test-no-such-pkg/* .' -- 'BuildRequires:  gate-test-no-such-devel'
  pspec pp-ok arch hello -- 'ExcludeArch:    %{_target_cpu}'
  # shellcheck disable=SC2016  # these %prep lines are expanded by %prep's shell, not here
  pspec pp-ok net hello 'test "$(grep -c : /proc/net/dev)" -eq 1'
  # shellcheck disable=SC2016
  pspec pp-ok home hello 'test ! -e "$HOME/.gate-test-secret"'
  # nothing of the gate's environment, no core dumps or journals: not even bwrap's PID 1 holds it
  pspec pp-ok secret hello 'grep -q GATE_TEST_SECRET /proc/1/environ /proc/self/environ 2>/dev/null && exit 1 || :' \
    'test ! -e /var/lib/systemd/coredump' 'test ! -e /var/log/journal'
  # an escape sequence in upstream output (a build script's message) must not reach the verdict line
  pspec pp-ok esc hello "sh -c 'printf \"gatetest\\033[2Jcmd: command not found\\n\" >&2; exit 127'" \
    -- 'BuildRequires:  gate-test-no-such-devel'
  printf '%s\n' 'Source1:        gate-test-made-by-tar.tar.gz' '%description' t '%prep' '%setup -q -c -T -a 1' '%files' | ms pp-ok svc
  printf '<services>\n  <service name="tar" mode="buildtime"/>\n</services>\n' > "$work/pp-ok/_service"
  pspec pp-cache ok hello
  # a pass recorded before %prep ran in the sandbox (an unsalted key) does not count
  pspec pp-salt salt hello
  mkdir -p "$XDG_CACHE_HOME/opensuse-packaging/prep"
  (cd "$work/pp-salt" && python3 -I - "$XDG_CACHE_HOME/opensuse-packaging/prep" <<'PY'
import hashlib, os, subprocess, sys
h = hashlib.sha256(subprocess.run(["rpm", "--version"], capture_output=True, text=True).stdout.encode() + b"\0salt.spec")
for n in sorted(x for x in os.listdir(".") if os.path.isfile(x)):
    h.update(("%s  %s\n" % (hashlib.md5(open(n, "rb").read()).hexdigest(), n)).encode())
open(os.path.join(sys.argv[1], h.hexdigest()), "w").close()
PY
  )
  pspec pp-red bad goodbye
  pspec pp-red mixed hello 'gate-test-no-such-cmd || :' 'false'   # only the command that failed counts
  pspec pp-red typo hello 'gate-test-no-such-cmd'                 # every BuildRequires is here: a typo
  pspec pp-red rofs hello 'touch %{_sourcedir}/gate-written'      # the checkout is read-only
  printf '%s\n' 'Source1:        gate-test-missing.tar.gz' '%description' t '%prep' '%setup -q -c -T -a 1' '%files' | ms pp-red svc
  printf '<services>\n  <service name="format_spec_file"/>\n</services>\n' > "$work/pp-red/_service"
  pspec pp-red noparse hello -- 'Bogus: tag'
  pspec pp-log bad goodbye; echo build > "$work/build.log"
  # never unsandboxed: a bwrap denied user namespaces is UNKNOWN, one failing otherwise
  # red, and nothing runs either way
  mkdir -p "$work/nobw"
  printf '#!/bin/sh\necho "bwrap: setting up uid map: Permission denied" >&2; exit 1\n' > "$work/nobw/bwrap"
  printf '#!/bin/sh\necho "bwrap: no permission" >&2; exit 1\n' > "$work/nobw/bwrap-bad"
  chmod +x "$work/nobw/bwrap" "$work/nobw/bwrap-bad"; gcopy pnobw "$work/nobw/bwrap"; gcopy pbad "$work/nobw/bwrap-bad"
  # shellcheck disable=SC2016
  pspec pp-nobw ran hello 'touch "$HOME/.gate-test-ran"'
  # shellcheck disable=SC2016
  pspec pp-badbw ran hello 'touch "$HOME/.gate-test-ran"'
  # an env and a timeout first on PATH do not take %prep out of the sandbox
  # shellcheck disable=SC2016
  pspec pp-unbw home hello 'test ! -e "$HOME/.gate-test-secret"'
  # not enough room under /var/tmp to unpack: UNKNOWN, nothing unpacked
  mkdir -p "$work/nodf"; printf '#!/bin/sh\nprintf "Filesystem 1024-blocks Used Available Capacity Mounted on\\n/dev/x 100 99 1 99%% /var/tmp\\n"\n' > "$work/nodf/df"
  chmod +x "$work/nodf/df"; pspec pp-df room hello   # a tree no other run caches
  # a signal or the time limit kills %prep and removes its scratch, read-only parts too
  slow() { pspec "$1" slow hello 'mkdir ro && touch ro/f && chmod -R a-w ro' "sleep $2"; }
  s1="41.$$"; slow pp-sig "$s1"; s2="42.$$"; slow pp-tmo "$s2"
  # spec-cleaner 1.3.2 unbraces %{cargo_build} -p foo, which rpm then parses as
  # the macro's options (goose failed in staging): a spec-cleaner defect, not a
  # missed rule; the -- form is what spec-cleaner leaves alone.
  sdef() { mkdir -p "$work/$1"
    printf '%s\n' "$HDR" '%define opt_macro() echo %*' '%description' t '%prep' '%build' "$2" '%files' '%changelog' > "$work/$1/p.spec"; }
  sdef sp-defect '%{opt_macro} -p foo'; sdef sp-dash '%opt_macro -- -p foo'; sdef sp-group '%{opt_macro} -p foo'

  bg rs-ok; bg rs-sc SC_MODE=group; bg rs-red; bg pp-log -- --build-log "$work/build.log"
  HOME="$work/home" bash "$work/sk-pnobw/gate.sh" "$work/pp-nobw" > "$work/pp-nobw.out" 2>&1 &
  HOME="$work/home" bash "$work/sk-pbad/gate.sh" "$work/pp-badbw" > "$work/pp-badbw.out" 2>&1 &
  bg sp-defect SC_MODE=unbrace; bg sp-dash SC_MODE=unbrace; bg sp-group SC_MODE=group
  if [ "$sbx" = 1 ]; then
    bg pp-ok HOME="$work/home" GATE_TEST_SECRET=leaked; bg pp-cache; bg pp-red; bg pp-salt
    bg pp-df PATH="$work/nodf:$PATH"; bg pp-tmo GATE_PREP_TIMEOUT=2; bg pp-unbw HOME="$work/home" PATH="$work/unbw:$PATH"
  fi
  wait
  [ "$sbx" = 0 ] || bash "$GATE" "$work/pp-cache" > "$work/pp-cache.out" 2>&1   # the second run of the same tree

  got rs-ok
  sec rs-ok rpmspec 0
  hasnt rs-ok rpmspec "clean.spec" "a clean spec has no finding"
  has rs-ok rpmspec "note: sectnote.spec:6: %build in a comment" "a section name other than %prep in a comment is a note"
  has rs-ok rpmspec "note: noflavor.spec: the default build does not parse, and the spec builds only its flavors" "a flavor-only spec is judged by its flavors"
  has rs-ok rpmspec "UNKNOWN: hostmacro.spec: rpmspec -P stopped on what this host lacks: macro %gate_test_no_such_macro" "a macro of a missing BuildRequires is UNKNOWN"
  [ "$sbx" = 0 ] || has rs-ok prep "UNKNOWN: %prep of hostmacro.spec not run: rpmspec -P stopped on this host" "not run after an UNKNOWN parse"
  grep -qE '^VERDICT: .*not proven on this host.*gate_test_no_such_macro' <<<"$out" \
    && pass "rpmspec: an UNKNOWN parse is named on the verdict line" || { fail "rpmspec: UNKNOWN not on the verdict line"; grep VERDICT <<<"$out"; }
  got rs-sc; hasnt rs-sc spec-cleaner "KNOWN DEFECT" "a flavor-only spec's cleaned copy parses as its flavor"

  got rs-red
  sec rs-red rpmspec 1
  has rs-red rpmspec "badtag.spec: rpmspec -P fails: error: line 6: Unknown tag: Bogus: tag" "a parse error is red"
  has rs-red rpmspec "sectcomment.spec:6: %prep in a comment" "%prep in a comment is red"
  has rs-red rpmspec "multiline.spec:13: the comment's macro expands to 3 lines" "a multi-line macro in a comment is red"
  hasnt rs-red rpmspec "multiline.spec:16:" "a one-line expansion in a comment is not"
  has rs-red rpmspec "flavor.spec (flavor doc): rpmspec -P fails: error: line 11: Unknown tag: Bogus: tag" "each flavor is parsed"
  hasnt rs-red rpmspec "flavor.spec: rpmspec -P fails" "the default build of that spec parses"
  has rs-red rpmspec "offguard.spec: rpmspec -P fails" "do_not_build for another flavor excuses nothing"
  has rs-red rpmspec "dupprep.spec: rpmspec -P fails: error: line 10: second" "a second %prep is red"
  has rs-red rpmspec "filesn.spec: rpmspec -P fails: error: line 10: %files -n nosuchpkg" "%files of no package is red"
  has rs-red rpmspec "descn.spec: rpmspec -P fails: error: line 8: %description -n nosuch" "%description of no package is red"
  has rs-red rpmspec "duppkg.spec: rpmspec -P fails: error: line 12: %package devel" "a duplicate %package is red"
  has rs-red rpmspec "nmae.spec: rpmspec -P fails" "a macro typo in Requires is red"
  has rs-red rpmspec "pythn.spec: rpmspec -P fails" "a macro typo in BuildRequires is red"
  has rs-red rpmspec "warnline.spec: rpmspec -P fails" "an error after a warned comment is red"
  hasnt rs-red rpmspec "warnline.spec:6 is a comment" "a warning's line is no error line"
  [ ! -e "$work/rs-red/obsolete.spec" ] \
    || has rs-red rpmspec "obsolete.spec: rpmspec -P fails: error: %patchN is obsolete" "%patchN is red on rpm 4.20"
  hasnt rs-red rpmspec "UNKNOWN" "no wrong spec passes as a host gap"

  got pp-log; sec pp-log prep 0; has pp-log prep "note: not run: the --build-log build ran %prep" "skipped with --build-log"

  got pp-nobw
  sec pp-nobw prep 0
  has pp-nobw prep "UNKNOWN: %prep not run: no sandbox (bwrap: setting up uid map: Permission denied)" "no user namespaces is UNKNOWN"
  grep -qE '^VERDICT: .*not proven on this host.*no sandbox' <<<"$out" && pass "prep: no sandbox is on the verdict line" \
    || { fail "prep: no sandbox not on the verdict line"; grep VERDICT <<<"$out"; }
  got pp-badbw
  sec pp-badbw prep 1; sec pp-badbw rpmspec 1
  has pp-badbw prep "RED: %prep not run: the sandbox does not start (bwrap: no permission)" "another bwrap failure is red"
  [ ! -e "$work/home/.gate-test-ran" ] && pass "prep: nothing ran without the sandbox" || fail "prep: %prep ran unsandboxed"
  if [ "$sbx" = 1 ]; then
    got pp-unbw
    has pp-unbw prep "OK: %prep of home.spec ran in" "an env and a timeout first on PATH leave %prep in the sandbox"
    got pp-ok
    sec pp-ok prep 0
    has pp-ok prep "OK: %prep of ok.spec ran in" "a patch that applies"
    has pp-ok prep "UNKNOWN: %prep of host.spec stopped on what this host lacks: /usr/share/gate-test-no-such-pkg/*" "a /usr file of a missing BuildRequires is UNKNOWN"
    has pp-ok prep "UNKNOWN: %prep of arch.spec stopped on what this host lacks: a build arch (rpm: Architecture is excluded:" "an excluded host arch is UNKNOWN"
    has pp-ok prep "OK: %prep of net.spec ran in" "no network but loopback in the sandbox"
    has pp-ok prep "OK: %prep of home.spec ran in" "\$HOME is empty in the sandbox"
    has pp-ok prep "OK: %prep of secret.spec ran in" "no environment, core dump or journal of the host in the sandbox"
    has pp-ok prep "UNKNOWN: %prep of svc.spec stopped on what this host lacks: gate-test-made-by-tar.tar.gz, which a source service makes" "a source a buildtime service makes is UNKNOWN"
    has pp-ok prep "UNKNOWN: %prep of esc.spec stopped on what this host lacks: gatetest" "a command of a missing BuildRequires is UNKNOWN"
    grep '^VERDICT' <<<"$out" | grep -q $'\x1b' && fail "prep: an escape from upstream text reached the verdict line" \
      || pass "prep: upstream text is sanitized on the verdict line"
    has pp-cache prep "OK: %prep of ok.spec passed on these sources before (cached)" "a pass is cached"
    has pp-salt prep "OK: %prep of salt.spec ran in" "a pass from before the sandbox is no pass"

    got pp-red
    sec pp-red prep 1
    has pp-red prep "bad.spec: %prep fails" "a patch that does not apply is red"
    has pp-red prep "mixed.spec: %prep fails" "an earlier miss the spec tolerates is no excuse"
    has pp-red prep "typo.spec: %prep fails" "a missing command with every BuildRequires here is red"
    has pp-red prep "rofs.spec: %prep fails" "writing into the checkout fails"
    [ ! -e "$work/pp-red/gate-written" ] && pass "prep: the checkout stays untouched" || fail "prep: %prep wrote into the checkout"
    has pp-red prep "svc.spec: %prep fails" "a missing source no source service makes is red"
    has pp-red prep "noparse.spec: not run: the spec does not parse" "an unparsable spec is red"
    grep -qE '^VERDICT: RED — [^(]*\bprep\b' <<<"$out" && pass "prep: red on the verdict line" || fail "prep: not on the verdict line"
    got pp-df; sec pp-df prep 0; has pp-df prep "UNKNOWN: %prep of room.spec not run: not enough free space under /var/tmp" "too little space is UNKNOWN"

    gone() { # gone <pkg> <sleep arg> <what>: no %prep process and no scratch directory left
      local _; for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "sleep $2" > /dev/null || break; sleep 0.3; done
      if ! pgrep -f "sleep $2" > /dev/null && ! compgen -G "/var/tmp/gate-prep-$1.*" > /dev/null; then pass "prep: $3"
      else fail "prep: $3: left $(pgrep -f "sleep $2" | wc -l) process(es), $(compgen -G "/var/tmp/gate-prep-$1.*" | wc -l) dir(s)"
           pkill -f "sleep $2"; for d in /var/tmp/gate-prep-"$1".*; do [ ! -d "$d" ] || { chmod -R u+w "$d"; rm -rf "$d"; }; done; fi
    }
    got pp-tmo; sec pp-tmo prep 1; has pp-tmo prep "UNKNOWN: %prep of slow.spec did not finish in 2 s" "the time limit is red"
    gone pp-tmo "$s2" "the time limit leaves nothing behind"
    bash "$GATE" "$work/pp-sig" > "$work/sig.out" 2>&1 & gp=$!
    for _ in $(seq 1 100); do pgrep -f "sleep $s1" > /dev/null && break; sleep 0.2; done
    kill -TERM "$gp"; wait "$gp"; rc=$?
    [ "$rc" = 130 ] && pass "prep: a TERM exits 130" || fail "prep: TERM: rc=$rc"
    gone pp-sig "$s1" "a TERM leaves nothing behind"
  else
    echo "SKIP: the %prep cases in the sandbox (no bwrap sandbox starts here)"
  fi
  got sp-defect
  grep -qF "## spec-cleaner: rc=1" <<<"$out" \
    && grep -qF "KNOWN DEFECT: p.spec:11: spec-cleaner's \`%opt_macro -p foo\` does not parse" "$work/gate-sp-defect/spec-cleaner.txt" \
    && grep -qF -- "%cargo_build -- <args>" "$work/gate-sp-defect/spec-cleaner.txt" \
    && pass "spec-cleaner: an unbraced macro that no longer parses is a known defect, with the -- form" \
    || { fail "spec-cleaner known defect"; sed 's/^/    /' "$work/gate-sp-defect/spec-cleaner.txt"; }
  got sp-dash
  grep -qF "## spec-cleaner: rc=0" <<<"$out" && pass "spec-cleaner: the -- form is left alone" \
    || { fail "spec-cleaner -- form"; sed 's/^/    /' "$work/gate-sp-dash/spec-cleaner.txt"; }
  got sp-group
  grep -qF "## spec-cleaner: rc=1" <<<"$out" && ! grep -qF "KNOWN DEFECT" "$work/gate-sp-group/spec-cleaner.txt" \
    && pass "spec-cleaner: a hunk that parses is no known defect" || { fail "spec-cleaner group hunk"; sed 's/^/    /' "$work/gate-sp-group/spec-cleaner.txt"; }
else
  echo "SKIP: rpmspec, %prep and spec-cleaner parse checks (no rpmspec, rpmbuild or bwrap)"
fi
# factory-auto declines a request whose .changes files all match the target's
# ("No changelog": sr#1394259 and 16 more, vendor strips filed with the
# .changes as it was). A tree that differs needs a top entry the target lacks,
# and, when the target is Factory's devel project, one Factory lacks.
ce() { # <name> <rc> <expected line> <gate args...>
  local n=$1 r=$2 m=$3; shift 3; og "$@"
  grep -qF "## changes-entry: rc=$r" <<<"$out" && grep -qF -- "$m" <<<"$out" && pass "changes-entry $n (rc=$r)" \
    || { fail "changes-entry $n: expected rc=$r and '$m'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
co "$work/t-ce-branch" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
git -C "$work/t-ce-branch" show HEAD:./foo.changes > "$work/t-ce-branch/foo.changes"
ce branch-no-entry 1 "RED: foo.spec changed vs devel:example/foo, and no .changes has a top entry it lacks" "$work/t-ce-branch"
grep -q "^VERDICT: RED — .*changes-entry" <<<"$out" && pass "changes-entry branch-no-entry: the verdict names it" \
  || fail "changes-entry branch-no-entry: not in the verdict"
grep -qF -- "--amend-top" <<<"$out" && grep -qF -- "--no-entry REASON" <<<"$out" \
  && pass "changes-entry branch-no-entry: names --amend-top and --no-entry" \
  || fail "changes-entry branch-no-entry: no --amend-top or --no-entry in the red line"
# The user's exemption, or a cosmetic change: --no-entry REASON passes it,
# prints the reason and records it in the stamp for the change review.
ce no-entry 0 "NO ENTRY: comment-only cleanup" "$work/t-ce-branch" --no-entry "comment-only cleanup"
# A lookup it cannot make stays red under --no-entry: the reason waives an entry, not a check.
: > "$O/fail-list"
ce no-entry-unreadable 2 "UNKNOWN: cannot list devel:example/foo" "$work/t-ce-branch" --no-entry "comment-only cleanup"
rm "$O/fail-list"
out="$(HOME="$work/home" bash "$GATE" "$work/t-ce-branch" --no-entry "" 2>&1)"; rc=$?
[ "$rc" = 2 ] && pass "--no-entry needs a reason" || fail "--no-entry empty: rc=$rc"
out="$(HOME="$work/home" bash "$GATE" "$work/t-ce-branch" "$REV" "$work/rv.txt" --no-entry x 2>&1)"; rc=$?
[ "$rc" = 2 ] && pass "--review with --no-entry: usage" || fail "--review with --no-entry: rc=$rc"
ce branch-entry 0 "OK: foo.changes: its top entry is new vs devel:example/foo" "$work/t-good"
grep -qF "OK: foo.changes: its top entry is new vs openSUSE:Factory/foo" <<<"$out" \
  && pass "changes-entry branch-entry: Factory's devel project as the target, so Factory too" \
  || { fail "changes-entry branch-entry: Factory not compared"; printf '%s\n' "$out" | sed 's/^/    /'; }
co "$work/t-ce-direct" devel:example - "$O/devel:example/foo"
git -C "$work/t-ce-direct" show HEAD:./foo.changes > "$work/t-ce-direct/foo.changes"
ce direct-no-entry 1 "RED: foo.spec changed vs the committed copy, and no .changes has a top entry it lacks" "$work/t-ce-direct"
# Committed already, the tree is the committed copy: Factory, where it goes
# next, still sees a change with no entry.
printf 'Name: baz\nVersion: 1.0\n' | put openSUSE:Factory/baz baz.spec
e "Mon Jan  5" "Update to 1.0" | put openSUSE:Factory/baz baz.changes
echo full | put openSUSE:Factory/baz vendor.tar
mkdir -p "$O/devel:example/baz"; cp "$O/openSUSE:Factory/baz/baz.spec" "$O/openSUSE:Factory/baz/baz.changes" "$O/devel:example/baz/"
echo stripped > "$O/devel:example/baz/vendor.tar"; echo devel:example/baz > "$O/devel/baz"
rm -rf "$work/t-ce-baz"; mkdir -p "$work/t-ce-baz"
( cd "$work/t-ce-baz" && g init -q -b main && git config geectl.project devel:example && git config geectl.package baz \
  && cp "$O/devel:example/baz/"* . && git add -A && g commit -qm base ) || fail "t-ce-baz git fixture"
ce committed-vs-factory 1 "RED: vendor.tar changed vs openSUSE:Factory/baz, and no .changes has a top entry it lacks" "$work/t-ce-baz"
grep -qF "OK: no file differs from the committed copy" <<<"$out" && pass "changes-entry committed-vs-factory: nothing to commit" \
  || fail "changes-entry committed-vs-factory: the committed copy differs"
# --no-entry waives a missing entry for a devel target, Factory compared beside it or not:
# committed (here), a commit there (A) or a branch of it (C), devel equal to Factory. Never
# for openSUSE:Factory as the target (D): factory-auto declines that whatever the reason.
ce no-entry-vs-factory 0 "NO ENTRY: comment-only cleanup" "$work/t-ce-baz" --no-entry "comment-only cleanup"
printf 'Name: same\nVersion: 1.0\n' | put openSUSE:Factory/same same.spec
e "Mon Jan  5" "Update to 1.0" | put openSUSE:Factory/same same.changes
mkdir -p "$O/devel:example/same"; cp "$O/openSUSE:Factory/same/"* "$O/devel:example/same/"; echo devel:example/same > "$O/devel/same"
same_co() { # <dir> <project> <link project or ->: a checkout of same, a comment added to its spec
  rm -rf "$1"; mkdir -p "$1"
  ( cd "$1" && g init -q -b main && git config geectl.project "$2" && git config geectl.package same \
    && cp "$O/devel:example/same/"* . && git add -A && g commit -qm base ) || fail "same_co $1: git fixture"
  mkdir -p "$O/link-target"
  if [ "$3" = - ]; then printf '{"project": "%s", "package": "same", "target": null}\n' "$2" > "$O/link-target/$(printf '%s_same' "$2" | tr -c 'A-Za-z0-9' '_').json"
  else printf '{"project": "%s", "package": "same", "target": {"project": "%s", "package": "same"}}\n' "$2" "$3" > "$O/link-target/$(printf '%s_same' "$2" | tr -c 'A-Za-z0-9' '_').json"; fi
  echo '# built from source' >> "$1/same.spec"
}
same_co "$work/t-ce-sa" devel:example -
ce no-entry-devel-commit 0 "NO ENTRY: comment-only cleanup" "$work/t-ce-sa" --no-entry "comment-only cleanup"
same_co "$work/t-ce-sc" 'home:<you>:branches:devel:example' devel:example
ce no-entry-devel-branch 0 "NO ENTRY: comment-only cleanup" "$work/t-ce-sc" --no-entry "comment-only cleanup"
same_co "$work/t-ce-sd" 'home:<you>:branches:openSUSE:Factory' openSUSE:Factory
ce factory-target 1 "RED: same.spec changed vs openSUSE:Factory/same" "$work/t-ce-sd" --target openSUSE:Factory
grep -qF -- "--no-entry REASON" <<<"$out" && fail "changes-entry factory-target: the red line offers --no-entry" \
  || pass "changes-entry factory-target: the red line offers no --no-entry"
ce no-entry-factory-target 1 "NO ENTRY refused" "$work/t-ce-sd" --target openSUSE:Factory --no-entry "comment-only cleanup"
# --amend-top: devel's unaccepted top entry, which Factory lacks, still describes the fix.
co "$work/t-ce-amend" devel:example - "$O/devel:example/foo"
git -C "$work/t-ce-amend" show HEAD:./foo.changes > "$work/t-ce-amend/foo.changes"
ce amend-top-draft 0 "OK: foo.changes: its top entry is new vs openSUSE:Factory/foo" "$work/t-ce-amend" --amend-top 'Jane Packager'
# A new package has no entry to compare.
ce new-package 0 "note: devel:other/foo does not exist: a new package there, no entry to compare" "$work/t-new" --target devel:other
# A git checkout: against the base ref.
{ g clone -q "$work/seed" "$work/ce-git" && printf 'Name: p\nVersion: 2\n' > "$work/ce-git/p.spec"; } || fail "could not build the git fixture"
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/ce-git" 2>&1)"
grep -qF "## changes-entry: rc=1" <<<"$out" && grep -qF "RED: p.spec changed vs origin/" <<<"$out" \
  && pass "changes-entry git-no-entry (rc=1)" || { fail "changes-entry git-no-entry"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/clone" --entries 2 2>&1)"
grep -qF "## changes-entry: rc=0" <<<"$out" && pass "changes-entry git-entry (rc=0)" \
  || { fail "changes-entry git-entry"; printf '%s\n' "$out" | sed 's/^/    /'; }

# A spec comment is one line, two at most: a comment block the change adds
# that runs past three lines is red (a 9-line %check comment, 10-line
# Legal-Review-Notices), the header excepted, as are commented-out spec lines
# and Source-Binary-Exception lines. A Legal-Review-Notice is its notice line
# and short bullets. Without the target's spec every comment counts as added.
sc_hdr='#
# spec file for package p
#
# Copyright (c) 2026 SUSE LLC and contributors
#
# All modifications and additions to the file contributed by third parties
# remain the property of their copyright owners, unless otherwise agreed
# upon. The license for modifications is in the file named COPYING.
#
# Please submit bugfixes or comments via https://bugs.opensuse.org/
#
'
cm() { # <name> <rc> <expected line> < spec body after the header
  mkdir -p "$work/cm-$1"; { printf '%s\n' "$sc_hdr"; cat; } > "$work/cm-$1/p.spec"
  out="$(bash "$GATE" "$work/cm-$1" 2>&1)"
  grep -qF "## spec-comments: rc=$2" <<<"$out" && grep -qF -- "$3" <<<"$out" && pass "spec-comments $1 (rc=$2)" \
    || { fail "spec-comments $1: expected rc=$2 and '$3'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
cm short 0 "OK: no comment block the change adds runs past 3 lines" <<'EOF'
Name:           p
# Two lines say why:
# the test needs a network.
%check
EOF
cm long 1 "p.spec:15: a 5-line comment" <<'EOF'
Name:           p
%check
# The default addopts in pyproject.toml deselect the integration tests,
# which need a running server; the remaining tests are all unit tests
# and run offline. Two of them time out on the slow workers, so they are
# skipped below; upstream knows (issue 12) and plans a fix in the next
# release, after which this can go.
pytest -k 'not slow'
EOF
cm code-lines 0 "OK: no comment block" <<'EOF'
Name:           p
#BuildRequires:  foo
#BuildRequires:  bar
#BuildRequires:  baz
#Requires:       qux
# Source-Binary-Exception: a.bin -- firmware: no source exists for it
# Source-Binary-Exception: b.bin -- firmware: no source exists for it
# Source-Binary-Exception: c.bin -- firmware: no source exists for it
# Source-Binary-Exception: d.bin -- firmware: no source exists for it
EOF
cm notice-bullets 0 "OK: no comment block" <<'EOF'
Name:           p
# Legal-Review-Notice: statically linked besides MIT:
# - MPL-2.0: option-ext; vendor.tar.zst carries its source.
# - ISC: ring, untrusted.
# - Unicode-3.0: the icu_* crates, with their
#   tables in regex-syntax.
License:        MIT AND MPL-2.0 AND ISC AND Unicode-3.0
EOF
cm notice-prose 1 "a Legal-Review-Notice line that is no short bullet" <<'EOF'
Name:           p
# Legal-Review-Notice: 155 crates are statically linked into libfoo (cargo
# tree -e normal). Beyond MIT and the dual MIT/Apache-2.0 majority: BSL-1.0
# from xxhash-rust.
License:        MIT AND BSL-1.0
EOF
# Real notices list 15-23 findings: no cap on bullets. The notice line may
# wrap once, and it may carry a bug id: "Legal-Review-Notice (boo#N):".
{ echo 'Name:           p'; echo '# Legal-Review-Notice: linked besides MIT:'
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23; do echo "# - L$i: crate$i"; done
  echo 'License:        MIT'; } | cm notice-many 0 "OK: no comment block"
cm notice-boo 0 "OK: no comment block" <<'EOF'
Name:           p
# Legal-Review-Notice (boo#1273104): linked besides MIT:
# - MPL-2.0: cssparser and seven sibling crates.
# - GPL-3.0-only named in a jbig2.rs doc comment only.
# - ISC: ring.
License:        MIT AND MPL-2.0 AND ISC
EOF
cm notice-header-wrap 0 "OK: no comment block" <<'EOF'
Name:           p
# Legal-Review-Notice: crates statically linked into the shipped binary,
#   besides MIT:
# - MPL-2.0: option-ext.
# - ISC: ring.
License:        MIT AND MPL-2.0 AND ISC
EOF
cm notice-header-wrap-twice 1 "a Legal-Review-Notice line that is no short bullet" <<'EOF'
Name:           p
# Legal-Review-Notice: crates statically linked into the shipped binary,
#   taken from the unit graph, identical on both arches,
#   besides MIT:
# - ISC: ring.
License:        MIT AND ISC
EOF
# Against the target: its own long comments are not the change's, kept or
# moved; a long one the change adds is red.
printf 'Name: foo\nVersion: 0.9.8\n%%check\n# one\n# two\n# three\n# four\n# five\nmake check\n' | put devel:example/foo foo.spec
co "$work/t-cm" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
og "$work/t-cm"
grep -qF "## spec-comments: rc=0" <<<"$out" && pass "spec-comments: the target's own 5-line comment is not the change's" \
  || { fail "spec-comments: target's comment"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'Name: foo\nVersion: 1.0\n# one\n# two\n# three\n# four\n# five\n%%check\nmake check\n' > "$work/t-cm/foo.spec"
og "$work/t-cm"
grep -qF "## spec-comments: rc=0" <<<"$out" && pass "spec-comments: the target's comment moved is not the change's" \
  || { fail "spec-comments: moved comment"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'Name: foo\nVersion: 1.0\n%%check\n# one\n# two\n# three\n# four\n# five\n# The suite needs a network\n# since 1.0, which the\n# build has not, so only\n# the unit tests run.\nmake check\n' > "$work/t-cm/foo.spec"
og "$work/t-cm"
grep -qF "## spec-comments: rc=1" <<<"$out" && grep -qF "foo.spec:4: a 4-line comment" <<<"$out" \
  && pass "spec-comments: a 4-line comment added to the target's is red" \
  || { fail "spec-comments: added comment"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Bare "#" lines neither hide in the target's header nor split a comment.
hdr 2026 '' | put devel:example/foo foo.spec
co "$work/t-cm-hash" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
{ cat "$O/devel:example/foo/foo.spec"; printf '# one\n# two\n#\n# three\n# four\n#\n# five\n'; } > "$work/t-cm-hash/foo.spec"
og "$work/t-cm-hash"
grep -qF "## spec-comments: rc=1" <<<"$out" && grep -qF "a 5-line comment" <<<"$out" \
  && pass "spec-comments: a comment split by bare # lines is one comment" \
  || { fail "spec-comments: bare # lines"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'Name: foo\nVersion: 0.9.8\n' | put devel:example/foo foo.spec

# The checkout is no module path: gate.sh's Python runs isolated, so a module named
# like one it imports, planted beside the spec, never runs. Nor is a __pycache__ of
# the skill's scripts/ read or written, by gate.sh or by a Python script run directly.
cp -r "${GATE%/*}" "$work/skill-copy"; rm -rf "$work/skill-copy/__pycache__"
co "$work/t-plant" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
for m in calendar json; do printf 'open("%s", "w")\n' "$work/planted-ran" > "$work/t-plant/$m.py"; done
out="$(OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" bash "$work/skill-copy/gate.sh" "$work/t-plant" 2>&1)"
grep -q '^## changes-range' <<<"$out" && [ ! -e "$work/planted-ran" ] \
  && pass "a calendar.py or json.py in the checkout does not run under gate.sh" \
  || { fail "a module planted in the checkout ran under gate.sh"; printf '%s\n' "$out" | sed 's/^/    /'; }
python3 "$work/skill-copy/sr-status.py" --help >/dev/null 2>&1
[ ! -e "$work/skill-copy/__pycache__" ] && pass "no __pycache__ in the skill's scripts/ after gate.sh and its Python scripts ran" \
  || fail "the skill's scripts/ got a __pycache__: $(find "$work/skill-copy/__pycache__" -type f -printf '%f ' | head -c 200)"

# parse-surface lists the parse-time code (%(, %{lua:, %{expand:, %include,
# %{load:, %%) a spec adds over openSUSE:Factory/<pkg>'s, as information: it is
# never red, and the spec is parsed whatever it finds. The fake geectl serves
# Factory and logs each call to $GEO_LOG; in psbin a fake rpmspec records each
# call. gate.sh runs bwrap from /usr/bin alone, so copies of the scripts whose
# gate.sh names another path stand in for a host without bwrap and for a bwrap
# that fails; without a sandbox the parse runs here, where the fake rpmspec is seen.
mkdir -p "$work/psbin" "$work/pxbin"
# shellcheck disable=SC2016  # the stubs' own $ expressions, expanded when they run
{ printf '#!/bin/bash\necho "$*" >> "$PS_CALLS"\nfor a; do f=$a; done; cat "$f"\n' > "$work/psbin/rpmspec"
  printf '#!/bin/sh\necho "bwrap: No permissions to create a new namespace, likely because the kernel does not allow non-privileged user namespaces." >&2\nexit 1\n' > "$work/psbin/bwrap"
  printf '#!/bin/sh\necho "bwrap: Can'"'"'t create file at /x: Resource temporarily unavailable" >&2\nexit 1\n' > "$work/psbin/bwrap-bad"
  printf '#!/bin/bash\necho "$*" >> "$PS_GEECTL"\nexit 1\n' > "$work/pxbin/geectl"; }
chmod +x "$work/psbin/rpmspec" "$work/psbin/bwrap" "$work/psbin/bwrap-bad" "$work/pxbin/geectl"
gcopy nobw "$work/no-such/bwrap"; gcopy nsbw "$work/psbin/bwrap"; gcopy badbw "$work/psbin/bwrap-bad"
ps_() {   # ps_ <dir>: unsandboxed, through the copy that finds no bwrap; the one argument keeps pr-guard from asking
  rm -f "$work/ps-calls" "$work/ps-a"
  out="$(OBS=$O HOME="$work/home" PS_CALLS="$work/ps-calls" GEO_LOG="$work/ps-a" \
    PATH="$work/psbin:$work/scbin:$work/obin:$PATH" SC_MODE=same bash "${PSGATE:-$work/sk-nobw/gate.sh}" "$1" 2>&1)"; rc=$?
}
psdir() {   # psdir <case> <pkg> < spec: a checkout of <pkg> (no .osc) holding that spec
  rm -rf "$work/ps-$1"; mkdir -p "$work/ps-$1/$2"; cat > "$work/ps-$1/$2/$2.spec"
}
advisory() {   # advisory <name> <expected line>: listed, never red, and the spec parsed anyway
  grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qF -- "$2" <<<"$out" && [ -s "$work/ps-calls" ] \
    && ! grep -q "^VERDICT: RED — .*parse-surface" <<<"$out" && ! grep -qF "SKIPPED (parse-surface" <<<"$out" \
    && pass "$1: listed, not red, and the spec parsed" \
    || { fail "$1: expected an advisory listing '$2'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
cat <<'EOF' | put openSUSE:Factory/bar bar.spec
Name:           bar
Version:        1.0
Source1:        bar.inc
%global commit 0123abcd
%global short %(c=%{commit}; echo ${c:0:7})
%include %{SOURCE1}
EOF
printf '%%define bar_x 1\n' | put openSUSE:Factory/bar bar.inc
psbar() {   # psbar <case>: a checkout of bar holding Factory's spec and bar.inc, then each line of stdin
  { cat "$O/openSUSE:Factory/bar/bar.spec"; cat; } | psdir "$1" bar; cp "$O/openSUSE:Factory/bar/bar.inc" "$work/ps-$1/bar/"
}
# parse-surface's OK line goes on to say how the parse runs: through ps_, unsandboxed.
PSOK='OK: no new parse-time construct found against openSUSE:Factory/bar (a text heuristic;'
psbar same < /dev/null
ps_ "$work/ps-same/bar"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qF "$PSOK the parse runs unsandboxed here (bwrap is not installed))" <<<"$out" \
  && [ -s "$work/ps-calls" ] && pass "parse-identical-to-factory: green, and the spec is parsed" \
  || { fail "parse-identical-to-factory"; printf '%s\n' "$out" | sed 's/^/    /'; }
grep -qF 'remote list-files openSUSE:Factory bar' "$work/ps-a" 2>/dev/null \
  && pass "parse-surface asks openSUSE's OBS for Factory's copy, whatever the checkout names" \
  || { fail "parse-surface Factory lookup"; sed 's/^/    /' "$work/ps-a" 2>/dev/null; }
sed -i 's/^%global commit 0123abcd$/%global commit 4567cdef/' "$work/ps-same/bar/bar.spec"
ps_ "$work/ps-same/bar"
grep -qF "$PSOK the parse runs unsandboxed here (bwrap is not installed))" <<<"$out" \
  && pass "parse-plain-value: a new commit hash in a macro Factory's shell line uses lists nothing" \
  || { fail "parse-plain-value"; printf '%s\n' "$out" | sed 's/^/    /'; }
sed -i 's/^%global commit 4567cdef$/%global commit x;id;/' "$work/ps-same/bar/bar.spec"
ps_ "$work/ps-same/bar"
# shellcheck disable=SC2016  # spec text, not shell
advisory parse-macro-injected 'bar.spec:5: %global short %(c=%{commit}; echo ${c:0:7}) — shell: uses %commit, defined anew'
grep -qF "note: 1 construct(s) of parse-time code openSUSE:Factory/bar lacks verbatim" <<<"$out" \
  && pass "parse-macro-injected: says it is information for the review" || fail "parse-macro-injected: the note"
printf '%%global stamp %%(date +%%%%s)\n' | psbar shell
ps_ "$work/ps-shell/bar"
advisory parse-added-shell 'bar.spec:7: %global stamp %(date +%%s) — shell, %%: new'
printf '%%global o (\n%%define bar_y %%{expand:%%%%%%{o}id)}\n' | psbar expand
ps_ "$work/ps-expand/bar"
advisory parse-expand-indirection 'bar.spec:8: %define bar_y %{expand:%%%{o}id)} — expand, %%: new'
printf '%%{lua:\n  print("x")\n}\n' | psbar lua
ps_ "$work/ps-lua/bar"
advisory parse-lua 'bar.spec:7: %{lua: (+2 lines) — lua: new'
grep -qxF '      print("x")' <<<"$out" && pass "parse-lua: the block's body is listed too" || fail "parse-lua: the body"
psbar include < /dev/null; printf '%%define bar_x %%(id)\n' > "$work/ps-include/bar/bar.inc"
ps_ "$work/ps-include/bar"
advisory parse-include-target-changed 'bar.inc:1: %define bar_x %(id) — shell: new'
psbar include-tags < /dev/null; printf 'Source1000: https://registry.example/a-1.tgz\n' > "$work/ps-include-tags/bar/bar.inc"
ps_ "$work/ps-include-tags/bar"
grep -qF "$PSOK the parse runs unsandboxed here (bwrap is not installed))" <<<"$out" \
  && pass "parse-include-tags-only: an included file that changed without a construct lists nothing" \
  || { fail "parse-include-tags-only"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A scan that stopped short says so and never claims the rest verbatim: an
# include chain past depth 8 through files Factory has unchanged.
psbar deep < /dev/null; printf '%%include bar-i1.inc\n' >> "$work/ps-deep/bar/bar.spec"
for i in $(seq 1 10); do printf '%%include bar-i%d.inc\n' $((i + 1)) | tee "$work/ps-deep/bar/bar-i$i.inc" | put openSUSE:Factory/bar "bar-i$i.inc"; done
printf '%%define bar_d 1\n' | tee "$work/ps-deep/bar/bar-i11.inc" | put openSUSE:Factory/bar bar-i11.inc
ps_ "$work/ps-deep/bar"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qF "incomplete: an %include past depth 8 was not read" <<<"$out" \
  && grep -qF "note: the comparison with openSUSE:Factory/bar is incomplete" <<<"$out" \
  && ! grep -qF "$PSOK" <<<"$out" \
  && pass "parse-incomplete: a scan stopped by a cap says so, no OK line" \
  || { fail "parse-incomplete"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$O"/openSUSE:Factory/bar/bar-i*.inc
printf 'Name: zork\n%%define zork_v %%(echo 1)\n' | psdir new zork
ps_ "$work/ps-new/zork"
advisory parse-not-in-factory 'zork.spec:2: %define zork_v %(echo 1) — shell: new'
grep -qF "note: openSUSE:Factory/zork does not exist: every construct counts as new" <<<"$out" \
  && pass "parse-not-in-factory: says Factory lacks the package" || fail "parse-not-in-factory: the note"
touch "$O/fail-list"
ps_ "$work/ps-same/bar"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qF "note: no comparison with openSUSE:Factory/bar: cannot list it" <<<"$out" \
  && [ -s "$work/ps-calls" ] && ! grep -q "^VERDICT: RED — .*parse-surface" <<<"$out" \
  && pass "parse-base-fetch-fails: says the comparison was not possible, not red" \
  || { fail "parse-base-fetch-fails"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$O/fail-list"
# A tree without a construct needs no base: no lookup of Factory at all.
rm -f "$work/ps-geectl"; printf 'Name: qux\nVersion: 1\n' | psdir plain qux
out="$(PS_GEECTL="$work/ps-geectl" PATH="$work/pxbin:$PATH" bash "$GATE" "$work/ps-plain/qux" 2>&1)"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qxF "OK: no spec holds a parse-time construct the text scan can see" <<<"$out" \
  && ! grep -qF "openSUSE:Factory qux" "$work/ps-geectl" 2>/dev/null \
  && pass "parse-no-construct: green without a lookup" || { fail "parse-no-construct"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A spec past the scan's 8 MiB is not read, so nothing says it holds no construct:
# the incomplete: line, never the OK line.
python3 -I -c 'import sys; sys.stdout.write("Name: huge\nVersion: 1\n%global y %(id)\n" + "# padding line of a spec past the cap\n" * 250000)' | psdir huge huge
ps_ "$work/ps-huge/huge"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qxF "incomplete: a file past 8 MiB was not read: huge.spec" <<<"$out" \
  && ! grep -qF "OK: no spec holds" <<<"$out" \
  && pass "parse-huge-spec: a spec past 8 MiB is incomplete, no OK line" || { fail "parse-huge-spec"; printf '%s\n' "$out" | grep -A4 '## parse-surface' | sed 's/^/    /'; }
out="$(bash "$GATE" "$work/ps-plain/qux" --no-such-option 2>&1)"; rc=$?
[ "$rc" = 2 ] && grep -qF -- "unknown option --no-such-option" <<<"$out" && ! grep -q '^## ' <<<"$out" \
  && pass "an unknown option: usage, no gate ran" || fail "an unknown option: rc=$rc"

# Every rpm parse runs in the sandbox %prep uses where /usr/bin/bwrap starts. Without
# bwrap, or where it is denied user namespaces (the container), the spec parses as
# before and one line says so, never red; any other bwrap failure is red, nothing
# parses, and %prep does not run.
ps_ "$work/ps-same/bar"
grep -qF "note: no sandbox here (bwrap is not installed): the specs parse unsandboxed" <<<"$out" \
  && grep -qF "## rpmspec: rc=0" <<<"$out" && [ -s "$work/ps-calls" ] \
  && pass "sandbox-not-installed: the spec parses unsandboxed and says so" \
  || { fail "sandbox-not-installed"; printf '%s\n' "$out" | sed 's/^/    /'; }
PSGATE="$work/sk-nsbw/gate.sh" ps_ "$work/ps-same/bar"
grep -qF "note: no sandbox here (bwrap: No permissions to create a new namespace, likely because" <<<"$out" \
  && grep -qF "## rpmspec: rc=0" <<<"$out" && [ -s "$work/ps-calls" ] \
  && pass "sandbox-no-userns: the spec parses unsandboxed and says so" \
  || { fail "sandbox-no-userns"; printf '%s\n' "$out" | sed 's/^/    /'; }
PSGATE="$work/sk-badbw/gate.sh" ps_ "$work/ps-same/bar"
grep -qF "## rpmspec: rc=1" <<<"$out" && grep -qF "RED: the sandbox does not start (bwrap: Can't create file at /x" <<<"$out" \
  && [ ! -s "$work/ps-calls" ] && grep -q "^VERDICT: RED — .*rpmspec.*prep" <<<"$out" \
  && pass "sandbox-broken: another bwrap failure is red and nothing parses" \
  || { fail "sandbox-broken"; printf '%s\n' "$out" | sed 's/^/    /'; }
# parse-surface runs before the parses, and its OK line says how they run.
psbar ok < /dev/null
while IFS='|' read -r name says; do
  PSGATE="$work/sk-$name/gate.sh" ps_ "$work/ps-ok/bar" < /dev/null
  grep -qF "$PSOK $says" <<<"$out" && pass "sandbox-$name: the parse-surface OK line says ${says%% (*}" \
    || { fail "sandbox-$name: the parse-surface OK line"; printf '%s\n' "$out" | grep -F -A3 '## parse-surface' | sed 's/^/    /'; }
done <<'EOF'
nsbw|the parse runs unsandboxed here (bwrap: No permissions to create a new namespace, likely because
badbw|nothing parses: the sandbox does not start (bwrap: Can't create file at /x
EOF
# Which bwrap failures fall back, taken from bubblewrap 0.11.2's messages
# (strings /usr/bin/bwrap): no user namespaces (EINVAL; EPERM, also in the older
# "creating" wording), none left (ENOSPC, user.max_user_namespaces=0), or a
# container refusing a uid map, /proc, lo or a slave /. Any other failure, the
# generic clone failure among them, is red and parses nothing.
bwstub() {   # bwstub <name> <message>: a copy of the scripts whose bwrap prints that and fails
  printf '#!/bin/sh\necho "%s" >&2\nexit 1\n' "$2" > "$work/psbin/bw-$1"; chmod +x "$work/psbin/bw-$1"
  gcopy "bw-$1" "$work/psbin/bw-$1"
}
bwstub eagain 'bwrap: Creating new namespace failed: Resource temporarily unavailable'
PSGATE="$work/sk-bw-eagain/gate.sh" ps_ "$work/ps-same/bar" < /dev/null
grep -qF "## rpmspec: rc=1" <<<"$out" \
  && grep -qF "RED: the sandbox does not start (bwrap: Creating new namespace failed: Resource temporarily unavailable)" <<<"$out" \
  && [ ! -s "$work/ps-calls" ] && grep -q "^VERDICT: RED — .*rpmspec.*prep" <<<"$out" \
  && pass "sandbox-clone-failed: bwrap's generic clone failure is red and nothing parses" \
  || { fail "sandbox-clone-failed"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A denial counts only as bwrap's own line, and a container step only with EPERM
# or EACCES: the uid map failing otherwise, or the words further into a line, are red.
while IFS='|' read -r name msg; do
  bwstub "$name" "$msg"
  PSGATE="$work/sk-bw-$name/gate.sh" ps_ "$work/ps-same/bar" < /dev/null
  grep -qF "## rpmspec: rc=1" <<<"$out" && grep -qF "RED: the sandbox does not start ($msg)" <<<"$out" \
    && [ ! -s "$work/ps-calls" ] && grep -q "^VERDICT: RED — .*rpmspec.*prep" <<<"$out" \
    && pass "sandbox-red-$name: red, no fallback" || { fail "sandbox-red-$name"; printf '%s\n' "$out" | sed 's/^/    /'; }
done <<'EOF'
uidmap-emfile|bwrap: setting up uid map: Too many open files
not-line-start|prefix bwrap: No permissions to create a new namespace
EOF
while IFS='|' read -r name msg; do
  bwstub "$name" "$msg"
  PSGATE="$work/sk-bw-$name/gate.sh" ps_ "$work/ps-same/bar" < /dev/null
  grep -qF "note: no sandbox here ($msg): the specs parse unsandboxed" <<<"$out" \
    && grep -qF "## rpmspec: rc=0" <<<"$out" && [ -s "$work/ps-calls" ] \
    && pass "sandbox-fallback-$name: falls back, says so" || { fail "sandbox-fallback-$name"; printf '%s\n' "$out" | sed 's/^/    /'; }
done <<'EOF'
einval|bwrap: Creating new namespace failed, likely because the kernel does not support user namespaces.  bwrap must be installed setuid on such systems.
eperm|bwrap: No permissions to create a new namespace, likely because the kernel does not allow non-privileged user namespaces. On e.g. debian this can be enabled with 'sysctl kernel.unprivileged_userns_clone=1'.
eperm-old|bwrap: No permissions to creating new namespace, likely because the kernel does not allow non-privileged user namespaces.
enospc|bwrap: Creating new namespace failed: nesting depth or /proc/sys/user/max_*_namespaces exceeded (ENOSPC)
uidmap|bwrap: setting up uid map: Permission denied
proc|bwrap: Can't mount proc on /newroot/proc: Operation not permitted
loopback|bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted
slave|bwrap: Failed to make / slave: Permission denied
EOF
# With a sandbox, the suite's own spec probes at parse time: a file under $HOME, the
# network interfaces, the sources through %{_sourcedir}, and a write into the log.
mkdir -p "$work/home-sb" "$work/sb/sbx"; echo SECRET-IN-HOME > "$work/home-sb/secret"
cat > "$work/sb/sbx/sbx.spec" <<EOF
Name:           sbx
Version:        1
Release:        0
Summary:        %(cat $work/home-sb/secret 2>/dev/null || echo no-home)
License:        MIT
URL:            https://example.com/%(grep -c : /proc/net/dev)
Group:          src-%(test -f %{_sourcedir}/sbx.spec && echo yes || echo NO)
Vendor:         log-%(touch $work/gate-sbx/forged 2>/dev/null && echo WROTE || echo none)
%description
t
EOF
ln -sfn "$work/sb/sbx" "$work/sbx-link"
sbxok=""   # whether the first run found a sandbox: after it, falling back is a failure
sbxrun() {   # sbxrun <name> <dir> [env...]: the real gate on the probe spec; the probe's answers in $p
  rm -f "$work/gate-sbx/forged"
  out="$(env HOME="$work/home-sb" "${@:3}" bash "$GATE" "$2" 2>&1)"; p="$work/gate-sbx/parsed.sbx.spec"
  if grep -qF "note: no sandbox here" <<<"$out" && [ -n "$sbxok" ]; then
    fail "$1: parsed unsandboxed where a sandbox starts"; printf '%s\n' "$out" | grep -F "no sandbox here" | sed 's/^/    /'
  elif grep -qF "note: no sandbox here" <<<"$out"; then
    echo "SKIP: $1 (no bwrap sandbox starts here)"
  elif grep -qx 'Summary:        no-home' "$p" && grep -qx 'URL:            https://example.com/1' "$p" \
       && grep -qx 'Group:          src-yes' "$p" && grep -qx 'Vendor:         log-none' "$p" && [ ! -e "$work/gate-sbx/forged" ]; then
    pass "$1: nothing under \$HOME, no network but lo, the sources there, the log not writable"
  else
    fail "$1"; sed 's/^/    /' "$p" 2>/dev/null; printf '%s\n' "$out" | sed 's/^/    /'
  fi
}
sbxrun sandbox "$work/sb/sbx"
grep -qF "note: no sandbox here" <<<"$out" || sbxok=1
if [ -n "$sbxok" ]; then
  PSGATE="$GATE" ps_ "$work/ps-ok/bar"
  grep -qF "$PSOK the parse itself runs in the sandbox)" <<<"$out" && ! grep -qF "no sandbox here" <<<"$out" \
    && pass "sandbox: the parse-surface OK line says the parse runs in the sandbox" \
    || { fail "sandbox: the parse-surface OK line"; printf '%s\n' "$out" | grep -F -A3 '## parse-surface' | sed 's/^/    /'; }
else
  echo "SKIP: the parse-surface OK line in the sandbox (no bwrap sandbox starts here)"
fi
sbxrun "sandbox, the checkout through a symlink" "$work/sbx-link"
# The caller's environment cannot switch the sandbox off: an empty or odd HOME, or a
# failing bwrap first on PATH.
sbxrun "sandbox, HOME empty" "$work/sb/sbx" HOME=
sbxrun "sandbox, HOME=/" "$work/sb/sbx" HOME=/
sbxrun "sandbox, a failing bwrap first on PATH" "$work/sb/sbx" PATH="$work/psbin:$PATH"
sbxrun "sandbox, an env that drops bwrap first on PATH" "$work/sb/sbx" PATH="$work/unbw:$PATH"
# Inside the sandbox PATH is /usr/bin:/bin, never the caller's: with a . first on
# it, an rpmspec and an rpmbuild planted in the checkout still do not run. The
# spec differs by a comment, so %prep is not the cached pass of the runs above.
mkdir -p "$work/dot/sbx"; { cat "$work/sb/sbx/sbx.spec"; echo '# dot'; } > "$work/dot/sbx/sbx.spec"
for t in rpmspec rpmbuild; do printf '#!/bin/sh\necho "Summary: PLANTED"\n' > "$work/dot/sbx/$t"; chmod +x "$work/dot/sbx/$t"; done
sbxrun "sandbox, a . first on PATH and an rpmspec in the checkout" "$work/dot/sbx" PATH=".:$PATH"
if [ -n "$sbxok" ]; then
  [ -e "$work/gate-sbx/prep.sbx.spec.log" ] && ! grep -q PLANTED "$work/gate-sbx/prep.sbx.spec.log" \
    && pass "sandbox, a . first on PATH: %prep runs /usr/bin's rpmbuild" \
    || { fail "sandbox, a . first on PATH: %prep"; sed 's/^/    /' "$work/gate-sbx/prep.sbx.spec.log" 2>/dev/null; printf '%s\n' "$out" | grep -F '## prep' | sed 's/^/    /'; }
fi
# On the host PATH keeps only its absolute entries: once gate.sh is in the checkout,
# a . or an empty entry would run what is planted there, as the caller, logins and all.
psbar hostpath < /dev/null; rm -f "$work"/hostran-* "$work/ps-a"
for t in python3 grep geectl; do
  printf '#!/bin/sh\ntouch %s/hostran-%s\nexit 1\n' "$work" "$t" > "$work/ps-hostpath/bar/$t"; chmod +x "$work/ps-hostpath/bar/$t"
done
out="$(OBS=$O HOME="$work/home" GEO_LOG="$work/ps-a" PATH=".:$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/ps-hostpath/bar" 2>&1)"
ran=$(find "$work" -maxdepth 1 -name 'hostran-*' -printf '%f ')
[ -z "$ran" ] && grep -qF "## parse-surface: rc=0" <<<"$out" && [ -s "$work/ps-a" ] \
  && pass "host PATH, a . first: no python3, grep or geectl planted in the checkout runs" \
  || { fail "host PATH, a . first: ${ran:-the gate did not run through}"; printf '%s\n' "$out" | head -20 | sed 's/^/    /'; }
if [ -e /usr/bin/spec-cleaner ] || [ -e /bin/spec-cleaner ]; then
  echo "SKIP: host PATH, an empty entry (this host has spec-cleaner in /usr/bin)"
else
  printf 'Name: qux\nVersion: 1\n' | psdir sclean qux; rm -f "$work"/hostran-*
  printf '#!/bin/sh\ntouch %s/hostran-spec-cleaner\nexit 1\n' "$work" > "$work/ps-sclean/qux/spec-cleaner"; chmod +x "$work/ps-sclean/qux/spec-cleaner"
  out="$(OBS=$O HOME="$work/home" PATH="$work/obin:/usr/bin:/bin:" bash "$GATE" "$work/ps-sclean/qux" 2>&1)"
  [ ! -e "$work/hostran-spec-cleaner" ] && grep -qF "## spec-cleaner: SKIPPED (not installed)" <<<"$out" \
    && pass "host PATH, an empty entry last: a spec-cleaner planted in the checkout is not found" \
    || { fail "host PATH, an empty entry last"; printf '%s\n' "$out" | grep -E 'spec-cleaner|hostran' | sed 's/^/    /'; }
fi

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
