#!/usr/bin/env python3
"""Before any Factory forward: has the devel project's state already reached
Factory, or a request on its way there, and who forwards it?

Devel maintainers forward what they accept themselves (129 of the 132 SRs other
maintainers accepted in one measured week got their own Factory forward), so an
accepted devel request is not a forward still to file. This asks Factory:

  forward-check.py <devel-project> <package>        one package
  forward-check.py <project>/<package> [...]        packages
  forward-check.py --batch FILE                     one <project><TAB><package>
                                                    (or prj/pkg) per line
  forward-check.py --mine [--since YYYY-MM-DD]      every submit request of yours
                                                    accepted into a project that
                                                    is neither openSUSE:* nor
                                                    home: since DATE (default:
                                                    14 days ago)
  --user U          OBS account (default: $GEECTL_OBS_USERNAME, else the login
                    `geectl remote whois` names)
  --deadline SECONDS  start no lookup after this many seconds (default 80; none
                    with --mine): the rest print as UNKNOWN and `# INCOMPLETE`
                    follows the count

A request to Factory is the forward only when it comes from the devel
project; it is current when its source revision holds the devel package's
current files (name and md5, expanded), stale otherwise. One line per package, as
each is decided (about 6 s each: run --mine in the background, or narrow it
with --since), the count last.
Output without the count line was cut off before the end: never read it as
"nothing due".
  FORWARDED <id> by <who> <state> current|stale
  MINE-OPEN <id> <state> current|stale   your own forward is open
  IN-FACTORY                   openSUSE:Factory holds the devel package's files
  MINE-DECLINED <id> by <who>: <reason>
      your forward of the current sources was declined: fix it, then file
      again superseding it, geectl request refile ... --supersede <id>
  DECLINED <id> by <who>: <reason>
      someone else's forward of the current sources was declined: report it
  FOREIGN-DECLINED <id> by <who>: <reason>
      an older declined request from the devel project, someone else's, which
      your geectl request file would offer to supersede: ask, never supersede it
  NOT-LANDED <id> <state>      your devel request is not accepted yet
  DEVEL-DECLINED <id> by <who>: <reason>   your devel request was declined
  GONE                         the package is no longer in the devel project
  WRONG-DEVEL                  openSUSE:Factory develops it in another project,
                               or has it under another spelling
  NEW-IN-FACTORY               yours, not in openSUSE:Factory, and the devel
                               package was not created by an accepted request
                               of yours, or Factory deleted it: ask before
                               submitting it (created by yours and never in
                               Factory: DUE, noting this)
  DUE                          yours to forward (autoforward-gate.sh ELIGIBLE)
  MAINTAINERS                  not yours to forward: the devel maintainers do
  UNKNOWN                      a lookup failed; never read as done
File a forward only on DUE, or on MINE-DECLINED once the decline is fixed.
A package not looked up by --deadline is UNKNOWN, and `# INCOMPLETE: K not
looked up: ...` follows the count; killed with SIGTERM, it prints
`# INCOMPLETE` too.

Exit: 0 nothing to do; 4 something needs you (a stale forward, MINE-DECLINED,
DECLINED, FOREIGN-DECLINED, DEVEL-DECLINED, WRONG-DEVEL, NEW-IN-FACTORY or
DUE); 3 a lookup failed or was cut by --deadline (wins over 4); 2 usage

Requests to an scmsync devel project's Gitea repository are not OBS requests
and are not covered; once one merged, its package is decided as any other,
autoforward-gate.sh reading the project git's maintainers.
"""

import argparse
import datetime
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

sys.pycache_prefix = "/dev/null/opensuse-packaging"  # no __pycache__ beside it is read
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import _sanitize  # noqa: E402  # escape/Unicode-smuggling filter for third-party text

HERE = os.path.dirname(os.path.abspath(__file__))
FACTORY = "openSUSE:Factory"
TIMEOUT = 60
CLEAN = {"FORWARDED", "MINE-OPEN", "IN-FACTORY", "NOT-LANDED", "GONE", "MAINTAINERS"}
SKIPPED = object()  # what a role lookup --deadline stopped returns
NOT_LOOKED_UP = "not looked up (--deadline reached)"


