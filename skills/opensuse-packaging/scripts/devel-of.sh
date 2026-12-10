#!/bin/bash
# Print the devel project registered for a package in a target project.
# This is the lightweight pre-SR existence check (don't `geectl remote
# list-packages | grep`).
#
# Distinguishes "package absent" from "package present but no devel project set"
# (a missing package and a package with no devel project both read as no
# devel project, so a package-meta probe decides which). For openSUSE:Factory
# a package whose meta names no devel project is read with `geectl remote
# devel-project`, which falls back to Factory's git index,
# pkgs/_meta/devel_packages in openSUSE/Factory on src.opensuse.org: the meta's
# devel field is null when the devel package is git-backed, and Factory takes
# no change_devel request for such a package.
#   exit 0  present, prints "<devel-project>/<pkg>"
#   exit 3  NOT in <target> (404 on the meta), under any spelling — new package
#   exit 6  NOT in <target> by this name, but it has the package under another
#           spelling (case, -/_/., a python3-/python3XX- flavour prefix as
#           python3dist() names it: python-authlib vs python-Authlib) — STOP
#   exit 4  IN <target> but no devel project set, in the meta nor (Factory)
#           the git index (with --find: and at least one DEVEL-CANDIDATE line
#           follows)
#   exit 7  only with --find: no devel project set and no candidate found —
#           report it, never invent a devel project
#   exit 5  lookup failed (auth, network, the package list for the spelling
#           check, or Factory's git index) — never read as "new package" or
#           "no devel project"
#   exit 2  usage error
#
# --find, when no devel project is set, prints where the package is really
# developed, best evidence first (reads only):
#   DEVEL-CANDIDATE <project> accepted-into-target=<n> last=<request id|->
# <n> counts the accepted submit requests from <project> into the target; a
# project that only holds a package of the name has n=0. The target, home:
# projects, branches and the openSUSE:/SUSE: products are no candidates.
#
# Usage: devel-of.sh [--find] <package> [target-project]   (target default: openSUSE:Factory)
# A batch caller sets DEVEL_OF_CACHE to a directory: the target's package list
# is then read once per run.
set -uo pipefail
case "${1:-}" in
  -h|--help) awk 'NR>1 { if (!/^#/) exit; print }' "$0"; exit 0;;
  '') awk 'NR>1 { if (!/^#/) exit; print }' "$0"; exit 2;;
esac
find=0; args=()
for a in "$@"; do if [ "$a" = --find ]; then find=1; else args+=("$a"); fi; done
[ "${#args[@]}" -ge 1 ] || { awk 'NR>1 { if (!/^#/) exit; print }' "$0"; exit 2; }
pkg="${args[0]}" ; target="${args[1]:-openSUSE:Factory}"
if ! meta="$(geectl remote package-meta "$target" "$pkg" --format json 2>&1)"; then
  if grep -q 'not_found' <<<"$meta"; then
    # A miss by this spelling only: Factory shipped python-Authlib while an SR
    # filed python-authlib anew.
    cached="${DEVEL_OF_CACHE:+$DEVEL_OF_CACHE/ls.$target}"
    # parallel callers wait for the one listing (the lock goes with this process)
    [ -z "$cached" ] || { exec 9> "$cached.lock" && flock 9; } || cached=""
    if [ -n "$cached" ] && [ -f "$cached" ]; then
      list="$(cat "$cached")"
    elif ! list="$(geectl remote list-packages "$target" --format json 2>&1 | python3 -I -c '
import sys, json
try:
    payload = json.load(sys.stdin)
except json.JSONDecodeError as e:
    sys.stderr.write(f"ERROR: unparseable package list: {e}\n"); sys.exit(2)
print("\n".join(payload.get("packages", [])))
')"; then
      echo "ERROR: cannot list $target to check other spellings of $pkg: $(head -n 1 <<<"$list")" >&2
      exit 5
    elif [ -n "$cached" ]; then
      printf '%s\n' "$list" > "$cached"
    fi
    near="$(python3 -I -c '
import re, sys
def key(n):
    n = re.sub(r"^python3(?:\.?\d+)?(?=[-_.])", "python", n.lower())
    return re.sub(r"[-_.]+", "-", n)
want = key(sys.argv[1])
print(" ".join(n for n in sys.stdin.read().split() if ":" not in n and key(n) == want))
' "$pkg" <<<"$list")" || { echo "ERROR: cannot compare $pkg with $target's package names" >&2; exit 5; }
    if [ -n "$near" ]; then
      echo "NOT IN $target as $pkg, but it has $near — the same package under another spelling: work on that one, never package it anew"
      exit 6
    fi
    echo "NOT IN $target (new package?) — submit via its devel project first (see references/submit-watch.md)"
    exit 3
  fi
  echo "ERROR: cannot read $target/$pkg meta: $meta" >&2
  exit 5
