#!/bin/bash
# test-gate-changelog.sh — changelog-validate judges only what the change adds: findings in older
# entries, at the file's end and on files the target has too are not judged.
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
export GEECTL_OBS_USERNAME=jpackager
mk_bin
devel "$work/old-hdr" 1
oh=$(grep -n '^-\{3,\}$' "$work/old-hdr/foo.changes" | sed -n 4p | cut -d: -f1); oh=$((oh + 1))
sed -i "${oh}s/.*/Mon Jan 5 2026 - Jane Packager <jane@example.com>/" "$work/old-hdr/foo.changes"

# In an older entry only a finding about its own header or order (entry-sequence) is not
# judged: one comparing it with the target, or about the file's end, is.
lastl=$(wc -l < "$work/old-hdr/foo.changes")
for v in "foo.changes:$((oh - 1)): changes-file-format: an older entry differs from the target beyond the whole-file normalization \`generate --write\` applies" \
         "foo.changes:$lastl: changes-file-format: trailing blank line(s) at end of file"; do
  out="$(VALIDATE_ERR="$(verr "$v")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
  grep -qF "## changelog-validate: rc=24" <<<"$out" \
    && pass "an older entry's changes-file-format (${v#*changes-file-format: }): judged, changelog-validate red" \
    || { fail "old-entry changes-file-format judged: $v"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
# The end of the .changes: not judged when the target's copy gives the same
# finding (at its own line) and ends in no fewer blank lines; judged without
# a target base, or when the change adds blank lines.
TB="changes-file-format: trailing blank line(s) at end of file"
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
OLDER="changes-file-format: an older entry differs from the target beyond the whole-file normalization \`generate --write\` applies"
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
  out="$(VALIDATE_ERR="$(verr "foo.changes:$l: $OLDER")" VALIDATE_BASE_ERR="$(verr "foo.changes:8: entry-sequence: header does not parse")" FACTORY="$work/hr-factory" \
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
# Several old CET headers repaired at once, with the findings verbatim as
# geectl 0.3.6 prints them (CamelCase rule names, the full messages): one older-entry
# finding on the tree, a header finding per CET line on the target's copy.
OLDER33="ChangesFileFormat: an older entry differs from the target beyond the whole-file normalization \`generate --write\` applies — never alter a previous entry (sanctioned exceptions only: a typo fix, an added bug reference, or a header the source validator itself rejects)"
devel "$work/hr2" 1; sed -i 's/^\(Wed Sep 16\|Tue Sep 15\) 10:00:00 UTC 2026/\1 10:00:00 CET 2026/' "$work/hr2/.osc/sources/foo.changes"
mkdir -p "$work/hr2-factory" && cp "$work/hr2/.osc/sources/foo.changes" "$work/hr2-factory/foo.changes"
hdr33=(); while IFS=: read -r n h; do
  hdr33+=("foo.changes:$n: EntrySequence: header does not parse as 'Day Mon DD HH:MM:SS UTC YYYY - Name <email>': $h — the source validator rejects an unparsable header anywhere in the file, so repair this header instead of deleting the entry")
done < <(grep -n ' CET 2026 - ' "$work/hr2/.osc/sources/foo.changes")
l=$(grep -n '^-\{3,\}$' "$work/hr2/foo.changes" | sed -n 2p | cut -d: -f1)
out="$(VALIDATE_ERR="$(verr "foo.changes:$l: $OLDER33")" VALIDATE_BASE_ERR="$(verr "${hdr33[@]}")" FACTORY="$work/hr2-factory" \
  PATH="$work/bin:$PATH" TARGET_SPEC=1 bash "$GATE" "$work/hr2" --target openSUSE:Factory/foo 2>&1)"
[ ${#hdr33[@]} -eq 2 ] && grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "## changes-guard: rc=0" <<<"$out" \
  && grep -qF "pre-existing, not judged (malformed header repaired): foo.changes:$l: ${OLDER33/ChangesFileFormat/changes-file-format}" <<<"$out" \
  && pass "two old CET headers repaired, geectl 0.3.6's findings: the older-entry finding is not judged, the changes gates are green" \
  || { fail "two old CET headers repaired, geectl 0.3.6 output"; printf '%s\n' "$out" | sed 's/^/    /'; }
V11OLD="foo.changes:$oh: changes-file-format: missing blank line after the entry header"
out="$(VALIDATE_ERR="$(verr "$V11OLD" "foo.changes:3: changes-file-format: missing blank line after the entry header")" FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a changes-file-format finding in an old entry and one in the new entry: changelog-validate red" \
  || { fail "old-entry changes-file-format plus a new-entry changes-file-format"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A finding with no entry line (files-referenced-in-spec on a file of the package) is judged unless
# a run over the target's files (read from OBS) has it too. TARGET_SPEC makes
# the fake geectl serve the target's spec, TARGET_EXTRA list one more file there,
# TARGET_ABSENT answer the listing with 404 (a new package).
V7="foo.obscpio:0: files-referenced-in-spec: file is in the package directory but referenced by no Source: or Patch: in the spec"
devel "$work/v7-osc" 1; : > "$work/v7-osc/foo.obscpio"
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_V7=1 TARGET_SPEC=1 TARGET_EXTRA=foo.obscpio FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (also on the base): $V7" <<<"$out" \
  && pass "a file-level finding the target's files have too: not judged, named" \
  || { fail "file-level finding in the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(VALIDATE_ERR="$(verr "$V7")" VALIDATE_BASE_V7=1 TARGET_SPEC=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-osc" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "a file-level finding the target lacks: changelog-validate red" \
  || { fail "file-level finding introduced vs the target"; printf '%s\n' "$out" | sed 's/^/    /'; }
# An obs_scm version bump renames the archive: a files-referenced-in-spec the target has for the
# previous version's file name is pre-existing (diff-pdf); not so when the name
# differs otherwise, the target lacks it, or the version did not move.
V7NEW="foo-1.3.obscpio:0: files-referenced-in-spec: file is in the package directory but referenced by no Source: or Patch: in the spec"
devel "$work/v7-bump" 1; : > "$work/v7-bump/foo-1.3.obscpio"
v7bump() { out="$(VALIDATE_ERR="$(verr "$V7NEW")" VALIDATE_BASE_V7=1 TARGET_SPEC=$1 TARGET_EXTRA=$2 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-bump" --target openSUSE:Factory/foo 2>&1)"; }
v7bump v1.2 foo-1.2.obscpio
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (also on the base, as foo-1.2.obscpio): $V7NEW" <<<"$out" \
  && pass "obs_scm bump: the renamed archive's files-referenced-in-spec the target has for the old name is pre-existing" \
  || { fail "obs_scm bump renamed archive"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7bump v1.2 bar-1.2.obscpio
grep -qF "## changelog-validate: rc=24" <<<"$out" && pass "obs_scm bump: the target's files-referenced-in-spec on another archive name excuses nothing" \
  || { fail "obs_scm bump other name"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7bump v1.2 ""
grep -qF "## changelog-validate: rc=24" <<<"$out" && pass "obs_scm bump: the target has no files-referenced-in-spec for the old name: judged" \
  || { fail "obs_scm bump no base finding"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7bump v1.3 foo-1.2.obscpio
grep -qF "## changelog-validate: rc=24" <<<"$out" && pass "no version bump: a files-referenced-in-spec on a new archive name is judged" \
  || { fail "no bump"; printf '%s\n' "$out" | sed 's/^/    /'; }
# An obs_scm mode="manual" bump as geectl 0.3.6 reports it (mbedtls): the
# renamed archive and the unrenamed .obsinfo, both on the base under their names there.
R33="files-referenced-in-spec: file is in the package directory but referenced by no Source: or Patch: in the spec"
cp -a "$work/v7-bump" "$work/v7-manual" && : > "$work/v7-manual/foo.obsinfo"
out="$(VALIDATE_ERR="$(verr "foo-1.3.obscpio:0: $R33" "foo.obsinfo:0: $R33")" VALIDATE_BASE_ERR="$(verr "foo-1.2.obscpio:0: $R33" "foo.obsinfo:0: $R33")" \
  TARGET_SPEC=v1.2 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7-manual" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" \
  && grep -qF "pre-existing, not judged (also on the base, as foo-1.2.obscpio): foo-1.3.obscpio:0: $R33" <<<"$out" \
  && grep -qF "pre-existing, not judged (also on the base): foo.obsinfo:0: $R33" <<<"$out" \
  && pass "obs_scm manual bump, geectl 0.3.6's findings: the renamed archive and the .obsinfo are pre-existing" \
  || { fail "obs_scm manual bump, geectl 0.3.6 output"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Each target file read for the base must match the md5 OBS lists for it: an
# empty, cut or error-page read that exits 0 builds no base (the change drops
# %changelog; a broken base spec would report that too).
V3="foo.spec:0: spec-has-changelog: no %changelog line in this spec"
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
# submission-carries-entry (no .changes differs from the target) is the change's own even when the base has it.
V2="foo.changes:0: submission-carries-entry: no .changes file differs from the target — every submit request carries an entry"
out="$(VALIDATE_ERR="$(verr "$V2")" VALIDATE_BASE_ERR="$(verr "$V2")" TARGET_SPEC=1 FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/old-hdr" --target openSUSE:Factory/foo 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "submission-carries-entry on the change and the base: judged" \
  || { fail "submission-carries-entry on the base"; printf '%s\n' "$out" | sed 's/^/    /'; }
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
# A working copy of the target itself (codenomad in devel:tools, node_modules.obscpio
# reached only through %include): the target's revision on OBS is the base while it is
# still the one the working copy was checked out at; once it moved, nothing is.
NM="node_modules.obscpio:0: $R33"
mkdir -p "$work/v7wc" && ( cd "$work/v7wc" && g init -q -b main && git config geectl.project devel:example \
  && git config geectl.package foo && git config geectl.backend obs && printf 'Name: foo\n' > foo.spec \
  && cp "$work/factory/foo.changes" . && : > node_modules.obscpio && g add . && g commit -qm "geectl base 3 0123456789abcdef0123456789abcdef" \
  && entry "Thu Oct 22 10:00:00 UTC 2026" "Update" > n && cat "$work/factory/foo.changes" >> n && mv n foo.changes ) \
  || fail "could not build the target working-copy fixture"
v7wc() { out="$(VALIDATE_ERR="$(verr "$NM")" VALIDATE_BASE_V7=1 TARGET_SPEC=1 TARGET_PRJ=devel:example TARGET_SRCMD5=$1 TARGET_EXTRA=$2 \
  FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7wc" 2>&1)"; }
v7wc 0123456789abcdef0123456789abcdef node_modules.obscpio
grep -qF "## changelog-validate: rc=0" <<<"$out" && grep -qF "pre-existing, not judged (also on the base): $NM" <<<"$out" \
  && pass "working copy of the target: a files-referenced-in-spec the target's checked-out revision has too is pre-existing" \
  || { fail "working copy of the target, base on OBS"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7wc 0123456789abcdef0123456789abcdef ""
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "working copy of the target: a files-referenced-in-spec the target lacks stays red" \
  || { fail "working copy of the target, new finding"; printf '%s\n' "$out" | sed 's/^/    /'; }
v7wc fedcba9876543210fedcba9876543210 node_modules.obscpio
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "working copy of the target: a target that moved since the checkout is no base" \
  || { fail "working copy of the target, target moved"; printf '%s\n' "$out" | sed 's/^/    /'; }
# geectl commit and update rewrite the first commit to the new revision: a tree with
# no spec or .changes edit since is the committed change itself, never its base.
cp -a "$work/v7wc" "$work/v7wc-done" && ( cd "$work/v7wc-done" && g commit -qam x && g reset -q --soft HEAD^ \
  && g commit -q --amend -m "geectl base 4 0123456789abcdef0123456789abcdef" ) || fail "could not build the committed working-copy fixture"
out="$(VALIDATE_ERR="$(verr "$NM")" VALIDATE_BASE_V7=1 TARGET_SPEC=1 TARGET_PRJ=devel:example TARGET_SRCMD5=0123456789abcdef0123456789abcdef \
  TARGET_EXTRA=node_modules.obscpio FACTORY="$work/factory" PATH="$work/bin:$PATH" bash "$GATE" "$work/v7wc-done" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" \
  && pass "working copy of the target: a committed tree with nothing pending is no base" \
  || { fail "working copy of the target, committed tree"; printf '%s\n' "$out" | sed 's/^/    /'; }

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
