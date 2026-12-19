#!/usr/bin/env python3
"""heartbeat.py — keep an unattended container session moving.

Run by the user, never by an agent (the image denies the agent `opencode api`).
It drives the opencode server inside the skill container through `podman exec
<container> opencode api`, which has the server password already, or with
--local through `opencode api` itself, inside the container, where the image's
entrypoint runs `check` (references/batch-orchestration.md "Heartbeat"):

  heartbeat.py [--container NAME | --local] create --session ID --mode drain|finish
               [--every INTERVAL] [--expires WHEN] [--workdir DIR]
  heartbeat.py [--container NAME | --local] list [--json]
  heartbeat.py [--container NAME | --local] delete --id ID
  heartbeat.py [--container NAME | --local] check --session ID [--workdir DIR]
               [--mode drain|finish] [--queue declines|incoming|freshcrab]
               [--slots N] [--stale MIN] [--repeat MIN] [--quiet MIN]
               [--min-free GIB] [--queue-every MIN] [--freshcrab-config FILE]
               [--freshcrab-every MIN] [--state FILE] [--dry-run]
  heartbeat.py [--container NAME | --local] check --config FILE

create adds an automation that prompts the session every INTERVAL (default
"15 minutes"), refused for a session heartbeat-check.json names (check
drives it already), with the heartbeat checklist: collect finished sub-agents'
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

check needs no model and no automation: it looks, and prompts the idle
session (the drain or finish checklist and every reason in one text) only
for a reason: the container restarted since the last check (the host's boot
id and the start of PID 1 inside it, podman's start time from the host); a
sub-agent went idle after the session did and none of its own sub-agents
(to three levels) runs (a hand-back nobody collected); an
item of `batch-status.py open --workdir DIR` (default: the session's
directory plus /reports) has had no event for --stale minutes (45) and no
running sub-agent's title names its package as a whole word (waiting-user and
filed items aside, and a ready-to-file one with a recorded blocker and no
agent); in drain mode while fewer than --slots (4) sub-agents
run, the board's queued items with no agent and what a --queue source lists
that was not offered before (declines: the declined requests and closed
PRs of sr-status.py's brief list, whose first read only records what is
there; incoming: incoming-requests.py's plain list; freshcrab: the
candidates of freshcrab's report-only feed (`freshcrab --config FILE
--dry-run`, --freshcrab-config) that no open item names, read at most every
--freshcrab-every minutes (360) and only after the board was read, a
failed, paused, partial or empty sweep or a missing freshcrab UNKNOWN),
read first and at most every --queue-every minutes (30);
--quiet minutes (240) without a turn; less than --min-free GiB (5; 0 turns
it off) free on the work directory's file system, or with --local on
/var/tmp's (the container's scratch). A busy session is left alone; one
that a question form or permission request holds, or whose running sub-agent
it holds, is a failure, since a prompt cannot answer it. A reason, or one
queued or new item, is not sent again for --repeat minutes (120). A missing status/
directory or a row it cannot read is a failed read, never an empty one. The
scripts it starts get no opencode server credential. Its state is
~/.local/state/heartbeat-check/<session>.json (--state); one it cannot write
sends nothing, and --dry-run prints what it would send and keeps a state of
its own. Each check prints one line, with a NOTE when a create automation prompts the
same session too (delete it: the two prompt it twice). --config FILE runs the entries of
{"checks": [{"session": ..., "workdir": ..., ...}]} whose workdir lies in
the current directory, and nothing when none does; an entry's keys are
check's long options.

Exit codes: 0 done (check: looked, prompted or had no reason to); 1 the
server refused or the session or automation does not exist, or check: a
lookup, its state or the prompt failed (what the others found is still
sent); 2 usage or a bad --config, or the container or its server cannot be
reached; 3 automations are switched off in the instance's settings file
(the message names the line to add).
"""

import argparse
import calendar
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import _opencode  # noqa: E402
from _opencode import DEFAULT_CONTAINER, SID, Fail, children  # noqa: E402
from _sanitize import sanitize  # noqa: E402

ENABLE = (
    'automations are off: set "automations": true at the top level (opencode 2.4 '
    'and later; under "experimental" before) in the instance\'s settings file '
    "~/.config/skill-container/<instance>/opencode.json "
    "(contrib/container/README.md), then run this again"
)

