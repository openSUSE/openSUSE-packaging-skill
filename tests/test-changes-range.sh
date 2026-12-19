#!/bin/bash
# test-changes-range.sh — changes-range.py reports the versions the new
# .changes entries describe that the target's .changes already documents
# (REPEATED), and a checkout older than its target (OLDER). The upstream
# releases a bump crosses are `geectl changelog validate` (upstream-releases), not this
# script: it fetches nothing. One re-review BLOCKed on the first (zpaqfranz
# 65.13-65.15, bullets for 65.14 and 65.13 the target already documented).
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CR="$HERE/../skills/opensuse-packaging/scripts/changes-range.py"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

# geectl is served from CR_GEectl (remote cat / link-target only — anything
# else must not run). The script fetches nothing: no URL stub, no gh.
mkdir -p "$work/stub"
cat > "$work/stub/sitecustomize.py" <<'PY'
import os, subprocess
_real_run = subprocess.run
def _run(cmd, *a, **k):
    if cmd and cmd[0] == "geectl":
        # CR_GEectl: `remote cat --format text PRJ PKG FILE` served from
        # CR_GEectl/PRJ/PKG/FILE, `remote link-target PRJ PKG --format json` from
        # CR_GEectl/link-target/PRJ/PKG
        root = os.environ.get("CR_GEectl")
        if root and cmd[1:3] == ["remote", "cat"] and cmd[3:5] == ["--format", "text"] and len(cmd) == 8:
            path = os.path.join(root, *cmd[5:])
            if os.path.isfile(path):
                return subprocess.CompletedProcess(cmd, 0, open(path).read(), "")
            return subprocess.CompletedProcess(
                cmd, 3, "",
                "error: https://api.opensuse.org/public/source/%s returned 404\n"
                "remediation: check the project, package, or request name and retry\n"
                % "/".join(cmd[5:]))
        if root and cmd[1:3] == ["remote", "link-target"] and cmd[5:] == ["--format", "json"]:
            path = os.path.join(root, "link-target", *cmd[3:5])
            if os.path.isfile(path):
                return subprocess.CompletedProcess(cmd, 0, open(path).read(), "")
            return subprocess.CompletedProcess(
                cmd, 3, "", '{"error":{"code":"not_found","context":"fake 404"}}')
        return subprocess.CompletedProcess(cmd, 1, "", "geectl must not run in this suite")
    return _real_run(cmd, *a, **k)
subprocess.run = _run
PY

GH='https://github.com/someone/thing'
spec() {  # spec <dir> <version> [Source0] [URL]
  mkdir -p "$1"
  printf 'Name:           thing\nVersion:        %s\nRelease:        0\nURL:            %s\nSource0:        %s\n' \
    "$2" "${4:-$GH}" "${3:-$GH/archive/refs/tags/v%{version\}.tar.gz}" > "$1/thing.spec"
}
# entry <text> — one .changes entry, led by the blank lines that part it from the
# one before (a command substitution keeps leading newlines, not trailing ones)
# one, with a time of day of its own: no two real entries share a header line
entry() {
  local n; n=$(printf '%s' "$1" | cksum); n=${n%% *}
  printf '\n\n%s\nMon Nov  2 %02d:%02d:%02d UTC 2026 - Packager <packager@example.org>\n\n%s' \
    '-------------------------------------------------------------------' $((n % 24)) $((n / 24 % 60)) $((n / 1440 % 60)) "$1"
}
# pkg <name> <old version> <new version> <old entries> <new entries> [Source0] [URL]
pkg() {
  local d="$work/$1"; rm -rf "$d"
  spec "$d/base" "$2" "${6:-}" "${7:-}"; spec "$d/co" "$3" "${6:-}" "${7:-}"
  printf '%s\n' "${4#$'\n\n'}" > "$d/base/thing.changes"
  printf '%s\n\n%s\n' "${5#$'\n\n'}" "${4#$'\n\n'}" > "$d/co/thing.changes"
  echo "$d"
}
# run <name> <expected rc> <expected text> <dir> [args] — LAST holds the output
run() {
  local name=$1 want=$2 text=$3 d=$4; shift 4
  local rc
  LAST="$(PYTHONPATH="$work/stub" CR_GEectl="$work/geectl" \
    python3 "$CR" "$d/co" --base "$d/base" "$@" 2>&1)"; rc=$?
  [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$LAST" && pass "$name (rc=$want)" || {
    fail "$name: expected rc=$want and '$text', got rc=$rc"; printf '%s\n' "$LAST" | sed 's/^/    /'; }
}
# runc: the same for a checkout that names its own target (geectl, git): no --base
runc() {
  local name=$1 want=$2 text=$3 d=$4; shift 4
  local rc
  LAST="$(PYTHONPATH="$work/stub" CR_GEectl="$work/geectl" \
    python3 "$CR" "$d" "$@" 2>&1)"; rc=$?
  [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$LAST" && pass "$name (rc=$want)" || {
    fail "$name: expected rc=$want and '$text', got rc=$rc"; printf '%s\n' "$LAST" | sed 's/^/    /'; }
}
has() { grep -qF -- "$2" <<<"$LAST" && pass "$1" || { fail "$1: no '$2' in"; printf '%s\n' "$LAST" | sed 's/^/    /'; }; }
hasnt() { ! grep -qF -- "$2" <<<"$LAST" && pass "$1" || { fail "$1: '$2' in"; printf '%s\n' "$LAST" | sed 's/^/    /'; }; }