# Lookups stop starting at this monotonic time (set from --deadline), so a
# long --mine run still prints its count before a harness kills the call.
DEADLINE = None


class Lookup(Exception):
    """A geectl call failed: the verdict is UNKNOWN, never a guess. args[1]
    tells a 404 apart."""


class Skipped(Exception):
    """--deadline passed before this lookup started (or while it ran)."""


def timeout(limit):
    """limit, cut to the time left before DEADLINE (at least 5 s); Skipped
    once DEADLINE has passed."""
    if DEADLINE is None:
        return limit
    left = DEADLINE - time.monotonic()
    if left <= 0:
        raise Skipped()
    return min(limit, max(5, left))


def geectl(*args, text=False):
    """A geectl read: JSON unless text=True, when the raw text is returned.
    A failure, a timeout or an unparseable answer is a Lookup; args[1]
    tells a 404 apart (geectl exits 3 for a missing resource)."""
    t = timeout(TIMEOUT)
    if "--format" not in args:
        args += ("--format", "text" if text else "json")
    try:
        r = subprocess.run(["geectl", *args], capture_output=True, text=True, timeout=t)
    except subprocess.TimeoutExpired:
        if DEADLINE is not None and time.monotonic() >= DEADLINE:
            raise Skipped()
        raise Lookup(f"geectl {args[0]} timed out after {t:.0f}s", False)
    except FileNotFoundError:
        raise Lookup("geectl: command not found", False)
    if r.returncode != 0:
        err = (r.stderr or "").strip()
        raise Lookup(f"geectl {' '.join(args)}: {err[:200]}", r.returncode == 3)
    if text:
        return r.stdout or ""
    try:
        return json.loads(r.stdout)
    except json.JSONDecodeError as e:
        raise Lookup(f"geectl {' '.join(args)}: unparseable answer: {e}", False)


def clean(text, width=None):
    s = " ".join(_sanitize.sanitize(text or "").split())
    return s if width is None or len(s) <= width else s[: width - 1] + "…"


def search(
    *,
    source_project=None,
    target_project=None,
    target_package=None,
    creator=None,
    states=(),
    since=None,
):
    """The submit requests a `geectl request search` finds, as dicts. --since
    matches a history entry at or after the date, so callers that need the
    state change at or after a date filter on state.when themselves."""
    cmd = ["request", "search", "--type", "submit"]
    if source_project:
        cmd += ["--source-project", source_project]
    if target_project:
        cmd += ["--target-project", target_project]
    if target_package:
        cmd += ["--target-package", target_package]
    if creator:
        cmd += ["--creator", creator]
    for state in states:
        cmd += ["--state", state]
    if since:
        cmd += ["--since", since]
    payload = geectl(*cmd)
    reqs = []
    for r in payload.get("requests", []):
        st = r.get("state") or {}
        acts = []
        for a in r.get("actions", []):
            if a.get("type") == "submit":
                acts.append(
                    (
                        a.get("source_project") or "",
                        a.get("source_rev") or "",
                        a.get("target_project") or "",
                        a.get("target_package") or "",
                    )
                )
        reqs.append(
            {
                "id": int(r.get("id")),
                "creator": r.get("creator") or "",
                "state": st.get("name") or "",
                "who": st.get("who") or "",
                "when": st.get("when") or "",
                "created": st.get("created") or "",
                "comment": st.get("comment") or "",
                "actions": acts,
            }
        )
    return reqs


def link_tag(prj, pkg):
    """(tag, base) of prj/pkg's _link: its element as text, "" when the
    _link cannot be read as one, and the baserev of a branch link (one with
    a <branch/> patch), else "". A Lookup propagates: a 404 means the
    package is gone, which the caller reads as absent."""
    text = geectl("remote", "cat", prj, pkg, "_link", "--format", "text", text=True)
    m = re.search(r"<link\b[^>]*>", text or "")
    tag = m.group(0) if m else ""
    branch = re.search(r"<branch\s*/>", text or "")
    return tag, link_attr(tag, "baserev") if branch else ""


