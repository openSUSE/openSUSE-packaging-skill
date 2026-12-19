#!/usr/bin/env python3
"""Versions the new .changes entries describe again, or a checkout older than its target.

  changes-range.py [DIR] [--target PRJ[/PKG] | --base DIR] [--git-base REF]
  DIR         package checkout (default .)
  --target    geectl working copy: the SR target (default: a branched checkout's
              link origin, else the committed copy, a direct commit's target)
  --base DIR  offline: a directory holding the target's spec and .changes; a
              missing DIR is a new package
  --git-base  git checkout: the ref holding the target's tree (default: the
              upstream tracking branch)

The old version is the target's spec Version, the new one the checkout's. The
upstream releases the bump crosses are `geectl changelog validate` (upstream-releases),
not this script: this one checks only the headings the new entries carry
against the target's .changes.

  REPEATED: V  a version the new entries describe (a line that starts with it,
               or with "Update to V") and the target's .changes already does
  OLDER: V     the checkout's version is older than the target's (a stale
               branch, or a downgrade)

The new entries are the checkout's entries above the first one whose header
line (date and author) the target's .changes has; when the version moved and
none is new, the top entry was amended in place and is the new one. A lookup
that fails is UNKNOWN, never clean.

Exit: 0 clean, or nothing to compare (no version change, a new package) ·
1 findings · 2 usage, or no verdict (a lookup failed)
"""

import argparse
import builtins
import json
import os
import re
import subprocess
import sys

sys.pycache_prefix = "/dev/null/opensuse-packaging"  # no __pycache__ beside it is read
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import _forges  # noqa: E402
import _sanitize  # noqa: E402  # escape/Unicode-smuggling filter for third-party text


# tag names and versions come from the forge: sanitize every printed line
def print(*args, **kw):  # noqa: A001
    builtins.print(
        *(_sanitize.sanitize(a) if isinstance(a, str) else a for a in args), **kw
    )


SEPARATOR = re.compile(r"(?m)^-{20,}[ \t]*$")
# The words that may lead a version heading, in any order: "Update to version",
# "Changes from version", "New upstream release", "includes".
_WORDS = (
    r"(?:(?:update[ds]?|upgraded?|bump(?:ed)?|to|the|new|upstream|versions?|"
    r"releases?|changes?|in|for|from|of|with|includes?|including|also|and)"
    r"[ \t]+){0,6}"
)
_BODY = r"(?:#+[ \t]*)?\[?" + _WORDS + r"v?(\d+(?:\.\d+)+)"
# a line describing a version: "- Update to version 1.2:", "  * 1.2: ...",
# "- Version 1.2 (skipped):", "## [1.2] - date"; a bullet or a line at column 0,
# since an indented line without a bullet wraps the one above
HEADING = re.compile(
    r"^(?:[ \t]*[-*+][ \t]*|(?=\S))"
    + _BODY
    + r"\]?(?=[ \t]*(?::|\(|,|$|[ \t]-[ \t]|[ \t]\u2014[ \t]))",
    re.I | re.M,
)
# what follows the numbers of a pre-release: 1.3.0~rc1, 15.0.0-canary.1, 2.0rc1
PRE = re.compile(
    r"[-~]|[._]?(?:a|b|c|rc|alpha|beta|pre|preview|dev)\d*(?:$|[.+])", re.I
)


class NoVerdict(Exception):
    pass


def vkey(v):
    """(release numbers, 0 for a pre-release of it or 1, the rest's numbers),
    trailing zeros dropped: 1.0 == 1.0.0 < 1.0.1-rc.1 < 1.0.1 < 1.1."""
    m = re.match(r"\D*(\d+(?:\.\d+)*)(.*)", v or "")
    if not m:
        return ((), 1, ())
    rel = [int(x) for x in m.group(1).split(".")]
    while rel and rel[-1] == 0:
        rel.pop()
    rest = m.group(2)
    return (
        tuple(rel),
        0 if PRE.match(rest) else 1,
        tuple(int(x) for x in re.findall(r"\d+", rest)),
    )


def entries(text):
    return [e.strip("\n") for e in SEPARATOR.split(text or "") if e.strip()]


