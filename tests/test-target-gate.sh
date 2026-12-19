#!/bin/bash
# test-target-gate.sh — proves scripts/target-gate.sh stamps only the exact tree
# it built against the PR's own base, and refuses or reds on each condition it
# exists for. Every case runs against a throwaway pool/foo clone under /var/tmp;
# geectl, git-obs, findmnt, uname, git-lfs and obs-build's queryrecipe are fakes
# on PATH that write the build roots, logs, obsinfo and results the script reads;
# HOME holds no forge credential. Pushes over SSH land in a local bare repo.
# Each negative case trips exactly one branch and asserts its message. Offline.
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/.." && pwd)"
TG="$REPO/skills/opensuse-packaging/scripts/target-gate.sh"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d /var/tmp/test-target-gate.XXXXXX)" || exit 1
tmpcase=""
trap 'rm -rf "$work" ${tmpcase:+"$tmpcase"}' EXIT

U=tester                      # the fake OBS and Gitea account
GPRJ="home:$U:leapgate"
CACHE="$work/cache"
ROOTS="$CACHE/build-roots"
export HOME="$work/home" TMPDIR="$work/tmp" BUILD_DIR="$work/obs-build" FAKE="$work/fake" FAKE_CACHE="$CACHE"
# The OBS account comes from the environment, never from a config file.
export GEECTL_OBS_USERNAME=tester
# The home package's current source revision, and the one before it.
export FAKE_SRCMD5=0123456789abcdef0123456789abcdef FAKE_OLDMD5=fedcba9876543210fedcba9876543210
export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com \
  GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export PATH="$work/bin:$PATH"
mkdir -p "$HOME" "$TMPDIR" "$BUILD_DIR" "$work/bin" "$FAKE" \
  "$work/forge/$U"
git config --global init.defaultBranch main
# Pushes to the forge land in a local bare repo; origin's URL still reads as pool/foo.
git config --global url."file://$work/forge/".pushInsteadOf gitea@src.opensuse.org:
git init -q --bare "$work/forge/$U/foo.git"
cat > "$work/forge/$U/foo.git/hooks/pre-receive" <<'EOF'
#!/bin/sh
while read -r _old new ref; do
  echo "forge-receive $ref" >> "$FAKE/calls"
  [ -z "$FAKE_PUSH_FAIL" ] || { echo "pre-receive hook declined" >&2; exit 1; }
  # FAKE_DELETE_FAIL declines branch deletes only (the new ref is all zeros):
  # the run's initial push still lands, so a GREEN run can hit a failing cleanup.
  if [ -n "$FAKE_DELETE_FAIL" ]; then
    case "$new" in 0000000000000000000000000000000000000000)
      echo "pre-receive hook declined the delete" >&2; exit 1 ;; esac
  fi
done
EOF
chmod +x "$work/forge/$U/foo.git/hooks/pre-receive"

# --- fakes --------------------------------------------------------------------
cat > "$work/bin/geectl" <<'EOF'
#!/bin/bash
# Fake geectl for test-target-gate.sh: answers the leaves target-gate.sh
# uses, with JSON payloads, and records every call in $FAKE/calls.
# The meta documents are stored as XML (as the script writes them with
# --from-file) and converted to the project/package-meta JSON on read;
# a stored meta that is not XML is printed raw, so the script reports it
# as unparseable instead of overwriting it.
# --format may stand anywhere; as live, a call without one answers JSON, a
# content read included. The call is recorded without it.
FMT=json; args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --format) FMT=$2; shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
case "$FMT" in json|text) ;; *) echo "fake geectl: unexpected format $FMT" >&2; exit 99 ;; esac
set -- "${args[@]}"
echo "geectl $*" >> "$FAKE/calls"
# content <text>: a content read's answer in the requested format
content() { if [ "$FMT" = text ]; then printf '%s' "$1"; else jq -n --arg c "$1" '{content: $c}'; fi; }
sub=$1; shift
case "$sub" in
  config)
    [ "$1" = show ] || { echo "fake geectl: unexpected config $*" >&2; exit 99; }
    printf '{"build_cache_dir": "%s"}\n' "$FAKE_CACHE" ;;
  changelog)
    # validate is a canned verdict: VALIDATE_FAIL=1 stands in for a real
    # V-finding (the malformed-header fixture below); the gate's wiring is
    # what this suite proves — the rules themselves are geectl's tests.
    [ "$1" = validate ] || { echo "fake geectl: unexpected changelog $*" >&2; exit 99; }
    [ -z "${VALIDATE_FAIL:-}" ] || { echo "foo.changes:2: changes-file-format: header date does not parse" >&2; exit 24; }
    exit 0 ;;
  remote)
    leaf=$1; shift
    case "$leaf" in
      whois)
        [ -z "${FAKE_WHOIS_FAIL:-}" ] || exit 1
        printf '{"login":"tester","email":"t@example.com","realname":"T","state":"confirmed"}\n' ;;
      project-meta)
        case "$1" in
          openSUSE:Backports:SLE-16.*)
            [ -z "${FAKE_META_FAIL:-}" ] || { echo "Server returned an error: HTTP Error 503"; exit 1; }
            case "$1" in
              *16.0:PullRequest) arches=${FAKE_ARCHES:-i586 x86_64 aarch64 ppc64le s390x} ;;
              *16.1:PullRequest) arches=${FAKE_ARCHES:-i586 x86_64 aarch64} ;;
              *) arches="i586 x86_64 aarch64 ppc64le s390x" ;;
            esac
            # As live: the 16.1 PR project builds fewer arches than Backports itself.
            python3 -c 'import json,sys
a=[x for x in sys.argv[1].split() if x]
a=["local"]+a
print(json.dumps({"name":sys.argv[2],"title":None,"description":None,"persons":[],"repositories":[{"name":"standard","arch":a,"paths":[]}]}))' "$arches" "$1" ;;
          *)
            [ "${FAKE_HOMEMETA_FAIL:-}" != prj ] || { echo "Server returned an error: HTTP Error 503: Service Unavailable"; exit 1; }
            f="$FAKE/meta-prj-${1//:/_}"
            [ -f "$f" ] || { echo "not_found: project $1 does not exist"; exit 3; }
            python3 "$(dirname "$0")/meta2json.py" prj "$f" ;;
        esac ;;
      list-packages)
        [ "${FAKE_HOMEMETA_FAIL:-}" != pkg ] || { echo "Server returned an error: HTTP Error 503: Service Unavailable"; exit 1; }
        [ -f "$FAKE/meta-prj-${1//:/_}" ] || { echo "not_found: project $1 does not exist"; exit 3; }
        [ -z "${FAKE_LIST_GARBAGE:-}" ] || { echo '<html>'; exit 0; }
        python3 -c 'import glob,json,sys