def link_attr(tag, name):
    m = re.search(rf'\b{name}="([^"]*)"', tag)
    return m.group(1) if m else ""


def tree(prj, pkg, rev=None):
    """(srcmd5, files) of prj/pkg expanded (at revision rev), files being its
    (name, md5) pairs; None when absent. Sources are equal when their files
    are: a linked devel package's srcmd5 also covers the link, so it differs
    from Factory's for the same files. The srcmd5 comes from the latest
    package-log entry and is only read for the unpinned listing (a pinned
    listing's caller compares files, never the srcmd5). list-files never
    expands a link, so a listing that carries _link is resolved by hand:
    the _link names its target (and pin), the target's listing at that
    revision is the expanded one, and local files overlay it. A branch link
    (a <branch/> patch and a baserev) merges three ways as OBS does: a file
    the branch changed, added or removed against the target at baserev is
    the branch's, any other the target's. A link with its own _service is
    the exception: its service results are in neither listing."""
    cmd = ["remote", "list-files", prj, pkg]
    if rev is not None:
        cmd += ["--rev", str(rev)]
    try:
        payload = geectl(*cmd)
    except Lookup as e:
        if e.args[1]:
            return None
        raise
    files = {(f.get("name"), f.get("md5")) for f in payload.get("files", [])}
    link = link_tag(prj, pkg) if any(n == "_link" for n, _ in files) else None
    depth, cprj, cpkg = 0, prj, pkg
    while link is not None and depth < 5:
        depth += 1
        tag, base = link
        # a _link that names no project or package keeps the linking one's
        tprj = link_attr(tag, "project") or cprj
        tpkg = link_attr(tag, "package") or cpkg
        trev = link_attr(tag, "rev")
        tcmd = ["remote", "list-files", tprj, tpkg]
        if trev:
            tcmd += ["--rev", trev]
        try:
            target = geectl(*tcmd)
        except Lookup as e:
            if e.args[1]:
                return None
            raise
        tfiles = {(f.get("name"), f.get("md5")) for f in target.get("files", [])}
        link = link_tag(tprj, tpkg) if any(n == "_link" for n, _ in tfiles) else None
        merged = {n: m for n, m in tfiles if n != "_link"}
        own = {n: m for n, m in files if n != "_link"}
        if base:
            try:
                was = geectl("remote", "list-files", tprj, tpkg, "--rev", base)
            except Lookup as e:
                # an unreadable base is unknown, never an absent package
                raise Lookup(e.args[0], False)
            was = {f.get("name"): f.get("md5") for f in was.get("files", [])}
            for n in (set(was) | set(own)) - {"_link"}:
                if own.get(n) != was.get(n):
                    merged.pop(n, None)
            merged.update({n: m for n, m in own.items() if m != was.get(n)})
        else:
            merged.update(own)
        files = set(merged.items())
        cprj, cpkg = tprj, tpkg
    if link is not None:
        raise Lookup(f"link chain deeper than 5 in {prj}/{pkg}", False)
    srcmd5 = None
    if rev is None:
        log = geectl("remote", "package-log", prj, pkg, "--limit", "1")
        entries = log.get("entries", [])
        if entries:
            srcmd5 = entries[0].get("srcmd5")
    return srcmd5, frozenset(files)


def last_change(prj, pkg):
    """The day prj/pkg's latest revision was committed (YYYY-MM-DD)."""
    payload = geectl("remote", "package-log", prj, pkg, "--limit", "1")
    try:
        when = payload["entries"][0]["time"]
        return datetime.datetime.fromtimestamp(
            int(when), datetime.timezone.utc
        ).strftime("%Y-%m-%d")
    except (KeyError, IndexError, TypeError, ValueError) as e:
        raise Lookup(f"unreadable {prj}/{pkg} package log: {e}", False)


