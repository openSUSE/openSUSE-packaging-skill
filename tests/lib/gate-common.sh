# gate-common.sh — helpers and fixture builders shared by the test-gate-*.sh
# suites. Functions and constants only: each suite makes its own mktemp $work,
# HOME and TMPDIR, sets HERE, GATE, GS and fails=0, then sources this and calls
# the builders it needs. Nothing here runs a gate or asserts.
# shellcheck shell=bash
# shellcheck disable=SC2015,SC2034,SC2154  # the assertion idiom as in the suites; SEP and O
# are read by the suites that source this, which set work, GATE and fails
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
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
# mk_unbw: an env and a timeout first on PATH that drop the sandbox: each prints
# bwrap's namespace message, then runs the command bwrap would have run, without bwrap.
mk_unbw() {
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
}
SEP=-------------------------------------------------------------------
g() { git -c user.name=t -c user.email=t@example.com "$@"; }
# mk_bin: the fake geectl in $work/bin that serves Factory from $FACTORY, and
# $work/factory, Factory's one-entry foo.changes.
mk_bin() {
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
    echo "{\"project\": \"openSUSE:Factory\", \"package\": \"foo\", \"srcmd5\": \"${TARGET_SRCMD5:-ffffffffffffffffffffffffffffffff}\", \"files\": [{\"name\": \"foo.changes\", \"size\": 1, \"mtime\": 1, \"md5\": \"$m\"}, {\"name\": \"foo.spec\", \"size\": 1, \"mtime\": 1, \"md5\": \"$sm\"}$x]}"; exit 0 ;;
  # TARGET_SPEC=empty|trunc|html: a read that exits 0 with an empty, cut or error-page body
  # TARGET_PRJ: the project the fake serves (a working copy of the target itself names its own)
  "remote cat") [ "$3 $4 $5" = "${TARGET_PRJ:-openSUSE:Factory} foo foo.spec" ] && [ -n "${TARGET_SPEC:-}" ] && {
      case $TARGET_SPEC in empty) ;; trunc) printf 'Name:' ;; html) echo '<html><body>502 Bad Gateway</body></html>' ;; *) tspec ;; esac; exit 0; }
    [ "$3 $4" = "${TARGET_PRJ:-openSUSE:Factory} foo" ] && [ -f "$FACTORY/$5" ] && { cat "$FACTORY/$5"; exit 0; } ;;
  # The run over the unchanged tree gate.sh rebuilds (any DIR but .) answers
  # VALIDATE_BASE_ERR, or with VALIDATE_BASE_V7 a files-referenced-in-spec for each file there but the
  # specs, .changes and _ files.
  "changelog validate") [ "$3" != . ] && { [ -n "${VALIDATE_BASE_ERR:-}" ] && { printf '%s\n' "$VALIDATE_BASE_ERR" >&2; exit 24; }
      [ -n "${VALIDATE_BASE_V7:-}" ] && python3 -I -c 'import json, os, sys
f = ["%s:0: files-referenced-in-spec: file is in the package directory but referenced by no Source: or Patch: in the spec" % n
     for n in sorted(os.listdir(sys.argv[1])) if not n.endswith((".spec", ".changes")) and not n.startswith(("_", "."))]
f and print(json.dumps({"error": {"code": "validation_failed", "context": "%d finding(s):\n" % len(f) + "\n".join(f)}}), file=sys.stderr)
sys.exit(0 if f else 1)' "$3" && exit 24
      exit 0; }
    [ -n "${VALIDATE_FAIL:-}" ] && { echo "foo.changes:2: changes-file-format: author must be 'Name <email>'" >&2; exit 24; }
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
        ftext="${ftext}${ftext:+\n}$tchg:0: changes-file-format: $newn new entries vs the target, expected at most $maxe — fold a fix-up into the top entry (one entry per SR); pass --entries $newn for deliberate per-version entries"
        found=$((found + 1))
      fi
      # Against Factory's copy, as factory-auto: a patch Factory lacks that no
      # line the .changes adds names.
      if [ -n "$tprj" ]; then
        for tp in *.patch; do
          [ -e "$tp" ] && [ ! -e "$FACTORY/$tp" ] || continue
          grep -vxFf "$FACTORY/$tchg" "$tchg" | grep -qF "$tp" && continue
          ftext="${ftext}${ftext:+\n}$tchg:0: patches-mentioned-in-changelog: $tp was added but is not mentioned in the new entries"
          found=$((found + 1))
        done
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
entry "Mon Jan  5 10:00:00 UTC 2026" "Initial package" > "$work/factory/foo.changes"
}
entry() { printf '%s\n%s - Jane Packager <jane@example.com>\n\n- %s\n\n' "$SEP" "$1" "$2"; }
devel() { # <dir> <number of uncommitted entries>: devel two committed entries ahead of Factory
  mkdir -p "$1/.osc/sources" && printf 'foo\n' > "$1/.osc/_package" && printf 'devel:example\n' > "$1/.osc/_project"
  printf '<directory name="foo" rev="3"><entry name="foo.changes"/><entry name="foo.spec"/></directory>\n' > "$1/.osc/_files"
  printf 'Name: foo\nVersion: 1.3\n' | tee "$1/foo.spec" > "$1/.osc/sources/foo.spec"
  { entry "Wed Sep 16 10:00:00 UTC 2026" "Fix the man page"; entry "Tue Sep 15 10:00:00 UTC 2026" "Drop the obsolete Obsoletes"
    cat "$work/factory/foo.changes"; } > "$1/.osc/sources/foo.changes"
  { [ "$2" -ge 2 ] && entry "Fri Sep 18 10:00:00 UTC 2026" "Fix the build"
    entry "Thu Sep 17 10:00:00 UTC 2026" "Build with the system zlib"; cat "$1/.osc/sources/foo.changes"; } > "$1/foo.changes"
}
verr() { python3 -I -c 'import json, sys; f = sys.argv[1:]; print(json.dumps({"error": {"code": "validation_failed", "message": "the validation failed", "remediation": "fix the findings and retry", "context": "%d finding(s):\n" % len(f) + "\n".join(f)}}))' "$@"; }
# mk_scbin: the stand-in spec-cleaner in $work/scbin.
# SC_MODE: same (writes the spec back unchanged), group (adds a Group: line),
# unbrace (%{opt_macro} -> %opt_macro, as 1.3.2 does to %{cargo_build}), fail
# (exits 1). An absent tool is red, never a pass.
mk_scbin() {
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
}
# mk_obs: the fake geectl in $work/obin and the OBS it serves from $O.
# The target section's OBS.
# must be the target's (sr#1392134: a branch of hardware's stale copy filed to
# devel:languages:python deleted that project's newer entries). A fake geectl
# serves $OBS/<prj>/<pkg>/<file> as JSON, the devel project from $OBS/devel/<pkg>,
# and a 500 for every meta read when $OBS/fail-meta exists. It logs each call
# to $GEO_LOG when set, so the parse-surface section can prove what it asked.
O="$work/obs"
mk_obs() {
mkdir -p "$work/obin"
export FAKE_DEVEL_PROJECT="$HERE/lib/fake-devel-project.py"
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
        [ -n "${VALIDATE_FAIL:-}" ] && { echo "foo.changes:2: changes-file-format: author must be 'Name <email>'" >&2; exit 24; }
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
      devel-project)
        # As geectl 0.3.6: the meta's devel, else Factory's git index
        # ($OBS/devel_packages; $OBS/fail-devel-packages fails its read).
        [ "$4 $5" = "--target-project openSUSE:Factory" ] || { echo "fake geectl: unexpected remote $*" >&2; exit 99; }
        m=$(mktemp); i=$OBS/devel_packages
        GEO_LOG= "$0" remote package-meta openSUSE:Factory "$3" --format json > "$m" 2>/dev/null; rc=$?
        [ "$rc" = 3 ] && rm -f "$m"
        [ "$rc" = 0 ] || [ "$rc" = 3 ] || echo @ERR > "$m"
        [ -e "$OBS/fail-devel-packages" ] && i=$OBS/fail-devel-packages && echo @ERR > "$i"
        python3 -I "$FAKE_DEVEL_PROJECT" "$3" "$m" "$i"; rc=$?
        rm -f "$m"; exit "$rc" ;;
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
{ e "Wed Sep 16" "Update to 0.9.8"; e "Tue Sep 15" "Update to 0.9.7"; e "Mon Jan  5" "Update to 0.9.5"; } | put devel:example/foo foo.changes
printf 'Name: foo\nVersion: 0.9.8\n' | put devel:example/foo foo.spec
e "Mon Jan  5" "Update to 0.9.5" | put hardware/foo foo.changes
printf 'Name: foo\nVersion: 0.9.5\n' | put hardware/foo foo.spec
e "Mon Jan  5" "Update to 0.9.5" | put openSUSE:Factory/foo foo.changes
printf 'Name: foo\nVersion: 0.9.5\n' | put openSUSE:Factory/foo foo.spec
mkdir -p "$O/devel"; echo devel:example/foo > "$O/devel/foo"
printf '000product\nbar devel:other\n' > "$O/devel_packages"
}
put() { mkdir -p "$O/$1" && cat > "$O/$1/$2"; }   # put <prj>/<pkg> <file> < content
e() { entry "$1 10:00:00 UTC 2026" "$2"; }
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
  git -C "$1" add foo.changes foo.spec   # geectl add: geectl commit sends the index
}
og() { out="$(GEECTL_OBS_USERNAME=jpackager OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" bash "$GATE" "$@" 2>&1)"; }