DRAIN = """HEARTBEAT (automated every {every}; the user's standing setup). Unattended: never use the question tool; a decision is recorded with batch-status.py event --ask and reported, and you go on with the other items. Do these steps in order, then reply with ONE line `HEARTBEAT <batch> <n in flight> <n blocked> <what you moved or started>`:
1. Process the user's queued messages in this session first, if there are any.
2. Collect the hand-backs of finished sub-agents and move each item on per references/batch-orchestration.md: gate, review, commit, file, forward when autoforward-gate.sh says ELIGIBLE; record every step with batch-status.py event.
3. Run batch-status.py open --workdir {workdir} --json and read all of it; never cut it with head or tail. A filed item: check its SR or PR per references/batch-orchestration.md "Each scheduled run"; it stays filed with no event unless its state changed. Each other stale item (`"stale": true`; the JSON has no STALE text) and each queued item with `"agent": null`: once any agent it names is confirmed gone, spawn a sub-agent for it (or leave it queued while the work lane is full), close it as superseded, or block it, with a batch-status.py event (superseded: phase blocked, --blocker 'superseded by <batch>' or 'superseded: <why>'). Any other item outside filed and waiting-user with no sub-agent running: re-dispatch it or record why it is blocked. An item whose recorded blocker still holds needs no event: never record 're-checked, unchanged'.
4. Re-check the blocked items whose blocker may have cleared (a dependency landed, a build finished, a request was accepted or declined) and move them on.
Never stop because a step waits: a busy session or a rate limit means retry at the next heartbeat. Reply instead with the single line `QUEUE-EMPTY <batch>` only when open lists no item outside waiting-user and filed, nothing is in flight, no sub-agent runs and nothing blocked or filed can move. Never accept, decline or comment on anyone else's item; no Bugzilla write."""

FINISH = """HEARTBEAT, FINISH (automated every {every}; this session is being retired). Unattended: never use the question tool; a decision is recorded with batch-status.py event --ask and reported. Start no new item and no new find. Do these steps in order, then reply with ONE line `HEARTBEAT <batch> <n in flight> <n blocked> <what you moved>`:
1. Process the user's queued messages in this session first, if there are any.
2. Collect the hand-backs of finished sub-agents and move each open item on to its end state or to a recorded blocker, recording every step with batch-status.py event.
3. Run batch-status.py open --workdir {workdir} --json and read all of it; never cut it with head or tail. A filed item: check its SR or PR per references/batch-orchestration.md "Each scheduled run"; it stays filed with no event unless its state changed. Each other stale item (`"stale": true`; the JSON has no STALE text) and each queued item with `"agent": null`: once any agent it names is confirmed gone, spawn a sub-agent for it (or leave it queued while the work lane is full), close it as superseded, or block it, with a batch-status.py event (superseded: phase blocked, --blocker 'superseded by <batch>' or 'superseded: <why>'). Any other item outside filed and waiting-user with no sub-agent running: re-dispatch it once or record why it is blocked. An item whose recorded blocker still holds needs no event: never record 're-checked, unchanged'.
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


CHECK_CONFIG = "/home/agent/.config/opencode/heartbeat-check.json"  # the container's


def checked_sessions(container):
    """The sessions heartbeat-check.json names; none when it is absent or unreadable."""
    path = os.environ.get("HEARTBEAT_CHECK_CONFIG") or CHECK_CONFIG
    try:
        if container is None:
            with open(path, encoding="utf-8") as f:
                text = f.read()
        else:
            r = subprocess.run(
                ["podman", "exec", container, "cat", path],
                capture_output=True,
                text=True,
                timeout=30,
            )
            text = r.stdout if r.returncode == 0 else ""
        checks = json.loads(text).get("checks") if text else None
    except (OSError, ValueError, AttributeError, subprocess.TimeoutExpired):
        return set()
    return {e.get("session") for e in checks or () if isinstance(e, dict)}


def cmd_create(a):
    if not re.fullmatch(r"ses_[A-Za-z0-9]+", a.session):
        raise Fail(2, f"not a session id: {a.session!r}")
    if a.session in checked_sessions(a.container):
        raise Fail(
            2,
            f"the heartbeat check already drives {a.session} (heartbeat-check.json"
            " names it): a model heartbeat on top prompts it twice; drop its entry"
            " there first",
        )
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


SCRIPTS = os.path.dirname(os.path.abspath(__file__))
QUEUES = {
    "declines": ["sr-status.py", "--brief", "--state", "declined"],
    "incoming": ["incoming-requests.py", "--format", "plain"],
}
QUEUE_NAMES = (*QUEUES, "freshcrab")
FRESHCRAB_TIMEOUT = 1800
VERSION = re.compile(r"[A-Za-z0-9._+~^-]{1,64}")
KEYS = ("package", "factory_version", "upstream_version")
# All freshcrab's report-only run needs, with the OBS login its geectl wants
# even to read, by user name and password file: no OPENCODE_*, no Gitea
# token, no password or API key by value, and no proxy variable whose URL
# carries a login (an "@" in its value).
FRESHCRAB_ENV = re.compile(
    r"PATH|HOME|USER|LOGNAME|LANG|LANGUAGE|TZ|TMPDIR|LC_\w+|XDG_\w+"
    r"|SSL_CERT_(FILE|DIR)|(https?|no)_proxy|(HTTPS?|NO)_PROXY"
    r"|GEECTL_OBS_(USERNAME|PASSWORD_FILE|URL)"
)
CREDENTIAL = re.compile(r"OPENCODE_\w*(PASSWORD|USERNAME|TOKEN|SECRET|AUTH)\w*", re.I)
NOT_STALLED = ("waiting-user", "filed")
NAME_CHARS = "A-Za-z0-9._+-"
BRIEF_ROW = re.compile(r"  (SR|PR) (\S+)  \[(.*)\]\s+(?:\S+ -> )?(\S+)(?:  @\S+)?")
INCOMING_ID = re.compile(r"\d+|[\w.+-]+/[\w.+-]+#\d+")
CHECK_EVERY = "few minutes, sent only when the heartbeat check finds work"


def one_line(text, limit=200):
    return " ".join(sanitize(str(text)).split())[:limit]


def run_script(name, *args, timeout=600):
    """(exit code, stdout, stderr) of one of the skill's scripts, started
    without the server's credentials; exit None when it did not run."""
    env = {k: v for k, v in os.environ.items() if not CREDENTIAL.fullmatch(k)}
    cmd = [sys.executable, os.path.join(SCRIPTS, name), *args]
    try:
        r = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            env=env,
            stdin=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError) as e:
        return None, "", str(e)
    return r.returncode, r.stdout, r.stderr


