#!/bin/bash
# List the Factory packages a devel project develops, as Factory's own _meta
# records them: one "<package> <devel-project>" line each, sorted.
#
# The list for a devel-project update sweep, and the SR target beside each name.
# Never sweep `geectl remote list-packages PRJ` intersected with Factory
# instead: that also lists PRJ's _aggregate and _link packages and every
# package PRJ carries whose Factory devel project is another one
# (Application:Geo: 170 such names against 51 it develops), and an SR filed
# to PRJ for one of those goes to the wrong project.
#
# The search misses a git-backed devel package (Factory's meta names no devel
# project for it), so the names Factory's git index pkgs/_meta/devel_packages
# gives PRJ are added.
#
#   exit 0  listed
#   exit 3  Factory names no package with that devel project
#   exit 5  the search or the git index failed or did not parse — never read
#           as "none"
#   exit 2  usage error
#
# Usage: devel-packages.sh <devel-project> [<devel-project> ...]
#   Names only (the list outdated.py reads):  devel-packages.sh PRJ | cut -d" " -f1
set -uo pipefail
case "${1:-}" in
  -h|--help) awk 'NR>1 { if (!/^#/) exit; print }' "$0"; exit 0;;
  ''|-*) awk 'NR>1 { if (!/^#/) exit; print }' "$0"; exit 2;;
esac
found=0
errf="$(mktemp)" || exit 5
if ! index="$(geectl gitea raw-file openSUSE Factory pkgs/_meta/devel_packages --format text 2>"$errf")"; then
  echo "ERROR: cannot read openSUSE:Factory's devel_packages index: $(head -n 1 "$errf")" >&2
  rm -f "$errf"
  exit 5
fi
rm -f "$errf"
if ! awk 'NF == 2 { found = 1; exit } END { exit !found }' <<<"$index"; then
  echo "ERROR: openSUSE:Factory's devel_packages index lists no package" >&2
  exit 5
fi
for prj in "$@"; do
  case "$prj" in
    *"'"*|*" "*|'') echo "ERROR: not a project name: $prj" >&2; exit 2;;
  esac
  if ! resp="$(geectl remote search-packages --devel-project "$prj" --format json 2>&1)"; then
    echo "ERROR: search for $prj failed: ${resp##*$'\n'}" >&2
    exit 5
  fi
  if ! names="$(python3 -I -c '
import sys, json
try:
    payload = json.load(sys.stdin)
except json.JSONDecodeError as e:
    sys.stderr.write(f"ERROR: unparseable search response: {e}\n"); sys.exit(2)
# The search attributes packages to their devel project across projects;
# keep only the Factory ones, as the old project-scoped search did.
for p in payload.get("packages", []):
    if p.get("project") == "openSUSE:Factory" and p.get("name"):
        print(p["name"])
' <<<"$resp")"; then
    echo "ERROR: the search answer for $prj did not parse" >&2
    exit 5
  fi
  while read -r n; do
    [ -n "$n" ] || continue
    printf '%s %s\n' "$n" "$prj"
    found=1
  done < <({ printf '%s\n' "$names"; awk -v p="$prj" 'NF == 2 && $2 == p { print $1 }' <<<"$index"; } | sort -u)
done
[ "$found" = 1 ] || { echo "NONE: Factory names no package developed in $*" >&2; exit 3; }
exit 0
