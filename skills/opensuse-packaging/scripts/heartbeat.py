#!/usr/bin/env python3
"""heartbeat.py — keep an unattended container session moving: a scheduled prompt.

Runs on the HOST, never in the container (the image denies the agent
`opencode api`). It drives the opencode server inside the skill container
through `podman exec <container> opencode api`, which has the server password
already (references/batch-orchestration.md "Heartbeat"):

  heartbeat.py [--container NAME] create --session ID --mode drain|finish
               [--every INTERVAL] [--expires WHEN] [--workdir DIR]
  heartbeat.py [--container NAME] list [--json]
  heartbeat.py [--container NAME] delete --id ID

create adds an automation that prompts the session every INTERVAL (default
"15 minutes") with the heartbeat checklist: collect finished sub-agents'
hand-backs and move each item on, sweep the batch's open and STALE items,
re-check blocked ones, reply with one HEARTBEAT line, or QUEUE-EMPTY when
nothing is left. --mode finish starts nothing new and replies DONE once the
open items are settled; it expires "in 24 hours" unless --expires says
otherwise (drain never expires unless --expires is given). --workdir is the
batch-status.py work directory the prompt names (default: the session's
directory plus /reports). The automation runs in the session's own directory,
which the server needs ("session is in another project" otherwise).

list prints every automation: id, name, trigger, status, last outcome, and
the target session's state: busy (the session or one of its sub-agent
sessions, down to three levels, runs a turn), idle, unknown (a lookup of its
sub-agent sessions failed), or FORM (a question form waits for an answer:
a heartbeat queues behind it and cannot unblock it; answer it through the
API). delete removes one; there is no edit, so a change is a new create and
a delete of the old one.

Exit codes: 0 done; 1 the server refused or the session or automation does
not exist; 2 usage, or the container or its server cannot be reached;
3 automations are switched off in the instance's settings file (the message
names the line to add).
"""

import argparse
import json
import os
import re
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import _opencode  # noqa: E402
from _opencode import DEFAULT_CONTAINER, SID, Fail, children  # noqa: E402

ENABLE = (
    'automations are off: set "automations": true at the top level (opencode 2.4 '
    'and later; under "experimental" before) in the instance\'s settings file '
    "~/.config/skill-container/<instance>/opencode.json "
    "(contrib/container/README.md), then run this again"
)

DRAIN = """HEARTBEAT (automated every {every}; the user's standing setup). Unattended: never use the question tool; a decision is recorded with batch-status.py event --ask and reported, and you go on with the other items. Do these steps in order, then reply with ONE line `HEARTBEAT <batch> <n in flight> <n blocked> <what you moved or started>`:
1. Process the user's queued messages in this session first, if there are any.
2. Collect the hand-backs of finished sub-agents and move each item on per references/batch-orchestration.md: gate, review, commit, file, forward when autoforward-gate.sh says ELIGIBLE; record every step with batch-status.py event.
3. Run batch-status.py open --workdir {workdir} --json and read all of it; never cut it with head or tail. A filed item: check its SR or PR per references/batch-orchestration.md "Each scheduled run"; it stays filed with no event unless its state changed. Each other stale item (`"stale": true`; the JSON has no STALE text) and each queued item with `"agent": null`: once any agent it names is confirmed gone, spawn a sub-agent for it (or leave it queued while the work lane is full), close it as superseded, or block it, with a batch-status.py event (superseded: phase blocked, --blocker 'superseded by <batch>' or 'superseded: <why>'). Any other item outside filed and waiting-user with no sub-agent running: re-dispatch it or record why it is blocked.
4. Re-check the blocked items whose blocker may have cleared (a dependency landed, a build finished, a request was accepted or declined) and move them on.
Never stop because a step waits: a busy session or a rate limit means retry at the next heartbeat. Reply instead with the single line `QUEUE-EMPTY <batch>` only when open lists no item outside waiting-user and filed, nothing is in flight, no sub-agent runs and nothing blocked or filed can move. Never accept, decline or comment on anyone else's item; no Bugzilla write."""

FINISH = """HEARTBEAT, FINISH (automated every {every}; this session is being retired). Unattended: never use the question tool; a decision is recorded with batch-status.py event --ask and reported. Start no new item and no new find. Do these steps in order, then reply with ONE line `HEARTBEAT <batch> <n in flight> <n blocked> <what you moved>`:
1. Process the user's queued messages in this session first, if there are any.
2. Collect the hand-backs of finished sub-agents and move each open item on to its end state or to a recorded blocker, recording every step with batch-status.py event.
3. Run batch-status.py open --workdir {workdir} --json and read all of it; never cut it with head or tail. A filed item: check its SR or PR per references/batch-orchestration.md "Each scheduled run"; it stays filed with no event unless its state changed. Each other stale item (`"stale": true`; the JSON has no STALE text) and each queued item with `"agent": null`: once any agent it names is confirmed gone, spawn a sub-agent for it (or leave it queued while the work lane is full), close it as superseded, or block it, with a batch-status.py event (superseded: phase blocked, --blocker 'superseded by <batch>' or 'superseded: <why>'). Any other item outside filed and waiting-user with no sub-agent running: re-dispatch it once or record why it is blocked.
When every item of the batch is landed, forwarded, filed or blocked with a recorded reason and no sub-agent runs, reply instead with the single line `DONE <batch>`. Never accept, decline or comment on anyone else's item; no Bugzilla write."""


