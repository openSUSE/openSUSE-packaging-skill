#!/usr/bin/env python3
"""token-use.py — the skill container's token use, in tokens only (no cost).

Runs on the HOST, like heartbeat.py: it reads the opencode server inside the
skill container through `podman exec <container> opencode api`.

  token-use.py [--container NAME] [--server URL] [--directory DIR]
               [--session ID] [--since YYYY-MM-DD] [--messages]
               [--workdir DIR] [--text]

It lists every session of DIR (default: the current directory, the work
directory's path in the container too unless the instance mounts it
elsewhere), or with --session the tree under one session, and sums their tokens. A session's
tokens cover its own messages only, never its sub-agents', so a tree is the
sum of its sessions. Every row keeps fresh input, cache read, cache write,
output and reasoning apart.

Attribution: a sub-agent session titled `<phase> <package>` (phase one of
update-build, changes-review, submit-watch, triage, incoming-review) counts for
that phase and package, unless the second word is a bare version or a word
like "my", "all" or "the"; any other sub-agent counts under its agent as the
phase, package "unattributed"; a top-level session is phase and package
"orchestration", and its tree is one row under its own title.

Breakdowns: total, by package, phase, top-level session, batch (the packages
of the items in <workdir>/status/*.json, as batch-status.py writes them; a
package in two batches counts in both), day (UTC) and model. The day is the
session's creation day; --messages reads every message instead and splits by
the message's day and model. --since keeps what falls on or after that day:
without --messages that is the session's creation day, so a session that
started earlier and ran on is dropped whole; use --messages for per-day
accuracy.

The report goes to <workdir>/token-use.json and token-use.md (default
workdir: DIR/reports), beside status/ and not in it, where batch-status.py
would read it as a batch. --text also prints the tables.

A failed lookup is never a zero: an HTTP error, no answer, an answer that is
not JSON or not the expected shape, or a directory with no session is an exit
code, and nothing is written.

Exit: 0 report written · 1 the server refused, no such session, or no session
in the directory · 2 usage, the container or its server unreachable, or an
answer not JSON or not the expected shape, or a listing that never settles ·
3 a batch status file unreadable or corrupt, or the report cannot be written
"""

import argparse
import datetime
import json
import os
import re
import sys
import tempfile
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import _sanitize  # noqa: E402
from _opencode import (  # noqa: E402
    DEFAULT_CONTAINER,
    SERVER,
    SID,
    Fail,
    api,
    children,
    pages,
    settled,
)

PHASES = ("update-build", "changes-review", "submit-watch", "triage", "incoming-review")
TITLE = re.compile(r"(" + "|".join(PHASES) + r") ([A-Za-z0-9][A-Za-z0-9._+-]*)(?:\s|$)")
VERSION = re.compile(r"v?\d+(\.\d+)*")
STOPWORDS = {
    "a",
    "all",
    "an",
    "any",
    "each",
    "every",
    "my",
    "new",
    "our",
    "the",
    "this",
}
FIELDS = (
    "tokens_input",
    "tokens_cache_read",
    "tokens_cache_write",
    "tokens_out",
    "tokens_reasoning",
)
BATCH = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+:@#-]{0,127}")


def zero():
    return dict.fromkeys(FIELDS, 0)


def add(acc, t):
    for k in FIELDS:
        acc[k] += t[k]


def weight(t):
    return sum(t[k] for k in FIELDS)


def tokens(t, where):
    """The five counts of an opencode `tokens` object; Fail on a bad one."""
    cache = t.get("cache") if isinstance(t, dict) else None
    if not isinstance(t, dict) or not isinstance(cache, dict):
        raise Fail(2, f"{where}: no tokens object with a cache: {str(t)[:200]}")
    out = {
        "tokens_input": t.get("input"),
        "tokens_cache_read": cache.get("read"),
        "tokens_cache_write": cache.get("write"),
        "tokens_out": t.get("output"),
        "tokens_reasoning": t.get("reasoning"),
    }
    for k, v in out.items():
        if isinstance(v, bool) or not isinstance(v, int) or v < 0:
            raise Fail(2, f"{where}: {k} is not a count: {v!r}")
    return out


def day_of(ms, where):
    if isinstance(ms, bool) or not isinstance(ms, (int, float)):
        raise Fail(2, f"{where}: no creation time")
    return datetime.datetime.fromtimestamp(ms / 1000, datetime.UTC).strftime("%Y-%m-%d")


def model_of(m):
    if not isinstance(m, dict) or not m.get("id"):
        return "unknown"
    s = f"{m.get('providerID') or '?'}/{m['id']}"
    return s + (f" {m['variant']}" if m.get("variant") else "")