def why_failed(name, rc, err):
    last = (err.strip().splitlines() or ["no message"])[-1]
    return f"{name} exit {rc}: {one_line(last)}"


def parse_declines(out):
    items = {}
    for line in out.splitlines():
        if not line.strip() or line.startswith("### Submissions for "):
            if "UNKNOWN" in line:
                raise ValueError(f"part of it UNKNOWN: {one_line(line)}")
            continue
        m = BRIEF_ROW.fullmatch(line)
        if not m or not re.fullmatch(r"\d+" if m[1] == "SR" else r"#\d+", m[2]):
            raise ValueError(f"a row it cannot read: {one_line(line, 120)!r}")
        kind, rid, st, target = m.groups()
        key = f"SR {rid}" if kind == "SR" else f"PR {target}{rid}"
        to = f" -> {target}" if kind == "SR" else ""
        items[key] = one_line(f"{key} {st.strip()}{to}")
    return items


def parse_incoming(out):
    items = {}
    for line in out.splitlines():
        f = line.split("\t", 6)
        if len(f) != 7 or not INCOMING_ID.fullmatch(f[0]):
            raise ValueError(f"a row it cannot read: {one_line(line, 120)!r}")
        items[f"incoming {f[0]}"] = one_line(f"{f[0]} {f[1]} -> {f[2]} ({f[3]})")
    return items


def read_queue(name):
    """({key: text}, None), or (None, why the read failed)."""
    script, *args = QUEUES[name]
    rc, out, err = run_script(script, *args)
    if rc != 0:
        return None, why_failed(script, rc, err)
    try:
        return (parse_declines if name == "declines" else parse_incoming)(out), None
    except ValueError as e:
        return None, f"{script}: {e}"