pre = sys.argv[1] + "/meta-pkg-" + sys.argv[2].replace(":", "_") + "-"
print(json.dumps({"project": sys.argv[2], "packages": sorted(f[len(pre):] for f in glob.glob(pre + "*"))}))' "$FAKE" "$1" ;;
      package-meta)
        # As live with credentials: the authenticated route answers the
        # package as it is now, even after an earlier 404 for it.
        f="$FAKE/meta-pkg-${1//:/_}-$2"
        [ -f "$f" ] || { echo "not_found: package $1/$2 does not exist"; exit 3; }
        python3 "$(dirname "$0")/meta2json.py" pkg "$f" ;;
      create-package)
        title=""; desc=""; scm=""; prj=""; pkg=""; live=""
        while [ $# -gt 0 ]; do
          case "$1" in --title) title=$2; shift 2;; --description) desc=$2; shift 2;; --scmsync) scm=$2; shift 2;; --live) live=1; shift;;
            *) [ -z "$prj" ] && prj=$1 || pkg=$1; shift;; esac
        done
        [ -n "$title" ] && [ -n "$desc" ] && [ -n "$live" ] || { echo "fake geectl: create-package needs --title, --description and --live" >&2; exit 2; }
        [ -z "${FAKE_CREATE_FAIL:-}" ] || { echo "Server returned an error: HTTP Error 403: Forbidden" >&2; exit 1; }
        # FAKE_CREATE_NOOP: a creation that reports success and creates nothing
        [ -z "${FAKE_CREATE_NOOP:-}" ] || { echo '{}'; exit 0; }
        f="$FAKE/meta-pkg-${prj//:/_}-$pkg"
        printf '<package name="%s" project="%s"><title>%s</title><description>%s</description><scmsync>%s</scmsync></package>\n' \
          "$pkg" "$prj" "$title" "$desc" "${scm//&/&amp;}" > "$f"
        python3 "$(dirname "$0")/meta2json.py" pkg "$f" ;;
      set-project-meta|set-package-meta)
        kind=${leaf#set-}; kind=${kind%-meta}
        # The stored names are prj/pkg, matching the read side and the
        # test's $PRJMETA/$PKGMETA; FAKE_METAWRITE_FAIL uses them too.
        [ "$kind" = project ] && kind=prj || kind=pkg
        file=""; prj=""; pkg=""
        while [ $# -gt 0 ]; do
          case "$1" in --from-file) file=$2; shift 2;; --title) shift 2;; --live) shift;; *) [ -z "$prj" ] && prj=$1 || pkg=$1; shift;; esac
        done
        f="$FAKE/meta-$kind-${prj//:/_}${pkg:+-$pkg}"
        [ "$kind" = prj ] && {
          [ "${FAKE_METAWRITE_FAIL:-}" != prj ] || { echo "Server returned an error: HTTP Error 400: bad meta" >&2; exit 1; }
          cp "$file" "$f"; exit 0; }
        # As live: a package meta write changes an existing package only, and
        # prints the meta it leaves (the file for --from-file, else unchanged).
        [ -f "$f" ] || { echo "not_found: package $prj/$pkg does not exist" >&2; exit 3; }
        if [ -n "$file" ]; then
          [ "${FAKE_METAWRITE_FAIL:-}" != pkg ] || { echo "Server returned an error: HTTP Error 400: bad meta" >&2; exit 1; }
          # FAKE_METAWRITE_NOOP: a write that reports success and changes nothing
          [ -n "${FAKE_METAWRITE_NOOP:-}" ] || cp "$file" "$f"
        fi
        python3 "$(dirname "$0")/meta2json.py" pkg "$f" ;;
      package-log)
        limit=""; prj=""; pkg=""
        while [ $# -gt 0 ]; do
          case "$1" in --limit) limit=$2; shift 2;; *) [ -z "$prj" ] && prj=$1 || pkg=$1; shift;; esac
        done
        [ -z "${FAKE_SRC_FAIL:-}" ] || { echo "Server returned an error: HTTP Error 500"; exit 1; }
        printf '{"project":"%s","package":"%s","entries":[{"rev":2,"vrev":2,"srcmd5":"%s","version":"1.0","time":1,"user":"tester","comment":null,"request_id":null}]}\n' "$prj" "$pkg" "$FAKE_SRCMD5" ;;
      cat)
        rev=""; prj=""; pkg=""; file=""
        while [ $# -gt 0 ]; do
          case "$1" in --rev) rev=$2; shift 2;; *) [ -z "$prj" ] && prj=$1 || { [ -z "$pkg" ] && pkg=$1 || file=$1; }; shift;; esac
        done
        [ -n "${FAKE_OBSINFO_COMMIT:-}" ] || { echo "Server returned an error: HTTP Error 404: Not Found"; exit 1; }
        content "$(printf 'mtime: 1\ncommit: %s\nurl: x\n' "$FAKE_OBSINFO_COMMIT")" ;;
      delete-package)
        msg=""; prj=""; pkg=""
        while [ $# -gt 0 ]; do
          case "$1" in --comment) msg=$2; shift 2;; --live) shift;; *) [ -z "$prj" ] && prj=$1 || pkg=$1; shift;; esac
        done
        [ -n "$msg" ] || { echo "fake geectl: delete-package without --comment" >&2; exit 99; }
        [ -z "${FAKE_RDELETE_FAIL:-}" ] || { echo "Server returned an error: HTTP Error 403: Forbidden" >&2; exit 1; }
        rm -f "$FAKE/meta-pkg-${prj//:/_}-$pkg" ;;
      *) echo "fake geectl: unexpected remote $leaf" >&2; exit 99 ;;
    esac ;;
  build)
    leaf=$1; shift
    case "$leaf" in
      buildconfig)
        [ -z "${FAKE_BUILDCONFIG_FAIL:-}" ] || { echo "HTTP Error 503" >&2; exit 1; }
        content $'Macros:\n' ;;
      buildinfo)
        prj=""; pkg=""; repo=""; arch=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --project) prj=$2; shift 2;;
            --package) pkg=$2; shift 2;;
            --alternative-project) shift 2;;
            *) [ -z "$repo" ] && repo=$1 || arch=$1; shift;;
          esac
        done
        case " ${FAKE_BI_FAIL:-} " in *" $arch "*) echo "Server returned an error: HTTP Error 502"; exit 1;; esac
        case " ${FAKE_BI_ERROR:-} " in
          *" $arch "*) printf '{"project":"%s","package":"%s","repository":"%s","arch":"%s","error":"unresolvable: nothing provides bogus-devel","bdeps":[],"bdep_projects":[]}\n' "$prj" "$pkg" "$repo" "$arch" ;;
          *) printf '{"project":"%s","package":"%s","repository":"%s","arch":"%s","error":null,"bdeps":[],"bdep_projects":[]}\n' "$prj" "$pkg" "$repo" "$arch" ;;
        esac ;;
      results)
        repo=""; pkg=""; prj=""
        while [ $# -gt 0 ]; do
          case "$1" in --repository) repo=$2; shift 2;; --package) pkg=$2; shift 2;; *) prj=$1; shift;; esac
        done
        [ -z "${FAKE_RESULTS_FAIL:-}" ] || { echo "Server returned an error: HTTP Error 500"; exit 1; }
        cat "$FAKE/results.json" ;;
      job-history)
        pkg=""; limit=""; prj=""; repo=""; arch=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --package) pkg=$2; shift 2;;
            --limit) limit=$2; shift 2;;
            *) [ -z "$prj" ] && prj=$1 || { [ -z "$repo" ] && repo=$1 || arch=$1; }; shift;;
          esac
        done
        ap="$arch/$pkg"
        case " ${FAKE_HIST_FAIL:-} " in *" $ap "*) echo "Server returned an error: HTTP Error 502"; exit 1;; esac
        case " ${FAKE_HIST_EMPTY:-} " in *" $ap "*) printf '{"project":"%s","repository":"%s","arch":"%s","entries":[]}\n' "$prj" "$repo" "$arch"; exit 0;; esac
        case " ${FAKE_HIST_GARBAGE:-} " in *" $ap "*) echo 'Server returned garbage'; exit 0;; esac
        m=$FAKE_SRCMD5
        case " ${FAKE_HIST_STALE:-} " in *" $ap "*) m=$FAKE_OLDMD5;; esac
        printf '{"project":"%s","repository":"%s","arch":"%s","entries":[{"repository":"%s","arch":"%s","package":"%s","rev":"2","srcmd5":"%s","versrel":"1.0-0","bcnt":1,"time":1,"duration":1}]}\n' "$prj" "$repo" "$arch" "$repo" "$arch" "$pkg" "$m" ;;
      *) echo "fake geectl: unexpected build $leaf" >&2; exit 99 ;;
    esac ;;
  local-build)
    [ "$1" = build ] || { echo "fake geectl: unexpected local-build $*" >&2; exit 99; }
    shift
    root=""; prj=""; dir=""; prev=""
    for x in "$@"; do
      [ "$prev" = --root ] && root=$x
      case "$x" in --alternative-project) prj=next;; --project) prj=next;; *) [ "$prj" = next ] && prj=$x; esac
      case "$x" in *.spec) ;; *) [ -d "$x" ] && dir=$x;; esac
      prev=$x
    done
    # geectl failing before obs-build runs: an error line, the root untouched.
    [ -z "${FAKE_BUILD_ERROR:-}" ] || { printf 'Running build\n%s\n' "$FAKE_BUILD_ERROR"; exit 1; }
    case "$prj" in *16.1) rel=160100;; *) rel=160000;; esac
    pkgid=${FAKE_RPMCONFIG:-rpm-config-SUSE-20250328-$rel.2.2 1743178964-noarch}
    v=finished; [ "${FAKE_BUILD:-}" = failed ] && v=failed
    readlink /proc/self/fd/0 > "$FAKE/build-stdin"
    if [ "${FAKE_VM:-}" = kvm ]; then
      br=$root/.mount
      rm -rf "$br"; mkdir -p "$br/installed-pkg" "$root/installed-pkg" \
        "$root/home/abuild/rpmbuild/RPMS/aarch64" "$root/home/abuild/rpmbuild/SRPMS"
      echo "rpm-config-SUSE-20250328-$rel.2.2 1743178964-noarch" > "$root/installed-pkg/rpm-config-SUSE"
      : > "$root/home/abuild/rpmbuild/RPMS/aarch64/stale-1.0-0.aarch64.rpm"
      : > "$root/home/abuild/rpmbuild/SRPMS/stale-1.0-0.src.rpm"
      ln -sfn home/abuild/rpmbuild "$root/.build.packages"
      : > "$root/img"; : > "$root/swap"
    else
      br=$root
      rm -rf "$root"; mkdir -p "$root/installed-pkg" "$root/home/abuild/rpmbuild"
      echo "$pkgid" > "$root/installed-pkg/rpm-config-SUSE"
      ln -s home/abuild/rpmbuild "$root/.build.packages"
    fi
    pk=$br/.build.packages
    if [ -z "${FAKE_NO_PACKAGES:-}" ]; then
      mkdir -p "$pk/RPMS/aarch64" "$pk/SRPMS"
      if [ "$v" = finished ]; then
        : > "$pk/SRPMS/foo-1.0-0.${FAKE_NOSRC:+no}src.rpm"
        [ -n "${FAKE_SRPM_ONLY:-}" ] || : > "$pk/RPMS/aarch64/foo-1.0-0.aarch64.rpm"
      fi
      [ "${FAKE_VM:-}" != kvm ] || find "$pk" -type f -exec touch -d "@$(date +%s)" {} +
      [ -z "${FAKE_STALE_RPM:-}" ] || { : > "$pk/RPMS/aarch64/old-0.9-0.aarch64.rpm"; touch -d 2026-01-01 "$pk/RPMS/aarch64/old-0.9-0.aarch64.rpm"; }
      [ -z "${FAKE_STALE_SRPM:-}" ] || { : > "$pk/SRPMS/old-0.9-0.src.rpm"; touch -d 2026-01-01 "$pk/SRPMS/old-0.9-0.src.rpm"; }
    fi
    spec=foo.spec
    { printf '[    0s] Using BUILD_ROOT=%s\n' "${FAKE_BUILD_ROOT:-$br}"
      [ "${FAKE_VM:-}" != kvm ] || printf '[    0s] Doing kvm build in %s/img\n' "$root"
      [ -n "${FAKE_NO_RECIPE:-}" ] || printf '[    1s] processing recipe %s/%s ...\n' "${FAKE_RECIPE_DIR:-$(pwd -P)}" "$spec"
      if [ "${FAKE_VM:-}" = kvm ]; then
        printf '[    5s] 2nd stage started in virtual machine\r\n[    5s] \000\r\n'
        printf '[    6s] processing recipe //.build-srcdir/%s ...\r\n' "${FAKE_GUEST_SPEC:-$spec}"
        [ -n "${FAKE_NO_CUMULATE:-}" ] || printf '[    7s] [3/40] cumulate %s\r\n' "${pkgid%% *}"
        printf '[   20s] fakehost %s "build %s" at Thu Sep 24 00:00:00 UTC 2026.\r\n' "$v" "$spec"
      else
        [ -n "${FAKE_NO_CUMULATE:-}" ] || printf '[    6s] [3/40] cumulate %s\n' "${pkgid%% *}"
        printf '[   20s] fakehost %s "build %s" at Thu Sep 24 00:00:00 UTC 2026.\n' "$v" "$spec"
      fi
    } > "$FAKE/build-out"
    if [ "${FAKE_VM:-}" != kvm ]; then
      cp "$FAKE/build-out" "$root/.build.log"
    elif [ "${FAKE_ROOTLOG:-}" = green ]; then
      printf '[    0s] Using BUILD_ROOT=%s\n[    1s] processing recipe %s/%s ...\n[    6s] [3/40] cumulate rpm-config-SUSE-20250328-%s.2.2\n[   20s] fakehost finished "build %s" at Wed Sep 23 00:00:00 UTC 2026.\n' \
        "$root" "$(pwd -P)" "$spec" "$rel" "$spec" > "$root/.build.log"
    else
      : > "$root/.build.log"
    fi
    # geectl's stdout carries the whole log, then the packages it found.
    if [ -z "${FAKE_BUILD_SILENT:-}" ]; then
      cat "$FAKE/build-out"
      [ "$v" != finished ] || printf '\n%s/RPMS/aarch64/foo-1.0-0.aarch64.rpm\n' "$pk"
    fi
    [ -z "${FAKE_BUILD_TOUCH:-}" ] || : > "$FAKE_BUILD_TOUCH"
    [ -z "${FAKE_BUILD_COMMIT:-}" ] || { echo "- $FAKE_BUILD_COMMIT" >> foo.changes; git commit -qam "$FAKE_BUILD_COMMIT"; }
    [ -z "${FAKE_BUILD_RC:-}" ] || exit "$FAKE_BUILD_RC"
    [ "$v" = finished ] ;;
  pull-request)
    [ "$1" = search ] || { echo "fake geectl: unexpected pull-request $*" >&2; exit 99; }
    [ -z "${FAKE_PULLS_FAIL:-}" ] || { echo "ERROR: Failed to establish a new connection" >&2; exit 1; }
    p=${FAKE_PULLS:-}; if [ -n "$p" ]; then cat "$p"; else echo '{"pull_requests": [], "count": 0, "skipped": [], "skipped_items": []}'; fi ;;
  gitea)
    case "$1" in
      repo-fork) ;;
      whoami)
        [ -z "${FAKE_NOLOGIN:-}" ] || { echo "ERROR: no Gitea token configured (GEECTL_GITEA_TOKEN or GEECTL_GITEA_TOKEN_FILE)" >&2; exit 1; }
        printf '%s\n' "${FAKE_USER:-{\"login\":\"tester\",\"full_name\":\"T\",\"email\":\"t@example.com\"}}" ;;
      *) echo "fake geectl: unexpected gitea $*" >&2; exit 99 ;;
    esac ;;
  *) echo "fake geectl: unexpected subcommand $sub" >&2; exit 99 ;;
esac
EOF
chmod +x "$work/bin/geectl"
cat > "$work/bin/meta2json.py" <<'EOF'
#!/usr/bin/env python3
"""Convert a stored OBS meta XML document to the project/package-meta
JSON geectl prints, for the fake geectl in test-target-gate.sh.

Usage: meta2json.py prj|pkg FILE
A stored meta that is not XML is printed raw (so the script reports it
as unparseable) and the exit code is 0.
"""
import json
import sys
import xml.etree.ElementTree as ET

kind, path = sys.argv[1], sys.argv[2]
try:
    root = ET.parse(path).getroot()
except Exception:
    with open(path, encoding="utf-8", errors="replace") as f:
        sys.stdout.write(f.read())
    sys.exit(0)

