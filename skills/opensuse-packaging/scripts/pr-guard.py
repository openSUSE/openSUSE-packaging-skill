#!/usr/bin/env python3
"""pr-guard.py -- harness guard for pool/ pull requests on src.opensuse.org.

Reads one tool-call event on stdin and refuses (exit 2) a call that would open,
update or merge a pool/ PR outside pool-pr.sh, merge any src.opensuse.org PR
(tea, git-obs, a merge or approve by geectl's pull-request leaves in program
code or a written script, a merge URL on pool, or elsewhere an API call that does not
provably only read; gh is not judged) but the user's own devel PR (the agent's own
tea, immediate git-obs or geectl --no-forward command, alone in its call, in a clone at
the PR head whose tree gate.sh stamped GREEN with the review's PASS and a GREEN
build, under the default login and instance: a PR the account
opened, open, onto the default branch of the organisation Factory's devel project
syncs from, a package autoforward-gate.sh would call ELIGIBLE, no review requested
or asking for changes, the base branch's required approvals given), push to a branch that heads an open pool
PR (where git runs and where a GIT_DIR or GIT_WORK_TREE assigned on git itself
places it; any other setting of those, GIT_COMMON_DIR or GIT_CONFIG* in the
call, any variable set by a name not written out, or a nameref, allexport, an
arithmetic context, xargs or an env given a word only the shell knows refuses
the push) or over HTTPS to src.opensuse.org (SSH carries the login), write a
target-gate.sh stamp or into the skill's state directory (gate.sh's stamps;
only the pinned gate.sh writes there; in a call that names that directory,
any write the guard cannot place), post a comment, review or request message
with a line or list item that starts with "merge ok" or "@group : approve",
run a geectl local-build build or chroot for an architecture the host does not
run natively (emulated), file a request against the
scmsync'd openSUSE:Backports:SLE-16.x projects, file a live submit
request from a home: project straight to openSUSE:Factory (or a project below it),
file a submit request to a project other than the package's devel project in
Factory's _meta, or into an _aggregate or a _link of another project,
file a submit request from a home subproject that does not have OBS delete
its branch once accepted, a live one from outside home: that does (geectl
0.3.0 files with cleanup by default; 0.3.1 refuses that itself, but a host may
still run 0.3.0; one whose source is unknown asks), or from a home branch whose package links to a
project other than the target (a link within the branch's own project
passes), file a request without --description (and --changes-entry), or
commit without -m, where geectl opens an editor and hangs, run a tea write
verb with an option tea does not have or in a form that opens tea's prompts
(a create with no option, a PR's interactive review), run a .sh file
with Python or a .py file with a shell, wait in fixed sleeps of a minute or
more in all (not in the Monitor tool, a background call or a script the call
runs), file a request
whose message is too long (over 160 characters of prose, which
is every line but a "- " list item; a list line over 100; over 1000 in all),
carries a work note for the user (build, sweep, gate or review status, the
session's tools), only says it forwards, or cannot be read, open a PR with tea or
git-obs, on any repository, whose title or description breaks the same rules
(the title one headline), write into a *:Update or *:Maintenance:* project outside
home: (a geectl commit, or any other geectl write) or one it cannot place, or
geectl commit in a git-backed checkout (its sources come from git, by pull
request). It refuses
the accept of a request someone else filed (or one it cannot read) and git-obs
pr review approve unless incoming-review.sh recorded PASS or FIXABLE for that
request's source and target srcmd5, or for the PR head its commit option
names, into Factory's devel project of a package the user maintains and may
move unattended: then it asks, showing the review and the facts it checked
again (the one accept that asks with no review: a request Admin filed, OBS's
cleanup, with delete actions only, each on a project below the user's own
branches namespace that no open submit request comes from); a submit to
openSUSE:Factory that an accepted FIXABLE review may hold
when a review record or a lookup it needs cannot be read; incoming-review.sh's
record option outside the
incoming-review agent (an argument it cannot read there counts on the agent's
own command line); any accept, approval, comment, decline, close, revoke or
supersede from the incoming-review or changes-review agent; and in the
incoming-review agent, every call judged, whatever parses or runs a
submission: the rpm family by name or through a link (rpmlint too), quilt
setup, geectl local-build (build, chroot, wipe), a local-build service run, precommit or
spec-cleaner, changelog generate, gate.sh, target-gate.sh and the skill's other scripts that parse a
spec, run a service or build, and any shell text naming PATH, BASH_ENV, ENV=, PS4, the hash builtin,
a nameref, allexport, an arithmetic context or a shell's rc file (brace-expanded too), setting a
variable by a name not written out, running a command word only the shell knows or sourcing a file,
since the guard looks names up on its own PATH; and a write, move or
delete of the installed guard (~/.claude/hooks), Claude Code's settings (a
.claude/settings.json or settings.local.json anywhere) or the opencode plugins
(~/.config/opencode/plugins), which the user changes by hand, a tree into
~/.claude or ~/.config/opencode included; and a command that moves a trusted
skill checkout's pin (in it: an update-ref of origin's remote-tracking refs, a
fetch or pull whose refspec writes them, a remote add, set-url, rename or
removal of origin, a remote.origin.* or url.* config write, a write into those
refs, packed-refs or its git config) or plants, moves or removes one, or writes
into its scripts/ (the skill locations under ~/.claude/skills and
~/.agents/skills, PR_GUARD_SKILL_DIR, and their link targets). A command run through fakeroot,
strace, ltrace, unshare, flock, taskset, chrt, prlimit, systemd-run, nsenter,
setpriv or script is judged as itself; a wrapper is one by a bare name or an
ELF or Mach-O binary, and a script named like one is read. A -h/--help
call of osc, tea, git-obs, git or geectl is not judged, and a refusal redacts the
credentials it would echo. Its rules live in _pr_guard.py beside it, read only
once a call matches the prefilter.

The agent's own commands (not the scripts or program code they run) are also
refused when they read a credential file (tea's, geectl's, osc's, gh's, netrc,
git's credential stores, osc's cookie jar, an MCP server's api-key, the
opencode server's service.json, a process's /proc environ, a file a geectl
login variable names) other than by listing it (geectl config import-oscrc,
which reads osc's itself and keeps no password, runs), print geectl's logins
from the environment (a dump of it: env or printenv with no command or name,
export or declare listing, a bare set; a login variable through printenv, echo
or printf), set or run an askpass program, run one of the tools' own secret
printers (gh auth, tea login helper/edit, git-obs login list, git credential
helpers, secret-tool, geectl remote create-token),
put a credential on an HTTP tool's, tea api's or git-obs api's command line,
or call the OBS or Gitea API with curl, wget or HTTPie instead of geectl or
git-obs.
Gitea reads through `git-obs -G src.opensuse.org -q api` stand: no typed
geectl leaf reads a file from Gitea, so the review machinery reads raw
files, trees and blobs, and the issue comments and PRs its review derives
from, through those six calls.

Some calls are left to the user instead (exit 0 with the hook's "ask"
decision on stdout; a refusal anywhere in the call still wins): a comment or
review posted with geectl, tea or git-obs (a close carrying one included; a tea
comment with no subcommand and no body also says how to read them), or
an API write to OBS or Gitea comments or reviews (gh, on GitHub, is not
judged; a comment on an OBS request the user filed runs, and so does one on
a request someone else filed whose every target package the user maintains
when its text's sha256 is the one its incoming review recorded, and a tea
comment on a src.opensuse.org issue or PR the user opened, or, with the same
review, one in a repository they maintain outside pool, as the call's only
command naming the src.opensuse.org login and a literal owner/name
repository); a submit to openSUSE:Factory while devel still holds the files an accepted FIXABLE
review saw and openSUSE:Factory does not; a live accept by geectl's request leaf that does not switch the forward off,
or a live merge of an obs: reference by its pull-request leaf, which forward the package
themselves; an accept or approve of a
request the user filed by geectl's request or pull-request leaf, or its change-state or change-review-state to accepted
of one, or a submit to
openSUSE:Factory from a devel project, unless autoforward-gate.sh would call the package ELIGIBLE
(no reviewer, the user's package or an unowned one in a project they maintain, Factory's devel
project; for a project kept in git, its project git's _maintainership.json and workflow.config
Reviewers), and every decline; a revoke, supersede or reopen of a request someone else filed (a
submit superseding it too), or its accept with geectl's force option, and a close, reopen or edit
(tea's issues verbs too) of, or an API write to, a PR someone else opened; a geectl commit of a
checkout whose files match no GREEN
gate.sh run (or of a whole project checkout, or one whose index, which geectl
commits, differs from its files); a submit request whose source
files match no GREEN gate.sh run with the change review's PASS and a GREEN
build recorded (named or not: a request file without a target, whose source the
guard still judges, or one whose source it cannot tell); a review recorded with gate.sh from a call the event names no
changes-review agent for (agent_type: the harness sets it, the model cannot), or
gate.sh arguments it cannot read where that review option could stand; a
recursive rm, or a find -delete with no name test, of two or more geectl
checkouts at once (one per rm passes); a live geectl gitea cleanup-forks, and
a live run of a geectl leaf the guard does not know. A commit after the call writes into its
checkout, and a submit after a write that can change what OBS holds (a
commit, a script, a write into a checkout), are refused: the agent splits the
call. A failed lookup there asks too, and so does an eval or trap string it cannot
read (a substitution, a variable the call does not set); a trap's command is
judged as running last, and with any & or coproc in the call every write counts
as running before a commit. A command word only the shell knows asks when its
arguments start a judged tool or a runner; program code that runs geectl itself
(python3 -c) is not asked.

A command line is judged one parsed command at a time, so what a command only
carries -- a commit message, a grep pattern, an echo -- is not read as a
command. Program text is read whole: every script a command runs (its path
expanded from what the call assigns, $PWD, $TMPDIR, $HOME and globs), inline
code (-c, -e, an eval or trap string), and text fed to a shell or interpreter
(heredoc, here-string, < FILE, a pipe from echo, printf or cat). A script the
same call writes is not run: its content is not known yet. The scripts in the
skill checkout's scripts/ run unread only when run by a path in that directory
(a link from elsewhere is read), while nothing untracked lies there (but
__pycache__) and every file scripts/ tracks is byte-identical to its blob at the pinned ref (as merged,
not as edited locally), with no environment change but TMPDIR, LC_ALL, LANG,
NO_COLOR and CHANGES_AUTHOR.

Usage: pr-guard.py < EVENT
  EVENT  the Claude Code PreToolUse JSON: {"tool_name", "cwd", "tool_input":
         {"command"} or {"file_path", "content" | "new_string"}, "agent_type"};
         the opencode plugin maps its tool arguments (2.x: and its agent) into
         the same shape.

Environment:
  PR_GUARD_SKILL_DIR  the skill checkout (default ~/.claude/skills/opensuse-packaging,
                      then ~/.agents/skills/opensuse-packaging)
  PR_GUARD_PIN_REF    the ref the skill's scripts must match to run unread
                      (default refs/remotes/origin/main)
  PR_GUARD_ARCH       the native architecture (default: this machine's)
  PR_GUARD_PULLS_DIR  offline stand-in for the open-PR lookup, for tests: <repo>.json
                      holds the Gitea response, a missing file reads as a 404
  PR_GUARD_META_DIR   offline stand-in for the submit-target lookups, for tests:
                      <pkg>.xml is Factory's _meta, src/<prj>/<pkg>.xml the
                      target's source listing, api/<path, /?&= as _> any other
                      GET ("@ERR" fails it); a missing file reads as a 404
  PR_GUARD_OBS_USER   the OBS account the asks judge (default: geectl config show)

A call that matches nothing guarded is allowed without a lookup. Once one
matches, anything the guard cannot establish -- a remote, branch or repository
held in a variable, a failed PR lookup or lookups past 40 s in all (under the
hook's 60 s timeout), an unreadable script or stdin program, a script path it
cannot expand, a malformed event, a missing _pr_guard.py -- refuses the call.

Exit: 0 = allowed (an ask prints the hook's JSON on stdout) · 2 = refused,
reason on stderr
"""