def attribute(s):
    """(phase, package) of one session."""
    if not s.get("parentID"):
        return "orchestration", "orchestration"
    m = TITLE.match(str(s.get("title") or ""))
    if m and not VERSION.fullmatch(m.group(2)) and m.group(2).lower() not in STOPWORDS:
        return m.group(1), m.group(2)
    return str(s.get("agent") or "unknown"), "unattributed"


def fetch(a):
    """Every session of the directory, or of --session's tree, by id."""
    if a.session:
        root = api(a.container, "GET", f"/api/session/{a.session}", server=a.server)
        root = root.get("data") if isinstance(root, dict) else None
        if not isinstance(root, dict) or root.get("id") != a.session:
            raise Fail(2, f"GET /api/session/{a.session}: not a session")
        found, todo = [root], [a.session]
        while todo:
            kids = children(a.container, todo.pop(), a.server, settle=True)
            found += kids
            todo += [k["id"] for k in kids]
    else:
        q = urllib.parse.quote(a.directory, safe="/")
        found = settled(
            a.container,
            f"/api/session?location%5Bdirectory%5D={q}&limit=200",
            a.server,
        )
        if not found:
            raise Fail(1, f"no session in directory {a.directory}")
    out = {}
    for s in found:
        if not isinstance(s, dict) or not SID.fullmatch(str(s.get("id"))):
            raise Fail(2, f"unexpected session entry: {str(s)[:200]}")
        out[s["id"]] = s
    return out


def top_of(sid, sessions):
    seen = set()
    while True:
        p = sessions[sid].get("parentID")
        if not p or p not in sessions or sid in seen:
            return sid
        seen.add(sid)
        sid = p


def units(a, sessions):
    """(session id, day, model, tokens) for each counted piece."""
    out = []
    for sid, s in sessions.items():
        if not a.messages:
            t = tokens(s.get("tokens"), f"session {sid}")
            day = day_of((s.get("time") or {}).get("created"), f"session {sid}")
            out.append((sid, day, model_of(s.get("model")), t))
            continue
        for m in pages(a.container, f"/api/session/{sid}/message?limit=200", a.server):
            if not isinstance(m, dict):
                raise Fail(2, f"session {sid}: unexpected message entry")
            if m.get("tokens") is None:
                continue
            where = f"message {m.get('id')} of {sid}"
            day = day_of((m.get("time") or {}).get("created"), where)
            model = model_of(m.get("model") or s.get("model"))
            out.append((sid, day, model, tokens(m.get("tokens"), where)))
    if a.since:
        out = [u for u in out if u[1] >= a.since]
    return out


def batches(workdir):
    """{package: [batch, ...]} from the batch status files of the work directory."""
    d = os.path.join(workdir, "status")
    try:
        names = sorted(os.listdir(d))
    except FileNotFoundError:
        return {}
    except OSError as e:
        raise Fail(3, f"{d}: unreadable: {e}") from None
    out = {}
    for fn in names:
        b = fn[: -len(".json")]
        if not fn.endswith(".json") or not BATCH.fullmatch(b):
            continue
        path = os.path.join(d, fn)
        try:
            with open(path, encoding="utf-8") as fh:
                doc = json.load(fh)
            items = doc["items"]
            pkgs = {str(i.get("package") or i["id"]) for i in items}
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
            raise Fail(
                3, f"{path}: unreadable or not a batch status file: {e}"
            ) from None
        for p in pkgs:
            out.setdefault(p, []).append(str(doc.get("batch") or b))
    return out