fi
# The meta names the devel project directly (devel-project reads the same
# field); a package with no devel project set has a null devel field.
if ! devel="$(python3 -I -c '
import sys, json
try:
    meta = json.load(sys.stdin)
except json.JSONDecodeError as e:
    sys.stderr.write(f"ERROR: unparseable package meta: {e}\n"); sys.exit(2)
devel = meta.get("devel")
if devel:
    print(devel.get("project", "") + "/" + devel.get("package", ""))
' <<<"$meta")"; then
  echo "ERROR: cannot read $target/$pkg meta: $devel" >&2
  exit 5
fi
if [ -n "$devel" ]; then
  echo "$devel"
  exit 0
fi
# A git-backed devel package leaves the Factory meta's devel field null:
# geectl's devel-project read falls back to Factory's git index for it.
if [ "$target" = openSUSE:Factory ]; then
  errf="$(mktemp)" || exit 5
  if ! rec="$(geectl remote devel-project "$pkg" --target-project "$target" --format json 2>"$errf")"; then
    echo "ERROR: cannot read $target's devel project for $pkg: $(head -n 1 "$errf")" >&2
    rm -f "$errf"
    exit 5
  fi
  rm -f "$errf"
  if ! indexed="$(python3 -I -c '
import sys, json
try:
    rec = json.load(sys.stdin)
except json.JSONDecodeError as e:
    sys.stderr.write(f"ERROR: unparseable devel-project answer: {e}\n"); sys.exit(2)
# Before 0.3.5 the answer has no "source" and is null for a git-backed devel
# package: that would read as "no devel project set".
if not isinstance(rec, dict) or "source" not in rec:
    sys.stderr.write("ERROR: geectl answered without a source: geectl 0.3.6 or later is needed to read the Factory devel_packages index\n"); sys.exit(2)
if rec.get("devel_project"):
    print(rec["devel_project"] + "/" + (rec.get("devel_package") or sys.argv[1]))
' "$pkg" <<<"$rec" 2>&1)"; then
    echo "ERROR: cannot read $target's devel project for $pkg: $indexed" >&2
    exit 5
  fi
  if [ -n "$indexed" ]; then
    echo "$indexed"
    exit 0
  fi
fi
echo "IN $target, no devel project set"
[ "$find" = 1 ] || exit 4
accepted="$(geectl request search --target-project "$target" --target-package "$pkg" --type submit --state accepted --format json 2>&1)" \
  || { echo "ERROR: cannot search the accepted requests into $target/$pkg: $(head -n 1 <<<"$accepted")" >&2; exit 5; }
holders="$(geectl remote search-packages --exact "$pkg" --format json 2>&1)" \
  || { echo "ERROR: cannot search the projects holding $pkg: $(head -n 1 <<<"$holders")" >&2; exit 5; }
cands="$(python3 -I -c '
import json, re, sys
pkg, target = sys.argv[1:3]
try:
    accepted, holders = (json.loads(t) for t in sys.argv[3:5])
except json.JSONDecodeError as e:
    sys.stderr.write(f"ERROR: unparseable search answer: {e}\n"); sys.exit(2)
skip = re.compile(r"(?:home|openSUSE|SUSE)(?::|$)|.*:branches:")
seen = {}
for r in accepted.get("requests", []):
    for a in r.get("actions") or []:
        src = a.get("source_project") or ""
        if (a.get("type"), a.get("target_project")) != ("submit", target):
            continue
        if (a.get("target_package") or a.get("source_package")) != pkg:
            continue
        if src and src != target and not skip.match(src):
            n, last = seen.get(src, (0, 0))
            seen[src] = (n + 1, max(last, int(r.get("id") or 0)))
for p in holders.get("packages", []):
    prj = p.get("project") or ""
    if p.get("name") == pkg and prj and prj != target and not skip.match(prj):
        seen.setdefault(prj, (0, 0))
for prj, (n, last) in sorted(seen.items(), key=lambda kv: (-kv[1][0], -kv[1][1], kv[0])):
    print(f"DEVEL-CANDIDATE {prj} accepted-into-target={n} last={last or chr(45)}")
' "$pkg" "$target" "$accepted" "$holders")" || { echo "ERROR: cannot read the search answers for $pkg" >&2; exit 5; }
if [ -z "$cands" ]; then
  echo "NO DEVEL-CANDIDATE: no project but $target and home: ones has held $pkg — report it, do not invent a devel project"
  exit 7
fi
printf '%s\n' "$cands"
exit 4