class Package:
    """One devel package and what Factory holds for it."""

    def __init__(self, prj, pkg, user, own):
        self.prj, self.pkg, self.user, self.own = prj, pkg, user, own
        self.accepted = None  # ids of your requests accepted into prj/pkg
        self.dropped = False  # openSUSE:Factory deleted it
        self.devel = None
        self.factory = None
        self.older = []  # declined forwards of older sources, for the role step
        self.revs = {}

    def carries(self, rev):
        """Does a forward of source revision rev (a srcmd5, or the revision
        number older requests carry) hold the devel package's current files?"""
        if not rev:
            return False
        if rev == self.devel[0]:
            return True
        if rev not in self.revs:
            self.revs[rev] = tree(self.prj, self.pkg, rev)
        return bool(self.revs[rev]) and self.revs[rev][1] == self.devel[1]

    def factory_devel(self):
        """Why openSUSE:Factory takes the package from elsewhere -- another
        devel project than prj (whose package is no _link to prj/pkg), or the
        package under another spelling -- else None."""
        try:
            r = subprocess.run(
                ["bash", os.path.join(HERE, "devel-of.sh"), self.pkg],
                capture_output=True,
                text=True,
                timeout=timeout(2 * TIMEOUT),
            )
        except subprocess.TimeoutExpired:
            if DEADLINE is not None and time.monotonic() >= DEADLINE:
                raise Skipped()
            raise Lookup("devel-of.sh timed out", False)
        if r.returncode in (3, 4):  # not in Factory, or no devel project named
            return None
        if r.returncode == 6:  # in Factory under another spelling: no forward
            return clean(r.stdout.strip(), 160)
        if r.returncode != 0:
            raise Lookup(f"devel-of.sh {self.pkg}: exit {r.returncode}", False)
        dprj, _, dpkg = r.stdout.strip().partition("/")
        if dprj == self.prj:
            return None
        try:
            target = geectl("remote", "link-target", dprj, dpkg).get("target")
        except Lookup as e:
            if e.args[1]:
                return f"openSUSE:Factory develops it in {dprj}"
            raise
        if (
            target
            and target.get("project") == self.prj
            and (target.get("package") or dpkg) == self.pkg
        ):
            return None
        return f"openSUSE:Factory develops it in {dprj}"

    def forwards(self, states, since=None):
        """Factory submit requests for the package from the devel project."""
        reqs = search(
            source_project=self.prj,
            target_project=FACTORY,
            target_package=self.pkg,
            states=states,
            since=since,
        )
        out = []
        for r in reqs:
            for src, rev, tgt, pkg in r["actions"]:
                if src == self.prj and tgt == FACTORY and pkg == self.pkg:
                    out.append(dict(r, rev=rev))
                    break
        return sorted(out, key=lambda r: r["id"], reverse=True)

    def decide(self):
        """(verdict, detail), or None when only the role step can decide."""
        own = self.own
        if own and own["state"] in ("new", "review"):
            return "NOT-LANDED", f"{own['id']} {own['state']}"
        if own and own["state"] == "declined":
            return (
                "DEVEL-DECLINED",
                f"{own['id']} by {clean(own['who'])}: {clean(own['comment'], 120)}",
            )
        wrong = self.factory_devel()
        if wrong:
            return "WRONG-DEVEL", wrong
        self.devel = tree(self.prj, self.pkg)
        if self.devel is None:
            return "GONE", f"no longer in {self.prj}"
        reqs = self.forwards(["new", "review", "declined"])
        for r in reqs:
            if r["state"] in ("new", "review"):
                age = "current" if self.carries(r["rev"]) else "stale"
                if r["creator"] == self.user:
                    return "MINE-OPEN", f"{r['id']} {r['state']} {age}"
                who = clean(r["creator"])
                return "FORWARDED", f"{r['id']} by {who} {r['state']} {age}"
        self.factory = tree(FACTORY, self.pkg)
        if self.factory and self.factory[1] == self.devel[1]:
            return "IN-FACTORY", ""
        if self.factory is not None:
            since = last_change(self.prj, self.pkg)
            for r in self.forwards(["accepted"], since=since):
                if r["when"] < since:
                    continue
                if self.carries(r["rev"]):
                    who = clean(r["creator"])
                    return "FORWARDED", f"{r['id']} by {who} accepted current"
        for r in reqs:
            if r["state"] != "declined":
                continue
            why = f"{r['id']} by {clean(r['who'])}: {clean(r['comment'], 120)}"
            if self.carries(r["rev"]):
                mine = r["creator"] == self.user
                return ("MINE-DECLINED" if mine else "DECLINED"), why
            self.older.append((r, why))
        return None

    def yours_new(self):
        """Whether an accepted request of yours created the devel package
        (its first revision's request) and openSUSE:Factory never had it."""
        if self.accepted is None:
            _, self.accepted = one(self.prj, self.pkg, self.user)
        if not self.accepted:
            return False
        # The package log is newest-first: the first revision is the last
        # entry.
        payload = geectl("remote", "package-log", self.prj, self.pkg)
        entries = payload.get("entries", [])
        first = str(entries[-1].get("request_id") or "").strip() if entries else ""
        if not first.isdigit() or int(first) not in self.accepted:
            return False
        # No typed leaf answers whether Factory ever held the package
        # (list-files --include-deleted is still missing): fail closed rather
        # than call a package DUE that Factory deleted.
        raise Lookup(
            "cannot tell whether openSUSE:Factory ever held this package: "
            "no typed leaf lists deleted revisions",
            False,
        )

    def role(self, verdict):
        """The verdict once autoforward-gate.sh has decided the role."""
        if verdict is SKIPPED:
            return "UNKNOWN", NOT_LOOKED_UP
        if verdict == "WRONG-DEVEL":
            return verdict, ""
        if verdict in ("BLOCKED", "NOT_YOURS"):
            return "MAINTAINERS", "reviewer role set" if verdict == "BLOCKED" else ""
        if verdict != "ELIGIBLE":
            return "UNKNOWN", f"autoforward-gate.sh: {verdict or 'no answer'}"
        if self.factory is None:
            try:
                created = self.yours_new()
            except Skipped:
                return "UNKNOWN", NOT_LOOKED_UP
            except Lookup as e:
                return "UNKNOWN", clean(str(e.args[0]), 160)
            if not created:
                if self.dropped:
                    return (
                        "NEW-IN-FACTORY",
                        "deleted from openSUSE:Factory: ask before submitting it again",
                    )
                return "NEW-IN-FACTORY", "ask before submitting a new package"
        theirs = [w for r, w in self.older if r["creator"] != self.user]
        if theirs:
            return "FOREIGN-DECLINED", theirs[0]
        mine = [r for r, _ in self.older if r["creator"] == self.user]
        notes = (
            ["NEW-IN-FACTORY, created by your request"] if self.factory is None else []
        )
        notes += [f"supersede {mine[0]['id']} with --supersede"] if mine else []
        return "DUE", "; ".join(notes)