def api(container, method, path, body=None):
    """The server's JSON answer to one API call; Fail on an HTTP error."""
    try:
        return _opencode.api(container, method, path, body)
    except Fail as e:
        if e.status and (
            e.status == 403
            or re.search(
                r"automations?\b.*(disabled|not enabled|experimental)", e.text, re.I
            )
        ):
            raise Fail(3, ENABLE) from None
        raise


def session(container, sid):
    return api(container, "GET", f"/api/session/{sid}").get("data") or {}


def busy(s):
    t = s.get("time") or {}
    return bool(t.get("busy")) and t.get("busy", 0) > t.get("idle", 0)


DEPTH = 3  # the image's experimental.subagent_depth


def state_of(container, sid, forms):
    """FORM, busy (the session or a descendant to DEPTH runs a turn), idle,
    gone, or unknown when a lookup of its sub-agent sessions failed."""
    if any(f.get("sessionID") == sid for f in forms):
        return "FORM"
    try:
        s = session(container, sid)
    except Fail:
        return "gone"
    if busy(s):
        return "busy"
    level = [sid]
    try:
        for _ in range(DEPTH):
            kids = [k for p in level for k in children(container, p)]
            if any(busy(k) for k in kids):
                return "busy"
            level = [k["id"] for k in kids]
            if not level:
                break
    except Fail:
        return "unknown"
    return "idle"


def cmd_create(a):
    if not re.fullmatch(r"ses_[A-Za-z0-9]+", a.session):
        raise Fail(2, f"not a session id: {a.session!r}")
    s = session(a.container, a.session)
    directory = (s.get("location") or {}).get("directory")
    if not directory:
        raise Fail(1, f"session {a.session} has no directory")
    workdir = a.workdir or directory.rstrip("/") + "/reports"
    prompt = (DRAIN if a.mode == "drain" else FINISH).format(
        every=a.every, workdir=workdir
    )
    body = {
        "directory": directory,
        "name": f"heartbeat {a.mode}: {s.get('title') or a.session}"[:80],
        "trigger": {"type": "every", "every": a.every},
        "action": {"type": "prompt", "prompt": prompt, "to": {"session": a.session}},
    }
    expires = a.expires or ("in 24 hours" if a.mode == "finish" else None)
    if expires:
        body["expires"] = expires
    d = api(a.container, "POST", "/api/experimental/automation", body).get("data") or {}
    print(
        f"created {d.get('id')} {body['name']!r} every {a.every}"
        + (f", expires {expires}" if expires else "")
    )
    return 0


def cmd_list(a):
    auts = api(a.container, "GET", "/api/experimental/automation").get("data") or []
    # Forms are listed per directory: one query for each automation's directory.
    forms, seen = [], set()
    for x in auts:
        d = x.get("directory")
        if d and d not in seen:
            seen.add(d)
            q = "/api/form?location[directory]=" + urllib.parse.quote(d, safe="/")
            forms += api(a.container, "GET", q).get("data") or []
    rows = []
    for x in auts:
        to = ((x.get("action") or {}).get("to") or {}).get("session")
        if to is not None and not SID.fullmatch(str(to)):
            to = None
        rows.append(
            {
                "id": x.get("id"),
                "name": x.get("name"),
                "trigger": x.get("trigger"),
                "status": x.get("status"),
                "last": x.get("lastOutcome"),
                "session": to,
                "state": state_of(a.container, to, forms) if to else None,
            }
        )
    if a.json:
        print(json.dumps(rows, indent=2))
        return 0
    for r in rows:
        t = r["trigger"] or {}
        when = t.get("every") or t.get("cron") or t.get("type")
        print(
            f"{r['id']}  {r['status']:<7} {str(r['last']):<8} {when:<12} "
            f"{r['session'] or '-'} {r['state'] or '-':<5} {r['name']}"
        )
    for f in forms:
        print(
            f"FORM {f.get('id')} waits in {f.get('sessionID')}: answer it, a heartbeat cannot"
        )
    return 0


def cmd_delete(a):
    if not re.fullmatch(r"aut_[A-Za-z0-9]+", a.id):
        raise Fail(2, f"not an automation id: {a.id!r}")
    api(a.container, "DELETE", f"/api/experimental/automation/{a.id}")
    print(f"deleted {a.id}")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="heartbeat.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        allow_abbrev=False,
    )
    ap.add_argument("--container", default=DEFAULT_CONTAINER)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("create", allow_abbrev=False)
    p.add_argument("--session", required=True)
    p.add_argument("--mode", required=True, choices=("drain", "finish"))
    p.add_argument("--every", default="15 minutes")
    p.add_argument("--expires")
    p.add_argument("--workdir")
    p = sub.add_parser("list", allow_abbrev=False)
    p.add_argument("--json", action="store_true")
    p = sub.add_parser("delete", allow_abbrev=False)
    p.add_argument("--id", required=True)
    a = ap.parse_args(argv)
    try:
        return {"create": cmd_create, "list": cmd_list, "delete": cmd_delete}[a.cmd](a)
    except Fail as e:
        print(f"heartbeat.py: {e}", file=sys.stderr)
        return e.code


if __name__ == "__main__":
    sys.exit(main())