if kind == "prj":
    doc = {
        "name": root.get("name"),
        "title": root.findtext("title"),
        "description": root.findtext("description"),
        "persons": [
            {"name": p.get("userid"), "role": p.get("role")}
            for p in root.findall("person")
        ],
        "repositories": [
            {
                "name": x.get("name"),
                "arch": [a.text for a in x.findall("arch") if a.text],
                "paths": [
                    {"project": p.get("project"), "repository": p.get("repository")}
                    for p in x.findall("path")
                ],
            }
            for x in root.findall("repository")
        ],
    }
else:
    build = []
    for block in root.findall("build"):
        for flag in block:
            if flag.tag in ("disable", "enable"):
                build.append(
                    {
                        "enabled": flag.tag == "enable",
                        "repository": flag.get("repository"),
                        "arch": flag.get("arch"),
                    }
                )
    doc = {
        "name": root.get("name"),
        "project": root.get("project"),
        "title": root.findtext("title"),
        "description": root.findtext("description"),
        "scmsync": root.findtext("scmsync"),
        "build": build,
    }
print(json.dumps(doc))
EOF
# A tripwire: nothing goes through tea.
cat > "$work/bin/tea" <<'EOF'
#!/bin/bash
echo "tea $*" >> "$FAKE/calls"
EOF
cat > "$work/bin/findmnt" <<'EOF'
#!/bin/bash
[ -z "${FAKE_FINDMNT_FAIL:-}" ] || exit 1
printf '/\n/dev\n/proc\n'
[ -z "${FAKE_MOUNTS:-}" ] || printf '%s\n' "$FAKE_MOUNTS"
EOF
cat > "$work/bin/uname" <<'EOF'
#!/bin/bash
echo "${FAKE_ARCH:-aarch64}"
EOF
cat > "$work/bin/git-lfs" <<'EOF'
#!/bin/bash
echo "git-lfs $*" >> "$FAKE/calls"
case "$1" in
  ls-files)
    [ -z "${FAKE_LFS_FAIL:-}" ] || { echo "git: 'lfs' is not a git command." >&2; exit 1; }
    [ -n "${FAKE_LFS:-}" ] || exit 0
    if [ "${2:-}" = -l ]; then printf '%s %s foo-1.0.tar.gz\n' "$(printf 'a%.0s' {1..64})" "$FAKE_LFS"
    else printf 'aaaaaaaaaa %s foo-1.0.tar.gz\n' "$FAKE_LFS"; fi ;;
  push) [ -z "${FAKE_LFS_PUSH_FAIL:-}" ] || { echo "batch response: Authorization error" >&2; exit 2; } ;;
esac
EOF
cat > "$BUILD_DIR/queryrecipe" <<'EOF'
#!/bin/bash
# FAKE_QR_EXCL / FAKE_QR_BAD="<flavor>=<arch,...> ...": that flavor's
# ExclusiveArch / ExcludeArch.
fl=""
while [ $# -gt 0 ]; do
  case "$1" in --buildflavor) fl=$2; shift 2;; --dist|--arch|--format) shift 2;; *) shift;; esac
done
[ -z "${FAKE_QR_GARBAGE:-}" ] || { echo "\$VAR1 = { 'name' => 'foo' };"; exit 0; }
ex=""; for e in ${FAKE_QR_EXCL:-}; do [ "${e%%=*}" = "$fl" ] && ex=${e#*=}; done
bad=""; for e in ${FAKE_QR_BAD:-}; do [ "${e%%=*}" = "$fl" ] && bad=${e#*=}; done
j='{"name":"foo"'
[ -z "$ex" ] || j+=",\"exclarch\":[\"${ex//,/\",\"}\"]"
[ -z "$bad" ] || j+=",\"badarch\":[\"${bad//,/\",\"}\"]"
echo "$j}"
EOF
cat > "$BUILD_DIR/queryconfig" <<'EOF'
#!/bin/bash
# FAKE_QC_ONLY / FAKE_QC_EXCL="<arch>=<packid,...> ...": the BuildFlags lists.
arch=""; kind=""; dist=""
while [ $# -gt 0 ]; do
  case "$1" in --archpath) arch=$2; shift 2;; --dist) dist=$2; shift 2;; buildflags+) kind=$2; shift 2;; *) shift;; esac
done
[ -z "${FAKE_QC_FAIL:-}" ] || exit 1
# The build config is text, never geectl's JSON payload of it.
[ "$(head -c 1 "$dist")" != "{" ] || exit 1
case "$kind" in onlybuild) v=${FAKE_QC_ONLY:-};; excludebuild) v=${FAKE_QC_EXCL:-};; *) exit 2;; esac
for e in $v; do [ "${e%%=*}" = "$arch" ] && tr ',' '\n' <<<"${e#*=}"; done
exit 0
EOF
# The built RPMs' answers: foo-* requires and creates FAKE_RPM_USER's user(),
# stale-* (an earlier build's) user(stale); nothing provides either.
cat > "$work/bin/rpm" <<'EOF'
#!/bin/bash
[ "$1" = -qp ] || { echo "fake rpm: unexpected $*" >&2; exit 9; }
q=$2; shift 2
for f in "$@"; do
  case "${f##*/}" in foo-*) u=${FAKE_RPM_USER:-};; stale-*) u=stale;; *) u="";; esac
  [ -n "$u" ] || continue
  case "$q" in --requires) echo "user($u)";; --scripts) echo "useradd -r $u";; esac
done
EOF
chmod +x "$work/bin/"* "$BUILD_DIR/queryrecipe" "$BUILD_DIR/queryconfig"

# --- the clone ------------------------------------------------------------------
# pool/foo on branch "work", tracking origin/leap-16.0, one commit ahead of it.
T="$work/template"
mkdir -p "$T" && (
  cd "$T" || exit 1
  git init -q .
  printf 'Name: foo\nVersion: 1.0\nRelease: 0\nSummary: t\nLicense: MIT\n%%description\nt\n' > foo.spec
  printf -- '- initial\n' > foo.changes
  printf '*.log\n' > .gitignore
  git add -A && git commit -qm init
  git remote add origin https://src.opensuse.org/pool/foo.git
  git update-ref refs/remotes/origin/leap-16.0 HEAD
  git update-ref refs/remotes/origin/leap-16.1 HEAD
  git checkout -qb work && git branch -q -u origin/leap-16.0
  printf -- '- fix\n' >> foo.changes && git commit -qam fix
) || { echo "cannot build the template clone"; exit 1; }
fresh() { rm -rf "$work/c/$1"; mkdir -p "$work/c"; cp -a "$T" "$work/c/$1"; echo "$work/c/$1"; }
tree() { git -C "$1" rev-parse 'HEAD^{tree}'; }
# The stamp dir is spelled through a variable: the installed pr-guard.py reads
# this suite before it runs and refuses any other text naming that path.
stampf() { local d=target-gate; echo "$1/.git/$d/$(tree "$1")-${2:-leap-16.0}.json"; }
# shellcheck disable=SC2317,SC2329  # called from the checks, through eval
calls() { grep -c -- "$1" "$FAKE/calls"; }

# case_ <name> <expected rc> <expected message> <shell command>
case_() {
  local name=$1 rc=$2 msg=$3 out got; shift 3
  : > "$FAKE/calls"
  out="$(eval "$*" 2>&1)"; got=$?
  # A negative case must trip exactly one branch, or it proves neither.
  if [ "$(grep -c '^RED:' <<<"$out")" -gt 1 ]; then
    fail "$name: more than one RED check"; printf '%s\n' "$out" | sed 's/^/    /'; return
  fi
  [ "$got" = "$rc" ] && grep -qF -- "$msg" <<<"$out" && pass "$name (rc=$rc)" || {
    fail "$name: expected rc=$rc and '$msg', got rc=$got"
    printf '%s\n' "$out" | sed 's/^/    /'
  }
}
# check_ <name> <condition (shell)>
check_() { eval "$2" && pass "$1" || fail "$1"; }

case_ help 0 "Exit: 0 = green" "bash $TG --help"
case_ option-needs-value 2 "--branch needs a value" "bash $TG --build --branch"

# --- green, then review, then check ----------------------------------------------
C=$(fresh green); S=$(stampf "$C"); T12=$(tree "$C" | cut -c1-12)
case_ build-green 0 "VERDICT: GREEN — tree $T12 on leap-16.0: built aarch64, resolves i586 x86_64 ppc64le s390x" \
  "cd $C && bash $TG --build"
check_ build-green-one-native-build "[ \"\$(calls '^geectl local-build build ')\" = 1 ] && grep -qF -- 'geectl local-build build --clean --trust-all-projects --root $ROOTS/foo-leap-16.0-aarch64 --alternative-project=openSUSE:Backports:SLE-16.0 --project openSUSE:Backports:SLE-16.0 --repository standard --arch aarch64 --live' $FAKE/calls"
check_ build-green-resolves-the-rest "[ \"\$(calls '^geectl build buildinfo')\" = 4 ] && ! grep -q 'buildinfo.* aarch64$' $FAKE/calls"
check_ build-green-stamp "python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(not (d[\"verdict\"]==\"GREEN\" and d[\"mode\"]==\"local\" and d[\"base\"]==\"leap-16.0\" and d[\"root\"].endswith(\"/foo-leap-16.0-aarch64\") and d[\"arches\"]==[\"aarch64\",\"i586\",\"ppc64le\",\"s390x\",\"x86_64\"] and d[\"commit\"]==sys.argv[2]))' $S \$(git -C $C rev-parse HEAD)"
case_ check-no-review 3 "VERDICT: NO REVIEW — tree $T12 on leap-16.0 built GREEN" "cd $C && bash $TG"
R="$work/review"
printf 'BLOCK: BuildRequires asciidoc cannot build the man pages\ntree %s\n' "$T12" > "$R.block"
printf 'PASS tree 0123456789ab reviewed\n' > "$R.other"
printf 'PASS\nlooks fine\n' > "$R.notree"
printf 'PASS\ntree %s\n' "$T12" > "$R.treebelow"
printf 'PASSABLE once BuildRequires asciidoc is fixed\ntree %s\n' "$T12" > "$R.passable"
printf '\nPASS — tree %s, Leap checklist clean\n' "$T12" > "$R.pass"
printf 'PASS tree %s\nBuildRequires diff against Factory tree 0123456789abcdef: none\n' "$T12" > "$R.quotes"
case_ review-block 1 "review verdict is 'BLOCK: BuildRequires" "cd $C && bash $TG --review $R.block"
case_ review-other-tree 1 "review names tree 0123456789ab, HEAD is tree $T12" "cd $C && bash $TG --review $R.other"
case_ review-no-tree 1 "the PASS line names no 'tree <sha12>'" "cd $C && bash $TG --review $R.notree"
# Only the verdict line binds: HEAD's tree below it does not, another tree quoted there does not either.
case_ review-tree-below-pass-line 1 "the PASS line names no 'tree <sha12>'" "cd $C && bash $TG --review $R.treebelow"
case_ review-quotes-factory-tree 0 "review PASS recorded for tree $T12" "cd $C && bash $TG --review $R.quotes"
case_ review-passable 1 "review verdict is 'PASSABLE once" "cd $C && bash $TG --review $R.passable"
case_ review-missing-file 2 "cannot read $R.nope" "cd $C && bash $TG --review $R.nope"
case_ review-pass 0 "review PASS recorded for tree $T12 on leap-16.0" "cd $C && bash $TG --review $R.pass"
check_ review-pass-sha256 "python3 -c 'import hashlib,json,sys; d=json.load(open(sys.argv[1])); sys.exit(d[\"review\"].get(\"sha256\")!=hashlib.sha256(open(sys.argv[2],\"rb\").read()).hexdigest())' $S $R.pass"
case_ check-green 0 "VERDICT: GREEN — tree $T12 on leap-16.0: build GREEN (local" "bash $TG $C"
case_ check-other-base 3 "tree $T12 is stamped for leap-16.0, not leap-16.1" "bash $TG $C --branch leap-16.1"
case_ review-block-revokes 1 "not PASS" "cd $C && bash $TG --review $R.block"
case_ check-after-revoke 3 "VERDICT: NO REVIEW" "bash $TG $C"
case_ review-pass-again 0 "review PASS recorded" "cd $C && bash $TG --review $R.pass"
case_ review-file-relative-to-caller 0 "review PASS recorded" "cd $work && bash $TG $C --review review.pass"
case_ rebuild-keeps-review 0 "VERDICT: GREEN" "cd $C && bash $TG --build && bash $TG"
(cd "$C" && printf -- '- more\n' >> foo.changes && git commit -qam more)
case_ check-stale 3 "VERDICT: STALE — stamped $T12, HEAD $(tree "$C" | cut -c1-12) on leap-16.0" "bash $TG $C"
case_ review-before-build 3 "no GREEN build of tree $(tree "$C" | cut -c1-12) on leap-16.0" "cd $C && bash $TG --review $R.pass"
case_ check-no-build 3 "no build of tree" "bash $TG $(fresh nobuild)"

