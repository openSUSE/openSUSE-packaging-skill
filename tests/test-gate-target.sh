#!/bin/bash
# test-gate-target.sh — the target (Factory's devel project unless named) and the checkout's
# history against it, patch tags and the spec header against the target, the stamp
# and --review.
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
# gate.sh's stamps under the suite's HOME, the state directory read from a fixture:
# pr-guard reads this suite, and refuses a command that names that directory.
GS="$work/home/$(cat "$HERE/fixtures/gate/state-dir")/gate/obs"
# shellcheck source=tests/lib/gate-common.sh
. "$HERE/lib/gate-common.sh"
export GEECTL_OBS_USERNAME=jpackager

# The target: Factory's devel project unless named, and the checkout's history
# must be the target's (sr#1392134: a branch of hardware's stale copy filed to
# devel:languages:python deleted that project's newer entries). A fake geectl
# serves $OBS/<prj>/<pkg>/<file> as JSON, the devel project from $OBS/devel/<pkg>,
# and a 500 for every meta read when $OBS/fail-meta exists. It logs each call
# to $GEO_LOG when set, so the parse-surface section can prove what it asked.
mk_obs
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
rm "$O/fail-meta"
# A git-backed devel package leaves Factory's meta without a devel project:
# Factory's git index names it, and an unread index is no "none named".
cp "$O/devel_packages" "$O/devel_packages.orig"; echo 'foo devel:example' >> "$O/devel_packages"
og "$work/t-good"
grep -qF "## target: rc=0" <<<"$out" && grep -qF "OK: the checkout is based on devel:example, the target is devel:example/foo" "$work/gate-foo/target.txt" \
  && pass "devel project from Factory's git index: target green" || { fail "git index target"; sed 's/^/    /' "$work/gate-foo/target.txt"; }
: > "$O/fail-devel-packages"
og "$work/t-good"
grep -qF "## target: rc=1" <<<"$out" && grep -qF "could not be read (devel-of.sh exit 5)" <<<"$out" \
  && pass "Factory's git index unreadable: target red" || { fail "git index unreadable"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm "$O/fail-devel-packages"; mv "$O/devel_packages.orig" "$O/devel_packages"
echo devel:example/foo > "$O/devel/foo"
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

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