def gate(packages, user):
    """{(prj, pkg): verdict} from autoforward-gate.sh --batch, in up to six
    parallel batches; a batch that fails leaves its rows out (UNKNOWN), one
    that --deadline stopped maps them to SKIPPED."""
    chunks = [packages[i::6] for i in range(min(6, len(packages)))]

    def run(chunk):
        try:
            limit = timeout(len(chunk) * 4 * TIMEOUT)
        except Skipped:
            return {(p.prj, p.pkg): SKIPPED for p in chunk}
        with tempfile.NamedTemporaryFile("w", suffix=".tsv", delete=False) as fh:
            fh.write("".join(f"{p.prj}\t{p.pkg}\n" for p in chunk))
        try:
            r = subprocess.run(
                [
                    "bash",
                    os.path.join(HERE, "autoforward-gate.sh"),
                    "--batch",
                    fh.name,
                    "--user",
                    user,
                ],
                capture_output=True,
                text=True,
                timeout=limit,
            )
        except subprocess.TimeoutExpired:
            if DEADLINE is not None and time.monotonic() >= DEADLINE:
                return {(p.prj, p.pkg): SKIPPED for p in chunk}
            return {}
        finally:
            os.unlink(fh.name)
        rows = {}
        for line in r.stdout.splitlines():
            name, _, rest = line.partition("\t")
            prj, _, pkg = name.partition("/")
            rows[(prj, pkg)] = rest.split("\t", 1)[0]
        return rows

    verdicts = {}
    with ThreadPoolExecutor(max_workers=6) as ex:
        for rows in ex.map(run, chunks):
            verdicts.update(rows)
    return verdicts