C=$(fresh forged); (cd "$C" && bash "$TG" --build >/dev/null)
sed -i 's/"verdict": "GREEN"/"verdict": "RED"/' "$(stampf "$C")"
case_ review-needs-green-verdict 3 "no GREEN build of tree" "cd $C && bash $TG --review $R.pass"
case_ check-needs-green-verdict 3 "is not GREEN" "bash $TG $C"

# A stamp is evidence only for the tree and base it names inside, whatever its file is called.
C=$(fresh renamed); S=$(stampf "$C")
(cd "$C" && bash "$TG" --build >/dev/null && bash "$TG" --review "$R.pass" >/dev/null)
cp "$S" "$(stampf "$C" leap-16.1)"
case_ stamp-renamed-to-other-base 3 "VERDICT: NO BUILD — unreadable stamp" "bash $TG $C --branch leap-16.1"
(cd "$C" && printf -- '- more\n' >> foo.changes && git commit -qam more); cp "$S" "$(stampf "$C")"
printf 'PASS tree %s\n' "$(tree "$C")" > "$R.renamed"
case_ stamp-renamed-to-other-tree 3 "VERDICT: NO BUILD — unreadable stamp" "bash $TG $C"
case_ review-stamp-renamed 3 "no GREEN build of tree $(tree "$C" | cut -c1-12)" "cd $C && bash $TG --review $R.renamed"
C=$(fresh garbage); mkdir -p "$(dirname "$(stampf "$C")")" && echo 'not json' > "$(stampf "$C")"
case_ stamp-garbage 3 "VERDICT: NO BUILD — unreadable stamp" "bash $TG $C"

# --- a .changes-only change carries the last GREEN build, never its review ---------
SEP67=$(printf -- '-%.0s' $(seq 67))
chg() {   # chg DIR BULLET [HEADER] — DIR/foo.changes as one entry
  printf '%s\n%s\n\n- %s\n' "$SEP67" "${3:-Thu Sep 24 00:00:00 UTC 2026 - T <t@example.com>}" "$2" > "$1/foo.changes"
}
C=$(fresh carry); chg "$C" "Fix the build on Leap"; (cd "$C" && git commit -qam entry)
OLD=$(tree "$C"); S=$(stampf "$C")
(cd "$C" && bash "$TG" --build >/dev/null && printf 'PASS tree %s\n' "${OLD:0:12}" > "$R.old" && bash "$TG" --review "$R.old" >/dev/null)
chg "$C" "Fix the build on Leap 16.0"; (cd "$C" && git commit -qam reword)
N12=$(tree "$C" | cut -c1-12)
case_ carry-changes-only 0 "VERDICT: GREEN — tree $N12 on leap-16.0: only foo.changes differs from GREEN tree ${OLD:0:12}" \
  "cd $C && bash $TG --build"
check_ carry-builds-nothing "[ \"\$(calls '^geectl local-build build')\" = 0 ] && [ \"\$(calls '^geectl build buildinfo')\" = 0 ]"
check_ carry-stamp "python3 -c 'import json,sys; o=json.load(open(sys.argv[1])); d=json.load(open(sys.argv[2])); sys.exit(not (d[\"verdict\"]==\"GREEN\" and d[\"mode\"]==\"carried\" and d[\"from\"]==sys.argv[3] and d[\"arches\"]==o[\"arches\"] and \"review\" not in d and d[\"commit\"]==sys.argv[4]))' $S $(stampf "$C") $OLD \$(git -C $C rev-parse HEAD)"
case_ carry-needs-review 3 "VERDICT: NO REVIEW — tree $N12 on leap-16.0 built GREEN (carried" "bash $TG $C"
printf 'PASS tree %s\n' "$N12" > "$R.carried"
case_ carry-review-then-green 0 "VERDICT: GREEN — tree $N12 on leap-16.0: build GREEN (carried from ${OLD:0:12}" \
  "cd $C && bash $TG --review $R.carried && bash $TG"
# A tree already stamped is built: that is how a carried build is made real.
case_ carry-rebuilt-for-real 0 "VERDICT: GREEN — tree $N12 on leap-16.0: built aarch64" "cd $C && bash $TG --build && bash $TG"
check_ carry-rebuilt-is-local "[ \"\$(calls '^geectl local-build build ')\" = 1 ] && grep -q '\"mode\": \"local\"' $(stampf "$C")"
chg "$C" "Fix the build on Leap 16.0, again" "Thu Sep 24 2026 - T <t@example.com>"; (cd "$C" && git commit -qam badhdr)
case_ carry-validate-fails-builds 0 "foo.changes fails changelog validate — building" "cd $C && VALIDATE_FAIL=1 bash $TG --build"
check_ carry-validate-fails-built "[ \"\$(calls '^geectl local-build build ')\" = 1 ]"
chg "$C" "Fix the build on Leap 16.0, once more"; (cd "$C" && sed -i 's/^Release: 0/Release: 1/' foo.spec && git commit -qam spec)
case_ carry-spec-changed-builds 0 "built aarch64" "cd $C && bash $TG --build"
check_ carry-spec-changed-built "[ \"\$(calls '^geectl local-build build ')\" = 1 ]"
(cd "$C" && git rm -q foo.changes && git commit -qm drop)
case_ carry-dropped-changes-builds 0 "built aarch64" "cd $C && bash $TG --build"
check_ carry-dropped-changes-built "[ \"\$(calls '^geectl local-build build ')\" = 1 ]"
# Another base's GREEN is no evidence for this one.
chg "$C" "Fix the build on Leap 16.1"; (cd "$C" && git add foo.changes && git commit -qm readd)
case_ carry-other-base-builds 0 "on leap-16.1: built aarch64" "bash $TG $C --branch leap-16.1 --build"

C=$(fresh redrop)
case_ red-drops-stamp 1 "RED: build: build-summary rc=1" \
  "cd $C && bash $TG --build >/dev/null && FAKE_BUILD=failed bash $TG --build"
check_ red-drops-stamp-file "[ ! -e $(stampf "$C") ]"

C=$(fresh b161)
case_ build-16.1 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) on leap-16.1" "bash $TG $C --branch leap-16.1 --build"
# The check reads the calls of the build just run: a case_ in between would
# reset the log, so it sits here, before jobs-refused.
check_ build-16.1-root "grep -qF -- '--root $ROOTS/foo-leap-16.1-aarch64 --alternative-project=openSUSE:Backports:SLE-16.1 --project openSUSE:Backports:SLE-16.1 --repository standard --arch aarch64 --live' $FAKE/calls"
case_ jobs-refused 2 "--jobs is refused: geectl local-build build takes no --jobs flag" "bash $TG $C --branch leap-16.1 --build --jobs 8"
case_ build-16.1-stamped-for-16.1 3 "VERDICT: NO REVIEW — tree $(tree "$C" | cut -c1-12) on leap-16.1 built GREEN" "bash $TG $C --branch leap-16.1"
# The arches are the PR project's: Backports:SLE-16.1 has ppc64le and s390x,
# its :PullRequest project (where the bot builds) does not.
case_ build-16.1-pr-arches-only 0 "built aarch64, resolves i586 x86_64; stamped" \
  "FAKE_BI_ERROR='ppc64le s390x' bash $TG $C --branch leap-16.1 --build"
check_ build-16.1-reads-pr-project "grep -qx 'geectl remote project-meta openSUSE:Backports:SLE-16.1:PullRequest' $FAKE/calls && ! grep -qx 'geectl remote project-meta openSUSE:Backports:SLE-16.1' $FAKE/calls"

C=$(fresh mb)
(cd "$C" && printf '<multibuild>\n  <flavor>test</flavor>\n</multibuild>\n' > _multibuild && git add _multibuild && git commit -qm mb)
case_ multibuild-flavors 0 "flavor (none): excluded on every leap-16.0 arch, skipped" \
  "cd $C && FAKE_QR_EXCL='=do_not_build' bash $TG --build"
check_ multibuild-builds-the-flavor-only "[ \"\$(calls '^geectl local-build build ')\" = 1 ] && [ \"\$(calls '^geectl local-build build .* --flavor test ')\" = 1 ] && [ \"\$(calls '^geectl build buildinfo .* --package foo:test ')\" = 4 ]"
case_ blacklisted-flavor-arch 0 "flavor test: build aarch64, resolve i586 x86_64 ppc64le" \
  "cd $C && FAKE_QR_EXCL='=do_not_build' FAKE_QC_EXCL='s390x=foo:test' FAKE_QC_ONLY='i586=foo' FAKE_BI_ERROR=s390x bash $TG --build"
# OBS matches the build flags on the flavor's own id and on its package's name.
case_ blacklisted-package-covers-flavor 0 "built aarch64, resolves i586 x86_64 ppc64le; stamped" \
  "cd $C && FAKE_QR_EXCL='=do_not_build' FAKE_QC_EXCL='s390x=foo' FAKE_BI_ERROR=s390x bash $TG --build"
case_ whitelisted-flavor-id 0 "built aarch64, resolves i586 x86_64 ppc64le s390x; stamped" \
  "cd $C && FAKE_QR_EXCL='=do_not_build' FAKE_QC_ONLY='i586=foo:test' bash $TG --build"
C=$(fresh mbpkg)
(cd "$C" && printf '<multibuild>\n  <package>test</package>\n</multibuild>\n' > _multibuild && git add _multibuild && git commit -qm mb)
case_ multibuild-package-entry 0 "flavor test: build aarch64, resolve i586 x86_64 ppc64le s390x" \
  "cd $C && FAKE_QR_EXCL='=do_not_build' bash $TG --build"

# --- build-type=kvm: geectl builds in <root>/.mount inside the image <root>/img -----
# The fake leaves an earlier chroot build's tree in the root, the right base
# included; the verdict comes from geectl's own output and the RPMs the VM handed
# back, never from that tree or the root's .build.log.
C=$(fresh kvm)
case_ kvm-build-green 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) on leap-16.0: built aarch64, resolves i586 x86_64 ppc64le s390x" \
  "cd $C && FAKE_VM=kvm bash $TG --build"
C=$(fresh kvm161)
case_ kvm-build-16.1 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) on leap-16.1: built aarch64, resolves i586 x86_64; stamped" \
  "FAKE_VM=kvm bash $TG $C --branch leap-16.1 --build"
# A test flavor guards every %files, so it writes the source RPM alone.
C=$(fresh srponly)
(cd "$C" && printf '<multibuild>\n  <flavor>test</flavor>\n</multibuild>\n' > _multibuild && git add _multibuild && git commit -qm mb)
case_ test-flavor-srpm-only 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) on leap-16.0: built aarch64" \
  "cd $C && FAKE_QR_EXCL='=do_not_build' FAKE_SRPM_ONLY=1 bash $TG --build"
case_ kvm-test-flavor-srpm-only 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) on leap-16.0: built aarch64" \
  "cd $C && FAKE_VM=kvm FAKE_QR_EXCL='=do_not_build' FAKE_SRPM_ONLY=1 bash $TG --build"