def read_freshcrab(exe, config, queue):
    """({key: text}, None): the candidates of freshcrab's report-only feed
    (docs/report-only-feed.md, schema 1), or (None, why) when the run failed,
    was paused, or its sweep did not cover every package."""

    def unknown(why):
        return None, f"freshcrab: UNKNOWN ({one_line(why)})"

    env = {
        k: v
        for k, v in os.environ.items()
        if FRESHCRAB_ENV.fullmatch(k)
        and not (k.lower().endswith("_proxy") and "@" in v)
    }
    cmd = [exe, "--config", config, "--queue", queue, "--dry-run"]
    try:
        r = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=FRESHCRAB_TIMEOUT,
            env=env,
            stdin=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError) as e:
        return unknown(e)
    last = (r.stderr.strip().splitlines() or ["no message"])[-1]
    if r.returncode != 0:
        return unknown(f"exit {r.returncode}: {last}")
    try:
        feed = json.loads(r.stdout)
    except (ValueError, RecursionError):
        feed = None
    if not isinstance(feed, dict):
        return unknown("its output is not a JSON object")
    v = feed.get("schema_version")
    if type(v) is not int or v != 1:
        return unknown(f"schema_version {one_line(v, 20)}")
    # A paused run reads complete with nothing checked: never "none".
    if feed.get("paused") is not False:
        return unknown("paused")
    cov = feed.get("coverage")
    verdict = cov.get("verdict") if isinstance(cov, dict) else None
    # A partial sweep still exits 0: only the verdict tells it from "none".
    if verdict != "complete":
        lost = cov.get("lost_sources") if isinstance(cov, dict) else None
        und = cov.get("undetermined") if isinstance(cov, dict) else None
        why = f"coverage {one_line(verdict, 20)}"
        if isinstance(lost, list) and lost:
            why += ", lost " + one_line(", ".join(map(str, lost)), 80)
        if isinstance(und, list) and und:
            why += f", {len(und)} undetermined"
        return unknown(why)
    checked = cov.get("checked")
    if type(checked) is not int or checked < 1:
        return unknown(f"nothing checked ({one_line(checked, 20)})")
    rows = feed.get("entries")
    if not isinstance(rows, list):
        return unknown("no entries list")
    items = {}
    for row in rows:
        f = [row.get(k) if isinstance(row, dict) else None for k in (*KEYS, "kind")]
        if not (
            isinstance(row, dict)
            and row.get("target") == "factory"
            and isinstance(f[0], str)
            and re.fullmatch(rf"[{NAME_CHARS}]+", f[0])
            and all(isinstance(v, str) and VERSION.fullmatch(v) for v in f[1:3])
            and isinstance(f[3], str)
            and re.fullmatch(r"[a-z]{1,20}", f[3])
        ):
            return unknown(f"an entry it cannot read: {one_line(row, 120)!r}")
        kind = "" if f[3] == "routine" else f" ({f[3]})"
        items[f"{f[0]} {f[2]}"] = f"{f[0]} {f[1]}→{f[2]}{kind}"
    return items, None


def read_board(workdir):
    """The open items of every batch in workdir; Fail when they were not read."""
    if not os.path.isdir(os.path.join(workdir, "status")):
        raise Fail(1, f"no {workdir}/status directory")
    rc, out, err = run_script(
        "batch-status.py", "open", "--workdir", workdir, "--json", timeout=120
    )
    if rc != 0:
        raise Fail(1, why_failed("batch-status.py open", rc, err))
    try:
        rows = json.loads(out)
    except ValueError:
        rows = None
    if not isinstance(rows, list) or not all(isinstance(r, dict) for r in rows):
        raise Fail(1, "batch-status.py open: not a JSON list of items")
    return rows


def started(container):
    """What changes when the container starts again: inside it the host's
    boot id and PID 1's start time, from the host podman's start time."""
    if container is None:
        with open("/proc/sys/kernel/random/boot_id", encoding="ascii") as f:
            boot = f.read().strip()
        with open("/proc/1/stat", encoding="ascii") as f:
            since = f.read().rsplit(")", 1)[1].split()[19]
        return f"{boot}/{since}"
    cmd = ["podman", "inspect", container, "--format", "{{.State.StartedAt}}"]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.SubprocessError) as e:
        raise Fail(1, f"podman inspect {container}: {e}") from None
    if r.returncode != 0 or not r.stdout.strip():
        raise Fail(1, f"podman inspect {container}: {one_line(r.stderr)}")
    return r.stdout.strip()


def idle_at(s):
    """When the session last went idle, in epoch seconds; 0 when it never ran."""
    t = s.get("time") if isinstance(s.get("time"), dict) else {}
    return float(t.get("idle") or 0) / 1000


def get_session(container, sid):
    s = _opencode.api(container, "GET", f"/api/session/{sid}").get("data")
    if not isinstance(s, dict):
        raise Fail(2, f"GET /api/session/{sid}: no session")
    return s