def headings(text):
    return {vkey(m): m for m in HEADING.findall(text)}


def run(cmd, cwd=None):
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.SubprocessError) as e:
        return 1, "", str(e)
    return p.returncode, p.stdout, p.stderr


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except FileNotFoundError:
        return None


def geectl_target(d, target):
    """(prj, pkg) the geectl working copy in d is compared with, or None:
    the committed copy."""
    rc, pkg, _ = run(["git", "config", "--get", "geectl.package"], cwd=d)
    pkg = pkg.strip() if rc == 0 else ""
    rc, prj, _ = run(["git", "config", "--get", "geectl.project"], cwd=d)
    prj = prj.strip() if rc == 0 else ""
    if target:
        tprj, _, tpkg = target.partition("/")
        return tprj, tpkg or pkg or os.path.basename(d)
    if not prj or not pkg:
        return None
    rc, out, err = run(
        ["geectl", "remote", "link-target", prj, pkg, "--format", "json"]
    )
    if rc:
        raise NoVerdict(
            f"geectl remote link-target {prj} {pkg} failed: {err.strip()[:200]}"
        )
    try:
        payload = json.loads(out)
    except ValueError as e:
        raise NoVerdict(
            f"geectl remote link-target {prj} {pkg} did not parse: {e}"
        ) from e
    tgt = (payload or {}).get("target")
    if not tgt or not tgt.get("project"):
        return None
    return tgt["project"], tgt.get("package") or pkg


def target_files(d, names, a):
    """({name: text or None}, where) of the target; None for a new package."""
    if a.base is not None:
        if not os.path.isdir(a.base):
            return None, a.base
        return {n: read(os.path.join(a.base, n)) for n in names}, a.base
    if os.path.isdir(os.path.join(d, ".osc")) and not os.path.exists(
        os.path.join(d, ".osc/_scm")
    ):
        # an osc checkout: the committed copy, unless --target names another
        if a.target is not None:
            pkg = read(os.path.join(d, ".osc/_package"))
            pkg = pkg.strip() if pkg else os.path.basename(d)
            tprj, _, tpkg = a.target.partition("/")
            prj, pkg = tprj, tpkg or pkg
            out = {}
            for n in names:
                rc, text, err = run(
                    ["geectl", "remote", "cat", "--format", "text", prj, pkg, n]
                )
                if rc == 3:
                    text = None
                elif rc:
                    raise NoVerdict(
                        f"geectl remote cat {prj} {pkg} {n} failed: {err.strip()[:200]}"
                    )
                out[n] = text
            return out, f"{prj}/{pkg}"
        out = {}
        for n in names:
            out[n] = read(os.path.join(d, ".osc/sources", n))
            if out[n] is None:
                out[n] = read(os.path.join(d, ".osc", n))
        return out, "the committed copy"
    if run(["git", "config", "--get", "geectl.package"], cwd=d)[0] == 0:
        t = geectl_target(d, a.target)
        if t is None:
            out = {}
            for n in names:
                rc, text, _ = run(["git", "show", f"HEAD:./{n}"], cwd=d)
                out[n] = text if rc == 0 else None
            return out, "the committed copy"
        prj, pkg = t
        out = {}
        for n in names:
            rc, text, err = run(
                ["geectl", "remote", "cat", "--format", "text", prj, pkg, n]
            )
            if rc == 3:
                text = None
            elif rc:
                raise NoVerdict(
                    f"geectl remote cat {prj} {pkg} {n} failed: {err.strip()[:200]}"
                )
            out[n] = text
        return out, f"{prj}/{pkg}"
    if run(["git", "rev-parse", "--show-toplevel"], cwd=d)[0] == 0:
        ref = a.git_base
        if ref is None:
            rc, ref, _ = run(
                [
                    "git",
                    "rev-parse",
                    "--abbrev-ref",
                    "--symbolic-full-name",
                    "@{upstream}",
                ],
                cwd=d,
            )
            ref = ref.strip()
            if rc or not ref:
                raise NoVerdict("no upstream tracking branch: pass --git-base REF")
        out = {}
        for n in names:
            rc, text, _ = run(["git", "show", f"{ref}:./{n}"], cwd=d)
            out[n] = text if rc == 0 else None
        return out, ref
    raise NoVerdict(f"{d} is no geectl working copy or git checkout: pass --base DIR")


