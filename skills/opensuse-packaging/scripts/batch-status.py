#!/usr/bin/env python3
"""batch-status.py — the status file of an unattended batch, and its table.

Event-driven: the orchestrator records each thing that happens to an item as
one event, the moment its agent returns, and the script rewrites the batch's
state (references/batch-orchestration.md "Status as data"):

  <workdir>/status/<batch>.json          the state, schema version 1
  <workdir>/status/<batch>.md            the same as a table, for a person
  <workdir>/status/<batch>.events.jsonl  every event, appended, never rewritten

The JSON and the table are rewritten whole (temp file + rename) under a lock
on <batch>.lock, so a reader never sees half a file and parallel writers lose
nothing. Each item is one state machine: queued, updating, gating, reviewing,
fixing, ready-to-file, filed, landed, forwarded, blocked, waiting-user.

  batch-status.py event --workdir DIR --batch ID --item ITEM --phase PHASE --event TEXT
                  [--package PKG] [--agent NAME | --no-agent] [--next TEXT]
                  [--blocker TEXT | --no-blocker] [--ask TEXT | --resolve DECISION]
  batch-status.py show --workdir DIR --batch ID [--stale-hours H] [--json]
  batch-status.py open --workdir DIR [--stale-hours H] [--json]

event prints the item's progress line, `<item> <old>→<new>: <event>`, for
the orchestrator's chat output. An item starts with an event in phase queued;
an event for an unknown item in any other phase is refused, so a typo never
starts a second item, and a new item that is open in another batch of the
work directory is refused, naming that batch: its events go there. --agent
names the agent now running for the item (it is listed in flight until an
event with another agent or --no-agent). --ask files
a question for the user, which sets the phase to waiting-user and prints the
decision's id; --resolve DECISION records this event's text as the answer.
Phase waiting-user needs an open decision of the item, from --ask on this or
an earlier event. show prints a verdict line, one row per item, the open
decisions and the agents in flight; --json prints the document. open lists the
open items (any phase but landed, forwarded and blocked) of every batch in the
work directory, oldest batch first, with the open decision's ask; --json as a
list. Both mark an item STALE when it has had no event for --stale-hours
(default 6) and either names an agent, which alone does not prove the agent
returned, or names none in a phase that needs one (queued, updating, gating,
reviewing, fixing, ready-to-file; a ready-to-file one with a recorded
blocker waits on that): nobody is moving it. open marks a filed item that
carries a blocker HELD ("held": true): its request is filed, but a step
after it, such as the Factory forward, is not. A phase change clears a
blocker unless the event records one again.
A new item is checked against the other batches under the work directory's
status/.new.lock, so two batches cannot start the same item at once.

Input is checked before anything is written: a bad name, phase, or text with
control characters, or over 300 characters, is exit 2. A failed lookup is
never good news: a corrupt status file or one of another schema version is
exit 3, show of a batch with no file is exit 3, and an unknown item or
decision is exit 1; none of them writes anything.

Exit: 0 done · 1 no such item or decision, or a decision answered already ·
2 usage or bad input, a new item open in another batch, or waiting-user with
no open decision · 3 status file missing (show), unreadable, corrupt or of
another schema version
"""

import argparse
import contextlib
import datetime
import fcntl
import json
import os
import re
import sys
import tempfile
import unicodedata

VERSION = 1
PHASES = (
    "queued",
    "updating",
    "gating",
    "reviewing",
    "fixing",
    "ready-to-file",
    "filed",
    "landed",
    "forwarded",
    "blocked",
    "waiting-user",
)
OPEN_END = ("landed", "forwarded", "blocked")
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+:@#-]{0,127}")
TEXT_MAX = 300
STALE_HOURS = 6.0
NEEDS_AGENT = ("queued", "updating", "gating", "reviewing", "fixing", "ready-to-file")


class Refused(Exception):
    """Exit 1: no such item or decision, or one answered already."""


class BadInput(Exception):
    """Exit 2: the event contradicts the batch state."""


class BadFile(Exception):
    """Exit 3: the status file cannot be used."""