def sessions(container, sid):
    """The session, its sub-agents, and the ids that run a turn: the
    running sessions of its tree, each sub-agent with a running descendant
    (to DEPTH levels) counted as running too."""
    active = _opencode.api(container, "GET", "/api/session/active").get("data")
    if isinstance(active, dict):
        ids = set(active)
    elif isinstance(active, list):
        ids = {x.get("id") if isinstance(x, dict) else x for x in active}
    else:
        raise Fail(2, "GET /api/session/active: no list of sessions")
    s = get_session(container, sid)
    kids = children(container, sid)
    tops = {k.get("id") for k in kids}
    running = ids & (tops | {sid})
    # Up from each other running session: cheaper than walking every idle
    # sub-agent down, and a session of another tree ends at its own root.
    for a in ids - tops - {sid}:
        chain, cur = [a], a
        for _ in range(DEPTH):
            cur = get_session(container, cur).get("parentID")
            if not cur or cur in tops or cur == sid:
                break
            chain.append(cur)
        if cur in tops:
            running |= {cur, *chain}
    return running, s, kids


def held(container, s, ids):
    """Why a question form or permission request holds one of ids, if one does."""
    d = (s.get("location") or {}).get("directory")
    if not d:
        return None
    loc = "location[directory]=" + urllib.parse.quote(d, safe="/")
    for what, path in (
        ("question form", "/api/form"),
        ("permission request", "/api/permission/request"),
    ):
        waiting = _opencode.api(container, "GET", f"{path}?{loc}").get("data") or []
        for w in waiting if isinstance(waiting, list) else []:
            if isinstance(w, dict) and w.get("sessionID") in ids:
                return f"a {what} holds {one_line(w.get('sessionID'))}: answer it, a prompt cannot"
    return None


def named(name, titles):
    word = re.compile(rf"(?<![{NAME_CHARS}]){re.escape(name)}(?![{NAME_CHARS}])")
    return any(word.search(t) for t in titles)


def event_age(row, now):
    try:
        t = time.strptime(row.get("event_time") or "", "%Y-%m-%dT%H:%M:%SZ")
    except (TypeError, ValueError):
        return None
    return now - calendar.timegm(t)


def state_path(c):
    path = c.state or os.path.join(
        os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"),
        "heartbeat-check",
        f"{c.session}.json",
    )
    return path + ".dry-run" if c.dry_run else path


def save(path, state):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        json.dump(state, f)
    os.replace(path + ".tmp", path)


def board_reasons(rows, titles, now, c):
    """(stalled reasons, queued items) of the board's open items."""
    out, queued = [], []
    for r in rows:
        item, phase = f"{r.get('batch')}/{r.get('item')}", r.get("phase")
        if phase in NOT_STALLED or named(
            str(r.get("package") or r.get("item")), titles
        ):
            continue
        if phase == "queued" and not r.get("agent"):
            queued.append(one_line(item))
            continue
        if phase == "ready-to-file" and r.get("blocker") and not r.get("agent"):
            continue  # a recorded blocker: the quiet prompt brings it back
        age = event_age(r, now)
        if age is not None and age < c.stale * 60:
            continue
        since = one_line(r.get("event_time") or "ever")
        out.append(
            (
                f"stalled:{item}:{r.get('event_time')}",
                f"{one_line(item)} is {one_line(phase)}, no event since {since}"
                " and no running sub-agent names it",
            )
        )
    return out, queued


def sane(state, now):
    """The state with every value of a wrong type, or from the future, dropped:
    the agent's user can write the file."""
    looked = state.get("looked")
    if not isinstance(looked, (int, float)) or not 0 <= looked <= now:
        looked = 0
    sent = state.get("sent") if isinstance(state.get("sent"), dict) else {}
    sent = {
        k: t
        for k, t in sent.items()
        if isinstance(t, (int, float)) and not isinstance(t, bool) and t <= now
    }
    offered = state.get("offered") if isinstance(state.get("offered"), dict) else {}
    offered = {
        q: [k for k in v if isinstance(k, str)]
        for q, v in offered.items()
        if q in QUEUE_NAMES and isinstance(v, list)
    }
    fc_looked = state.get("freshcrab_looked")
    if not isinstance(fc_looked, (int, float)) or not 0 <= fc_looked <= now:
        fc_looked = 0
    started = state.get("started")
    return {
        "started": started if isinstance(started, str) else None,
        "looked": looked,
        "freshcrab_looked": fc_looked,
        "sent": sent,
        "offered": offered,
    }