# Only what the prefilter needs is loaded up front: most calls stop at it, and
# must cost little more than the interpreter's start.
import json
import os
import re
import signal
import sys

# No match, no analysis -- so the prefilter may only skip a call the rules would
# let through; tests/test-pr-guard.sh checks that over every fixture event. The
# opencode plugins carry a verbatim copy so they spawn this guard only on a
# match; the suite compares them. Any path matches, because a file a command
# runs is where a POST hides; so does anything that can name a path or a
# program without one: ~, .., a variable, a substitution, $'...', cd; and the
# names the credential rules need where no path shows (gh, a netrc, curl -u,
# geectl's login variables, a dump of the environment);
# the recorder of contributor reviews, by its name alone from PATH; and the words
# that move a skill checkout's pin or plant one (origin, update-ref, insteadOf,
# mv, cp, ln, mkdir, rsync, clone, init, replace, symbolic-ref, config, remote,
# fetch, pull).
PREFILTER = re.compile(
    r"\/|~|\.\.|\x60|\$[{A-Za-z_@*('\x22]|tea\b|git-obs|\bobs\b|src\.opensuse\.org|\bpush\b"
    r"|\b(?:geectl|osc|python[0-9.]*|bash|sh|zsh|dash|ksh|node|perl|source|env|uv|eval|cd|pushd|sleep|rm|find)\b|-delete\b"
    r"|(?:^|[\s;&|(])\.\s|\bsend-pack\b|\btarget-gate\b|\bincoming-review\b"
    r"|\borigin\b|\bupdate-ref\b|[Ii][Nn][Ss][Tt][Ee][Aa][Dd][Oo][Ff]|\b(?:mv|cp|ln|mkdir|rsync|clone|init|replace|symbolic-ref|config|remote|fetch|pull)\b"
    r"|\bgh\b|credential|secret-tool|netrc|oscrc|[Aa][Ss][Kk][Pp][Aa][Ss][Ss]"
    r"|[Aa]uthorization|\b(?:curl|wget|xhs?|https?)\b"
    r"|\bprintenv\b|GEECTL_|(?:^|[\s;&|(])(?:set|export|declare|typeset|readonly)(?:[ \t]+-[px]+)*[ \t]*(?:$|[;&|)\n])"
)
# A call run inside a directory of credential files, or in one above them, is
# judged whatever it says: a bare `.` or a relative name reaches them from there.
CRED_DIR = re.compile(
    r"/\.(?:config/(?:tea|geectl|gh|git|mcp-[^/]*)|local/state/(?:opencode)|ssh)(?:/|$)"
)
CRED_HOMES = (
    "/.config/tea",
    "/.config/geectl",
    "/.config/gh",
    "/.local/state/opencode",
    "/.config/mcp-",
    "/.ssh",
)
ANSI_C = re.compile(r"\$'((?:[^'\\]|\\.)*)'")
ESCAPE = re.compile(
    r"\\(x[0-9a-fA-F]{1,2}|u[0-9a-fA-F]{1,4}|U[0-9a-fA-F]{1,8}|[0-7]{1,3}|.)"
)
# Claude Code runs a call unjudged when it kills the hook at its 60 s timeout:
# a call not decided by then is refused instead.
DEADLINE = 50