out="$(python3 "$CR" --help 2>&1)"; rc=$?
[ $rc = 0 ] && grep -q '^Exit:' <<<"$out" && pass "--help names its exit codes" || fail "--help: rc=$rc"
out="$(python3 "$CR" --bogus 2>&1)"; rc=$?
[ $rc = 2 ] && grep -qF "unrecognized arguments: --bogus" <<<"$out" && pass "unknown option (rc=2)" || fail "unknown option: rc=$rc $out"

OLD97=$(entry '- Update to version 0.9.97:
  * Faster graph build')
ZS="$GH/archive/refs/tags/%{version}.tar.gz#/thing-%{version}.tar.gz"

# zpaqfranz re-review: the target already documents 65.13-65.15; the new entry
# repeats 65.14 and 65.13 as sub-headings.
d=$(pkg zpaq 65.15 65.16 "$(entry '- Update to 65.15 (upstream notes this release is still to be
  stabilized):
  * Lower memory use')$(entry '- Update to 65.14:
  * t -ssd')$(entry '- Update to 65.13:
  * Guards')" "$(entry '- Update to 65.16:
  * New repack command
  * 65.14: t with a path and -ssd: multithreaded verification
  * 65.13: self-overwrite guards')" "$ZS")
run "zpaqfranz: versions the target documents, described again" 1 "REPEATED: 65.14" "$d"
has "65.13 too" "REPEATED: 65.13"; hasnt "65.16 is new" "REPEATED: 65.16"
hasnt "nothing crossed" "MISSING"
# A version only mentioned (not described) is no repeat.
d=$(pkg zpaq 65.15 65.16 "$(entry '- Update to 65.15:')$(entry '- Update to 65.14:')" "$(entry '- Update to 65.16:
  * Fixes the regression 65.14 brought in')" "$ZS")
run "a mention of an old version is no repeat" 0 "VERDICT: CLEAN" "$d"

# dtrx, doctest: a whitespace fix in an old entry, even the one right below the
# new entry, does not make it new; coverage-tools: a wrapped line that starts
# with an old version heads nothing.
d=$(pkg dtrx 65.15 65.16 "$(entry '- Update to 65.15:
  * Lower memory use')$(entry '- Update to 65.14:
  * t -ssd')" "$(entry '- Update to 65.16:
  * New repack command
- Remove a stale file, which made set_version pick
  65.14, the duplicate service')" "$ZS")
sed -i 's/^  \* t -ssd$/  * t -ssd   /; s/^  \* Lower memory use$/  * Lower memory use  /' "$d/co/thing.changes"
grep -qF '  * t -ssd   ' "$d/co/thing.changes" && grep -qF '  * Lower memory use  ' "$d/co/thing.changes" \
  && pass "dtrx: the old entries really differ" || fail "dtrx fixture"
run "an edited old entry and a wrapped line repeat nothing" 0 "VERDICT: CLEAN" "$d"

# A checkout behind its target (a stale branch) is a downgrade, not a clean range.
d=$(pkg older 0.9.99 0.9.97 "$(entry '- Update to version 0.9.99:')" "$(entry '- Fix the build')")
run "older than the target" 1 "OLDER: 0.9.97 here is older than 0.9.99" "$d"
hasnt "older: no verdict of clean" "CLEAN"

# A packaged pre-release sorts before its release: 1.3.0~rc1 -> 1.3.0 is no downgrade.
d=$(pkg rcbase 1.3.0~rc1 1.3.0 "$(entry '- Update to 1.3.0~rc1:')" "$(entry '- Update to 1.3.0:')")
run "a pre-release before its release" 0 "VERDICT: CLEAN" "$d"

# A top entry amended in place (gate.sh --amend-top) keeps its header and is
# still the new entry; its own older headings repeat nothing.
d="$work/amend"; rm -rf "$d"; spec "$d/base" 0.9.97; spec "$d/co" 0.9.99
H='-------------------------------------------------------------------
Mon Nov  2 09:00:00 UTC 2026 - Packager <packager@example.org>
'
printf '%s\n- Update to version 0.9.97:\n  * Faster graph build\n' "$H" > "$d/base/thing.changes"
printf '%s\n- Update to version 0.9.99:\n  * serve\n- Update to version 0.9.98:\n  * Paths\n- Update to version 0.9.97:\n  * Faster graph build\n' \
  "$H" > "$d/co/thing.changes"
run "an amended top entry is the new entry" 0 "VERDICT: CLEAN" "$d"

# "Changes since V" is about what came after V: no heading of V.
d=$(pkg since 65.15 65.16 "$(entry '- Update to 65.15:')" "$(entry '- Update to 65.16:
- Changes since 65.15:
  * New repack command')" "$ZS")
run "\"Changes since V\" describes no V" 0 "VERDICT: CLEAN" "$d"

# geectl working copies: a branch against its link origin (or --target)
# through geectl remote cat, a direct commit against its committed copy.
gt() { git -c user.name=t -c user.email=t@example.com -c init.defaultBranch=main "$@"; }
mkdir -p "$work/geectl/devel:example/thing" "$work/geectl/link-target/home:<you>:branches:devel:example"
d=$(pkg gw 0.9.97 0.9.99 "$OLD97" "$(entry '- Update to version 0.9.99:')")
cp "$d/base/thing.spec" "$d/base/thing.changes" "$work/geectl/devel:example/thing/"
printf '%s' '{"project": "home:<you>:branches:devel:example", "package": "thing", "target": {"project": "devel:example", "package": "thing"}}' \
  > "$work/geectl/link-target/home:<you>:branches:devel:example/thing"
mkdir -p "$d/wc" && cp "$d/base/thing.spec" "$d/base/thing.changes" "$d/wc/"
{ gt -C "$d/wc" init -q && gt -C "$d/wc" add . && gt -C "$d/wc" commit -qm base \
  && gt -C "$d/wc" config geectl.package thing \
  && gt -C "$d/wc" config geectl.project 'home:<you>:branches:devel:example' \
  && cp "$d/co/thing.spec" "$d/co/thing.changes" "$d/wc/"; } || fail "geectl fixture"
runc "geectl: a branch against its link origin" 0 "against devel:example/thing" "$d/wc"
runc "geectl: --target" 0 "against devel:example/thing" "$d/wc" --target devel:example/thing
runc "geectl: a --target without the package is a new package" 0 "new package" "$d/wc" --target devel:other/thing
printf '%s' '{"project": "home:<you>:branches:devel:example", "package": "thing", "target": null}' \
  > "$work/geectl/link-target/home:<you>:branches:devel:example/thing"
runc "geectl: a direct commit against its committed copy" 0 "against the committed copy" "$d/wc"

# git checkouts: the upstream tracking branch, or --git-base.
d=$(pkg git 0.9.97 0.9.99 "$OLD97" "$(entry '- Update to version 0.9.99:')")
{ gt -C "$d/base" init -q && gt -C "$d/base" add . && gt -C "$d/base" commit -qm base && gt clone -q "$d/base" "$d/clone" \
  && cp "$d/co/thing.spec" "$d/co/thing.changes" "$d/clone/"; } || fail "git fixture"
runc "git: the upstream branch" 0 "against origin/main" "$d/clone"
runc "git: --git-base" 0 "against main" "$d/clone" --git-base main

# Nothing to compare: no version change, or a new package.
d=$(pkg same 0.9.97 0.9.97 "$OLD97" "$(entry '- Add a patch')")
run "no version change" 0 "no version change" "$d"
d=$(pkg new 0.9.97 0.9.99 "$OLD97" "$(entry '- Initial package')"); rm -rf "$d/base"
run "new package" 0 "new package" "$d"
d=$(pkg nochanges 0.9.97 0.9.99 "$OLD97" "x"); rm -f "$d/co/thing.changes"
run "no .changes in the checkout" 2 "thing.changes" "$d"

[ $fails -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