def low_disk(paths, floor):
    """([(key, text)] for each file system under floor GiB free, why a
    lookup failed or None): each of paths, each file system once."""
    if floor <= 0:
        return [], None
    out, seen, failed = [], set(), []
    for path in dict.fromkeys(p for p in paths if p):
        try:
            dev = os.stat(path).st_dev
            free = shutil.disk_usage(path).free / 2**30
        except OSError as e:
            failed.append(f"free space of {path}: {e}")
            continue
        if dev in seen:
            continue
        seen.add(dev)
        if free < floor:
            out.append(
                (
                    f"disk:{path}",
                    f"only {free:.1f} GiB free on {path} (floor {floor} GiB): remove the"
                    " scratch of landed or closed items before starting more work",
                )
            )
    return out, "; ".join(failed) or None


def check(c, container):
    """(exit code, one line) for one session."""
    sid = c.session
    if not SID.fullmatch(sid):
        return 2, f"not a session id: {sid!r}"
    if "freshcrab" in (c.queue or ()) and not c.freshcrab_config:
        return 2, f"{sid}: --queue freshcrab needs --freshcrab-config"
    path = state_path(c)
    try:
        with open(path, encoding="utf-8") as f:
            state = json.load(f)
    except FileNotFoundError:
        state = {}
    except (OSError, ValueError) as e:
        return 1, f"{sid}: state {path} unreadable ({e}); nothing sent"
    if not isinstance(state, dict):
        return 1, f"{sid}: state {path} is no JSON object; nothing sent"
    now = time.time()
    state = sane(state, now)
    # A state it cannot write would send the same prompt at every run.
    try:
        save(path, state)
    except OSError as e:
        return 1, f"{sid}: state {path} not writable ({e}); nothing sent"
    try:
        active, s, kids = sessions(container, sid)
    except Fail as e:
        return e.code, f"{sid}: {e}"
    failed = []
    try:
        hold = held(container, s, active | {sid})
    except Fail as e:
        hold = None
        failed.append(f"forms: {e}")
    if hold:
        return 1, f"{sid}: FAILED {hold}"
    if sid in active:
        if failed:
            return 1, f"{sid}: busy, left alone | FAILED " + "; ".join(failed)
        return 0, f"{sid}: busy, left alone"
    workdir = c.workdir
    if not workdir:
        directory = (s.get("location") or {}).get("directory")
        workdir = directory.rstrip("/") + "/reports" if directory else None
    rows = None
    try:
        if not workdir:
            raise Fail(1, "the session names no directory: give --workdir")
        rows = read_board(workdir)
    except Fail as e:
        failed.append(f"board: {e}")
    looked, fc_looked = state["looked"], state["freshcrab_looked"]
    found = {}
    running = sum(k.get("id") in active for k in kids)
    # The slow reads before the session is read again: they must not age it.
    if c.queue and c.mode == "drain" and running < c.slots:
        if now - looked >= c.queue_every * 60:
            for q in dict.fromkeys(c.queue):
                if q == "freshcrab":
                    continue
                items, why = read_queue(q)
                if why:
                    failed.append(f"queue {q}: {why}")
                else:
                    found[q] = items
            looked = now
        if "freshcrab" in c.queue and now - fc_looked >= c.freshcrab_every * 60:
            exe = shutil.which("freshcrab")
            if rows is None:  # no board to tell the open ones: next time
                failed.append("freshcrab: UNKNOWN (no board read, sweep skipped)")
            elif not exe:
                failed.append("freshcrab: UNKNOWN (not installed)")
                fc_looked = now
            else:
                qfile = os.path.join(os.path.dirname(path), "freshcrab-queue.json")
                items, why = read_freshcrab(exe, c.freshcrab_config, qfile)
                if why:
                    failed.append(why)
                else:
                    found["freshcrab"] = items
                fc_looked = now
    start = state.get("started")
    try:
        start = started(container)
    except (Fail, OSError, IndexError) as e:
        failed.append(f"start time: {e}")
    tail = " | FAILED " + "; ".join(failed) if failed else ""
    try:
        active, s, kids = sessions(container, sid)
    except Fail as e:
        return e.code, f"{sid}: {e}{tail}"
    if sid in active:
        # The sweep ran: its throttle holds though what it found is dropped.
        state["freshcrab_looked"] = fc_looked
        try:
            save(path, state)
        except OSError as e:
            return (
                1,
                f"{sid}: busy, left alone{tail} | FAILED state {path} not written ({e})",
            )
        return (1 if failed else 0), f"{sid}: busy, left alone{tail}"

    titles = [one_line(k.get("title") or "") for k in kids if k.get("id") in active]
    idle = idle_at(s)
    reasons = []
    if state.get("started") not in (None, start):
        reasons.append(
            (f"restart:{start}", "the container restarted since the last check")
        )
    for k in kids:
        if k.get("id") not in active and idle_at(k) > idle:
            reasons.append(
                (
                    f"handback:{k.get('id')}:{idle_at(k)}",
                    f"sub-agent {one_line(k.get('id'))} "
                    f"({one_line(k.get('title') or '', 60)})"
                    " ended after the session did and was not collected",
                )
            )
    stalled, queued = board_reasons(rows or [], titles, now, c)
    reasons += stalled
    offered = state["offered"]
    sent = {k: t for k, t in state["sent"].items() if now - t < c.repeat * 60}
    new = []
    for q, items in found.items():
        if q not in offered and q == "declines":
            offered[q] = sorted(items)
            continue
        seen = set(offered.get(q) or ())
        offered[q] = sorted(seen & set(items))
        if q == "freshcrab":
            # One an open item names is held back while it is open, never
            # marked offered: it comes again once that item closes.
            board = {str(r.get("package") or r.get("item")) for r in rows or ()}
            seen |= {k for k in items if k.split(" ")[0] in board}
        new += [(q, k, t) for k, t in items.items() if k not in seen]
    # Each item is its own key: a new one does not resend the others.
    queued = [i for i in queued if f"queued:{i}" not in sent]
    new = [(q, k, t) for q, k, t in new if f"new:{q}:{k}" not in sent]
    if c.mode == "drain" and (queued or new):
        if len(titles) < c.slots:
            text = f"a sub-agent slot is free ({len(titles)} of {c.slots} run)"
            if queued:
                text += "; queued on the board: " + ", ".join(queued[:10])
            rest = [t for q, _, t in new if q != "freshcrab"]
            fresh = [t for q, _, t in new if q == "freshcrab"]
            if rest:
                text += "; new: " + "; ".join(rest[:10])
            if len(queued) > 10 or len(rest) > 10:
                text += "; and more"
            if fresh:
                text += (
                    f"; freshcrab: {len(fresh)} new candidate"
                    + ("s: " if len(fresh) > 1 else ": ")
                    + ", ".join(fresh[:10])
                    + (", and more" if len(fresh) > 10 else "")
                    + ' (each checked per references/batch-orchestration.md "freshcrab feed"'
                    " before an item opens)"
                )
            keys = [f"queued:{i}" for i in queued]
            keys += [f"new:{q}:{k}" for q, k, _ in new]
            reasons.append((keys, text))
        elif new:
            looked = state["looked"]
    if idle and now - idle >= c.quiet * 60:
        reasons.append(("quiet", f"no turn for {int((now - idle) / 60)} minutes"))
    # Host side, /var/tmp is the host's, not the agent's scratch.
    low, why = low_disk(
        [workdir, "/var/tmp" if container is None else None], c.min_free
    )
    reasons += low
    if why:
        failed.append(why)

    due = [(k, t) for k, t in reasons if isinstance(k, list) or k not in sent]
    told = "; ".join(t for _, t in due)
    if due and not c.dry_run:
        checklist = (DRAIN if c.mode == "drain" else FINISH).format(
            every=CHECK_EVERY, workdir=workdir or "<work dir>/reports"
        )
        text = checklist + "\n\nWhat the heartbeat check found:\n"
        text += "\n".join(f"- {t}" for _, t in due)
        try:
            _opencode.api(
                container, "POST", f"/api/session/{sid}/prompt", {"text": text}
            )
        except Fail as e:
            failed.append(f"prompt: {e}")
            due = []
    if due:
        for k, _ in due:
            sent |= dict.fromkeys(k if isinstance(k, list) else [k], now)
        if any(isinstance(k, list) for k, _ in due):
            for q, k, _ in new:
                offered.setdefault(q, []).append(k)
        line = f"{sid}: {'dry run, would wake' if c.dry_run else 'woke'}: {told}"
    elif told:
        line = f"{sid}: not woken: {told}"
    else:
        line = f"{sid}: {'no reason in what was read' if failed else 'nothing to do'}"
    state = {
        "started": start,
        "looked": looked,
        "freshcrab_looked": fc_looked,
        "sent": sent,
        "offered": offered,
    }
    try:
        save(path, state)
    except OSError as e:
        failed.append(f"state {path} not written ({e})")
    twin = model_heartbeats(container, sid)
    if twin:
        line += f" | NOTE: automation {', '.join(twin)} prompts it too: heartbeat.py delete --id"
    if failed:
        return 1, line + " | FAILED " + "; ".join(one_line(f, 300) for f in failed)
    return 0, line


