#!/bin/bash
# test-gate-obs-build.sh — --obs-build records OBS's build of the stamped tree.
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
        # tail-only: a log past geectl's 4 MiB read cap, whose default read is its tail
        case " $* " in *" --start 0 "*) h=1 ;; *) h="" ;; esac
        [ -e "$OB/head-fail" ] && [ -n "$h" ] && { echo "geectl: api.opensuse.org returned 500" >&2; exit 1; }
        [ -f "$OB/log-$5-$6-$4" ] && [ -e "$OB/tail-only" ] && [ -z "$h" ] \
          && { tail -n +2 "$OB/log-$5-$6-$4"; exit 0; }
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
json.dump({"project": "devel:example", "package": "foo", "srcmd5": "0123456789abcdef0123456789abcdef", "files": files}, open(target_path, "w"))
if link:
    files.insert(0, {"name": "_link", "size": 1, "mtime": 1, "md5": "1"})
json.dump({"project": "home:<you>:branches:devel:example", "package": "foo",
           "srcmd5": "0123456789abcdef0123456789abcdef", "link_lsrcmd5": None,
           "link_xsrcmd5": None, "link_error": None, "service_code": None,
           "service_lsrcmd5": None, "service_xsrcmd5": None, "service_error": None,
           "files": files}, open(path, "w"))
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
ej() { printf '{"label": "%s", "code": "%s"},' "$1" "$2"; }   # a red / not-judged entry
pj() {   # <label> <code> [origin code, - none] [detail] [origin detail]: a pre-existing entry, as geectl 0.3.6 gives it
  local oc=${3:-$2} od=${5:-}
  if [ "$oc" = - ]; then oc=null od=null; else oc="\"$oc\"" od="\"$od\""; fi
  printf '{"label": "%s", "code": "%s", "detail": "%s", "origin_code": %s, "origin_detail": %s},' "$1" "$2" "${4:-}" "$oc" "$od"; }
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
  && [ "$(sv "$SO" source_revs.foo)" = "$SRC" ] \
  && pass "--obs-build: every repo green from the stamped files, each log GREEN: recorded, stamp identity captured" \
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
# A log past geectl's 4 MiB read cap: its default read is the tail, without the
# Building … srcmd5 line (comfy-embedded-docs, sdrangel, gdal); the log is read from byte 0.
TO=$(obstamp); blog x86_64 "$SRC" finished; blog aarch64 "$SRC" finished; touch "$work/ob/tail-only"; vdgreen; ob
[ "$rc" = 0 ] && grep -qF "OBS build of tree ${TO:0:12} recorded" <<<"$out" && [ "$(sv "$SO" build.srcmd5)" = "$SRC" ] \
  && pass "--obs-build: a log longer than geectl's read cap is read from its head: recorded" \
  || { fail "--obs-build log past the read cap: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
touch "$work/ob/head-fail"; vdgreen; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "cannot read the build log of openSUSE_Tumbleweed/" <<<"$out" \
  && pass "--obs-build: a log whose head cannot be read is UNKNOWN, never green" \
  || { fail "--obs-build log head unreadable: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/tail-only" "$work/ob/head-fail"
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
vd FAILED "" "$(ej openSUSE_Tumbleweed/aarch64 failed)" "" "$(pj 16.1/x86_64 unresolvable)"; ob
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
# Judged for a devel or Factory target: Tumbleweed on x86_64 and aarch64; Leap is a note; any other repo or arch is a note, never red or pending.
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
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "$(pe 16.1/x86_64 building)"; ob --target openSUSE:Leap:16.1
[ "$rc" = 4 ] && grep -qF "VERDICT: PENDING" <<<"$out" && grep -qF "16.1/x86_64 building" <<<"$out" \
  && pass "--obs-build --target openSUSE:Leap:16.1: Leap 16.1 still building beside green Tumbleweed is PENDING (rc=4)" || { fail "--obs-build 16.1 building: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej 16.1/x86_64 failed)"; ob --target openSUSE:Leap:16.1
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64" <<<"$out" \
  && pass "--obs-build --target openSUSE:Leap:16.1: a red 16.1 is red" || { fail "--obs-build 16.1 red: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej 15.7/x86_64 failed)"; ob --repos '15\.7'
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "15.7/x86_64" <<<"$out" \
  && pass "--obs-build --repos '15\\.7': a red 15.7 is red" || { fail "--obs-build --repos 15.7: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
blogr 15.7 x86_64 finished; blogr 16.1 x86_64 finished
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)$(gl 16.1/x86_64)$(gl 15.7/x86_64)"; ob --repos '15\.7' --target openSUSE:Leap:16.1
[ "$rc" = 0 ] && [ "$(sv "$SO" build.others)" = "['15.7', '16.1']" ] && [ "$(sv "$SO" build.added)" = "['15.7']" ] \
  && pass "--obs-build --repos: a green 15.7 is recorded among the judged repos, beside 16.1, as one --repos added" || { fail "--obs-build --repos green: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
stt() { python3 -I -c 'import json, sys
st = json.load(open(sys.argv[1])); st["target"] = sys.argv[2]; json.dump(st, open(sys.argv[1], "w"))' "$SO" "$1"; }
stt openSUSE:Factory
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "" "$(ej 16.1/x86_64 failed)"; ob
[ "$rc" = 0 ] && grep -qF "note: Leap, not judged for this target (never red or pending): 16.1/x86_64 failed" <<<"$out" && [ "$(sv "$SO" build.others)" = "[]" ] \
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
tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "$NP")"; ob --target openSUSE:Leap:16.1
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, red in devel:example too (reported, not red): 16.1/x86_64 unresolvable" <<<"$out" \
  && [ "$(sv "$SO" build.preexisting)" = "['16.1/x86_64 unresolvable']" ] \
  && pass "--obs-build --target openSUSE:Leap:16.1 without a link: a 16.1 unresolvable the target has, same detail, is PRE-EXISTING" \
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
  ob --target "$tg" --repos '16\.1'
  [ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, red in devel:example too (reported, not red): 16.1/x86_64 unresolvable" <<<"$out" \
    && pass "--obs-build --target $tg --repos 16.1, no link and no stamp target: a 16.1 unresolvable it has, same detail, is PRE-EXISTING" \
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
stt devel:example/foo; tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "$NP")"; ob --target other:example/foo --repos '16\.1'
[ "$rc" = 0 ] && grep -qF "note: --target other:example/foo is not consulted: the reds are compared with devel:example/foo, the stamp's target" <<<"$out" \
  && grep -qF "PRE-EXISTING, red in devel:example too" <<<"$out" \
  && pass "--obs-build --target beside a stamp target: the stamp's is the reference, the option named as unused" \
  || { fail "--obs-build --target with a stamp target: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A red on a repo/arch the reference never built on is PRE-EXISTING; a green
# there, a failed history read or a repo the user named is red.
NV="$work/ob/never-devel:example-16.1-x86_64"
tgr "$(st_ x86_64 succeeded)$(lpd unresolvable "nothing provides python3-bar")"; : > "$NV"; ob --target openSUSE:Leap:16.1
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, never built in devel:example on 16.1/x86_64" <<<"$out" \
  && pass "--obs-build --target openSUSE:Leap:16.1: a repo/arch the reference never built on is PRE-EXISTING, whatever its detail" \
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
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(pj 16.1/aarch64 unresolvable)$(pj 16.1/x86_64 failed)"; ob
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
# geectl 0.3.6 calls a red PRE-EXISTING only for the origin's same code (an
# unresolvable: the same missing capabilities) and carries both sides in the
# payload: the gate takes that without reading the build results again, and on
# a repo/arch --repos or --arches names asks for the same detail too.
V1="nothing provides python3dist(foo) >= 1.0 needed by foo"; V2="nothing provides python3dist(foo) >= 2.0 needed by foo"
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(pj 16.1/x86_64 unresolvable unresolvable "$V2" "$V1")"
rm -f "$work/ob/results.json" "$work/ob/origin.json"; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, red in devel:example too (reported, not red): 16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: a PRE-EXISTING unresolvable geectl compared is taken from the payload, no build results read" \
  || { fail "--obs-build same names from the payload: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
for o in "--repos 16\.1" "--arches x86_64"; do
  # shellcheck disable=SC2086  # $o is an option and its value
  ob $o
  [ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
    && pass "--obs-build $o: a repo/arch the user named is not excused by equal names" \
    || { fail "--obs-build $o named: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(pj 16.1/x86_64 unresolvable unresolvable "$V1" "$V1")"; ob --arches x86_64
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" \
  && pass "--obs-build --arches x86_64: the same detail on a named repo/arch is PRE-EXISTING" \
  || { fail "--obs-build named, same detail: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(pj 16.1/x86_64 unresolvable broken)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: a PRE-EXISTING entry whose origin code differs is red" \
  || { fail "--obs-build origin other code: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd PENDING "" "" "$(pe openSUSE_Tumbleweed/aarch64 building)" "$(pj 16.1/x86_64 failed unresolvable)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 failed" <<<"$out" \
  && pass "--obs-build: a failed build the link origin has unresolvable is red, the rest still building or not" \
  || { fail "--obs-build origin unresolvable, mine failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A red geectl leaves is compared with the origin's build results: other
# missing names stay red.
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd unresolvable "$V2")"
orx "$(st_ x86_64 succeeded)$(lpd unresolvable "nothing provides python3-bar")"
vd FAILED "" "$(ej 16.1/x86_64 unresolvable)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: unresolvable in the link origin for other missing names is red" \
  || { fail "--obs-build origin other names: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# geectl 0.3.6 calls a red the origin has no build of PRE-EXISTING (no
# origin_code): GREEN on its own. The gate judges it as a red geectl leaves:
# red unless the origin or the stamp's devel project excuses it.
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(pj 16.1/x86_64 unresolvable - "$V2")"
orx "$(st_ x86_64 succeeded)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build: a red the link origin never built, GREEN by geectl 0.3.6 alone, is red" \
  || { fail "--obs-build origin never built: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A red on a repo the link origin lacks is compared with the devel project
# the stamp names, else it stays red.
stt other:devel/foo
orx "$(st_ x86_64 succeeded)"
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd unresolvable "$V2")"
dvr() { local d; d="$(lpd "$@")"; printf '{"results": [%s]}\n' "${d%,}" > "$work/ob/devel.json"; }
vd FAILED "" "$(ej 16.1/x86_64 unresolvable)"; dvr unresolvable "$V1"; ob --target openSUSE:Leap:16.1
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "PRE-EXISTING, red in other:devel too (reported, not red): 16.1/x86_64 unresolvable" <<<"$out" \
  && pass "--obs-build --target openSUSE:Leap:16.1: a red on a repo the reference lacks is judged against the stamp's devel project" \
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
vdgreen; ob; rm -f "$work/ob/origin.json"; vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(pj 16.1/x86_64 failed -)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "the link origin" <<<"$out" \
  && pass "--obs-build: a failed lookup of the link origin's results is UNKNOWN" \
  || { fail "--obs-build origin lookup failed: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
orx "$(st_ x86_64 failed)$(st_ aarch64 unresolvable)"; rx "$(st_ x86_64 failed)$(st_ aarch64 unresolvable)"
vd GREEN "" "" "" "$(pj openSUSE_Tumbleweed/x86_64 failed)$(pj openSUSE_Tumbleweed/aarch64 unresolvable)"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "no judged build succeeded" <<<"$out" \
  && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: GREEN with nothing green, only PRE-EXISTING reds, is UNKNOWN and keeps the recorded build" \
  || { fail "--obs-build only pre-existing: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
# geectl calls a linked package's failed build PRE-EXISTING when no job is
# recorded for it, GREEN on its own: it counts only once its job built the
# current sources (no job: UNKNOWN, older sources: PENDING).
blog x86_64 "$SRC" finished; blog aarch64 "$SRC" finished
rx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd failed "")"; orx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd failed "")"
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "$(pj 16.1/x86_64 failed)"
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
# The stamp's target is the link origin (devel:example), but --target
# openSUSE:Factory is the user's: Factory's scope is judged, Tumbleweed only,
# and the reds are still compared with the link origin (codenomad, swift-lang).
rm -f "$work/ob/verdict-argv"
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "" "$(ej 16.1/x86_64 failed)"; ob --target openSUSE:Factory
[ "$rc" = 0 ] && grep -qF -- "--target openSUSE:Factory" "$work/ob/verdict-argv" && [ "$(sv "$SO" build.scope)" = factory ] \
  && [ "$(sv "$SO" build.others)" = "[]" ] && [ "$(sv "$SO" build.factory)" = True ] \
  && grep -qF "note: --target openSUSE:Factory judges Factory's scope (no Leap 16): the reds are compared with devel:example/foo, the link origin" <<<"$out" \
  && pass "--obs-build --target openSUSE:Factory on a link: Factory's scope judged, the stamp recording it" \
  || { fail "--obs-build --target openSUSE:Factory on a link: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
orx "$(st_ x86_64 succeeded)$(st_ aarch64 unresolvable)$(lpd succeeded "")"; rx "$(st_ x86_64 succeeded)$(st_ aarch64 unresolvable)$(lpd failed "")"
vd FAILED "" "$(ej openSUSE_Tumbleweed/aarch64 unresolvable)"; ob --target openSUSE:Factory
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF "16.1/x86_64 failed" <<<"$out" && [ "$(sv "$SO" build.scope)" = factory ] \
  && [ "$(sv "$SO" build.preexisting)" = "['openSUSE_Tumbleweed/aarch64 unresolvable']" ] \
  && pass "--obs-build --target openSUSE:Factory: a Leap 16 red is not judged when the results are judged whole" \
  || { fail "--obs-build --target openSUSE:Factory rejudge: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
vd FAILED "" "$(ej openSUSE_Tumbleweed/aarch64 unresolvable)"; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && [ "$(sv "$SO" build.scope)" = factory ] \
  && grep -qF "note: Leap, not judged for this target (never red or pending): 16.1/x86_64 failed" <<<"$out" \
  && [ "$(sv "$SO" build.leap_notes)" = "['16.1/x86_64 failed']" ] \
  && pass "--obs-build without --target: the stamp's devel target judges no Leap 16, a red there is a note" \
  || { fail "--obs-build devel scope: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
for lt in openSUSE:Leap:16.1 openSUSE:Backports:SLE-16.1; do
  vd FAILED "" "$(ej openSUSE_Tumbleweed/aarch64 unresolvable)"; ob --target "$lt"
  [ "$rc" = 1 ] && grep -qF "VERDICT: RED" <<<"$out" && grep -qF "16.1/x86_64" <<<"$out" && [ -z "$(sv "$SO" build)" ] \
    && pass "--obs-build --target $lt: a Leap target judges Leap 16, a red there is red" \
    || { fail "--obs-build --target $lt scope: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
done
vd GREEN "$(gl openSUSE_Tumbleweed/x86_64)$(gl openSUSE_Tumbleweed/aarch64)" "" "" "" "$(ej 16.1/x86_64 failed)$(ej 15.7/x86_64 failed)"; ob
[ "$rc" = 0 ] && grep -qF "VERDICT: GREEN" <<<"$out" && grep -qF -- "--target openSUSE:Factory" "$work/ob/verdict-argv" \
  && grep -qF "note: Leap, not judged for this target (never red or pending): 16.1/x86_64 failed, 15.7/x86_64 failed" <<<"$out" \
  && [ "$(sv "$SO" build.scope)" = factory ] && [ "$(sv "$SO" build.leap_notes)" = "['16.1/x86_64 failed', '15.7/x86_64 failed']" ] \
  && pass "--obs-build: a devel target asks geectl for Factory's scope, the Leap reds it leaves unjudged a note in the stamp" \
  || { fail "--obs-build devel scope, geectl's not_judged: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
orx "$(st_ x86_64 succeeded)$(st_ aarch64 succeeded)$(lpd succeeded "")"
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
vd GREEN "$(gl 16.0/x86_64)" "" "" "$(pj openSUSE_Tumbleweed/x86_64 failed)$(pj openSUSE_Tumbleweed/aarch64 unresolvable)"; ob --target openSUSE:Leap:16.0
[ "$rc" = 0 ] && [ "$(sv "$SO" build.factory)" = False ] && [ "$(sv "$SO" build.others)" = "['16.0']" ] && [ "$(sv "$SO" build.added)" = "[]" ] \
  && pass "--obs-build --target openSUSE:Leap:16.0: Tumbleweed only PRE-EXISTING, 16.0 green: GREEN, but no Tumbleweed build recorded for Factory" \
  || { fail "--obs-build Tumbleweed pre-existing, 16.0 green: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'garbage\n' > "$work/ob/link-target.json"; ob
[ "$rc" = 1 ] && grep -qF "VERDICT: UNKNOWN" <<<"$out" && grep -qF "cannot read the link of" <<<"$out" \
  && [ "$(sv "$SO" build.kind)" = obs ] \
  && pass "--obs-build: an unreadable link target is UNKNOWN and keeps the recorded build" \
  || { fail "--obs-build link target unreadable: rc=$rc"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$work/ob/link-target.json"

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