def unquoted(text):
    """text as the shell joins its words: line continuations joined, $'...'
    decoded, then quotes and backslashes dropped (o''sc, "osc", \\osc,
    o\\<newline>sc and $'\\x6fsc' all read osc). The opencode plugin carries
    the same function."""

    def esc(m):
        e = m.group(1)
        if e[0] in "xuU" and len(e) > 1:
            return chr(min(int(e[1:], 16), 0x10FFFF))
        return chr(int(e, 8)) if e[0] in "01234567" else e

    text = text.replace("\\\n", "")
    text = ANSI_C.sub(lambda m: ESCAPE.sub(esc, m.group(1)), text)
    return re.sub(r"[\"'\\]", "", text)


# A call run inside the stamp directory, or the skill's state directory (gate.sh's
# stamps), is judged whatever it says. In pieces: the guard reads this file too
# when a call runs it.
STAMP_DIR = "target-" + "gate"
STATE_DIR = re.compile(r"/\.local/+st" + r"ate/+opensuse-packaging(?:/|$)")


def text_of(ev):
    """What the prefilter reads: the command, or the file and what goes in it."""
    inp = ev.get("tool_input") if isinstance(ev, dict) else None
    if not isinstance(inp, dict):
        return None
    if isinstance(inp.get("command"), str):
        return inp["command"]
    if isinstance(inp.get("file_path"), str):
        body = inp.get("content", inp.get("new_string"))
        return inp["file_path"] + "\n" + (body if isinstance(body, str) else "")
    return None