def model_heartbeats(container, sid):
    """The ids of the automations that prompt sid on a timer; none when unreadable."""
    try:
        auts = _opencode.api(container, "GET", "/api/experimental/automation")
    except Fail:
        return []
    return [
        one_line(str(x.get("id")))
        for x in (auts.get("data") or [] if isinstance(auts, dict) else [])
        if isinstance(x, dict)
        and ((x.get("action") or {}).get("to") or {}).get("session") == sid
        and (x.get("trigger") or {}).get("type") in ("every", "cron")
    ]


def check_parser(sub):
    p = sub.add_parser("check", allow_abbrev=False)
    p.add_argument("--config")
    p.add_argument("--session")
    p.add_argument("--workdir")
    p.add_argument("--mode", default="drain", choices=("drain", "finish"))
    p.add_argument("--queue", action="append", choices=sorted(QUEUE_NAMES))
    p.add_argument("--slots", type=int, default=4)
    p.add_argument("--stale", type=int, default=45, metavar="MIN")
    p.add_argument("--repeat", type=int, default=120, metavar="MIN")
    p.add_argument("--quiet", type=int, default=240, metavar="MIN")
    p.add_argument("--min-free", type=int, default=5, metavar="GIB")
    p.add_argument("--queue-every", type=int, default=30, metavar="MIN")
    p.add_argument("--freshcrab-config", metavar="FILE")
    p.add_argument("--freshcrab-every", type=int, default=360, metavar="MIN")
    p.add_argument("--state")
    p.add_argument("--dry-run", action="store_true")
    return p