def mine_since(user, since):
    """{(project, package): None} for your requests accepted into a devel
    project since DATE."""
    found = {}
    for r in search(creator=user, states=["accepted"], since=since):
        if r["when"] < since:
            continue
        for _, _, prj, pkg in r["actions"]:
            if prj and not prj.startswith(("openSUSE:", "home:")):
                found[(prj, pkg)] = None
    return found


def one(prj, pkg, user):
    """(your latest blocking own request to prj/pkg, or None; the ids of yours to it
    that were accepted). New and review are truly open and block whatever
    their age: an open request filed before the latest accept still blocks
    the forward. A declined request is terminal: one declined before the
    latest accept is superseded by it and no longer blocks: a stale
    pre-accept decline would otherwise block the forward forever, after the
    forward already landed through a later accept. The gate compares the
    decline time, never the filing time: a request filed before the accept
    but declined after it is the newest word from the devel."""
    reqs = search(
        creator=user,
        target_project=prj,
        target_package=pkg,
        states=["new", "review", "declined", "accepted", "revoked", "superseded"],
    )
    landed = max((r["when"] for r in reqs if r["state"] == "accepted"), default="")
    pending = [
        r
        for r in reqs
        if r["state"] in ("new", "review")
        or (r["state"] == "declined" and r["when"] > landed)
    ]
    accepted = {r["id"] for r in reqs if r["state"] == "accepted"}
    return (max(pending, key=lambda r: r["id"]) if pending else None), accepted


def pairs(words, where):
    """[(project, package)]: one "<project> <package>" pair, or any number of
    "prj/pkg" words; ValueError naming `where` on anything else, since
    "prj p1 p2 p3" read as pairs checks p2/p3."""
    if len(words) == 2 and not any("/" in w for w in words):
        return [tuple(words)]
    out = []
    for w in words:
        prj, _, pkg = w.partition("/")
        if not prj or not pkg or "/" in pkg:
            raise ValueError(
                f"{where}: not <project>/<package>: {w!r} (one bare "
                "<project> <package> pair, or prj/pkg words, or --batch FILE)"
            )
        out.append((prj, pkg))
    return out


def batch(path):
    """The (project, package) lines of a --batch file: tab or space separated,
    or prj/pkg; blank lines and # comments skipped."""
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except OSError as e:
        raise ValueError(f"--batch {path}: {e.strerror}")
    out = []
    for n, line in enumerate(lines, 1):
        words = line.split()
        if words and not words[0].startswith("#"):
            if len(words) > 2 or (len(words) == 2 and "/" in "".join(words)):
                raise ValueError(f"--batch {path}:{n}: more than one package")
            out += pairs(words, f"--batch {path}:{n}")
    if not out:
        raise ValueError(f"--batch {path}: no packages")
    return out