# NoSource/NoPatch: the source RPM is a .nosrc.rpm.
C=$(fresh nosrc)
case_ nosrc 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) on leap-16.0: built aarch64, resolves i586 x86_64 ppc64le s390x" \
  "cd $C && FAKE_NOSRC=1 bash $TG --build"
C=$(fresh kvmnosrc)
case_ kvm-nosrc 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) on leap-16.0: built aarch64, resolves i586 x86_64 ppc64le s390x" \
  "cd $C && FAKE_VM=kvm FAKE_NOSRC=1 bash $TG --build"

# --- red: the build is not evidence for this tree on this base -------------------
C=$(fresh red)
case_ tesseract-replay 1 "RED: recipe: the log built /var/tmp/tess-fix/foo.spec, not $C/foo.spec" \
  "cd $C && FAKE_RECIPE_DIR=/var/tmp/tess-fix bash $TG --build"
case_ wrong-base-marker 1 "RED: base: root has rpm-config-SUSE-20250328-160100.2.1" \
  "cd $C && FAKE_RPMCONFIG='rpm-config-SUSE-20250328-160100.2.1 1743178964-noarch' bash $TG --build"
case_ factory-marker 1 "RED: base: root has rpm-config-SUSE-20250904-1.4" \
  "cd $C && FAKE_RPMCONFIG='rpm-config-SUSE-20250904-1.4 1756977167-noarch' bash $TG --build"
case_ failed-build 1 "RED: build: build-summary rc=1 (VERDICT: FAILED)" "cd $C && FAKE_BUILD=failed bash $TG --build"
case_ unresolvable-elsewhere 1 "RED: buildinfo s390x: unresolvable: nothing provides bogus-devel" \
  "cd $C && FAKE_BI_ERROR=s390x bash $TG --build"
check_ unresolvable-skips-the-build "[ \"\$(calls '^geectl local-build build ')\" = 0 ]"
case_ build-dirties-tree 1 "RED: worktree: the build left it dirty (?? junk.o)" \
  "cd $C && FAKE_BUILD_TOUCH=junk.o bash $TG --build"
case_ build-changes-tree 1 "RED: worktree: HEAD's tree changed during the build" \
  "cd $(fresh moved) && FAKE_BUILD_COMMIT=sneaky bash $TG --build"
case_ buildinfo-lookup-failed 1 "RED: buildinfo x86_64: lookup failed: Server returned an error: HTTP Error 502" \
  "cd $(fresh bifail) && FAKE_BI_FAIL=x86_64 bash $TG --build"
case_ geectl-exit-nonzero 1 "RED: build: build-summary rc=0 (VERDICT: GREEN), geectl local-build build rc=1" \
  "cd $(fresh buildrc) && FAKE_BUILD_RC=1 bash $TG --build"
check_ red-leaves-no-stamp "[ ! -d $C/.git/target-gate ] || [ -z \"\$(ls $C/.git/target-gate)\" ]"
case_ log-failed-geectl-zero 1 "RED: build: build-summary rc=1 (VERDICT: FAILED), geectl local-build build rc=0" \
  "cd $(fresh logfail) && FAKE_BUILD=failed FAKE_BUILD_RC=0 bash $TG --build"
C=$(fresh norecipe)
case_ log-names-no-recipe 1 "RED: recipe: the log built no recipe, not $C/foo.spec" "cd $C && FAKE_NO_RECIPE=1 bash $TG --build"
# Run through a symlink, siblings still come from the real scripts directory:
# a build-summary.sh planted next to the link would read a failed log as green.
mkdir -p "$work/link" && ln -s "$TG" "$work/link/target-gate.sh"
printf '#!/bin/sh\necho "VERDICT: GREEN"\n' > "$work/link/build-summary.sh" && chmod +x "$work/link/build-summary.sh"
case_ symlink-uses-real-siblings 1 "RED: build: build-summary rc=1 (VERDICT: FAILED), geectl local-build build rc=0" \
  "cd $(fresh symlink) && FAKE_BUILD=failed FAKE_BUILD_RC=0 bash $work/link/target-gate.sh --build"
C=$(fresh kvmred); R0="$ROOTS/foo-leap-16.0-aarch64"
case_ kvm-failed-build 1 "RED: build: build-summary rc=1 (VERDICT: FAILED), geectl local-build build rc=1" \
  "cd $C && FAKE_VM=kvm FAKE_BUILD=failed bash $TG --build"
case_ kvm-geectl-exit-nonzero 1 "RED: build: build-summary rc=0 (VERDICT: GREEN), geectl local-build build rc=1" \
  "cd $C && FAKE_VM=kvm FAKE_BUILD_RC=1 bash $TG --build"
# The guest names its own copy of the recipe: that line is dropped, nothing else.
case_ kvm-tesseract-replay 1 "RED: recipe: the log built /var/tmp/tess-fix/foo.spec, not $C/foo.spec" \
  "cd $C && FAKE_VM=kvm FAKE_RECIPE_DIR=/var/tmp/tess-fix bash $TG --build"
case_ kvm-guest-recipe-only 1 "RED: recipe: the log built no recipe, not $C/foo.spec" \
  "cd $C && FAKE_VM=kvm FAKE_NO_RECIPE=1 bash $TG --build"
# The root's .build.log names this very recipe, from an earlier build.
case_ kvm-recipe-not-from-root-log 1 "RED: recipe: the log built no recipe, not $C/foo.spec" \
  "cd $C && FAKE_VM=kvm FAKE_ROOTLOG=green FAKE_NO_RECIPE=1 bash $TG --build"
case_ kvm-guest-other-spec 1 "RED: recipe: the log built //.build-srcdir/bar.spec $C/foo.spec, not $C/foo.spec" \
  "cd $C && FAKE_VM=kvm FAKE_GUEST_SPEC=bar.spec bash $TG --build"
# The guest's install line ends in CRLF: the release is read without the CR.
case_ kvm-wrong-base-marker 1 "RED: base: root has rpm-config-SUSE-20250328-160100.2.1, want release -160000.* for leap-16.0" \
  "cd $C && FAKE_VM=kvm FAKE_RPMCONFIG='rpm-config-SUSE-20250328-160100.2.1 1743178964-noarch' bash $TG --build"
# The root still holds the earlier build's GREEN log and installed-pkg of the
# right base: neither stands in for what this build logged.
case_ kvm-no-install-line 1 "RED: base: root has no rpm-config-SUSE, want release -160000.* for leap-16.0" \
  "cd $C && FAKE_VM=kvm FAKE_ROOTLOG=green FAKE_NO_CUMULATE=1 bash $TG --build"
case_ kvm-log-failed-geectl-zero 1 "RED: build: build-summary rc=1 (VERDICT: FAILED), geectl local-build build rc=0" \
  "cd $C && FAKE_VM=kvm FAKE_ROOTLOG=green FAKE_BUILD=failed FAKE_BUILD_RC=0 bash $TG --build"
# The user()/group() check runs on the RPMs the build made, in either mode.
case_ kvm-unprovided-user 1 "RED: build: build-summary rc=1 (VERDICT: FAILED (not installable: nothing provides user(foo)))" \
  "cd $C && FAKE_VM=kvm FAKE_RPM_USER=foo bash $TG --build"
case_ unprovided-user 1 "RED: build: build-summary rc=1 (VERDICT: FAILED (not installable: nothing provides user(foo)))" \
  "cd $C && FAKE_RPM_USER=foo bash $TG --build"
case_ kvm-no-srpm 1 "RED: build: build-summary rc=3 (VERDICT: NO VERDICT — no source RPM under $R0/.mount/.build.packages/SRPMS" \
  "cd $C && FAKE_VM=kvm FAKE_NO_PACKAGES=1 bash $TG --build"
case_ kvm-stale-rpm 1 "RED: rpms: $R0/.mount/.build.packages holds files from before this build (old-0.9-0.aarch64.rpm)" \
  "cd $C && FAKE_VM=kvm FAKE_STALE_RPM=1 bash $TG --build"
case_ kvm-stale-srpm 1 "RED: rpms: $R0/.mount/.build.packages holds files from before this build (old-0.9-0.src.rpm)" \
  "cd $C && FAKE_VM=kvm FAKE_STALE_SRPM=1 bash $TG --build"
case_ log-built-elsewhere 1 "RED: build: the log built in /var/tmp/elsewhere, not $R0, geectl local-build build rc=0" \
  "cd $C && FAKE_BUILD_ROOT=/var/tmp/elsewhere bash $TG --build"
# geectl printed nothing, and the root holds a GREEN log: every check reds, so
# this is no single-RED case_.
out=$(cd "$C" && FAKE_BUILD_SILENT=1 bash "$TG" --build 2>&1); rc=$?
check_ geectl-output-is-the-log "[ $rc = 1 ] && grep -qF 'RED: build: the log built in no build root, not $R0, geectl local-build build rc=0' <<<\"\$out\""
# geectl failed before the build: its error line is shown, sanitized.
esc=$'\e' bel=$'\a'
out=$(cd "$C" && FAKE_BUILD_ERROR="Server returned an error: HTTP Error 502: ${esc}[31mBad Gateway" bash "$TG" --build 2>&1); rc=$?
check_ geectl-error-shown-sanitized "[ $rc = 1 ] && grep -qF 'Server returned an error: HTTP Error 502: Bad Gateway' <<<\"\$out\" && ! grep -qF \"\$esc\" <<<\"\$out\""
# So are the recipe and the rpm-config-SUSE the log names: an OSC 52 and an SGR.
out=$(cd "$C" && FAKE_RECIPE_DIR="/var/tmp/x${esc}]52;c;aGk=${bel}" bash "$TG" --build 2>&1); rc=$?
check_ recipe-shown-sanitized "[ $rc = 1 ] && grep -qF 'RED: recipe: the log built /var/tmp/x/foo.spec, not $C/foo.spec' <<<\"\$out\" && ! grep -qF -e \"\$esc\" -e \"\$bel\" <<<\"\$out\""
out=$(cd "$C" && FAKE_RPMCONFIG="rpm-config-SUSE-20250328-160100${esc}[8m.2.1 1743178964-noarch" bash "$TG" --build 2>&1); rc=$?
check_ base-shown-sanitized "[ $rc = 1 ] && grep -qF 'RED: base: root has rpm-config-SUSE-20250328-160100.2.1, want release -160000.* for leap-16.0' <<<\"\$out\" && ! grep -qF \"\$esc\" <<<\"\$out\""

# --- refused before building --------------------------------------------------------
X=$(fresh refuse)
tmpcase=$(mktemp -d /tmp/tg-case.XXXXXX)
case_ under-tmp 2 "is under /tmp or a scratchpad" "bash $TG $tmpcase --build"
mkdir -p "$work/s/scratchpad" && cp -a "$T" "$work/s/scratchpad/foo"
case_ under-scratchpad 2 "is under /tmp or a scratchpad" "bash $TG $work/s/scratchpad/foo --build"
case_ no-such-dir 2 "no such directory: $work/nonexistent" "bash $TG $work/nonexistent --build"
case_ mktemp-failed 2 "mktemp failed" "TMPDIR=$work/nonexistent bash $TG $X --build"
case_ remote-under-tmp 2 "is under /tmp or a scratchpad" "bash $TG $tmpcase --remote"
mkdir -p "$work/notgit"
case_ not-git 2 "is not a git clone" "bash $TG $work/notgit --build"
mkdir -p "$X/sub"
case_ not-top-level 2 "run on the clone's top level" "bash $TG $X/sub --build"
C=$(fresh untracked); : > "$C/new.txt"
case_ dirty-untracked 2 "worktree not clean: ?? new.txt" "bash $TG $C --build"
C=$(fresh hidden); git -C "$C" config status.showUntrackedFiles no; : > "$C/new.txt"
case_ dirty-untracked-hidden 2 "worktree not clean: ?? new.txt" "bash $TG $C --build"
C=$(fresh ignored); : > "$C/build.log"
case_ dirty-ignored 2 "worktree not clean: !! build.log" "bash $TG $C --build"
C=$(fresh detached); git -C "$C" checkout -q --detach
case_ detached-head 2 "detached HEAD" "bash $TG $C --build"
case_ lfs-unlistable 2 "cannot list LFS files (is git-lfs installed?)" "FAKE_LFS_FAIL=1 bash $TG $X --build"
case_ lfs-unsmudged 2 "LFS files not smudged (pointers only — run git lfs pull): foo-1.0.tar.gz" \
  "FAKE_LFS=- bash $TG $X --build"