def main():
    ap = argparse.ArgumentParser(
        prog="changes-range.py",
        description=__doc__.split("\n\n", 1)[0],
        epilog=__doc__.split("\n\n", 1)[1],
        formatter_class=argparse.RawDescriptionHelpFormatter,
        allow_abbrev=False,
    )
    ap.add_argument("dir", nargs="?", default=".", metavar="DIR")
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--target", metavar="PRJ[/PKG]")
    g.add_argument("--base", metavar="DIR")
    ap.add_argument("--git-base", metavar="REF")
    a = ap.parse_args()
    d = os.path.abspath(a.dir)
    try:
        sys.exit(check(d, a))
    except NoVerdict as e:
        print(f"UNKNOWN: {e}")
        sys.exit(2)


def check(d, a):
    rc, pkg, _ = run(["git", "config", "--get", "geectl.package"], cwd=d)
    pkg = pkg.strip() if rc == 0 and pkg.strip() else os.path.basename(d)
    specs = sorted(f for f in os.listdir(d) if f.endswith(".spec"))
    spec = (
        f"{pkg}.spec"
        if f"{pkg}.spec" in specs
        else (specs[0] if len(specs) == 1 else None)
    )
    if spec is None:
        raise NoVerdict(f"no {pkg}.spec in {d}, and not exactly one *.spec")
    changes = spec[: -len(".spec")] + ".changes"
    new_spec, new_changes = read(os.path.join(d, spec)), read(os.path.join(d, changes))
    if new_changes is None:
        raise NoVerdict(f"no {changes} in {d}")
    old_files, where = target_files(d, (spec, changes), a)
    if old_files is None or old_files[spec] is None:
        print(f"OK: {where} has no {spec}: a new package, no range to check")
        return 0
    old = _forges.spec_facts(old_files[spec])[1]
    new = _forges.spec_facts(new_spec)[1]
    for v, side in ((old, where), (new, d)):
        if not v or "%" in v:
            raise NoVerdict(f"cannot read the Version of {spec} in {side}: {v!r}")
    if vkey(old) == vkey(new):
        print(f"OK: no version change ({new} in {where} and here)")
        return 0
    # the entries above the first one whose header (date and author) the target
    # has: a fix to an older entry's text does not make it new
    old_entries, mine = entries(old_files[changes]), entries(new_changes)
    seen, top = {e.split("\n", 1)[0] for e in old_entries}, []
    for e in mine:
        if e.split("\n", 1)[0] in seen:
            break
        top.append(e)
    amended = None
    if not top and mine:
        # the version moved but no header is new: the top entry was amended in
        # place (gate.sh --amend-top), and the target's copy of it repeats nothing
        top, amended = mine[:1], mine[0].split("\n", 1)[0]
    fresh = "\n".join(top)
    known = headings(
        "\n".join(e for e in old_entries if e.split("\n", 1)[0] != amended)
    )
    repeated = [v for k, v in sorted(headings(fresh).items()) if k in known]
    found = [
        f"REPEATED: {v}: the new entries describe it, and {where}'s {changes} already does"
        for v in repeated
    ]
    print(f"changes-range: {old} -> {new} against {where}")
    if vkey(new) < vkey(old):
        print(
            f"OLDER: {new} here is older than {old} in {where}: a downgrade, or a "
            "checkout the target has moved past"
        )
        print("VERDICT: 1 finding(s) — no range: the new version is not newer")
        return 1
    for line in found:
        print(line)
    if found:
        print(
            f"VERDICT: {len(found)} finding(s) — drop what the target already documents"
        )
        return 1
    print("VERDICT: CLEAN — no version the target already documents is described again")
    return 0


if __name__ == "__main__":
    # an uncaught exception would exit 1, which reads as findings
    try:
        main()
    except Exception:
        import traceback

        traceback.print_exc()
        print("UNKNOWN: internal error, no verdict")
        sys.exit(2)