def entries(path):
    """(argv, None) for each check in the config file whose workdir lies
    here, (None, why) for each entry it cannot use."""
    try:
        with open(path, encoding="utf-8") as f:
            conf = json.load(f)
    except (OSError, ValueError) as e:
        raise Fail(2, f"{path}: not readable ({e})") from None
    checks = conf.get("checks") if isinstance(conf, dict) else None
    if not isinstance(checks, list):
        raise Fail(2, f'{path}: no {{"checks": [{{...}}]}} list')
    here = os.path.abspath(os.getcwd())
    out = []
    for n, e in enumerate(checks, 1):
        wd = e.get("workdir") if isinstance(e, dict) else None
        if not isinstance(wd, str) or not os.path.isabs(wd):
            out.append((None, f"{path}: entry {n} has no absolute workdir"))
            continue
        if os.path.commonpath([here, os.path.abspath(wd)]) != here:
            continue
        bad = [k for k in e if k == "config" or not re.fullmatch(r"[a-z][a-z-]*", k)]
        if bad:
            out.append((None, f"{path}: entry {n}: not an option: {bad[0]!r}"))
            continue
        argv = []
        for k, v in e.items():
            for x in v if isinstance(v, list) else [v]:
                if x is True:
                    argv.append(f"--{k}")
                elif x is not False:
                    argv += [f"--{k}", str(x)]
        out.append((argv, None))
    return out


def cmd_check(a):
    if (a.config is None) == (a.session is None):
        raise Fail(2, "check takes --session or --config")
    if a.config is None:
        code, line = check(a, a.container)
        print(line)
        return code
    p = argparse.ArgumentParser(prog="heartbeat.py", allow_abbrev=False)
    one = check_parser(p.add_subparsers(dest="cmd"))
    worst = 0
    for argv, why in entries(a.config):
        if why:
            print(why)
            worst = 2
            continue
        try:
            c = one.parse_args(argv)
        except SystemExit:
            print(f"{a.config}: an entry it refuses: {' '.join(argv)}")
            worst = 2
            continue
        if c.session is None:
            print(f"{a.config}: an entry without a session")
            worst = 2
            continue
        try:
            code, line = check(c, a.container)
        except Exception as e:  # one entry must not stop the others
            code = 1
            line = f"{c.session}: FAILED {type(e).__name__}: {one_line(e)}"
        print(line)
        worst = max(worst, code)
    return worst


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="heartbeat.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        allow_abbrev=False,
    )
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--container", default=DEFAULT_CONTAINER)
    g.add_argument("--local", action="store_true")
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
    check_parser(sub)
    a = ap.parse_args(argv)
    if a.local:
        a.container = None
    try:
        return {
            "create": cmd_create,
            "list": cmd_list,
            "delete": cmd_delete,
            "check": cmd_check,
        }[a.cmd](a)
    except Fail as e:
        print(f"heartbeat.py: {e}", file=sys.stderr)
        return e.code


if __name__ == "__main__":
    sys.exit(main())