def main():
    ap = argparse.ArgumentParser(
        allow_abbrev=False,
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument("packages", nargs="*")
    ap.add_argument("--mine", action="store_true")
    ap.add_argument("--batch", metavar="FILE")
    ap.add_argument("--since")
    ap.add_argument("--user")
    ap.add_argument("--deadline", type=float, metavar="SECONDS")
    a = ap.parse_intermixed_args()
    if [a.mine, bool(a.packages), bool(a.batch)].count(True) != 1:
        ap.error("give <devel-project> <package>, --batch FILE, or --mine")
    if a.since and (not a.mine or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", a.since)):
        ap.error("--since YYYY-MM-DD goes with --mine")
    if a.deadline is not None and a.deadline < 0:
        ap.error("--deadline takes 0 or more seconds")
    # --mine is a background run of ~6 s a package: a default cut would read
    # 222 of 349 as UNKNOWN. A harness kill still prints # INCOMPLETE.
    deadline = a.deadline if a.deadline is not None else (None if a.mine else 80)
    try:
        wanted = batch(a.batch) if a.batch else pairs(a.packages, "arguments")
    except ValueError as e:
        ap.error(str(e))
    start = time.monotonic()
    user = a.user
    if not user:
        user = os.environ.get("GEECTL_OBS_USERNAME", "").strip()
        if not user:
            try:
                who = geectl("remote", "whois")
            except Lookup as e:
                who = e.args[0]
            user = who.get("login") if isinstance(who, dict) else None
            if not isinstance(user, str) or not user.strip():
                print(
                    "cannot determine account (set GEECTL_OBS_USERNAME or pass"
                    f" --user; geectl remote whois named none: {who})",
                    file=sys.stderr,
                )
                return 2
            user = user.strip()
    global DEADLINE
    DEADLINE = None if deadline is None else start + deadline
    counts, stale, skipped = {}, False, []

    def interrupted(signum, frame):
        sys.stdout.write("# INCOMPLETE: interrupted before every package was decided\n")
        sys.stdout.flush()
        os._exit(3)

    signal.signal(signal.SIGTERM, interrupted)
    try:
        if a.mine:
            since = a.since or (
                datetime.datetime.now(datetime.timezone.utc)
                - datetime.timedelta(days=14)
            ).strftime("%Y-%m-%d")
            todo = mine_since(user, since)
        else:
            todo = dict.fromkeys(wanted, "lookup")
    except (Lookup, Skipped) as e:
        why = e.args[0] if e.args else "--deadline reached"
        print(f"UNKNOWN: cannot list the requests ({why})", file=sys.stderr)
        return 3

    def emit(p, verdict, detail):
        nonlocal stale
        counts[verdict] = counts.get(verdict, 0) + 1
        stale |= verdict in ("FORWARDED", "MINE-OPEN") and detail.endswith(" stale")
        if detail == NOT_LOOKED_UP:
            skipped.append(f"{p.prj}/{p.pkg}")
        print(f"{p.prj}/{p.pkg}  {verdict} {detail}".rstrip(), flush=True)

    def decide(p):
        try:
            if p.own == "lookup":
                p.own, p.accepted = one(p.prj, p.pkg, user)
            return p, p.decide()
        except Skipped:
            return p, ("UNKNOWN", NOT_LOOKED_UP)
        except Lookup as e:
            return p, ("UNKNOWN", clean(str(e.args[0]), 160))

    packages = [
        Package(prj, pkg, user, own) for (prj, pkg), own in sorted(todo.items())
    ]
    undecided = []
    with ThreadPoolExecutor(max_workers=10) as ex:
        for fut in as_completed([ex.submit(decide, p) for p in packages]):
            p, result = fut.result()
            if result is None:
                undecided.append(p)
            else:
                emit(p, *result)
    if undecided:
        roles = gate(undecided, user)
        for p in undecided:
            emit(p, *p.role(roles.get((p.prj, p.pkg), "")))
    print(
        f"# {len(packages)} package(s): "
        + (", ".join(f"{n} {v}" for v, n in sorted(counts.items())) or "none")
    )
    if skipped:
        print(
            f"# INCOMPLETE: {len(skipped)} not looked up (--deadline reached; raise "
            "it, or ask for these): " + ", ".join(sorted(skipped))
        )
    if "UNKNOWN" in counts:
        return 3
    return 4 if stale or set(counts) - CLEAN else 0


if __name__ == "__main__":
    # devel-of.sh reads Factory's package list once a run, not once a package
    with tempfile.TemporaryDirectory(prefix="forward-check.") as lists:
        os.environ["DEVEL_OF_CACHE"] = lists
        sys.exit(main())