def watched(cwd):
    """A cwd the call is judged in whatever it says: the stamp or state
    directory, a directory of credential files, or one above them -- as written
    or resolved, as the rules place it (a symlink, a leading //)."""
    if not isinstance(cwd, str) or not cwd:
        return False
    home = os.path.expanduser("~")
    homes = {home.rstrip("/"), os.path.realpath(home).rstrip("/")}
    for d in (cwd, os.path.realpath(cwd)):
        top = os.path.normpath(d).rstrip("/") + "/"
        if (
            STAMP_DIR in d
            or STATE_DIR.search(d)
            or CRED_DIR.search(d)
            or any((h + r + "/").startswith(top) for h in homes for r in CRED_HOMES)
        ):
            return True
    return False


# The agent that reviews a contributor's submission as text: each of its calls is
# judged, since a bare rpmspec, rpmbuild or quilt names no path.
READER = "incoming-review"


def skip(ev, text):
    """True when the rules cannot refuse the call: no prefilter match, and no
    call of the incoming-review agent."""
    cwd = ev.get("cwd") if isinstance(ev, dict) else None
    reader = isinstance(ev, dict) and ev.get("agent_type") == READER
    return text is None or not (
        PREFILTER.search(text)
        or PREFILTER.search(unquoted(text))
        or watched(cwd)
        or reader
    )