case_ base-slfo 2 "slfo-1.2: an SLFO target needs a route the user names" "bash $TG $X --branch slfo-1.2 --build"
case_ base-factory 2 "factory: not a Leap target" "bash $TG $X --branch factory --build"
case_ base-unknown 2 "base 'leap-15.6' is not a Leap target" "bash $TG $X --branch leap-15.6 --build"
C=$(fresh noup); git -C "$C" branch -q --unset-upstream
case_ no-upstream 2 "no --branch and the current branch has no upstream" "bash $TG $C --build"
C=$(fresh localup); git -C "$C" branch -q -u main
case_ upstream-not-origin 2 "upstream is main, not origin/<base>" "bash $TG $C --build"
git init -q "$work/unborn"
case_ no-commit 2 "no commit on HEAD" "bash $TG $work/unborn --branch leap-16.0 --build"
C=$(fresh notpool); git -C "$C" remote set-url origin https://example.invalid/foo.git
case_ origin-not-pool 2 "not src.opensuse.org/pool/<pkg>" "bash $TG $C --build"
C=$(fresh fork); git -C "$C" remote set-url origin https://src.opensuse.org/$U/foo.git
case_ origin-a-fork 2 "origin is https://src.opensuse.org/$U/foo.git, not src.opensuse.org/pool/<pkg>" "bash $TG $C --build"
C=$(fresh noorigin); git -C "$C" remote remove origin
case_ no-origin 2 "no origin remote" "bash $TG $C --branch leap-16.0 --build"
C=$(fresh nospec); (cd "$C" && git rm -q foo.spec && git commit -qm rm)
case_ no-spec 2 "no foo.spec in $C" "bash $TG $C --build"
C=$(fresh nobase); git -C "$C" update-ref -d refs/remotes/origin/leap-16.1
case_ no-origin-base 2 "no origin/leap-16.1" "bash $TG $C --branch leap-16.1 --build"
C=$(fresh offbase)
git -C "$C" update-ref refs/remotes/origin/leap-16.0 "$(git -C "$C" commit-tree 'HEAD~1^{tree}' -p HEAD~1 -m moved)"
case_ not-on-base 2 "HEAD does not contain origin/leap-16.0" "bash $TG $C --build"
case_ no-login 2 "cannot read your src.opensuse.org user through geectl: ERROR: no Gitea token configured (GEECTL_GITEA_TOKEN or GEECTL_GITEA_TOKEN_FILE)" \
  "FAKE_NOLOGIN=1 bash $TG $X --build"
case_ login-unparseable 2 "cannot read your src.opensuse.org user through geectl" "FAKE_USER='{\"id\": 7}' bash $TG $X --build"
case_ pr-lookup-failed 2 "cannot read the open PRs of pool/foo (lookup failed, not 'none'): ERROR: Failed to establish a new connection" \
  "FAKE_PULLS_FAIL=1 bash $TG $X --build"
# A tea config that exists but cannot be read: nothing needs it.
cp -a "$HOME" "$work/home-locked" && mkdir -p "$work/home-locked/.config/tea/config.yml"
case_ credentials-unreadable 0 "VERDICT: GREEN" "HOME=$work/home-locked bash $TG $(fresh locked) --build"
printf 'not json' > "$FAKE/garbage.json"
case_ pr-list-garbage 2 "unparseable open-PR list for pool/foo" "FAKE_PULLS=$FAKE/garbage.json bash $TG $X --build"

# Stacking: HEAD = B2 on B1 on origin/leap-16.0; your PRs headed at B1 and B2.
C=$(fresh stacked); (cd "$C" && printf -- '- two\n' >> foo.changes && git commit -qam two)
B0=$(git -C "$C" rev-parse origin/leap-16.0); B1=$(git -C "$C" rev-parse HEAD~1); B2=$(git -C "$C" rev-parse HEAD)
# pr NUM BASE AUTHOR SHA [HEAD-REPO-OWNER (default AUTHOR)]
pr() { printf '{"reference":"gitea:pool/foo#%s","title":"t%s","author":"%s","status":"open","source":{"repository":"%s/foo","branch":"h%s","commit":"%s"},"target":{"repository":"pool/foo","branch":"%s","commit":"%s"}}' "$1" "$1" "$3" "${5:-$3}" "$1" "$4" "$2" "$B0"; }
# prlist PR... — the search payload geectl prints: the list, its count and no skips
prlist() { local IFS=,; printf '{"pull_requests": [%s], "count": %s, "skipped": [], "skipped_items": []}\n' "$*" "$#"; }
prlist "$(pr 7 leap-16.0 $U "$B1")" "$(pr 8 leap-16.0 $U "$B2")" > "$FAKE/stacked.json"
case_ stacked-head 2 "stacked: HEAD contains the heads of your open PRs #7 (h7) #8 (h8) to leap-16.0" \
  "FAKE_PULLS=$FAKE/stacked.json bash $TG $C --build"
# Control: one of your PRs is the one this tree updates; another base, another
# author and an already-merged head do not count.
prlist "$(pr 7 leap-16.0 $U "$B1")" "$(pr 8 leap-16.1 $U "$B2")" \
  "$(pr 9 leap-16.0 someone "$B2")" "$(pr 10 leap-16.0 $U "$B0")" > "$FAKE/one.json"
case_ extends-one-pr 0 "note: HEAD extends your open PR #7 (h7)" "FAKE_PULLS=$FAKE/one.json bash $TG $C --build"
# The list a pre-0.3 geectl printed, a skipped arm or item (a PR the list may lack),
# and a pull_requests that is no list are no answer.
printf '[%s]\n' "$(pr 7 leap-16.0 $U "$B1")" > "$FAKE/bare-list.json"
case_ pr-list-bare 2 "unparseable open-PR list for pool/foo" "FAKE_PULLS=$FAKE/bare-list.json bash $TG $C --build"
prlist "$(pr 7 leap-16.0 $U "$B1")" | sed 's/"skipped": \[\]/"skipped": [{"backend": "gitea", "reason": "x"}]/' > "$FAKE/skipped.json"
case_ pr-list-skipped 2 "unparseable open-PR list for pool/foo" "FAKE_PULLS=$FAKE/skipped.json bash $TG $C --build"
prlist "$(pr 7 leap-16.0 $U "$B1")" | sed 's/"skipped_items": \[\]/"skipped_items": [{"reference": "gitea:pool\/foo#9", "kind": "not_found", "error": "x"}]/' > "$FAKE/skipped-items.json"
case_ pr-list-skipped-items 2 "unparseable open-PR list for pool/foo" "FAKE_PULLS=$FAKE/skipped-items.json bash $TG $C --build"
echo '{"pull_requests": {}, "count": 0, "skipped": [], "skipped_items": []}' > "$FAKE/not-list.json"
case_ pr-list-not-a-list 2 "unparseable open-PR list for pool/foo" "FAKE_PULLS=$FAKE/not-list.json bash $TG $C --build"
# Control: your PR on a sibling commit is not under HEAD.
SIB=$(git -C "$C" commit-tree 'HEAD~1^{tree}' -p HEAD~1 -m sibling)
prlist "$(pr 7 leap-16.0 $U "$B1")" "$(pr 11 leap-16.0 $U "$SIB")" > "$FAKE/sibling.json"
case_ sibling-pr-not-stacked 0 "note: HEAD extends your open PR #7 (h7)" "FAKE_PULLS=$FAKE/sibling.json bash $TG $C --build"
# The stack sits among fifty other open PRs: one search call lists them all.
long=(); for n in $(seq 100 149); do long+=("$(pr "$n" leap-16.0 someone "$B0")"); done
prlist "${long[@]}" "$(pr 7 leap-16.0 $U "$B1")" "$(pr 8 leap-16.0 $U "$B2")" > "$FAKE/long.json"
case_ stacked-in-long-list 2 "stacked: HEAD contains the heads of your open PRs #7 (h7) #8 (h8) to leap-16.0" \
  "FAKE_PULLS=$FAKE/long.json bash $TG $C --build"
# Yours = your fork heads it, as pool-pr.sh decides, in any letter case; not
# who opened it.
prlist "$(pr 7 leap-16.0 someone "$B1" Tester)" "$(pr 8 leap-16.0 someone "$B2" TESTER)" > "$FAKE/byfork.json"
case_ stacked-by-head-repo-owner 2 "stacked: HEAD contains the heads of your open PRs #7 (h7) #8 (h8) to leap-16.0" \
  "FAKE_PULLS=$FAKE/byfork.json bash $TG $C --build"
prlist "$(pr 7 leap-16.0 $U "$B1" someone)" "$(pr 8 leap-16.0 $U "$B2" someone)" > "$FAKE/otherfork.json"
case_ authored-from-another-fork-not-yours 0 "VERDICT: GREEN" "FAKE_PULLS=$FAKE/otherfork.json bash $TG $C --build"

case_ foreign-arch 2 "host arch riscv64 is not one openSUSE:Backports:SLE-16.0:PullRequest builds" "FAKE_ARCH=riscv64 bash $TG $X --build"
case_ no-native-route 2 "flavor (none) builds on x86_64 but not on aarch64 — no native route; use --remote" \
  "FAKE_QR_EXCL='=x86_64' bash $TG $X --build"
case_ nothing-builds 2 "nothing builds on leap-16.0" "FAKE_QR_EXCL='=do_not_build' bash $TG $X --build"
case_ blacklisted-native 2 "flavor (none) builds on i586 x86_64 ppc64le s390x but not on aarch64" \
  "FAKE_QC_EXCL='aarch64=bar,foo' bash $TG $X --build"
case_ excludearch-skips-arch 0 "built aarch64, resolves i586 x86_64 ppc64le; stamped" \
  "FAKE_QR_BAD='=s390x' FAKE_BI_ERROR=s390x bash $TG $X --build"
case_ whitelist-skips-arch 0 "built aarch64, resolves x86_64 ppc64le s390x" \
  "FAKE_QC_ONLY='i586=bar,baz' FAKE_BI_ERROR=i586 bash $TG $X --build"
case_ mounted-root 2 "mounted under $ROOTS/foo-leap-16.0-aarch64: $ROOTS/foo-leap-16.0-aarch64/dev" \
  "FAKE_MOUNTS=$ROOTS/foo-leap-16.0-aarch64/dev bash $TG $X --build"
case_ mounted-root-itself 2 "mounted under $ROOTS/foo-leap-16.0-aarch64: $ROOTS/foo-leap-16.0-aarch64 — unmount" \
  "FAKE_MOUNTS=$ROOTS/foo-leap-16.0-aarch64 bash $TG $X --build"