def now():
    return datetime.datetime.now(datetime.UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def bad_char(c):
    return unicodedata.category(c) in ("Cc", "Cf", "Zl", "Zp")


def name(value):
    if not NAME.fullmatch(value):
        raise argparse.ArgumentTypeError(f"not a valid name: {value!r}")
    return value


def text(value):
    if any(bad_char(c) for c in value):
        raise argparse.ArgumentTypeError("text holds a control or format character")
    if not value.strip() or len(value) > TEXT_MAX:
        raise argparse.ArgumentTypeError(f"text must be 1-{TEXT_MAX} characters")
    return value


def safe(value):
    """Text read back from a file another hand may have edited."""
    if value is None:
        return None
    return "".join(" " if bad_char(c) else c for c in str(value))


def hours(value):
    try:
        h = float(value)
    except ValueError:
        h = 0
    if not 0 < h < float("inf"):
        raise argparse.ArgumentTypeError(f"not a positive number of hours: {value!r}")
    return h


def stale(item, limit):
    """No event for `limit` hours on an agent, or on an idle item that needs one
    (not a ready-to-file one with a recorded blocker); an unreadable time counts."""
    if not item.get("agent") and (
        item.get("phase") not in NEEDS_AGENT
        or (item.get("phase") == "ready-to-file" and item.get("blocker"))
    ):
        return False
    try:
        t = datetime.datetime.strptime(
            item.get("event_time") or "", "%Y-%m-%dT%H:%M:%SZ"
        ).replace(tzinfo=datetime.UTC)
    except ValueError:
        return True
    return datetime.datetime.now(datetime.UTC) - t > datetime.timedelta(hours=limit)


def batches(workdir):
    """(batch, doc) of every status file under workdir, by batch id."""
    d = os.path.join(workdir, "status")
    try:
        names = sorted(os.listdir(d))
    except FileNotFoundError:
        return []
    except OSError as e:
        raise BadFile(f"{d}: unreadable: {e}") from None
    out = []
    for fn in names:
        b = fn[: -len(".json")]
        if fn.endswith(".json") and NAME.fullmatch(b):
            out.append((b, load(os.path.join(d, fn), b, missing_ok=False)))
    return out


def workdir(value):
    if not os.path.isdir(value):
        raise argparse.ArgumentTypeError(f"no such directory: {value!r}")
    return value


def paths(workdir, batch):
    base = os.path.join(workdir, "status", batch)
    return {
        "json": base + ".json",
        "md": base + ".md",
        "events": base + ".events.jsonl",
        "lock": base + ".lock",
    }


def validate(doc, path):
    def bad(why):
        raise BadFile(f"{path}: not a schema version {VERSION} status file: {why}")

    if not isinstance(doc, dict):
        bad("not a JSON object")
    if doc.get("version") != VERSION:
        raise BadFile(
            f"{path}: schema version {doc.get('version')!r}, this script reads "
            f"version {VERSION}"
        )
    for key in ("batch", "updated"):
        if not isinstance(doc.get(key), str):
            bad(f"no {key}")
    for key in ("items", "in_flight", "decisions"):
        if not isinstance(doc.get(key), list) or not all(
            isinstance(x, dict) for x in doc[key]
        ):
            bad(f"{key} is not a list of objects")
    optional = {
        "items": ("package", "agent", "agent_since", "event", "event_time", "next")
        + ("blocker",),
        "in_flight": ("item", "since"),
        "decisions": ("item", "ask", "since", "answer", "answered"),
    }
    required = {"items": "id", "in_flight": "agent", "decisions": "id"}
    for key, fields in optional.items():
        for x in doc[key]:
            if not isinstance(x.get(required[key]), str):
                bad(f"an entry of {key} has no {required[key]}")
            for f in fields:
                if not isinstance(x.get(f), (str, type(None))):
                    bad(f"{key} {x[required[key]]!r}: {f} is not a string or null")
    for item in doc["items"]:
        if item.get("phase") not in PHASES:
            bad(f"item {item['id']!r} is in unknown phase {item.get('phase')!r}")
    return doc


def load(path, batch, missing_ok):
    try:
        with open(path, encoding="utf-8") as fh:
            raw = fh.read()
    except FileNotFoundError:
        if missing_ok:
            return {
                "version": VERSION,
                "batch": batch,
                "updated": "",
                "items": [],
                "in_flight": [],
                "decisions": [],
            }
        raise BadFile(f"{path}: no status file for batch {batch!r}") from None
    except (OSError, UnicodeDecodeError) as e:
        raise BadFile(f"{path}: unreadable: {e}") from None
    try:
        doc = json.loads(raw)
    except json.JSONDecodeError as e:
        raise BadFile(f"{path}: corrupt JSON: {e}") from None
    doc = validate(doc, path)
    if doc["batch"] != batch:
        raise BadFile(f"{path}: holds batch {doc['batch']!r}, not {batch!r}")
    return doc


def replace(path, content):
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=f".{os.path.basename(path)}.", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise


@contextlib.contextmanager
def locked(path):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    except OSError as e:
        raise BadFile(f"{path}: cannot lock: {e}") from None
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def progress(item_id, old, new, why):
    arrow = f"{old}→{new}" if old != new else new
    return f"{item_id} {arrow}: {why}"


def cmd_event(a, p):
    with locked(p["lock"]), contextlib.ExitStack() as new_item:
        doc = load(p["json"], a.batch, missing_ok=True)
        t = now()
        item = next((i for i in doc["items"] if i["id"] == a.item), None)
        if item is None:
            if a.phase != "queued":
                raise Refused(
                    f"no item {a.item!r} in batch {a.batch!r}; an item starts queued"
                )
            # Held to the write, so another batch cannot add the item meanwhile.
            new_item.enter_context(
                locked(os.path.join(a.workdir, "status", ".new.lock"))
            )
            for b, other in batches(a.workdir):
                if b != a.batch and any(
                    i["id"] == a.item and i["phase"] not in OPEN_END
                    for i in other["items"]
                ):
                    raise BadInput(
                        f"item {a.item!r} is open in batch {b!r}; record its events there"
                    )
            item = {
                "id": a.item,
                "package": a.package or a.item,
                "phase": "queued",
                "agent": None,
                "event": None,
                "event_time": None,
                "next": None,
                "blocker": None,
            }
            doc["items"].append(item)
            old = "new"
        else:
            old = item["phase"]
            if a.package:
                item["package"] = a.package
        resolved = None
        if a.resolve:
            resolved = next((d for d in doc["decisions"] if d["id"] == a.resolve), None)
            if resolved is None or resolved.get("item") != a.item:
                raise Refused(f"no decision {a.resolve!r} for item {a.item!r}")
            if resolved.get("answer") is not None:
                raise Refused(f"decision {a.resolve!r} is answered already")
            resolved["answer"] = a.event
            resolved["answered"] = t
        why = a.event
        phase = a.phase
        if a.ask:
            n = 1 + max(
                (int(d["id"][1:]) for d in doc["decisions"] if d["id"][1:].isdigit()),
                default=0,
            )
            doc["decisions"].append(
                {
                    "id": f"d{n}",
                    "item": a.item,
                    "ask": a.ask,
                    "since": t,
                    "answer": None,
                    "answered": None,
                }
            )
            phase = "waiting-user"
            why = f"{a.event}; decision d{n}: {a.ask}"
        elif phase == "waiting-user" and not any(
            d.get("item") == a.item and d.get("answer") is None
            for d in doc["decisions"]
        ):
            raise BadInput(
                f"item {a.item!r} has no open decision; waiting-user needs --ask"
            )
        item["phase"] = phase
        if a.agent or a.no_agent:
            item["agent"] = a.agent
            item["agent_since"] = t if a.agent else None
        item["event"] = why
        item["event_time"] = t
        if a.next is not None:
            item["next"] = a.next
        if a.blocker is not None or a.no_blocker:
            item["blocker"] = a.blocker
        elif phase != old:  # a blocker belongs to the phase that recorded it
            item["blocker"] = None
        doc["in_flight"] = [
            {"agent": i["agent"], "item": i["id"], "since": i.get("agent_since")}
            for i in doc["items"]
            if i.get("agent")
        ]
        doc["updated"] = t
        record = {
            "time": t,
            "item": a.item,
            "from": old,
            "to": phase,
            "event": a.event,
        }
        for key in ("agent", "next", "blocker", "ask", "resolve"):
            if getattr(a, key):
                record[key] = getattr(a, key)
        if a.no_agent:
            record["agent"] = None
        if a.no_blocker:
            record["blocker"] = None
        replace(p["json"], json.dumps(doc, indent=1, ensure_ascii=False) + "\n")
        replace(p["md"], render(doc, STALE_HOURS, markdown=True))
        fd = os.open(p["events"], os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(record, ensure_ascii=False) + "\n")
    print(progress(a.item, old, phase, why))


def cell(value, width):
    value = safe(value)
    value = " ".join(value.split()) if value else "-"
    return value if len(value) <= width else value[: width - 1] + "…"


def md(value):
    return value.replace("\\", "\\\\").replace("|", "\\|").replace("<", "&lt;")


def render(doc, limit, markdown=False):
    counts = {p: 0 for p in PHASES}
    for item in doc["items"]:
        counts[item["phase"]] += 1
    n = len(doc["items"])
    stale_ids = {i["id"] for i in doc["items"] if stale(i, limit)}
    open_d = [d for d in doc["decisions"] if d.get("answer") is None]
    phases = ", ".join(f"{c} {p}" for p, c in counts.items() if c)
    lines = [
        f"BATCH {cell(doc['batch'], 60)} updated {cell(doc['updated'], 20)}: "
        f"{n} item{'s' if n != 1 else ''}{' (' + phases + ')' if phases else ''}; "
        f"{len(doc['in_flight'])} in flight"
        f"{f'; {len(stale_ids)} STALE' if stale_ids else ''}; "
        f"{len(open_d)} open decision"
        f"{'s' if len(open_d) != 1 else ''}"
    ]
    cols = (("ITEM", 28), ("PHASE", 13), ("AGENT", 20), ("LAST EVENT", 44))
    cols += (("NEXT", 28), ("BLOCKER", 36))
    rows = []
    for item in doc["items"]:
        t = (item.get("event_time") or "")[11:16]
        event = f"{t} {safe(item.get('event')) or '-'}" if t else item.get("event")
        agent = item.get("agent")
        if item["id"] in stale_ids:
            agent = f"STALE {safe(agent) or '-'}"
        row = (item["id"], item["phase"], agent, event)
        rows.append(row + (item.get("next"), item.get("blocker")))
    if markdown:
        lines[0] = f"# {lines[0]}\n"
        lines.append("| " + " | ".join(h for h, _ in cols) + " |")
        lines.append("|" + "---|" * len(cols))
        for row in rows:
            cells = (md(cell(v, w)) for v, (_, w) in zip(row, cols))
            lines.append("| " + " | ".join(cells) + " |")
        lines.append("")
    else:
        lines.append(" ".join(f"{h:<{w}}" for h, w in cols).rstrip())
        for row in rows:
            lines.append(
                " ".join(f"{cell(v, w):<{w}}" for v, (_, w) in zip(row, cols)).rstrip()
            )
    tail = len(lines)
    for d in open_d:
        lines.append(
            f"DECISION {cell(d['id'], 8)} [{cell(d.get('item'), 40)}] since "
            f"{cell(d.get('since'), 20)}: {cell(d.get('ask'), TEXT_MAX)}"
        )
    for f in doc["in_flight"]:
        lines.append(
            f"IN-FLIGHT {cell(f.get('agent'), 40)} [{cell(f.get('item'), 40)}] since "
            f"{cell(f.get('since'), 20)}"
            + (" STALE" if f.get("item") in stale_ids else "")
        )
    if markdown:
        lines[tail:] = [md(x) for x in lines[tail:]]
    sep = "  \n" if markdown else "\n"
    return sep.join(lines) + "\n"


def cmd_show(a, p):
    doc = load(p["json"], a.batch, missing_ok=False)
    if a.json:
        print(json.dumps(doc, indent=1, ensure_ascii=True))
    else:
        sys.stdout.write(render(doc, a.stale_hours))


def cmd_open(a):
    rows = []
    for b, doc in batches(a.workdir):
        for i in doc["items"]:
            if i["phase"] in OPEN_END:
                continue
            ask = next(
                (
                    d
                    for d in doc["decisions"]
                    if d.get("item") == i["id"] and d.get("answer") is None
                ),
                None,
            )
            rows.append(
                {
                    "batch": b,
                    "item": i["id"],
                    "package": i.get("package"),
                    "phase": i["phase"],
                    "agent": i.get("agent"),
                    "stale": stale(i, a.stale_hours),
                    "held": i["phase"] == "filed" and bool(i.get("blocker")),
                    "event": i.get("event"),
                    "event_time": i.get("event_time"),
                    "next": i.get("next"),
                    "blocker": i.get("blocker"),
                    "decision": ask and ask["id"],
                    "ask": ask and ask.get("ask"),
                }
            )
    if a.json:
        print(json.dumps(rows, indent=1, ensure_ascii=True))
        return
    n_b = len({r["batch"] for r in rows})
    n_s = sum(r["stale"] for r in rows)
    n_h = sum(r["held"] for r in rows)
    print(
        f"OPEN {len(rows)} item{'s' if len(rows) != 1 else ''} in {n_b} "
        f"batch{'es' if n_b != 1 else ''}; {n_s} STALE"
        + (f"; {n_h} filed HELD" if n_h else "")
    )
    cols = (("BATCH", 24), ("ITEM", 28), ("PHASE", 13), ("AGENT", 24))
    cols += (("LAST EVENT", 20), ("BLOCKER / ASK", 60))
    print(" ".join(f"{h:<{w}}" for h, w in cols).rstrip())
    for r in rows:
        agent = f"STALE {safe(r['agent']) or '-'}" if r["stale"] else r["agent"]
        why = f"{r['decision']}: {safe(r['ask'])}" if r["decision"] else r["blocker"]
        phase = "filed HELD" if r["held"] else r["phase"]
        row = (r["batch"], r["item"], phase, agent, r["event_time"], why)
        print(" ".join(f"{cell(v, w):<{w}}" for v, (_, w) in zip(row, cols)).rstrip())


def parser():
    ap = argparse.ArgumentParser(
        prog="batch-status.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        allow_abbrev=False,
    )
    sub = ap.add_subparsers(dest="cmd", required=True)

    def cmd(nm):
        p = sub.add_parser(nm, allow_abbrev=False)
        p.add_argument("--workdir", required=True, type=workdir)
        p.add_argument("--batch", required=True, type=name)
        return p

    p = cmd("event")
    p.add_argument("--item", required=True, type=name)
    p.add_argument("--phase", required=True, choices=PHASES)
    p.add_argument("--event", required=True, type=text)
    p.add_argument("--package", type=name)
    g = p.add_mutually_exclusive_group()
    g.add_argument("--agent", type=name)
    g.add_argument("--no-agent", action="store_true")
    p.add_argument("--next", type=text)
    g = p.add_mutually_exclusive_group()
    g.add_argument("--blocker", type=text)
    g.add_argument("--no-blocker", action="store_true")
    g = p.add_mutually_exclusive_group()
    g.add_argument("--ask", type=text)
    g.add_argument("--resolve", type=name)
    p = cmd("show")
    p.add_argument("--stale-hours", type=hours, default=STALE_HOURS)
    p.add_argument("--json", action="store_true")
    p = sub.add_parser("open", allow_abbrev=False)
    p.add_argument("--workdir", required=True, type=workdir)
    p.add_argument("--stale-hours", type=hours, default=STALE_HOURS)
    p.add_argument("--json", action="store_true")
    return ap


def main(argv=None):
    a = parser().parse_args(argv)
    try:
        if a.cmd == "open":
            cmd_open(a)
        else:
            run = cmd_event if a.cmd == "event" else cmd_show
            run(a, paths(a.workdir, a.batch))
    except Refused as e:
        print(f"batch-status.py: {e}", file=sys.stderr)
        return 1
    except BadInput as e:
        print(f"batch-status.py: {e}", file=sys.stderr)
        return 2
    except BadFile as e:
        print(f"batch-status.py: {e}", file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
