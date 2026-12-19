#!/bin/bash
# test-gate-basics.sh — gate.sh refuses a directory that is not a package checkout before any gate
# runs, --entries counts the entries a change adds against the right base, and the
# changes-range, changes-guard and changelog-validate gates read a devel checkout.
# One of the test-gate-*.sh suites; their helpers and fixture builders are in
# lib/gate-common.sh. Offline; TMPDIR keeps gate.sh's logs in the work dir.
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
GATE="$HERE/../skills/opensuse-packaging/scripts/gate.sh"
fails=0
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
export TMPDIR="$work" XDG_CACHE_HOME="$work/cache"
# shellcheck source=tests/lib/gate-common.sh
. "$HERE/lib/gate-common.sh"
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

# --entries N is "entries the submission adds vs the target": validate
# counts them too. A git clone whose upstream holds one entry, two added.
export GEECTL_OBS_USERNAME=jpackager
mk_bin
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

# A direct commit counts its entries against the committed copy, but its
# patches against Factory, where factory-auto checks them at the forward: a
# patch devel committed earlier that Factory lacks and no new entry names is
# red, in an .osc checkout and in a geectl working copy alike.
devel "$work/devel-patch" 1
printf 'x\n' | tee "$work/devel-patch/x.patch" > "$work/devel-patch/.osc/sources/x.patch"
printf 'Patch0: x.patch\n' | tee -a "$work/devel-patch/foo.spec" >> "$work/devel-patch/.osc/sources/foo.spec"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-patch" 2>&1)"
grep -qF "## changelog-validate: rc=1" <<<"$out" && grep -qF "patches-mentioned-in-changelog: x.patch" <<<"$out" \
  && grep -qF "(vs openSUSE:Factory/foo)" <<<"$out" \
  && pass "direct commit: a patch Factory lacks, unmentioned, is red though the committed copy has it" \
  || { fail "direct commit: the patch mention not checked against Factory"; printf '%s\n' "$out" | sed 's/^/    /'; }
sed -i '0,/Build with the system zlib/s//Build with the system zlib, add x.patch/' "$work/devel-patch/foo.changes"
out="$(FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/devel-patch" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" \
  && pass "direct commit: the patch named in the new entry is green" \
  || { fail "direct commit: a named patch not green"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/home" "$work/wc-patch" && cp "$work/devel-patch/.osc/sources/"* "$work/wc-patch/"
( cd "$work/wc-patch" && g init -q -b main && git config geectl.project devel:example && git config geectl.package foo \
  && g add . && g commit -qm checkout ) || fail "could not build the working-copy fixture"
cp "$work/devel-one/foo.changes" "$work/wc-patch/foo.changes"
out="$(FACTORY="$work/factory" HOME="$work/home" PATH="$work/bin:$PATH" bash "$GATE" "$work/wc-patch" 2>&1)"
grep -qF "patches-mentioned-in-changelog: x.patch" <<<"$out" && grep -qF "(vs openSUSE:Factory/foo)" <<<"$out" \
  && pass "direct commit from a geectl working copy: the patch mention is checked against Factory" \
  || { fail "working copy: the patch mention not checked against Factory"; printf '%s\n' "$out" | sed 's/^/    /'; }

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
# remote-tracking ref is moved by hand instead, as a push would move it.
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
# validate reads every header, but old entries are never rewritten: a entry-sequence
# finding in an entry older than the new one is not judged; one in the new
# entry, or any other rule, still is. geectl's error is JSON on stderr.
devel "$work/old-hdr" 1
oh=$(grep -n '^-\{3,\}$' "$work/old-hdr/foo.changes" | sed -n 4p | cut -d: -f1); oh=$((oh + 1))
sed -i "${oh}s/.*/Mon Jan 5 2026 - Jane Packager <jane@example.com>/" "$work/old-hdr/foo.changes"
V5OLD="foo.changes:$oh: entry-sequence: header does not parse as 'Day Mon DD HH:MM:SS UTC YYYY - Name <email>': Mon Jan 5 2026 - Jane Packager <jane@example.com>"
out="$(VALIDATE_ERR="$(verr "$V5OLD")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (in an older entry): foo.changes:$oh: entry-sequence" <<<"$out" \
  && pass "an old time-less header, a correct new entry: changelog-validate green, the old finding named" \
  || { fail "old time-less header"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(VALIDATE_ERR="$(verr "$V5OLD" "foo.changes:2: changes-file-format: author must be 'Name <email>'")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "an old time-less header and a bad new entry: changelog-validate red" \
  || { fail "old header plus a bad new entry"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(VALIDATE_ERR="$(verr "foo.changes:2: entry-sequence: header does not parse as 'Day Mon DD HH:MM:SS UTC YYYY - Name <email>': x")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a bad header in the new entry: changelog-validate red" \
  || { fail "bad new header"; printf '%s\n' "$out" | sed 's/^/    /'; }
oe=$(grep -n '^-\{3,\}$' "$work/old-hdr/foo.changes" | sed -n 2p | cut -d: -f1); oe=$((oe + 1))
out="$(VALIDATE_ERR="$(verr "foo.changes:$oe: entry-sequence: entry headers are not strictly descending (this entry is not older than the one at line 2)")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a new entry dated before the one under it: changelog-validate red" \
  || { fail "new entry out of order"; printf '%s\n' "$out" | sed 's/^/    /'; }

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