class Late(BaseException):
    """The deadline: not an OSError, as TimeoutError is, so no handler in the
    rules takes it for a failed read and judges on."""


def late(*_):
    raise Late


def rules():
    """_pr_guard.py, compiled from its source: no bytecode cache to trust."""
    path = os.path.join(os.path.dirname(os.path.realpath(__file__)), "_pr_guard.py")
    with open(path, encoding="utf-8") as fh:
        code = compile(fh.read(), path, "exec")
    mod = {"__name__": "_pr_guard", "__file__": path}
    exec(code, mod)
    return mod


def main(argv):
    if argv[1:2] in (["-h"], ["--help"]):
        print(__doc__.strip())
        return 0
    if len(argv) > 1:
        sys.stderr.write("usage: pr-guard.py < EVENT (see --help)\n")
        return 2
    signal.signal(signal.SIGALRM, late)
    signal.alarm(DEADLINE)
    raw = sys.stdin.buffer.read().decode("utf-8", "replace")
    try:
        ev = json.loads(raw)
        text = text_of(ev)
    except ValueError:
        ev, text = None, raw
    if skip(ev, text):
        return 0
    mod = {}
    try:
        if ev is None:
            raise ValueError("the event is not JSON")
        mod = rules()
        why = mod["judge"](ev)
    except Exception as e:  # fail closed: the call matched a guarded pattern
        why = "pr-guard: BLOCKED [undecided] a guarded pattern matched but the guard "
        try:
            why += mod.get("redact", str)(f"failed ({type(e).__name__}: {e}), ")
        except Exception:
            why += "failed, "
        why += "so the call is refused."
    if why and getattr(why, "ask", False):  # the harness asks the user
        out = {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "ask",
                "permissionDecisionReason": str(why),
            }
        }
        print(json.dumps(out))
        return 0
    if why:
        sys.stderr.write(why + "\n")
        return 2
    return 0


if __name__ == "__main__":
    try:
        try:
            code = main(sys.argv)
        finally:
            signal.alarm(0)
    except Late:
        sys.stderr.write(
            f"pr-guard: BLOCKED [undecided] no verdict within {DEADLINE} s, "
            "so the call is refused.\n"
        )
        code = 2
    except Exception as e:  # never exit 1: Claude Code would run the call
        sys.stderr.write(
            f"pr-guard: BLOCKED [undecided] the guard failed ({type(e).__name__}), "
            "so the call is refused.\n"
        )
        code = 2
    sys.exit(code)
