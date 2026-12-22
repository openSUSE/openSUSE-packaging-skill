#!/bin/bash
# test-gate-stamp.sh — --build-log against the tree, the stamp a GREEN run writes, scmsync
# checkouts and a fresh mkpac.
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
mk_obs
mk_scbin
mk_bin
P='home:<you>:branches:devel:example'
sv() { python3 -I -c 'import json, sys
v = json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    v = v.get(k) if isinstance(v, dict) else None
print("" if v is None else v)' "$1" "$2" 2>/dev/null; }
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
REV=$(printf -- '--%s' review)
( cd "$work/t-st" && g add foo.changes foo.spec && g commit -qm co ) || fail "git in the working copy"
echo "- one more bullet" >> "$work/t-st/foo.changes"; git -C "$work/t-st" add foo.changes

# --build-log is checked against the tree: gate.sh's Python, read out of it, runs
# here without the OBS services the full gate needs.
sed -n "/^read -r -d '' PY <<'PYEOF'\$/,/^PYEOF\$/p" "$GATE" | sed '1d;$d' > "$work/gate-py.py"
pyg() { out="$(OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" python3 -I "$work/gate-py.py" "$@" 2>&1)"; rc=$?; }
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

# --show prints the stamp, read-only, against the checkout's tree now.
shw() { out="$(OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" bash "$GATE" "$work/t-st" --show "$@" 2>&1)"; rc=$?; }
rm -f "$SF"; shw
[ "$rc" = 3 ] && grep -q "^STAMP: none" <<<"$out" && pass "--show without a stamp: rc 3, says none" \
  || { fail "--show no stamp: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
st12=$(mkstamp | cut -c1-12)
python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); d["review"] = {"verdict": "PASS", "time": "T1"}
d["build"] = {"verdict": "GREEN", "kind": "obs", "srcmd5": "abcdef0123456789", "repos": ["openSUSE_Tumbleweed/x86_64"], "factory": True, "preexisting": []}
json.dump(d, open(sys.argv[1], "w"))' "$SF"
before=$(sha256sum "$SF"); shw
[ "$rc" = 0 ] && grep -qF "tree: $st12 matches" <<<"$out" && grep -qF "review: PASS at T1" <<<"$out" \
  && grep -qF "build: OBS, sources abcdef012345" <<<"$out" && grep -qF "build repos: openSUSE_Tumbleweed/x86_64; tumbleweed green: True" <<<"$out" \
  && grep -qF "stamp identity: none recorded" <<<"$out" \
  && [ "$(sha256sum "$SF")" = "$before" ] \
  && pass "--show of the current tree: rc 0, tree, build and review, the stamp unchanged" \
  || { fail "--show current tree: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
cp "$work/t-st/foo.spec" "$work/t-st.spec.bak"; echo "# edit" >> "$work/t-st/foo.spec"; shw
[ "$rc" = 3 ] && grep -qF "tree: $st12 DIFFERS" <<<"$out" && [ "$(sha256sum "$SF")" = "$before" ] \
  && pass "--show after an edit: rc 3, the tree differs, the stamp unchanged" \
  || { fail "--show edited tree: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
mv "$work/t-st.spec.bak" "$work/t-st/foo.spec"
# the restored file's stat is new, so a plain git status would rewrite the index
idx=$(sha256sum "$work/t-st/.git/index"); shw
[ "$rc" = 0 ] && [ "$(sha256sum "$work/t-st/.git/index")" = "$idx" ] \
  && pass "--show leaves git's index as it was" || fail "--show index: rc=$rc, index rewritten"
shw --full
[ "$rc" = 2 ] && grep -qF -- "--show prints the recorded stamp and runs no gate" <<<"$out" \
  && pass "--show with a gate option: usage error" || { fail "--show --full: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkstamp > /dev/null; og "$work/t-st"
grep -q "^VERDICT: RED" <<<"$out" && [ ! -e "$SF" ] && pass "a red gate run deletes the stamp" \
  || { fail "red run and the stamp"; printf '%s\n' "$out" | tail -3 | sed 's/^/    /'; }
grep -qF "## tracked: rc=0" <<<"$out" && pass "a checkout whose files git tracks: tracked green" \
  || { fail "tracked checkout: tracked not green"; printf '%s\n' "$out" | sed 's/^/    /'; }
# geectl commit sends the index: a spec edited after geectl add is not what the
# commit sends, so the gate is red there and stamps nothing (pr-guard refuses the commit).
co "$work/t-loose" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
echo "# edited after geectl add" >> "$work/t-loose/foo.spec"
og "$work/t-loose"
grep -qF "## tracked: rc=1" <<<"$out" \
  && grep -qF "RED: foo.spec changed but not staged; geectl commit sends the staged files: geectl add foo.spec --live, then rerun gate.sh" <<<"$out" \
  && grep -q "^VERDICT: RED — .*tracked" <<<"$out" && [ ! -e "$SF" ] \
  && pass "a file changed after geectl add: tracked red, nothing stamped" \
  || { fail "unstaged edit: not red"; printf '%s\n' "$out" | sed 's/^/    /'; }
for fl in assume-unchanged skip-worktree; do
  git -C "$work/t-loose" update-index --$fl foo.spec
  og "$work/t-loose"
  grep -qF "## tracked: rc=1" <<<"$out" && grep -qF "RED: foo.spec carries an index flag or an unmerged entry" <<<"$out" \
    && pass "a file hidden by $fl: tracked red" \
    || { fail "$fl: not red"; printf '%s\n' "$out" | sed 's/^/    /'; }
  git -C "$work/t-loose" update-index --no-$fl foo.spec
done
git -C "$work/t-loose" add foo.spec
# a staged file deleted from the working copy: geectl rm, not geectl add
mv "$work/t-loose/foo.changes" "$work/t-loose.changes"
og "$work/t-loose"
grep -qF "## tracked: rc=1" <<<"$out" \
  && grep -qF "RED: foo.changes changed but not staged; geectl commit sends the staged files: geectl rm foo.changes --live, then rerun gate.sh" <<<"$out" \
  && pass "a staged file deleted: tracked red, geectl rm --live named" \
  || { fail "deleted staged file"; printf '%s\n' "$out" | sed 's/^/    /'; }
mv "$work/t-loose.changes" "$work/t-loose/foo.changes"
og "$work/t-loose"
grep -qF "## tracked: rc=0" <<<"$out" && pass "the edit once geectl added: tracked green" \
  || { fail "staged edit: tracked not green"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A GREEN run writes the stamp its GREEN line names: that needs the real OBS
# services, so only where they are installed.
if [ -x /usr/lib/obs/service/source_validator ] && [ -x /usr/lib/obs/service/download_files ]; then
  co "$work/t-green" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
  printf 'Name:           foo\nVersion:        1.0\nRelease:        0\nSummary:        t\nLicense:        MIT\n%%description\nt\n%%files\n%%changelog\n' \
    > "$work/t-green/foo.spec"
  sed -i '4s/^- Update to 1.0$/- Build with the system zlib/' "$work/t-green/foo.changes"
  git -C "$work/t-green" add foo.changes foo.spec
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
  git -C "$work/t-ne" add qux.changes qux.spec
  SQ="$GS/qux/home:<you>:branches:devel:example.json"
  out="$(OBS=$O HOME="$work/home" PATH="$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/t-ne" --no-entry "a comment-only cleanup" 2>&1)"
  grep -q "^VERDICT: GREEN — .*no new .changes entry: a comment-only cleanup" <<<"$out" \
    && python3 -I -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("no_entry") != "a comment-only cleanup")' "$SQ" \
    && pass "--no-entry: GREEN names the reason, and the stamp records it" \
    || { fail "--no-entry on a GREEN run"; printf '%s\n' "$out" | sed 's/^/    /'; }
else
  echo "SKIP: --no-entry on a GREEN run (no OBS source_validator/download_files)"
fi


# Stamp identity: source_revs names the expanded srcmd5 of the stamped package
# only when a bracket capture (plain, expanded, plain, expanded) proves it and
# the expanded files are the stamped tree; else {} and a reason, never a guess.
# gitea_head_sha is null outside a git-backed checkout (the scmsync section).
mkdir -p "$work/ibin" "$work/idseq"
cat > "$work/ibin/geectl" <<'EOF'
#!/bin/bash
# Serves $IDSEQ/{plain,expanded}{1,2}.json in call order per kind; @ERR fails.
kind=plain; for a in "$@"; do [ "$a" = --expand ] && kind=expanded; done
n=1; [ -f "$IDSEQ/n-$kind" ] && n=$(($(cat "$IDSEQ/n-$kind") + 1)); echo "$n" > "$IDSEQ/n-$kind"
printf '%s %s\n' "$kind" "$*" >> "$IDSEQ/calls"
f="$IDSEQ/$kind$n.json"; [ -f "$f" ] || f="$IDSEQ/${kind}2.json"
[ -f "$f" ] || { echo "fake geectl: no $f" >&2; exit 1; }
grep -qx '@ERR' "$f" && { echo "geectl: api.opensuse.org returned 500" >&2; exit 1; }
cat "$f"
EOF
chmod +x "$work/ibin/geectl"
idpay() { # <checkout> <project> <package> <kind>: the four listing payloads
  rm -f "$work/idseq"/plain*.json "$work/idseq"/expanded*.json "$work/idseq"/n-* "$work/idseq/calls"
  IDSEQ="$work/idseq" python3 -I - "$@" <<'PY'
import hashlib, json, os, sys
d, prj, pkg, kind = sys.argv[1:5]
seq = os.environ["IDSEQ"]
def md5(name):
    return hashlib.md5(open(os.path.join(d, name), "rb").read()).hexdigest()
fm = {n: md5(n) for n in ("foo.spec", "foo.changes", "_service", "_multibuild")
      if os.path.isfile(os.path.join(d, n))}
def files(m):
    return [{"name": n, "size": 1, "mtime": 1, "md5": v} for n, v in sorted(m.items())]
plain_md5, exp_md5 = "1" * 32, "2" * 32
base = {"project": prj, "package": pkg, "rev": None, "link_lsrcmd5": None,
        "link_xsrcmd5": None, "link_error": None, "service_code": None,
        "service_lsrcmd5": None, "service_xsrcmd5": None, "service_error": None,
        "include_deleted": False}
plain = dict(base, srcmd5=plain_md5, expand=False, files=files(fm))
exp = dict(base, srcmd5=plain_md5, expand=True, files=files(fm))
if kind in ("link", "link-unnamed", "moved", "expanded-moved", "wrong-files",
            "link-service", "service-error"):
    plain["files"] = files(dict(fm, _link="3" * 32))
    plain["link_lsrcmd5"] = plain_md5
    exp["srcmd5"] = exp_md5
    exp["link_lsrcmd5"] = plain_md5
    if kind != "link-unnamed":
        plain["link_xsrcmd5"] = exp_md5
        exp["link_xsrcmd5"] = exp_md5.upper()
if kind in ("service", "link-service", "service-error"):
    svc = {"_service:download_files:foo.tar.gz": "4" * 32}
    plain["files"] = files(dict(fm, **svc))
    exp["files"] = files(dict(fm, **svc))
    exp["srcmd5"] = exp_md5
    for p in (plain, exp):
        p["service_code"] = "succeeded"
        p["service_lsrcmd5"] = plain_md5
        p["service_xsrcmd5"] = exp_md5
    if kind == "link-service":
        plain["link_xsrcmd5"] = "5" * 32  # the link stage, not the final identity
        exp["link_xsrcmd5"] = "5" * 32
    if kind == "service-error":
        plain["service_error"] = "download failed"
        exp["service_error"] = "download failed"
if kind == "wrong-files":
    exp["files"] = files(dict(fm, **{"foo.spec": "6" * 32}))
if kind == "duplicate":
    plain["files"] = plain["files"] + plain["files"][:1]
if kind == "wrong-project":
    plain["project"] = "devel:other"
if kind == "running":
    for p in (plain, exp):
        p["service_code"] = "running"
        p["service_lsrcmd5"] = plain_md5
        p["service_xsrcmd5"] = plain_md5
if kind == "link-error":
    plain["link_error"] = "unresolvable"
if kind == "binding":
    plain["files"] = files(dict(fm, _link="3" * 32))
    plain["link_lsrcmd5"] = "8" * 32
    plain["link_xsrcmd5"] = exp_md5
    exp["srcmd5"] = exp_md5
    exp["link_lsrcmd5"] = plain_md5
    exp["link_xsrcmd5"] = exp_md5
if kind == "unbound":
    exp["srcmd5"] = exp_md5
if kind == "unnamed-service":
    plain["files"] = files(fm)
    exp["files"] = files(fm)
    exp["srcmd5"] = exp_md5
if kind == "malformed":
    plain["srcmd5"] = "abc"
    exp["srcmd5"] = "abc"
plain2, exp2 = dict(plain), dict(exp)
if kind == "moved":
    plain2 = dict(plain, link_xsrcmd5="7" * 32)
if kind == "expanded-moved":
    exp2 = dict(exp, srcmd5="7" * 32, link_xsrcmd5="7" * 32)
for name, payload in (("plain1", plain), ("plain2", plain2),
                      ("expanded1", exp), ("expanded2", exp2)):
    json.dump(payload, open(os.path.join(seq, name + ".json"), "w"))
PY
}
idco() { # <kind>: a fresh checkout of foo in $P, a _service tracked when serviced
  co "$work/t-id" "$P" devel:example "$O/devel:example/foo"
  case $1 in service|link-service|service-error|unnamed-service)
    printf '<services/>\n' > "$work/t-id/_service"; git -C "$work/t-id" add _service ;; esac
  rm -f "$work/id-stamp.json"
}
pyi() { out="$(IDSEQ="$work/idseq" HOME="$work/home" PATH="$work/ibin:$PATH" python3 -I "$work/gate-py.py" "$@" 2>&1)"; rc=$?; }
idcase() { # <kind> <expected source_revs json>
  idco "$1"; idpay "$work/t-id" "$P" foo "$1"
  pyi stamp "$work/id-stamp.json" "$work/t-id" "$P" foo ""
  got=$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d.get("source_revs"), sort_keys=True), d.get("gitea_head_sha"))' "$work/id-stamp.json" 2>/dev/null)
  [ "$rc" = 0 ] && [ "$got" = "$2 None" ] && pass "stamp identity: $1" \
    || { fail "stamp identity $1: rc=$rc got '$got' want '$2 None'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
idcase plain '{"foo": "11111111111111111111111111111111"}'
idcase link '{"foo": "22222222222222222222222222222222"}'
idcase service '{"foo": "22222222222222222222222222222222"}'
idcase link-unnamed '{}'
idcase service-error '{}'
idcase moved '{}'
idcase expanded-moved '{}'
idcase wrong-files '{}'
idcase malformed '{}'
idcase link-service '{}'
idcase duplicate '{}'
idcase wrong-project '{}'
idcase running '{}'
idcase link-error '{}'
idcase binding '{}'
idcase unbound '{}'
idcase unnamed-service '{}'
# The bracket is four reads in order, and a failed first read stops it.
idco link; idpay "$work/t-id" "$P" foo link
pyi stamp "$work/id-stamp.json" "$work/t-id" "$P" foo ""
[ "$(cut -d' ' -f1 "$work/idseq/calls" | tr '\n' ' ')" = "plain expanded plain expanded " ] \
  && grep -qF "stamp identity: foo=22222222222222222222222222222222" <<<"$out" \
  && pass "stamp identity: bracket reads plain, expanded, plain, expanded" \
  || { fail "stamp identity bracket order"; cat "$work/idseq/calls" 2>/dev/null; printf '%s\n' "$out" | sed 's/^/    /'; }
printf '@ERR\n' > "$work/idseq/plain1.json"; rm -f "$work/idseq/n-plain" "$work/idseq/n-expanded" "$work/idseq/calls" "$work/id-stamp.json"
pyi stamp "$work/id-stamp.json" "$work/t-id" "$P" foo ""
[ "$rc" = 0 ] && [ "$(wc -l < "$work/idseq/calls")" = 1 ] \
  && grep -qF "stamp identity: none" <<<"$out" \
  && pass "stamp identity: a failed lookup stamps no identity and is not retried" \
  || { fail "stamp identity failed lookup: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A dotted package name is the exact source key; a _multibuild flavor is not a
# second source package.
idco plain; git -C "$work/t-id" config geectl.package foo.bar
printf '<multibuild><flavor>test</flavor></multibuild>\n' > "$work/t-id/_multibuild"
git -C "$work/t-id" add _multibuild
idpay "$work/t-id" "$P" foo.bar plain
pyi stamp "$work/id-stamp.json" "$work/t-id" "$P" foo.bar ""
python3 -I -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("source_revs") != {"foo.bar": "1" * 32})' "$work/id-stamp.json" \
  && pass "stamp identity: dotted package, exact one source key" \
  || { fail "stamp identity dotted package"; printf '%s\n' "$out" | sed 's/^/    /'; }
# --review captures the identity when OBS holds the tree by then, and a later
# failed capture does not erase the proven one.
idco link; idpay "$work/t-id" "$P" foo link
printf '@ERR\n' > "$work/idseq/plain1.json"
pyi stamp "$SF" "$work/t-id" "$P" foo ""
idpay "$work/t-id" "$P" foo link
echo "PASS — tree $(sv "$SF" tree | cut -c1-12) — clean" > "$work/rv-id.txt"
out="$(IDSEQ="$work/idseq" HOME="$work/home" PATH="$work/ibin:$PATH" bash "$GATE" "$work/t-id" "$REV" "$work/rv-id.txt" 2>&1)"; rc=$?
[ "$rc" = 0 ] && [ "$(sv "$SF" source_revs.foo)" = "22222222222222222222222222222222" ] \
  && pass "stamp identity: --review captures it once OBS holds the tree" \
  || { fail "stamp identity --review capture: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
idpay "$work/t-id" "$P" foo moved
out="$(IDSEQ="$work/idseq" HOME="$work/home" PATH="$work/ibin:$PATH" bash "$GATE" "$work/t-id" "$REV" "$work/rv-id.txt" 2>&1)"; rc=$?
[ "$rc" = 0 ] && [ "$(sv "$SF" source_revs.foo)" = "22222222222222222222222222222222" ] \
  && pass "stamp identity: a moved re-capture at --review keeps the proven identity" \
  || { fail "stamp identity --review moved: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
shw
grep -qF "stamp identity: foo=22222222222222222222222222222222" <<<"$out" \
  && pass "--show prints the stamp identity" \
  || { fail "--show stamp identity"; printf '%s\n' "$out" | sed 's/^/    /'; }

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
[ "$(sv "$SC" gitea_head_sha)" = "$(git -C "$work/t-scm" rev-parse HEAD)" ] \
  && python3 -I -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("source_revs") != {})' "$SC" \
  && pass "scmsync stamp: gitea_head_sha is the synced commit, no source identity" \
  || { fail "scmsync stamp identity"; printf '%s\n' "$out" | sed 's/^/    /'; }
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

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