def report(a, sessions, us, by_batch):
    recs = {}
    for sid, s in sessions.items():
        phase, package = attribute(s)
        recs[sid] = {
            "session": sid,
            "parent": s.get("parentID"),
            "agent": s.get("agent"),
            "model": model_of(s.get("model")),
            "title": s.get("title"),
            "package": package,
            "phase": phase,
            "top": top_of(sid, sessions),
            **zero(),
        }

    def group(key):
        rows = {}
        for sid, day, model, t in us:
            for k in key(recs[sid], day, model):
                r = rows.setdefault(k, {**zero(), "sessions": set()})
                add(r, t)
                r["sessions"].add(sid)
        return rows

    total = zero()
    for sid, _, _, t in us:
        add(total, t)
        add(recs[sid], t)
    counted = {u[0] for u in us}

    def rows(name, g, by_key=False):
        items = sorted(
            g.items(), key=(lambda kv: kv[0]) if by_key else (lambda kv: -weight(kv[1]))
        )
        return [
            {name: k, **{f: r[f] for f in FIELDS}, "sessions": len(r["sessions"])}
            for k, r in items
        ]

    tops = rows("session", group(lambda r, d, m: [r["top"]]))
    for row in tops:
        row["title"] = sessions[row["session"]].get("title")
    batch_rows = rows(
        "batch", group(lambda r, d, m: by_batch.get(r["package"]) or ["(no batch)"])
    )
    return {
        "version": 1,
        "generated": datetime.datetime.now(datetime.UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "container": a.container,
        "directory": None if a.session else a.directory,
        "session": a.session,
        "since": a.since,
        "source": "messages" if a.messages else "sessions",
        "total": {**total, "sessions": len(counted)},
        "by_package": rows("package", group(lambda r, d, m: [r["package"]])),
        "by_phase": rows("phase", group(lambda r, d, m: [r["phase"]])),
        "by_top": tops,
        "by_batch": batch_rows,
        "by_day": rows("day", group(lambda r, d, m: [d]), by_key=True),
        "by_model": rows("model", group(lambda r, d, m: [m])),
        "sessions": sorted(
            (r for r in recs.values() if r["session"] in counted),
            key=lambda r: -weight(r),
        ),
    }


HEAD = ("input", "cache read", "cache write", "output", "reasoning", "sessions")


def clean(v):
    s = _sanitize.sanitize(str(v if v is not None else "-"))
    return re.sub(r"[\s|]+", " ", s).strip()[:60]


def table(title, label, rows, extra=None):
    cols = [label] + ([extra] if extra else []) + list(HEAD)
    body = [
        [clean(r[label])]
        + ([clean(r.get(extra))] if extra else [])
        + [f"{r[f]:,}" for f in FIELDS]
        + [str(r["sessions"])]
        for r in rows
    ]
    nlab = 2 if extra else 1
    w = [max([len(c)] + [len(b[i]) for b in body]) for i, c in enumerate(cols)]

    def line(cells):
        return (
            "| "
            + " | ".join(
                c.ljust(w[i]) if i < nlab else c.rjust(w[i])
                for i, c in enumerate(cells)
            )
            + " |"
        )

    sep = (
        "|"
        + "|".join(
            "-" * (w[i] + 1) + (":" if i >= nlab else "-") for i in range(len(cols))
        )
        + "|"
    )
    return "\n".join([f"## {title}", "", line(cols), sep] + [line(b) for b in body])


def render(doc):
    scope = (
        f"session tree {doc['session']}"
        if doc["session"]
        else f"directory {doc['directory']}"
    )
    head = (
        f"# Token use — {clean(scope)}\n\n"
        f"From {doc['source']} totals, {doc['total']['sessions']} sessions"
        + (f", since {doc['since']}" if doc["since"] else "")
        + f"; generated {doc['generated']}. Tokens only; input is fresh input, "
        "cache read and write apart."
    )
    parts = [
        head,
        table("Total", "total", [{"total": "all", **doc["total"]}]),
        table("By package", "package", doc["by_package"]),
        table("By phase", "phase", doc["by_phase"]),
        table("By top-level session", "title", doc["by_top"], extra="session"),
        table("By batch", "batch", doc["by_batch"]),
        table("By day (UTC)", "day", doc["by_day"]),
        table("By model", "model", doc["by_model"]),
    ]
    return "\n\n".join(parts) + "\n"


def write(path, content):
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".token-use.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def since(value):
    try:
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
            raise ValueError
        datetime.date.fromisoformat(value)
    except ValueError:
        raise argparse.ArgumentTypeError(f"not a YYYY-MM-DD date: {value!r}") from None
    return value


def session_id(value):
    if not SID.fullmatch(value):
        raise argparse.ArgumentTypeError(f"not a session id: {value!r}")
    return value


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="token-use.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        allow_abbrev=False,
    )
    ap.add_argument("--container", default=DEFAULT_CONTAINER)
    ap.add_argument("--server", default=SERVER)
    ap.add_argument("--directory", default=os.getcwd())
    ap.add_argument("--session", type=session_id)
    ap.add_argument("--since", type=since)
    ap.add_argument("--messages", action="store_true")
    ap.add_argument("--workdir")
    ap.add_argument("--text", action="store_true")
    a = ap.parse_args(argv)
    a.directory = a.directory.rstrip("/") or "/"
    workdir = a.workdir or os.path.join(a.directory, "reports")
    try:
        if not os.path.isdir(workdir):
            raise Fail(2, f"no such work directory: {workdir}")
        by_batch = batches(workdir)
        sessions = fetch(a)
        doc = report(a, sessions, units(a, sessions), by_batch)
        md = render(doc)
        try:
            write(
                os.path.join(workdir, "token-use.json"),
                json.dumps(doc, indent=1) + "\n",
            )
            write(os.path.join(workdir, "token-use.md"), md)
        except OSError as e:
            raise Fail(3, f"cannot write the report in {workdir}: {e}") from None
    except Fail as e:
        print(f"token-use.py: {e}", file=sys.stderr)
        return e.code
    if a.text:
        print(md, end="")
    else:
        print(f"wrote {workdir}/token-use.json and token-use.md")
    return 0


if __name__ == "__main__":
    sys.exit(main())