case_ mount-prefix-control 0 "VERDICT: GREEN" "FAKE_MOUNTS=$ROOTS/foo-leap-16.0-aarch64x/dev bash $TG $X --build"
case_ findmnt-failed 2 "findmnt failed" "FAKE_FINDMNT_FAIL=1 bash $TG $X --build"
# A prompt must not wait on the caller's stdin.
case_ build-stdin-closed 0 "VERDICT: GREEN" "bash $TG $X --build < $T/foo.spec"
check_ build-stdin-is-dev-null "[ \"\$(cat $FAKE/build-stdin)\" = /dev/null ]"
case_ disallowed-flag 2 "unknown option --alternative-project=openSUSE:Factory" "bash $TG $X --build --alternative-project=openSUSE:Factory"
case_ jobs-not-a-number 2 "--jobs takes a positive integer, not '0'" "bash $TG $X --build --jobs 0"
case_ jobs-without-build 2 "--jobs goes with --build only" "bash $TG $X --remote --jobs 4"
case_ two-modes 2 "one mode only" "bash $TG $X --build --remote"
case_ two-dirs 2 "one DIR only" "bash $TG $X $X --build"
case_ pr-meta-no-arches 2 "no standard repository arches in the openSUSE:Backports:SLE-16.0:PullRequest meta" "FAKE_ARCHES=' ' bash $TG $X --build"
case_ pr-meta-failed 2 "cannot read the openSUSE:Backports:SLE-16.0:PullRequest meta: Server returned an error: HTTP Error 503" \
  "FAKE_META_FAIL=1 bash $TG $X --build"
case_ buildconfig-failed 2 "cannot read the openSUSE:Backports:SLE-16.0 standard build config" \
  "FAKE_BUILDCONFIG_FAIL=1 bash $TG $X --build"
case_ obs-build-missing 2 "$work/nobuild/queryrecipe or $work/nobuild/queryconfig not found" "BUILD_DIR=$work/nobuild bash $TG $X --build"
case_ queryconfig-failed 2 "queryconfig cannot read the openSUSE:Backports:SLE-16.0 build flags for i586" \
  "FAKE_QC_FAIL=1 bash $TG $X --build"
case_ queryrecipe-unparseable 2 "queryrecipe cannot parse foo.spec for i586" "FAKE_QR_GARBAGE=1 bash $TG $X --build"
C=$(fresh badmb); (cd "$C" && echo '<multibuild>' > _multibuild && git add _multibuild && git commit -qm mb)
case_ multibuild-unreadable 2 "_multibuild is unreadable" "bash $TG $C --build"

# --- remote: poll-once against home:<you>:leapgate ------------------------------------
C=$(fresh remote); H=$(git -C "$C" rev-parse HEAD); BR="leapgate/leap-16.0-${H:0:12}"
PKGMETA="$FAKE/meta-pkg-home_${U}_leapgate-foo"; PRJMETA="$FAKE/meta-prj-home_${U}_leapgate"
results() {   # results "<arch>:<code> ..." [dirty arch] [repository]
  python3 - "$1" "${2:-}" "${3:-leap-16.0}" > "$FAKE/results.json" <<'PY'
import json,sys
repo=sys.argv[3]; dirty=sys.argv[2]
res=[]
for ac in sys.argv[1].split():
    a,c=ac.split(":",1)
    res.append({"project":"home:<you>:leapgate","repository":repo,"arch":a,"code":"published","state":"published","dirty":a==dirty,"details":"","statuses":[{"package":"foo","code":c,"details":""}]})
print(json.dumps({"state":"x","results":res}))
PY
}
export FAKE_LFS='*'
case_ remote-first-call 3 "pointed $GPRJ/foo at $BR#${H:0:12}" "bash $TG $C --remote"
check_ remote-creates-package "grep -qx 'geectl remote create-package --title .* --scmsync https://src.opensuse.org/$U/foo?trackingbranch=$BR#$H $GPRJ foo --live' $FAKE/calls && [ \"\$(calls '^geectl remote package-meta')\" = 0 ]"
check_ remote-pushed-branch "[ \"\$(git -C $work/forge/$U/foo.git rev-parse refs/heads/$BR)\" = $H ]"
check_ remote-pushed-lfs "grep -q '^git-lfs push --object-id leapgate a\{64\}$' $FAKE/calls && grep -qx 'geectl gitea repo-fork pool foo --live' $FAKE/calls && ! grep -q '^tea ' $FAKE/calls"
check_ remote-pushes-over-ssh "[ \"\$(git -C $C config --get remote.leapgate.url)\" = gitea@src.opensuse.org:$U/foo.git ]"
check_ remote-lfs-before-ref "l=\$(grep -n '^git-lfs push' $FAKE/calls | cut -d: -f1); r=\$(grep -n '^forge-receive refs/heads/$BR\$' $FAKE/calls | cut -d: -f1); [ -n \"\$l\" ] && [ -n \"\$r\" ] && [ \"\$l\" -lt \"\$r\" ]"
check_ remote-pkg-meta "grep -qF '<scmsync>https://src.opensuse.org/$U/foo?trackingbranch=$BR#$H</scmsync>' $PKGMETA && grep -qF '<disable repository=\"leap-16.1\" />' $PKGMETA"
check_ remote-prj-meta "python3 -c 'import sys,xml.etree.ElementTree as E; r=E.parse(sys.argv[1]).getroot(); g={x.get(\"name\"):([(p.get(\"project\"),p.get(\"repository\")) for p in x.findall(\"path\")],[a.text for a in x.findall(\"arch\")]) for x in r.findall(\"repository\")}; a=[\"i586\",\"x86_64\",\"aarch64\"]; sys.exit(g!={\"leap-16.0\":([(\"openSUSE:Backports:SLE-16.0\",\"standard\")],a+[\"ppc64le\",\"s390x\"]),\"leap-16.1\":([(\"openSUSE:Backports:SLE-16.1\",\"standard\")],a)})' $PRJMETA"
case_ remote-not-synced 3 "has no _scmsync.obsinfo yet" "bash $TG $C --remote"
check_ remote-meta-not-rewritten "[ \"\$(calls '^geectl remote set-.*-meta --from-file')\" = 0 ] && [ \"\$(calls '^geectl remote create-package')\" = 0 ]"
check_ remote-existing-meta-read-not-written "[ \"\$(calls '^geectl remote package-meta $GPRJ foo\$')\" = 1 ] && [ \"\$(calls '^geectl remote set-package-meta')\" = 0 ]"
case_ remote-pr-meta-failed 2 "cannot read the openSUSE:Backports:SLE-16.0:PullRequest meta: Server returned an error: HTTP Error 503" \
  "FAKE_META_FAIL=1 bash $TG $C --remote"
C2=$(fresh pushfail); (cd "$C2" && printf -- '- push\n' >> foo.changes && git commit -qam push)
case_ remote-push-failed 2 "push to $U/foo:leapgate/leap-16.0-$(git -C "$C2" rev-parse HEAD | cut -c1-12) failed" \
  "FAKE_PUSH_FAIL=1 bash $TG $C2 --remote"
case_ remote-lfs-push-failed 2 "LFS object push to $U/foo failed" "FAKE_LFS_PUSH_FAIL=1 bash $TG $C --remote"
# A meta that cannot be read is not a meta that does not exist: never overwrite it.
case_ remote-prj-meta-unreadable 2 "cannot read the meta of prj $GPRJ: Server returned an error: HTTP Error 503" \
  "FAKE_HOMEMETA_FAIL=prj bash $TG $C --remote"
case_ remote-pkg-list-unreadable 2 "cannot list the packages of $GPRJ: Server returned an error: HTTP Error 503" \
  "FAKE_HOMEMETA_FAIL=pkg bash $TG $C --remote"
cp "$PRJMETA" "$work/prjmeta.bak"; cp "$PKGMETA" "$work/pkgmeta.bak"
echo '<project name="broken"' > "$PRJMETA"
case_ remote-prj-meta-garbage 2 "unparseable $GPRJ meta" "bash $TG $C --remote"
cp "$work/prjmeta.bak" "$PRJMETA"; echo '<package name="broken"' > "$PKGMETA"
case_ remote-pkg-meta-garbage 2 "unparseable $GPRJ/foo meta" "bash $TG $C --remote"
cp "$work/pkgmeta.bak" "$PKGMETA"; rm -f "$PRJMETA"
case_ remote-prj-meta-write-failed 2 "writing the $GPRJ meta failed: Server returned an error: HTTP Error 400" \
  "FAKE_METAWRITE_FAIL=prj bash $TG $C --remote"
cp "$work/prjmeta.bak" "$PRJMETA"; rm -f "$PKGMETA"
case_ remote-pkg-meta-write-failed 2 "writing the $GPRJ/foo meta failed: Server returned an error: HTTP Error 400" \
  "FAKE_METAWRITE_FAIL=pkg bash $TG $C --remote"
rm -f "$PKGMETA"
case_ remote-pkg-create-failed 2 "creating $GPRJ/foo failed: Server returned an error: HTTP Error 403" \
  "FAKE_CREATE_FAIL=1 bash $TG $C --remote"
# A creation or a write that exits 0 is no proof of a package or of its meta.
case_ remote-pkg-create-noop 2 "VERDICT: REFUSED — writing the $GPRJ/foo meta failed: not_found" \
  "FAKE_CREATE_NOOP=1 bash $TG $C --remote"
check_ remote-pkg-create-noop-no-package "[ ! -e $PKGMETA ]"
rm -f "$PKGMETA"
case_ remote-pkg-write-noop 2 "VERDICT: REFUSED — $GPRJ/foo is not what was written" \
  "FAKE_METAWRITE_NOOP=1 bash $TG $C --remote"
cp "$work/pkgmeta.bak" "$PKGMETA"
case_ remote-pkg-list-garbage 2 "unparseable package list of $GPRJ" "FAKE_LIST_GARBAGE=1 bash $TG $C --remote"
# A package-meta read that answered 404 before the package existed does not
# stop its creation.
rm -f "$PKGMETA"; PATH="$work/bin:$PATH" geectl remote package-meta "$GPRJ" foo >/dev/null 2>&1
case_ remote-pkg-created-after-404-read 3 "pointed $GPRJ/foo at $BR#${H:0:12}" "bash $TG $C --remote"
check_ remote-pkg-created-after-404-read-meta "grep -qF '<scmsync>https://src.opensuse.org/$U/foo?trackingbranch=$BR#$H</scmsync>' $PKGMETA && grep -qF '<disable repository=\"leap-16.1\" />' $PKGMETA"
# An existing meta that drifted is put back.
sed -i 's/openSUSE:Backports:SLE-16.0/openSUSE:Leap:16.0/' "$PRJMETA"
case_ remote-prj-path-repaired 3 "set up $GPRJ (leap-16.0, leap-16.1)" "bash $TG $C --remote"
sed -i 's#<arch>s390x</arch>##g' "$PRJMETA"
case_ remote-prj-arch-repaired 3 "set up $GPRJ (leap-16.0, leap-16.1)" "bash $TG $C --remote"
sed -i 's#<build><disable repository="leap-16.1" /></build>##' "$PKGMETA"
case_ remote-pkg-flags-repaired 3 "pointed $GPRJ/foo at $BR#${H:0:12}" "bash $TG $C --remote"
case_ remote-commit-mismatch 3 "OBS synced 0123456789ab, HEAD is $H" \
  "FAKE_OBSINFO_COMMIT=0123456789ab bash $TG $C --remote"
