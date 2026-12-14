"""The skill container's opencode server, from the host or from inside.

Shared by heartbeat.py and token-use.py: one API call through
`podman exec <container> opencode api`, which has the server password already,
or, with no container, through `opencode api` itself, inside the container;
and the child sessions of a session. Not directly runnable.
"""

import json
import re
import subprocess
import urllib.parse

SERVER = "http://127.0.0.1:4096"
DEFAULT_CONTAINER = "opensuse-packaging-work-agent"
SID = re.compile(r"ses_[A-Za-z0-9]+")


class Fail(Exception):
    def __init__(self, code, msg, status=None, text=""):
        super().__init__(msg)
        self.code = code
        self.status = status
        self.text = text


def api(container, method, path, body=None, server=SERVER):
    """The server's JSON answer to one API call; Fail on an HTTP error (exit 1),
    no answer or an answer that is not JSON (exit 2). A container of None
    runs opencode api here."""
    script = f'opencode api {method} "$0" --server "$1"'
    if body is not None:
        script += ' -d "$(cat)"'
    cmd = ["sh", "-c", script, path, server]
    if container is not None:
        cmd = (
            ["podman", "exec"]
            + (["-i"] if body is not None else [])
            + [container, *cmd]
        )
    try:
        r = subprocess.run(
            cmd,
            input=None if body is None else json.dumps(body),
            capture_output=True,
            text=True,
            timeout=120,
        )
    except (OSError, subprocess.SubprocessError) as e:
        raise Fail(2, f"cannot run {cmd[0]}: {e}") from None
    # opencode api prints the body on stdout and "HTTP <code> ..." on stderr.
    text = r.stdout.strip()
    m = re.search(r"^HTTP (\d{3})\b", r.stderr or "", re.M)
    status = int(m.group(1)) if m else (200 if r.returncode == 0 else None)
    if status is None:
        raise Fail(
            2,
            f"no answer from the server in {container or 'this container'}: "
            f"{(r.stderr or text).strip()[:300]}",
        )
    if status >= 400:
        raise Fail(1, f"{method} {path}: HTTP {status}: {text[:300]}", status, text)
    try:
        return json.loads(text) if text else {}
    except ValueError:
        raise Fail(2, f"{method} {path}: not JSON: {text[:300]}") from None


def pages(container, path, server=SERVER):
    """Every item of a listing the server pages with cursor.next."""
    out, cursor, seen = [], None, set()
    sep = "&" if "?" in path else "?"
    while True:
        q = path
        if cursor:
            q += sep + "cursor=" + urllib.parse.quote(str(cursor), safe="")
        d = api(container, "GET", q, server=server)
        data = d.get("data") if isinstance(d, dict) else None
        if not isinstance(data, list):
            raise Fail(2, f"GET {q}: no data list in the answer")
        out += data
        cursor = (d.get("cursor") or {}).get("next")
        if not cursor or not data or cursor in seen:
            return out
        seen.add(cursor)


def settled(container, path, server=SERVER, tries=5):
    """A listing read until two reads in a row hold the same ids: the server
    pages by last update, so a session updated mid-read can fall between pages."""
    last = None
    for _ in range(tries):
        items = pages(container, path, server)
        ids = {i.get("id") if isinstance(i, dict) else None for i in items}
        if ids == last:
            return items
        last = ids
    raise Fail(2, f"GET {path}: the listing did not settle in {tries} reads")


def children(container, sid, server=SERVER, settle=False):
    """A session's child sessions, every page."""
    path = f"/api/session?parentID={sid}&limit=200"
    kids = (settled if settle else pages)(container, path, server)
    if not all(isinstance(k, dict) for k in kids):
        raise Fail(2, f"GET {path}: a child entry is not an object")
    return [k for k in kids if SID.fullmatch(str(k.get("id")))]