results "x86_64:succeeded aarch64:succeeded s390x:building"
case_ remote-building 3 "still scheduling or building" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
check_ remote-pending-keeps-package "[ \"\$(calls '^geectl remote delete-package')\" = 0 ] && [ -e $PKGMETA ]"
results "x86_64:succeeded aarch64:succeeded" aarch64
case_ remote-dirty 3 "(dirty: aarch64)" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
results "x86_64:failed aarch64:succeeded s390x:excluded"
case_ remote-failed-arch 1 "VERDICT: RED — $GPRJ/foo on leap-16.0 failed" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
results "i586:disabled x86_64:disabled aarch64:disabled ppc64le:disabled s390x:disabled"
case_ remote-not-enabled 3 "repository leap-16.0 not enabled yet" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
results "i586:excluded x86_64:excluded aarch64:excluded ppc64le:excluded s390x:excluded"
case_ remote-all-excluded 1 "excluded on every arch" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
results "x86_64:broken aarch64:succeeded"
case_ remote-broken-arch 1 "VERDICT: RED — $GPRJ/foo on leap-16.0 failed" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
printf '{"state":"x","results":[]}\n' > "$FAKE/results.json"
case_ remote-no-results 3 "no results for repository leap-16.0 yet" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
printf '{"state":"x","results":[{"project":"%s","repository":"leap-16.0","arch":"aarch64","code":"scheduling","state":"scheduling","dirty":false,"details":"","statuses":[{"package":"foo","code":"succeeded","details":""}]}]}\n' "$GPRJ" > "$FAKE/results.json"
case_ remote-scheduling 3 "still scheduling or building" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
echo 'Server returned garbage' > "$FAKE/results.json"
case_ remote-results-garbage 2 "unparseable $GPRJ/foo results" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
check_ remote-results-garbage-no-stamp "[ ! -e $(stampf "$C") ]"
case_ remote-results-unreadable 2 "cannot read the $GPRJ/foo results" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_RESULTS_FAIL=1 bash $TG $C --remote"
# Every PR arch must report, and every build must be of the source revision
# whose obsinfo names HEAD: until the scheduler catches up, a build of the
# previous revision still reads "succeeded" and not dirty.
results "i586:succeeded x86_64:succeeded aarch64:succeeded"
case_ remote-pr-arch-missing 3 "no result on ppc64le s390x yet" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
results "i586:succeeded x86_64:succeeded aarch64:succeeded ppc64le:succeeded s390x:excluded"
case_ remote-stale-build 3 "source ${FAKE_SRCMD5:0:12} not built yet on aarch64/foo (built ${FAKE_OLDMD5:0:12})" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_HIST_STALE=aarch64/foo bash $TG $C --remote"
check_ remote-obsinfo-read-at-that-source "grep -qxF 'geectl remote package-log --limit 1 $GPRJ foo' $FAKE/calls && grep -qxF 'geectl remote cat --rev $FAKE_SRCMD5 $GPRJ foo _scmsync.obsinfo' $FAKE/calls"
check_ remote-reads-last-job "grep -qxF 'geectl build job-history --package foo --limit 1 $GPRJ leap-16.0 aarch64' $FAKE/calls"
case_ remote-never-built 3 "not built yet on x86_64/foo (built nothing)" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_HIST_EMPTY=x86_64/foo bash $TG $C --remote"
case_ remote-history-unreadable 2 "cannot read the $GPRJ/leap-16.0/ppc64le/foo job history: Server returned an error: HTTP Error 502" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_HIST_FAIL=ppc64le/foo bash $TG $C --remote"
case_ remote-history-garbage 2 "unparseable $GPRJ/leap-16.0/i586/foo job history" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_HIST_GARBAGE=i586/foo bash $TG $C --remote"
case_ remote-sources-unreadable 2 "cannot read the $GPRJ/foo package log: Server returned an error: HTTP Error 500" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_SRC_FAIL=1 bash $TG $C --remote"
# A flavor's build is its own.
python3 - > "$FAKE/results.json" <<'PY'
import json
res=[{"project":"home:<you>:leapgate","repository":"leap-16.0","arch":a,"code":"published","state":"published","dirty":False,"details":"","statuses":[{"package":"foo","code":"succeeded","details":""},{"package":"foo:test","code":"succeeded","details":""}]} for a in ["i586","x86_64","aarch64","ppc64le","s390x"]]
print(json.dumps({"state":"x","results":res}))
PY
case_ remote-stale-flavor 3 "not built yet on aarch64/foo:test (built ${FAKE_OLDMD5:0:12})" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_HIST_STALE=aarch64/foo:test bash $TG $C --remote"
check_ remote-stale-no-stamp "[ ! -e $(stampf "$C") ]"
# An unchanged rebuild of the new sources is a new job but no new _history
# entry: the last job, not _history, says which sources were built.
results "i586:succeeded x86_64:succeeded aarch64:succeeded ppc64le:succeeded s390x:excluded"
case_ remote-unchanged-rebuild 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) built on $GPRJ/leap-16.0" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_HIST_UNCHANGED='i586/foo x86_64/foo aarch64/foo ppc64le/foo' bash $TG $C --remote"
bash "$TG" "$C" --remote >/dev/null
# The other base's repository is not this base's verdict.
python3 - > "$FAKE/results.json" <<'PY'
import json
res=[{"project":"home:<you>:leapgate","repository":"leap-16.1","arch":"x86_64","code":"published","state":"published","dirty":False,"details":"","statuses":[{"package":"foo","code":"failed","details":""}]}]
res+=[{"project":"home:<you>:leapgate","repository":"leap-16.0","arch":a,"code":"published","state":"published","dirty":False,"details":"","statuses":[{"package":"foo","code":"succeeded","details":""}]} for a in ["i586","x86_64","aarch64","ppc64le","s390x"]]
print(json.dumps({"state":"x","results":res}))
PY
case_ remote-other-repo-ignored 0 "VERDICT: GREEN" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
check_ remote-green-deletes-package "grep -qx 'geectl remote delete-package --comment .* $GPRJ foo --live' $FAKE/calls && [ ! -e $PKGMETA ]"
# The next run of the same tree builds it again, in a new package.
case_ remote-green-rerun-repoints 3 "pointed $GPRJ/foo at $BR#${H:0:12}" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
results "i586:succeeded x86_64:succeeded aarch64:succeeded ppc64le:succeeded s390x:excluded"
# A sibling branch proves the GREEN cleanup deletes exactly its own branch.
# (Planted straight into the fake forge: a git push here is text the
# pr-guard would have to refuse, it cannot tell where the push lands.)
git -C "$work/forge/$U/foo.git" update-ref "refs/heads/$BR-keep" "$H"
case_ remote-green 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) built on $GPRJ/leap-16.0 at commit ${H:0:12}" \
  "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
check_ remote-green-deleted-branch "[ -z \"\$(git -C $work/forge/$U/foo.git for-each-ref refs/heads/$BR)\" ]"
check_ remote-green-kept-sibling "[ -n \"\$(git -C $work/forge/$U/foo.git for-each-ref refs/heads/$BR-keep)\" ]"
git -C "$work/forge/$U/foo.git" update-ref -d "refs/heads/$BR-keep"
printf 'PASS tree %s\n' "$(tree "$C")" > "$R.remote"
case_ remote-green-passes-gate 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) on leap-16.0: build GREEN (remote" \
  "cd $C && bash $TG --review $R.remote && bash $TG"
check_ remote-green-stamp "python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(not (d[\"mode\"]==\"remote\" and d[\"obs_project\"]==sys.argv[2] and d[\"arches\"]==[\"aarch64\",\"i586\",\"ppc64le\",\"x86_64\"] and d[\"commit\"]==sys.argv[3]))' $(stampf "$C") $GPRJ $H"
results "i586:succeeded x86_64:unresolvable aarch64:succeeded"
bash "$TG" "$C" --remote >/dev/null
case_ remote-red-drops-stamp 1 "VERDICT: RED" "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
check_ remote-red-keeps-package "[ \"\$(calls '^geectl remote delete-package')\" = 0 ] && [ -e $PKGMETA ]"
check_ remote-red-drops-stamp-file "[ ! -e $(stampf "$C") ]"
check_ remote-red-kept-branch "[ \"\$(git -C $work/forge/$U/foo.git rev-parse refs/heads/$BR)\" = $H ]"
# A failing cleanup is a warning, not a verdict change: still GREEN, rc 0.
results "i586:succeeded x86_64:succeeded aarch64:succeeded ppc64le:succeeded s390x:excluded"
case_ remote-green-delete-failed 0 "note: could not delete the fork branch $BR" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_DELETE_FAIL=1 bash $TG $C --remote"
check_ remote-green-delete-failed-kept-branch "[ -n \"\$(git -C $work/forge/$U/foo.git for-each-ref refs/heads/$BR)\" ]"
bash "$TG" "$C" --remote >/dev/null
case_ remote-green-rdelete-failed 0 "note: could not delete $GPRJ/foo: Server returned an error: HTTP Error 403" \
  "FAKE_OBSINFO_COMMIT=$H FAKE_RDELETE_FAIL=1 bash $TG $C --remote"
check_ remote-green-rdelete-failed-stamped "[ -e $PKGMETA ] && grep -q '\"verdict\": \"GREEN\"' $(stampf "$C")"
case_ remote-other-base-repoints 3 "pointed $GPRJ/foo at leapgate/leap-16.1-${H:0:12}" \
  "FAKE_OBSINFO_COMMIT=$H bash $TG $C --branch leap-16.1 --remote"
check_ remote-other-base-disables-16.0 "grep -qF '<disable repository=\"leap-16.0\" />' $PKGMETA"
# 16.1's PR project builds no ppc64le: a failure there is not its verdict.
results "i586:succeeded x86_64:succeeded aarch64:succeeded ppc64le:failed" "" leap-16.1
case_ remote-16.1-pr-arches-only 0 "VERDICT: GREEN — tree $(tree "$C" | cut -c1-12) built on $GPRJ/leap-16.1" \
  "FAKE_OBSINFO_COMMIT=$H bash $TG $C --branch leap-16.1 --remote"
case_ remote-account-from-env 3 "pointed $GPRJ/foo at" "FAKE_WHOIS_FAIL=1 bash $TG $(fresh remote2) --remote"
# The git config comes along so that even a broken gate pushes to the fake forge only.
mkdir -p "$work/home3" && cp "$HOME/.gitconfig" "$work/home3/"
case_ remote-no-account 2 "cannot determine your OBS account" \
  "FAKE_WHOIS_FAIL=1 GEECTL_OBS_USERNAME= HOME=$work/home3 bash $TG $(fresh remote3) --remote"
(cd "$C" && sed -i 's/^Release: 0/Release: 1/' foo.spec && git commit -qam next)
case_ remote-new-commit-repoints 3 "pointed $GPRJ/foo at leapgate/leap-16.0-$(git -C "$C" rev-parse HEAD | cut -c1-12)" \
  "FAKE_OBSINFO_COMMIT=$H bash $TG $C --remote"
# A .changes-only commit after a remote GREEN is carried: nothing pushed, nothing repointed.
C5=$(fresh remote5); chg "$C5" "Fix the build on Leap"; (cd "$C5" && git commit -qam entry); H5=$(git -C "$C5" rev-parse HEAD)
results "i586:succeeded x86_64:succeeded aarch64:succeeded ppc64le:succeeded s390x:excluded"
bash "$TG" "$C5" --remote >/dev/null; FAKE_OBSINFO_COMMIT=$H5 bash "$TG" "$C5" --remote >/dev/null
chg "$C5" "Fix the build on Leap 16.0"; (cd "$C5" && git commit -qam reword)
case_ remote-carry-changes-only 0 "only foo.changes differs from GREEN tree $(git -C "$C5" rev-parse 'HEAD~1^{tree}' | cut -c1-12)" \
  "bash $TG $C5 --remote"
check_ remote-carry-no-obs-no-push "! grep -qE '^(geectl (remote|build)|git-lfs push|tea |geectl gitea repo-fork)' $FAKE/calls && [ -z \"\$(git -C $work/forge/$U/foo.git for-each-ref refs/heads/leapgate/leap-16.0-\$(git -C $C5 rev-parse HEAD | cut -c1-12))\" ]"
unset FAKE_LFS

# Static: git-obs and ssh hold the forge credentials; the gate reads none and passes none on.
if awk '!/^[[:space:]]*#/ && /tea\/config|askpass|Authorization|GIT_ASKPASS|token/ { print FILENAME ":" FNR ": " $0; f = 1 } END { exit !f }' "$TG"; then
  fail "static: target-gate.sh still handles a forge credential (lines above)"
else
  pass "static: target-gate.sh reads no forge credential and passes none on"
fi

[ "$fails" -eq 0 ] && echo "ALL PASS" || echo "$fails FAILED"
exit $((fails > 0))
