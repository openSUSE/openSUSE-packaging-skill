#!/bin/bash
# The commit/SR gate chain as ONE tool call: the SR target, the tracked files
# (geectl working copies), no copy of a skill script, the parse-time code the specs add
# (parse-surface), source_validator, factory-auto's
# URL check (download_files), the spec as rpm parses it (rpmspec -P), %prep
# (rpmbuild -bp, without --build-log), spec-cleaner, `geectl changelog validate`,
# changes-guard.sh, a one-Legal-Review-Notice-per-License
# check, the spec header, terse spec comments, the patch tags, a new .changes
# entry for a changed tree, each run unpiped with its exit code read directly, then
# one VERDICT line. Five separate calls cost five provider steps and five result
# blocks that ride along in context for the rest of the session; this costs one.
# The adversarial change review (agents/changes-review.md) still follows — it is
# a judgement, not a check, and stays outside this script.
# changes-range.py runs as a note that is never red: the versions the new
# .changes entries describe that the target's .changes already does.
#
# Usage: gate.sh [DIR] [--entries N] [--amend-top AUTHOR] [--squash-mine AUTHOR] [--rewrap-mine AUTHOR] [--target PRJ[/PKG]]
#                [--git-base REF] [--build-log FILE] [--cleaner-deviation REASON]
#                [--no-entry REASON] [--full]
#        gate.sh [DIR] --review FILE
#        gate.sh [DIR] --show
#        gate.sh [DIR] --obs-build [--repos REGEX] [--arches REGEX] [--target PRJ[/PKG]]
#   DIR          package checkout (default .)
#   --entries N  entries the submission adds vs the target (`geectl changelog
#                validate`, default 1); a header or order
#                finding (entry-sequence) validate makes in an older entry, or a file-level or
#                end-of-file one a run over the target's files (read from OBS;
#                for a working copy of the target itself, only while OBS still
#                holds the revision it was checked out at and a .spec or .changes
#                differs from it; a finding committed before further edits is excused)
#                has too, is printed as pre-existing, not judged; so is an
#                .obscpio/.obsinfo files-referenced-in-spec that run has for the previous Version's
#                file name (an obs_scm bump renames the archive)
#                (so is an older entry that differs from the target's
#                only by blank lines trimmed at the end of the file and
#                malformed headers of old entries repaired, as
#                changes-guard.sh checks them)
#   --amend-top  the .changes top entry is yours and still unaccepted (changes-guard)
#   --squash-mine  the new top entry folds the run of your own unaccepted entries
#                under it into one, when the user asks for it (changes-guard)
#   --rewrap-mine  an older entry of yours Factory lacks may be rewrapped, format
#                only (changes-guard); only when the target is Factory's devel
#                project, so Factory is where the change goes next
#   --target     the SR target (default: Factory's devel project, devel-of.sh; for a
#                link into another openSUSE:/SUSE: project, that maintenance
#                project; for a package Factory lacks, the link origin, else the
#                checkout's own project). A geectl working copy whose link origin (its
#                own project when it is no link) is not the target is red: its
#                .changes history is not the target's (sr#1392134). A forward to
#                openSUSE:Factory from Factory's devel project is fine.
#                changes-guard then compares against the target's .changes and
#                `geectl changelog validate` its patch mentions
#   --git-base   git checkout: the target's ref for `geectl changelog validate`
#                and patch-tags
#                (a fork PR's upstream is the pushed fork branch, which compares clean),
#                and the tree --entries takes file-level findings against: a ref
#                that already holds the change excuses them
#   --build-log  also run build-summary.sh on this local-build log, in any form
#                build-summary.sh takes (verdict only). Red unless it is a build
#                of this tree: a spec of the checkout, its source RPM of the
#                spec's name and version, started after the last change to any
#                file but a .changes (with no spec: its recipe is the
#                checkout's); a _multibuild package passes it once per build,
#                the base package and each flavor. GREEN records them as the
#                tree's build. Without it (and without --obs-build) %prep runs
#                here: rpmbuild -bp --nodeps in a bwrap sandbox (no network,
#                only /usr and /etc of the host, a HOME of its own, the checkout
#                read-only, only a scratch dir under /var/tmp writable), a pass
#                cached per spec and sources; red when it fails or passes 900 s,
#                or when bwrap fails to start for another reason than missing
#                user namespaces; UNKNOWN but not red without bwrap or user
#                namespaces, when /var/tmp lacks the room, or when %prep stops
#                on what a BuildRequires missing here would bring
#   --cleaner-deviation  the spec-cleaner diff left is a documented deviation
#                (references/spec-cleaner.md "Checking a spec file"): name it.
#                The gate passes, prints the reason and keeps the diff for the
#                change review, which judges every hunk of it
#   --no-entry   the change adds no .changes entry on purpose (the user said so,
#                or it is cosmetic, a comment-only cleanup): name why. The
#                changes-entry gate passes, and the verdict and the stamp carry
#                the reason for the change review; never with openSUSE:Factory as
#                the target (factory-auto declines "No changelog"), nor a failed
#                lookup
#   --full       print every gate's complete output (default: last 12 lines each;
#                full output is always saved under $TMPDIR/gate-<pkg>/)
#   --review FILE  record the change review instead of running the gates: FILE's
#                first non-empty line starts with PASS and names "tree <key12>",
#                the tree the last GREEN run printed (a scmsync checkout's or a
#                geectl working copy's git rev-parse HEAD^{tree} too); needs that GREEN run
#   --show       print the stamp instead of running the gates, read-only: the
#                recorded tree and whether the checkout still is that tree, the
#                gate verdict, the recorded build (log or OBS: repos, Tumbleweed
#                green, pre-existing reds) and the review; exit 0 when the stamp
#                is of the current tree, 3 when there is none or it is another's
#   --obs-build  record OBS's build of the committed tree instead (gate 1 in
#                OBS-ONLY mode): `geectl build verdict` judges it — the judged
#                repo/arch/flavor (Tumbleweed on x86_64 and aarch64, Leap 16 too
#                only for a Leap target, see --target; any other repo/arch a
#                note, never red or pending), a red the
#                link origin has too (the same code; unresolvable: the same
#                missing capabilities) PRE-EXISTING, one still building, scheduled
#                or built from older sources PENDING (beside a green one too) —
#                and this keeps a PRE-EXISTING one on a repo/arch --repos or
#                --arches names only for the origin's same detail, judges one
#                the origin has no build of as a red geectl leaves; a failed one,
#                like each green build, counts only once its log (read from byte 0)
#                and job show the current sources (unknown or older sources:
#                PENDING; no job of a link, an unreadable log: UNKNOWN), and a
#                payload of another shape is UNKNOWN. A red geectl
#                leaves is compared too, with the link origin, else the stamp's
#                target when another package, else --target: the same code
#                there is PRE-EXISTING, so is a red on a repo/arch the
#                reference has never built on (no succeeded job in its history;
#                an unreadable history stays red), and one on a repo it lacks
#                (Factory has no Leap 16) when the stamp names a devel project
#                that has it too; one the reference disables is not judged.
#                Never excused: a repo/arch the reference builds green, one
#                --repos or --arches names, a name the change adds. With every
#                red excused, the build results are judged whole. It records a
#                GREEN verdict in the stamp, after build-summary.sh reads each
#                green log GREEN. A red build drops the tree's recorded build.
#                The stamp records the repos judged, the green ones --repos
#                added, whether a Tumbleweed build succeeded, and the
#                PRE-EXISTING ones
#   --repos REGEX  with --obs-build: also judge the repos whose name matches
#                (re.search), when the user says another target matters
#   --arches REGEX  with --obs-build: also judge the arches that match
#   --target PRJ[/PKG]  with --obs-build: the package a red is compared with when
#                the checkout has no link and its stamp names no other
#                package (a branch whose _link was removed); another
#                project than the checkout's. Leap 16 is judged only
#                when it or the stamp's target is a Leap, Backports, SLFO/SUSE
#                or Maintenance project (the stamp's build "scope":
#                factory+leap16); for any other target, devel or Factory, a
#                Leap red is a note: every Leap entry left unjudged, any
#                state, is kept in the stamp's leap_notes (scope: factory)
# Parsing a spec runs its %(...), Lua and the files it includes as you, and %prep
# runs the package's code. Both run in a sandbox of /usr/bin/bwrap: no network,
# only /usr and /etc of the host, HOME=/tmp/home, the checkout read-only, a
# fresh directory (a copy of the spec, %prep's scratch) the only place to write,
# no environment but PATH=/usr/bin:/bin, the locale and HOME. Without bwrap, or
# where it is denied user namespaces (a container), the specs parse unsandboxed,
# as before, and rpmspec says so, while %prep does not run; any other failure to
# start it is red, and nothing parses. parse-surface lists the parse-time code a spec adds over
# openSUSE:Factory/<pkg>'s (_parse_scan.py: %(, %{lua:, %{expand:, %include,
# %{load:, %% and the forms that rebuild one), as information, never red; a
# lookup that fails says the comparison was not possible. A contributor's
# submission is read as text only until the user's go to accept it
# (references/untrusted-content.md "The two sharp local-execution vectors").
# Entry: a tree that differs from the target needs a .changes top entry the
# target lacks (factory-auto: "No changelog"), and one Factory lacks too when
# the target is Factory's devel project; --amend-top and --squash-mine take an
# entry Factory lacks, --no-entry REASON none.
# Stamp (geectl working copies): a GREEN run records the tree it judged, a
# sha256 over the md5 and name of every file the commit would send (no _link,
# no _service:*), in ~/.local/state/opensuse-packaging/gate/obs/<pkg>/<prj>.json;
# a red run deletes it. Beside the tree it records the stamp identity, the
# expansion the tree key cannot see: source_revs {<package>: <expanded srcmd5>}
# when a bracket capture (plain, expanded, plain, expanded list-files reads,
# the plain listing itself naming the expanded identity for a link or service,
# service_error and link_error null) proves OBS holds this exact tree, else {}
# with the reason printed — a tree not yet committed has no identity, commit it
# and rerun gate.sh or --obs-build; gitea_head_sha is the synced commit of a
# git-backed working copy, else null. --review and --obs-build capture the
# identity when it becomes provable and never erase a proven one on a failed
# capture; a GREEN rerun captures afresh, never carries it. A rerun of the
# same tree keeps its review and build;
# a tree that differs only in *.changes keeps the build, never the review. Nothing tracked (a fresh working copy before
# geectl add) is red and stamps nothing, and --review refuses it. A git-backed
# working copy (a package OBS syncs from git, geectl.backend "git") takes no
# geectl commit: a change goes by git PR. Its tree is the files OBS lists, the
# ones a forward would send, stamped only while the checkout holds each with
# OBS's md5 (but _scmsync.obsinfo and build.specials.obscpio, which OBS makes)
# and no other, its git HEAD is the commit OBS synced, no assume-unchanged or
# skip-worktree flag hides a file, and git sees nothing untracked, ignored or
# changed; --review and --obs-build then work as in any working copy. An
# OBS-native working copy (a git repository, its project and package in git
# config geectl.*) stamps the files git tracks, with the working copy's md5;
# --review accepts a PASS line naming that tree or the git tree (git rev-parse
# HEAD^{tree}), and --obs-build works as in any working copy.
# Exit: 0 = every gate green (--review, --obs-build: recorded), 1 = at least one
#       red (VERDICT names them; --review: the verdict file is not a PASS of this
#       tree; --obs-build: a red build, OBS holds other files, a lookup failed,
#       or QUEUED-STUCK / BLOCKED-UPSTREAM — never file, the recorded build stays),
#       2 = usage, or DIR is not a package checkout (no *.spec, no geectl working copy),
#       3 = --review, --obs-build: no GREEN gate run of the current tree,
#       4 = --obs-build: a judged build still building, scheduled or built
#       from older sources: wait with `geectl build verdict`, then rerun.
set -uo pipefail
unset GATE_SANDBOX   # set below, only when a sandbox starts
# Only the absolute entries of PATH: in the checkout an empty, . or relative one
# would run a file planted there instead of the host's tool.
abs=""; rest="$PATH:"
while [ -n "$rest" ]; do
  case ${rest%%:*} in /*) abs+=${abs:+:}${rest%%:*} ;; esac
  rest=${rest#*:}
done
export PATH=$abs
HERE="$(cd "$(dirname "$0")" && pwd)"
# Its Python reads and writes no __pycache__ beside the scripts: a directory under
# /dev/null cannot exist, so no compiled module can be planted there either.
export PYTHONPYCACHEPREFIX=/dev/null/opensuse-packaging
# bwrap, and the env and timeout that start it, from the system alone, never
# ones found on PATH
BWRAP=/usr/bin/bwrap
ENVCMD=/usr/bin/env TIMEOUTCMD=/usr/bin/timeout
read -r -d '' PY <<'PYEOF'
import calendar
import difflib
import glob
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import tempfile
import sys
import time
import xml.etree.ElementTree as ET


def listing_file(path):
    """A geectl list-files JSON payload as {name: md5}. None when it cannot
    be read."""
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except OSError:
        return None
    try:
        payload = json.loads(text)
    except ValueError:
        return None
    return {f.get("name"): f.get("md5") for f in payload.get("files", [])}


def geectl_json(args):
    """A geectl JSON read: the parsed payload, or None on any failure."""
    try:
        p = subprocess.run(["geectl", *args, "--format", "json"], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if p.returncode != 0:
        return None
    try:
        return json.loads(p.stdout or "{}")
    except ValueError:
        return None


DIGEST = re.compile(r"[0-9a-fA-F]{32}")


def _listing_identity(payload, prj, pkg, expand):
    """One list-files payload read for the stamp identity, or None when it is
    malformed or carries an error: the coordinates, the srcmd5, the files as
    {name: md5}, the link/service identity legs, and whether the expansion
    floats (a _link, a _service or a _service:* entry, or any identity leg
    named). A leg an older geectl does not report reads as null."""
    if not isinstance(payload, dict):
        return None
    if payload.get("project") != prj or payload.get("package") != pkg:
        return None
    if payload.get("rev") is not None or payload.get("expand", expand) is not expand or payload.get("include_deleted", False):
        return None
    srcmd5 = payload.get("srcmd5")
    if not isinstance(srcmd5, str) or not DIGEST.fullmatch(srcmd5):
        return None
    if payload.get("link_error") is not None or payload.get("service_error") is not None:
        return None
    if payload.get("service_code") not in (None, "succeeded"):
        return None
    legs = {}
    for name in ("link_lsrcmd5", "link_xsrcmd5", "service_lsrcmd5", "service_xsrcmd5"):
        value = payload.get(name)
        if value is not None and not (isinstance(value, str) and DIGEST.fullmatch(value)):
            return None
        legs[name] = value.lower() if value else None
    entries = payload.get("files")
    if not isinstance(entries, list):
        return None
    files = {}
    for entry in entries:
        if not isinstance(entry, dict):
            return None
        name, md5 = entry.get("name"), entry.get("md5")
        if not isinstance(name, str) or not name or "/" in name or name in files:
            return None
        if not isinstance(md5, str) or not DIGEST.fullmatch(md5):
            return None
        files[name] = md5.lower()
    floats = (any(n == "_link" or n == "_service" or n.startswith("_service:") for n in files)
              or payload.get("service_code") is not None
              or any(legs.values()))
    return {"srcmd5": srcmd5.lower(), "files": files, "floats": floats, **legs}


def capture_identity(prj, pkg, fm):
    """({pkg: expanded srcmd5}, "") when OBS provably holds the stamped tree
    fm as that expansion, else ({}, why). The capture brackets the expanded
    read between plain reads and repeats both: the plain listing's own srcmd5
    is the unexpanded revision, so a link retarget or service rerun leaves it
    standing while the expansion moves, and only an identity the plain
    listing itself names (link_xsrcmd5 / service_xsrcmd5, a digest) can see a
    move before the first expanded read. Every binding leg must name the
    plain revision and every expanded-identity leg the final expanded srcmd5,
    so a link and a service naming distinct stages prove no identity. The
    expanded files, but _link and _service:*, must be the stamped tree
    exactly: an uncommitted tree, a moved source and a failed or malformed
    read all stamp no identity, never a guessed one. The first failed read
    stops the capture; nothing is retried."""
    if any(not isinstance(m, str) or not DIGEST.fullmatch(m) for m in fm.values()):
        return {}, "the stamped tree has a file with no content to bind"
    reads = []
    for expand in (False, True, False, True):
        args = ["remote", "list-files", prj, pkg] + (["--expand"] if expand else [])
        payload = geectl_json(args)
        if payload is None:
            return {}, "cannot read %s/%s through geectl (list-files%s)" % (
                prj, pkg, " --expand" if expand else "")
        ident = _listing_identity(payload, prj, pkg, expand)
        if ident is None:
            return {}, "the %s listing of %s/%s is malformed or carries an error" % (
                "expanded" if expand else "plain", prj, pkg)
        reads.append(ident)
    plain, expanded, plain2, expanded2 = reads
    if plain != plain2 or expanded != expanded2:
        return {}, "%s/%s moved during the capture" % (prj, pkg)
    plain_src, exp_src = plain["srcmd5"], expanded["srcmd5"]
    for read in (plain, expanded):
        for leg in ("link_lsrcmd5", "service_lsrcmd5"):
            if read[leg] is not None and read[leg] != plain_src:
                return {}, "the expansion of %s/%s belongs to another revision" % (prj, pkg)
    if (expanded["link_lsrcmd5"] is None and expanded["service_lsrcmd5"] is None
            and exp_src != plain_src):
        return {}, "the expanded listing of %s/%s binds to no revision" % (prj, pkg)
    if (plain["floats"] or expanded["floats"]) and not (
            plain["link_xsrcmd5"] or plain["service_xsrcmd5"]):
        return {}, "the plain listing of %s/%s names no expanded identity" % (prj, pkg)
    for read in (plain, expanded):
        for leg in ("link_xsrcmd5", "service_xsrcmd5"):
            if read[leg] is not None and read[leg] != exp_src:
                return {}, "the listings of %s/%s name two expanded identities" % (prj, pkg)
    held = {n: m for n, m in expanded["files"].items()
            if n != "_link" and not n.startswith("_service:")}
    if held != {n: m.lower() for n, m in fm.items()}:
        return {}, ("OBS does not hold this tree as %s/%s yet"
                    " (commit it, then rerun gate.sh or --obs-build)" % (prj, pkg))
    return {pkg: exp_src}, ""


def identity_note(revs, head, why=None):
    parts = ["%s=%s" % (k, revs[k]) for k in sorted(revs or {})]
    if head:
        parts.append("gitea %s" % head)
    if parts:
        return "stamp identity: " + "; ".join(parts)
    return "stamp identity: none" + (" (%s)" % why if why else " recorded")


def refresh_identity(st, d, prj, pkg, fm):
    """Capture the stamp identity into st when it is provable now; a failed
    capture keeps a proven identity and fills a legacy stamp's fields."""
    revs = {}
    if isinstance(prj, str) and prj and isinstance(pkg, str) and pkg and isinstance(fm, dict):
        revs, _why = capture_identity(prj, pkg, fm)
    if revs:
        st["source_revs"] = revs
    elif not isinstance(st.get("source_revs"), dict):
        st["source_revs"] = {}
    head = SCM_HEAD[-1] if backend(d) == "git" and SCM_HEAD else None
    if head:
        st["gitea_head_sha"] = head
    elif "gitea_head_sha" not in st:
        st["gitea_head_sha"] = None


def _raw_files(prj, pkg, rev=None, payload=None):
    """(files, link_tag, branch) of prj/pkg at rev: files as a {name: md5}
    dict, the _link element's text when the listing carries one, else None,
    and whether that link carries a <branch/> patch. None on any failure."""
    if payload is None:
        cmd = ["remote", "list-files", prj, pkg]
        if rev is not None:
            cmd += ["--rev", str(rev)]
        payload = geectl_json(cmd)
    if payload is None:
        return None
    files = {f.get("name"): f.get("md5") for f in payload.get("files", [])}
    tag, branch = None, False
    if "_link" in files:
        try:
            p = subprocess.run(["geectl", "remote", "cat", prj, pkg, "_link", "--format", "text"],
                               capture_output=True, text=True, timeout=60)
            text = p.stdout if p.returncode == 0 else None
        except (OSError, subprocess.TimeoutExpired):
            text = None
        if text is None:
            return None
        m = re.search(r"<link\b[^>]*>", text)
        tag = m.group(0) if m else ""
        branch = bool(re.search(r"<branch\s*/>", text))
    return files, tag, branch


def remote_files(prj, pkg, rev=None, first=None):
    """The expanded files of prj/pkg (at revision rev) as {name: md5}, or
    None on any failure. list-files never expands a link, so a listing that
    carries _link is resolved by hand: the _link names its target (and pin),
    the target's listing at that revision is the expanded one, and local
    files overlay it. A branch link (a <branch/> patch and a baserev) merges
    three ways as OBS does: a file the branch changed, added or removed
    against the target at baserev is the branch's, any other the target's.
    A link with its own _service is the exception: its service results are
    in neither listing."""
    raw = _raw_files(prj, pkg, rev, payload=first)
    if raw is None:
        return None
    files, tag, branch = raw
    depth = 0
    while tag is not None and depth < 5:
        depth += 1

        def attr(name, _tag=tag):
            mm = re.search(rf'\b{name}="([^"]*)"', _tag)
            return mm.group(1) if mm else ""

        # a _link that names no project or package keeps the linking one's
        tprj, tpkg, trev = attr("project") or prj, attr("package") or pkg, attr("rev")
        baserev = attr("baserev") if branch else ""
        traw = _raw_files(tprj, tpkg, trev or None)
        if traw is None:
            return None
        tfiles, tag, branch = traw
        prj, pkg = tprj, tpkg
        merged = {n: m for n, m in tfiles.items() if n != "_link"}
        own = {n: m for n, m in files.items() if n != "_link"}
        if baserev:
            braw = _raw_files(tprj, tpkg, baserev)
            if braw is None:
                return None
            base = braw[0]
            for n in (set(base) | set(own)) - {"_link"}:
                if own.get(n) != base.get(n):
                    merged.pop(n, None)
            merged.update({n: m for n, m in own.items() if m != base.get(n)})
        else:
            merged.update(own)
        files = merged
    if tag is not None:
        return None
    return files


def listing(d, prj, pkg):
    # the expanded listing geectl reads: {name: md5}, or None
    return remote_files(prj, pkg)


def link(d, prj, pkg):
    payload = geectl_json(["remote", "link-target", prj, pkg])
    if payload is None:
        return 2
    tgt = payload.get("target") or {}
    if tgt.get("project"):
        print("%s/%s" % (tgt.get("project"), tgt.get("package") or pkg))
    return 0


def md5(path):
    h = hashlib.md5()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


# what OBS adds to the files of a package it syncs from git
SCM_MADE = {"_scmsync.obsinfo", "build.specials.obscpio"}
SCM_WHY = []
SCM_TREE = []  # the synced commit's git tree, once scm_stray() found nothing past it
SCM_HEAD = []  # the synced commit itself, the stamp's gitea_head_sha


def scm_stray(d, prj, pkg, local, remote):
    # What in git-backed checkout d is not the commit OBS synced, which a
    # build of the tree still copies in: HEAD must be the commit
    # _scmsync.obsinfo names (the one remote lists), no index flag may hide
    # a file from git, and git must see nothing untracked, ignored or
    # changed (but the top-level files the md5 check holds to OBS's).
    # "" when none, else why
    def note(why):
        return "note: no tree to stamp: %s; a change goes by git PR, and once OBS synced it, geectl update and rerun" % why
    p = subprocess.run(["geectl", "remote", "cat", prj, pkg, "_scmsync.obsinfo", "--format", "text"],
                       capture_output=True)
    if p.returncode != 0:
        err = (p.stderr.decode("utf-8", "replace").strip().splitlines()
               or ["geectl exited %d" % p.returncode])[-1][:160]
        return "UNKNOWN: cannot read the commit OBS synced for %s/%s: %s" % (prj, pkg, err)
    if hashlib.md5(p.stdout).hexdigest() != remote.get("_scmsync.obsinfo"):
        return ("UNKNOWN: the _scmsync.obsinfo read is not the one OBS lists for %s/%s:"
                " the listing changed, rerun" % (prj, pkg))
    synced = [ln.split(":", 1)[1].strip() for ln in p.stdout.decode("utf-8", "replace").splitlines()
              if ln.startswith("commit:")]
    # git replace would let the synced commit read as another commit's tree
    env = dict(os.environ, GIT_NO_REPLACE_OBJECTS="1")
    g = subprocess.run(["git", "rev-parse", "HEAD"], cwd=d, capture_output=True, text=True, env=env)
    head = g.stdout.strip() if g.returncode == 0 else ""
    if not synced or not head or synced[0].lower() != head.lower():
        return note("the checkout is at %s, OBS synced %s/%s at %s"
                    % (head[:12] or "no commit", prj, pkg, (synced or ["no commit"])[0][:12]))
    tree = subprocess.run(["git", "rev-parse", "--verify", "-q", head + "^{tree}"],
                          cwd=d, capture_output=True, text=True, env=env)
    if tree.returncode != 0:
        return "UNKNOWN: git cannot read the tree of %s in %s" % (head[:12], d)
    # assume-unchanged (a lowercase tag) and skip-worktree (S) hide an edit from git status
    ls = subprocess.run(["git", "ls-files", "-v", "--", "."],
                        cwd=d, capture_output=True, text=True, env=env)
    if ls.returncode != 0:
        return "UNKNOWN: git ls-files failed in %s" % d
    odd = [ln[2:] for ln in ls.stdout.splitlines() if not ln.startswith("H ")]
    if odd:
        return note("git's index hides changes to %s (assume-unchanged or skip-worktree)"
                    % ", ".join(odd[:4]))
    st = subprocess.run(["git", "status", "--porcelain", "--untracked-files=all", "--ignored",
                         "--", "."], cwd=d, capture_output=True, text=True, env=env)
    if st.returncode != 0:
        return "UNKNOWN: git status failed in %s" % d
    odd = [ln[3:] for ln in st.stdout.splitlines() if not (ln[:3] == "!! " and ln[3:] in local)]
    if odd:
        return note("git sees what the commit lacks: %s" % ", ".join(odd[:4]))
    SCM_TREE.append(tree.stdout.strip())
    if re.fullmatch(r"[0-9a-fA-F]{40}", head):
        SCM_HEAD.append(head.lower())
    return ""


def scm(d, prj, pkg):
    # A git-backed working copy (a package OBS syncs from git, geectl.backend
    # "git"): its tree is the files OBS lists, once the checkout holds each
    # with OBS's md5 (but what OBS makes), no other, and nothing past the
    # commit OBS synced (scm_stray()); else None, and why in SCM_WHY
    SCM_HEAD.clear()
    remote = listing(d, prj, pkg)
    if remote is None:
        SCM_WHY.append("UNKNOWN: cannot read the files OBS lists for %s/%s" % (prj, pkg))
        return None
    remote = {n: m for n, m in remote.items()
              if n != "_link" and not (n or "").startswith("_service:")}
    local = {n for n in os.listdir(d) if not n.startswith(".")
             and os.path.isfile(os.path.join(d, n)) and not os.path.islink(os.path.join(d, n))}
    odd = sorted((set(remote) - SCM_MADE) ^ local)
    odd += [n for n in sorted(local & set(remote)) if md5(os.path.join(d, n)) != remote[n]]
    if odd:
        SCM_WHY.append("note: no tree to stamp: OBS lists other files for %s/%s than this checkout"
                       " holds (%s); a change goes by git PR, and once OBS synced it, geectl update and rerun"
                       % (prj, pkg, ", ".join(odd[:4])))
        return None
    stray = scm_stray(d, prj, pkg, local, remote)
    if stray:
        SCM_WHY.append(stray)
        return None
    return remote


def gitwc(d, prj, pkg):
    # An OBS-native working copy's files: the ones git tracks, with the
    # working copy's md5; the stamp is over the working copy as it is. Its
    # git tree goes to SCM_TREE, so --review accepts a PASS line naming it,
    # as for a git-backed working copy. OBS packages hold no subdirectories,
    # so only top-level files count.
    env = dict(os.environ, GIT_NO_REPLACE_OBJECTS="1")
    ls = subprocess.run(["git", "ls-files"], cwd=d, capture_output=True, text=True, env=env)
    if ls.returncode != 0:
        SCM_WHY.append("UNKNOWN: git ls-files failed in %s" % d)
        return None
    tree = subprocess.run(["git", "rev-parse", "--verify", "-q", "HEAD^{tree}"],
                          cwd=d, capture_output=True, text=True, env=env)
    if tree.returncode == 0:
        SCM_TREE.append(tree.stdout.strip())
    out = {}
    for n in sorted(x for x in ls.stdout.splitlines()
                    if x and "/" not in x and x != "_link" and not x.startswith("_service:")):
        h = hashlib.md5()
        try:
            with open(os.path.join(d, n), "rb") as fh:
                for chunk in iter(lambda: fh.read(1 << 20), b""):
                    h.update(chunk)
            out[n] = h.hexdigest()
        except OSError:
            out[n] = "-"
    return out


def backend(d):
    # the working copy's backend from git config (obs|git), "" when unset
    try:
        p = subprocess.run(["git", "config", "--get", "geectl.backend"], cwd=d,
                           capture_output=True, text=True)
    except OSError:
        return ""
    return p.stdout.strip() if p.returncode == 0 else ""


def files(d):
    # the files the commit would send, with the working copy's md5; in a
    # git-backed working copy (geectl.backend "git") the ones OBS lists
    # (scm()); in an OBS-native working copy the ones git tracks (gitwc())
    if not os.path.lexists(os.path.join(d, ".git")):
        return None
    env = dict(os.environ, GIT_NO_REPLACE_OBJECTS="1")
    try:
        prj = subprocess.run(["git", "config", "--get", "geectl.project"], cwd=d,
                             capture_output=True, text=True, env=env).stdout.strip()
        pkg = subprocess.run(["git", "config", "--get", "geectl.package"], cwd=d,
                             capture_output=True, text=True, env=env).stdout.strip()
    except OSError:
        prj = pkg = ""
    if not prj or not pkg:
        SCM_WHY.append("note: no tree to stamp: no geectl.project/geectl.package"
                       " in git config — not a geectl working copy")
        return None
    if backend(d) == "git":
        return scm(d, prj, pkg)
    return gitwc(d, prj, pkg)


def key(fm):
    return hashlib.sha256("".join("%s  %s\n" % (m, n) for n, m in sorted(fm.items())).encode()).hexdigest()


def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
    except (OSError, ValueError):
        return None
    return d if isinstance(d, dict) else None


def save(path, d):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = "%s.%d.tmp" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(d, fh, indent=1, sort_keys=True)
        fh.write("\n")
    os.replace(tmp, path)


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def present(fm):
    # a missing file ("-") has no content for the key to bind
    return {n: m for n, m in fm.items() if m != "-"}


def tracked(d):
    fm = files(d)
    if fm is None and SCM_WHY:
        print(SCM_WHY[-1])
        return 1 if SCM_WHY[-1].startswith("UNKNOWN") else 0
    if fm is None:
        print("note: no geectl working copy, no tree to stamp")
        return 0
    if not present(fm):
        print("nothing to stamp: no tracked files (geectl add the package files first)")
        return 1
    if backend(d) == "git":
        print("OK: %d file(s), the ones OBS lists; a change goes by git PR, never geectl commit" % len(fm))
        return 0
    # geectl commit sends the index, the gates read the working copy: a stamp
    # of one is no verdict on the other, and pr-guard refuses that commit.
    env = dict(os.environ, GIT_NO_REPLACE_OBJECTS="1")
    git_ = ["git", "-c", "core.quotepath=off"]
    diff = subprocess.run(git_ + ["diff", "--name-status", "-z", "--relative", "--", "."], cwd=d,
                          capture_output=True, text=True, env=env)
    flags = subprocess.run(git_ + ["ls-files", "-v", "-z", "--", "."], cwd=d,
                           capture_output=True, text=True, env=env)
    if diff.returncode != 0 or flags.returncode != 0:
        print("UNKNOWN: git diff or git ls-files failed in %s" % d)
        return 1
    hidden = [e[2:] for e in flags.stdout.split("\0") if e and not e.startswith("H ")]
    if hidden:
        print("RED: %s carries an index flag or an unmerged entry (assume-unchanged,"
              " skip-worktree, a conflict): clear it, stage the file, then rerun gate.sh"
              % " ".join(hidden))
        return 1
    f = diff.stdout.split("\0")
    pairs = list(zip(f[0::2], f[1::2]))
    gone = [n for s, n in pairs if s == "D"]
    edited = [n for s, n in pairs if s != "D"]
    if pairs:
        fix = ["geectl add %s --live" % " ".join(edited)] if edited else []
        fix += ["geectl rm %s --live" % " ".join(gone)] if gone else []
        print("RED: %s changed but not staged; geectl commit sends the staged files: %s,"
              " then rerun gate.sh" % (" ".join(n for _, n in pairs), " and ".join(fix)))
        return 1
    print("OK: %d file(s), the ones git tracks; a change goes by geectl commit" % len(fm))
    return 0


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def changelog_only(old, new):
    # only *.changes differ: nothing that builds changed
    return (isinstance(old, dict) and set(old) == set(new)
            and all(old[n] == new[n] for n in old if not n.endswith(".changes")))


def build_note(st):
    b = st.get("build") if isinstance(st.get("build"), dict) else {}
    if b.get("carried"):
        return "build: carried from tree %s, only .changes changed since" % b["carried"]
    if b.get("kind") == "obs":
        return "build: OBS, sources %s" % (b.get("srcmd5") or "?")[:12]
    if b.get("kind") == "log":
        more = len(b.get("logs") or [1]) - 1
        return "build: %s%s" % (b.get("log"), " and %d more" % more if more > 0 else "")
    return ("build: none recorded for this tree; geectl request file asks for one (gate.sh's own --build-log LOG,"
            " or --obs-build once OBS built the commit)")


STARTED = re.compile(r'started "build ([^"]+)" at (.+?)\.?\s*$')
RECIPE = re.compile(r'(?:finished|failed) "build ([^"]+)"')
WROTE_SRPM = re.compile(r"Wrote: \S*/SRPMS/(\S+?)\.(?:no)?src\.rpm\b")


def log_facts(log):
    # (the spec it built, when it started, its source RPM's n-v-r)
    recipe, started, srpm = None, None, None
    with open(log, encoding="utf-8", errors="replace") as fh:
        for ln in fh:
            m = STARTED.search(ln)
            if m:
                recipe, started = m.group(1), m.group(2)
            m = RECIPE.search(ln)
            if m:
                recipe = m.group(1)
            m = srpm is None and WROTE_SRPM.search(ln)
            if m:
                srpm = m.group(1)
    when = None
    if started:
        try:
            when = calendar.timegm(time.strptime(" ".join(started.split()), "%a %b %d %H:%M:%S UTC %Y"))
        except ValueError:
            pass
    return recipe, when if when is not None else os.path.getmtime(log), srpm


def flavors(d):
    try:
        root = ET.parse(os.path.join(d, "_multibuild")).getroot()
    except FileNotFoundError:
        return []
    except (OSError, ET.ParseError):
        return None
    return [e.text.strip() for e in root.iter() if e.tag in ("package", "flavor") and (e.text or "").strip()]


def name_fits(n, names):
    # n starts with a spelling of Name up to what only a build knows (a macro
    # left unexpanded, the flavor); one that starts with that, any n fits
    return any(not p or n.startswith(p) for p in (re.split(r"%|@BUILD_FLAVOR@", x)[0] for x in names))


def buildlogs(d, *logs):
    # Whether GREEN logs are builds of this tree: a spec of it, the source RPM
    # of its name (any flavor's) and version, started after the newest file
    # but a .changes; one per build of a _multibuild, the base package unless
    # the spec excludes it. With no spec (kiwi, Dockerfile) there is no source
    # RPM: the recipe must be a file of the checkout.
    want, excluded = {}, False
    for spec in sorted(os.listdir(d)):
        if spec.endswith(".spec"):
            lines = read_lines(os.path.join(d, spec))
            vals = spec_values(lines)
            names = set().union(*(expansions(x, vals) for x in vals.get("name") or [""]))
            versions = set().union(*(expansions(x, vals) for x in vals.get("version") or [""]))
            want[spec] = (names, versions)
            excluded = excluded or base_excluded(lines, vals)
    fm = files(d)
    names = [n for n in fm if fm[n] != "-"] if fm is not None else list(want)
    stamps = [(os.path.getmtime(os.path.join(d, n)), n) for n in names
              if not n.endswith(".changes") and os.path.isfile(os.path.join(d, n))]
    newest = max(stamps, default=(0, ""))
    bad, seen, srpms = [], set(), set()
    for log in logs:
        recipe, start, srpm = log_facts(log)
        seen.add(sha256(log))
        if not want:
            if recipe and not os.path.isfile(os.path.join(d, recipe)):
                bad.append("%s built %s, which this checkout does not have" % (log, recipe))
                continue
        elif recipe and recipe not in want:
            bad.append("%s built %s, not this checkout's %s" % (log, recipe, ", ".join(want)))
            continue
        elif not srpm:
            bad.append("%s names no source RPM it wrote (Wrote: …/SRPMS/…src.rpm): not known to be a build of this tree" % log)
            continue
        else:
            parts = srpm.rsplit("-", 2)
            n, v = (parts[0], parts[1]) if len(parts) == 3 else (srpm, "")
            srpms.add(n)
            mine = [nv for spec, nv in want.items() if not recipe or spec == recipe]
            if not any(name_fits(n, ns) and any("%" in x or x == v for x in vs) for ns, vs in mine):
                said = "; ".join("%s %s" % ("|".join(sorted(ns)), "|".join(sorted(vs))) for ns, vs in mine)
                bad.append("%s built %s, the spec says %s" % (log, srpm, said))
        if newest[0] > start + 1:
            bad.append("%s changed after %s started: rebuild" % (newest[1], log))
    fl = flavors(d)
    if fl is None:
        bad.append("_multibuild: cannot read it")
    elif fl:
        need = ([] if excluded else ["the base package"]) + fl
        varies = any(len(ns) > 1 for ns, _ in want.values())
        got, what = (len(srpms), "distinct source RPM(s)") if varies else (len(seen), "distinct build log(s)")
        if got < len(need):
            bad.append("a _multibuild package: %d build(s) (%s), %d %s: pass --build-log once per build"
                       % (len(need), ", ".join(need), got, what))
    for b in bad:
        print("RED: " + b)
    if not bad:
        print("OK: %d log(s), each a build of this tree" % len(logs))
    return 1 if bad else 0


def stamp(path, d, prj, pkg, target, *logs):
    fm = files(d)
    if fm is None or not present(fm):
        return 1
    revs, why = capture_identity(prj, pkg, fm)
    head = SCM_HEAD[-1] if backend(d) == "git" and SCM_HEAD else None
    st = {"project": prj, "package": pkg, "target": target, "tree": key(fm),
          "files": fm, "verdict": "GREEN", "time": now(),
          "source_revs": revs, "gitea_head_sha": head}
    if os.environ.get("GATE_NO_ENTRY"):  # the change review sees why the change adds no entry
        st["no_entry"] = os.environ["GATE_NO_ENTRY"]
    old = load(path)
    if old and old.get("tree") == st["tree"]:
        # A rerun of the same tree keeps its review and build.
        for k in ("review", "build"):
            if old.get(k):
                st[k] = old[k]
    elif old and changelog_only(old.get("files"), fm):
        # A changelog builds nothing: its build stands, never its review.
        for k in ("build",):
            if isinstance(old.get(k), dict):
                st[k] = dict(old[k], carried=old.get("tree", "")[:12])
    if logs:
        st["build"] = {"verdict": "GREEN", "kind": "log", "log": logs[0], "logs": list(logs),
                       "sha256": [sha256(x) for x in logs], "time": now()}
    save(path, st)
    print(st["tree"])
    print(build_note(st))
    print(identity_note(revs, head, why))
    return 0


def review(path, d, fpath):
    fm = files(d)
    if fm is not None and not present(fm):
        st = load(path)
        # only a stamp of no content: another tree's may still match OBS's copy
        if st and isinstance(st.get("files"), dict) and not present(st["files"]):
            os.remove(path)
        add = "geectl add the package files first"
        print("VERDICT: NO GATE — nothing to review: no tracked files (%s)" % add)
        return 3
    t = key(fm) if fm is not None else ""
    st = load(path)
    if SCM_WHY:
        print(SCM_WHY[-1])
    if not st or st.get("verdict") != "GREEN" or not t or st.get("tree") != t:
        print("VERDICT: NO GATE — no GREEN gate run of tree %s: run gate.sh, then --review" % (t[:12] or "?"))
        return 3
    try:
        with open(fpath, "rb") as fh:
            raw = fh.read()
    except OSError as e:
        print("VERDICT: REFUSED — cannot read %s: %s" % (fpath, e.strerror))
        return 2
    lines = [ln.strip() for ln in raw.decode("utf-8", "replace").splitlines() if ln.strip()]
    first = lines[0] if lines else ""
    # Only the verdict line binds: a body may quote the target's or an older tree.
    trees = re.findall(r"\btree ([0-9a-f]{12,})\b", first)
    bad = None
    if not re.match(r"PASS\b", first):
        bad = "review verdict is '%s', not PASS" % first[:40]
    elif not trees:
        bad = "the PASS line names no 'tree <key12>'"
    else:
        # a working copy's git tree (HEAD^{tree}) is the same tree as the gate's
        gt = SCM_TREE[-1] if fm is not None and SCM_TREE else ""
        wrong = sorted({x for x in trees if not t.startswith(x) and not (gt and gt.startswith(x))})
        if wrong:
            bad = "review names tree %s, the checkout is tree %s" % (wrong[0][:12], t[:12])
    if bad:
        if st.pop("review", None) is not None:
            save(path, st)
        print("VERDICT: RED — " + bad)
        return 1
    st["review"] = {"verdict": "PASS", "sha256": hashlib.sha256(raw).hexdigest(), "time": now()}
    refresh_identity(st, d, st.get("project"), st.get("package"), fm)
    save(path, st)
    print("VERDICT: GREEN — review PASS recorded for tree %s of %s/%s" % (t[:12], st.get("project"), st.get("package")))
    return 0



def show(path, d):
    # read-only: what the stamp holds, against the checkout's tree now
    os.environ["GIT_OPTIONAL_LOCKS"] = "0"  # git status may refresh the index
    fm = files(d)
    if fm is None and SCM_WHY:
        print(SCM_WHY[-1])
    t = key(fm) if fm is not None and present(fm) else ""
    st = load(path)
    if not st:
        print("STAMP: none for this working copy; current tree %s" % (t[:12] or "?"))
        return 3
    rec = st.get("tree") or ""
    same = bool(t) and rec == t
    print("STAMP: %s/%s, target %s" % (st.get("project"), st.get("package"), st.get("target") or "?"))
    print("tree: %s %s (current %s)" % (rec[:12] or "?", "matches" if same else "DIFFERS", t[:12] or "?"))
    print("gate: %s at %s" % (st.get("verdict"), st.get("time")))
    if st.get("no_entry"):
        print("no entry: %s" % st["no_entry"])
    print(build_note(st))
    revs = st.get("source_revs") if isinstance(st.get("source_revs"), dict) else {}
    print(identity_note(revs, st.get("gitea_head_sha")))
    b = st.get("build") if isinstance(st.get("build"), dict) else {}
    if b.get("kind") == "obs":
        print("build repos: %s; tumbleweed green: %s; pre-existing: %s"
              % (", ".join(b.get("repos") or []) or "-", b.get("factory"), b.get("preexisting") or "-"))
    r = st.get("review") if isinstance(st.get("review"), dict) else {}
    print("review: %s" % ("%s at %s" % (r.get("verdict"), r.get("time")) if r else "none recorded"))
    return 0 if same else 3

SRCMD5 = re.compile(r"Building \S+ for project '[^']*' repository '[^']*' arch '[^']*' srcmd5 '([0-9a-f]+)'")


def geectl_verdict(prj, pkg, flags):
    """(rc, stdout, err) of `geectl build verdict`: the leaf judges the build
    over the gate's scope and waits on the event bus to the deadline. Its
    deadline timeout (rc 5) still carries a PENDING payload, which geectl_run
    cannot report, so this keeps the rc."""
    try:
        r = subprocess.run(["geectl", "build", "verdict", prj, pkg, *flags,
                            "--event-bus", "--deadline-secs", "80", "--format", "json"],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           text=True, timeout=900)
    except (OSError, subprocess.TimeoutExpired) as e:
        return -1, "", type(e).__name__
    if r.returncode and r.returncode != 5:
        return r.returncode, r.stdout, (r.stderr.strip().splitlines()
                                        or ["geectl exited %d" % r.returncode])[-1][:160]
    return r.returncode, r.stdout, None


def geectl_run(args, out=None):
    # (stdout, None), or (None, what failed): a failed lookup is never a verdict
    if "--format" not in args:
        args = [*args, "--format", "json"]
    try:
        p = subprocess.run(["geectl", *args], stdout=out or subprocess.PIPE, stderr=subprocess.PIPE,
                           text=True, timeout=900)
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, type(e).__name__
    if p.returncode:
        return None, (p.stderr.strip().splitlines() or ["geectl exited %d" % p.returncode])[-1][:160]
    return ("" if out else p.stdout), None
# OBS build results codes: what is not built here, and what is still on its way
SKIPPED = {"disabled", "excluded"}
WAITING = {"scheduled", "building", "blocked", "finished", "signing", "dispatching"}
REDS = {"failed", "unresolvable", "broken"}
MISSING = re.compile(r"nothing provides\s+(\S+?)(?:,|\s|$)")


def same_missing(a, b):
    """Whether two unresolvable details miss the same capability names, whatever
    their version tokens and wording; a detail naming none matches only itself."""
    na, nb = set(MISSING.findall(a or "")), set(MISSING.findall(b or ""))
    return na == nb if na and nb else (a or "") == (b or "")


def same_red(code, mine, there, theirs, named):
    """Whether a red (code, details mine) is the one the reference has (code
    there, details theirs): the same code, an unresolvable for the same missing
    names, or the same detail where the user named the repo/arch."""
    return code in REDS and there == code and (
        code != "unresolvable" or (mine or "") == (theirs or "") or not named and same_missing(mine, theirs))


class Unreadable(Exception):
    """A read the verdict cannot do without: never a verdict of its own."""


def link_bound(prj, pkg, origin):
    """The newest commit time a linked package's expanded sources can depend
    on: the link's own last commit, or the target's too when the link follows
    it (no rev pin in its _link). None when it cannot be told."""
    def log_time(p, k):
        text, _ = geectl_run(["remote", "package-log", p, k, "--limit", "1"])
        try:
            entries = json.loads(text).get("entries", []) if text else []
            return int(entries[0].get("time") or 0) if entries else 0
        except (ValueError, TypeError, AttributeError):
            return 0
    link_time = log_time(prj, pkg)
    text, _ = geectl_run(["remote", "cat", prj, pkg, "_link", "--format", "text"])
    pin = None
    if text:
        m = re.search(r"<link\b[^>]*>", text)
        if m:
            mm = re.search(r'\brev="([^"]*)"', m.group(0))
            pin = mm.group(1) if mm else None
    if pin:
        return link_time or None
    bound = max(link_time, log_time(origin[0], origin[1]))
    return bound or None


def cell(label):
    """(repo, arch, flavor suffix) of a verdict label repo/arch[:flavor]."""
    repo, _, rest = label.partition("/")
    arch, colon, flavor = rest.partition(":")
    return repo, arch, colon + flavor


def results_of(prj, pkg):
    """(`geectl build results` payload of pkg and its flavors, None), or (None, what failed)."""
    text, err = geectl_run(["build", "results", prj, "--package", pkg, "--multibuild"])
    try:
        res = json.loads(text) if text else None
    except ValueError:
        res = None
    return (res, None) if isinstance(res, dict) else (None, err or "unparseable")


def details(res, pkg):
    """{(repo, arch, flavor suffix): details} of pkg in a build results payload."""
    out = {}
    for r in (res or {}).get("results", []):
        for s in r.get("statuses", []):
            name = s.get("package") or ""
            if name == pkg or name.startswith(pkg + ":"):
                out[(r.get("repository"), r.get("arch"), name[len(pkg):])] = s.get("details") or ""
    return out


def obsbuild(path, d, prj, pkg, tmp, outdir, summary, repos="", arches="", given=""):
    # a recorder over `geectl build verdict`: the leaf judges the build (the
    # judged scope, PENDING, the event-bus wake-up); this re-reads each red it
    # excused or left against the references below, and records a GREEN verdict
    # in the stamp after build-summary.sh reads each green log GREEN.
    # _obs_scope.py describes the judged scope, for the stamp's
    # factory/others/added and the link origin.
    sys.path.insert(0, os.path.dirname(os.path.abspath(summary)))
    import _obs_scope as scope

    rx = {}
    for opt, v in (("--repos", repos), ("--arches", arches)):
        try:
            rx[opt] = re.compile(v) if v else None
        except re.error as e:
            print("gate.sh: %s %r: %s" % (opt, v, e), file=sys.stderr)
            return 2
    extra, wide = rx["--repos"], rx["--arches"]
    fm = files(d)
    t = key(fm) if fm is not None and present(fm) else ""
    st = load(path)
    if SCM_WHY:
        print(SCM_WHY[-1])
    if not t or not st or st.get("verdict") != "GREEN" or st.get("tree") != t:
        print("VERDICT: NO GATE — no GREEN gate run of tree %s: run gate.sh before the commit, then --obs-build" % (t[:12] or "?"))
        return 3
    who = "%s/%s" % (prj, pkg)
    # the current sources: the package log's srcmd5, and whether the package
    # is a link (its log's srcmd5 is the link's own, not the expanded one no
    # typed leaf reports)
    text, err = geectl_run(["remote", "package-log", prj, pkg, "--limit", "1"])
    try:
        log = json.loads(text) if text else None
    except ValueError:
        log = None
    entries = log.get("entries", []) if isinstance(log, dict) else []
    srcmd5 = entries[0].get("srcmd5") if entries else None
    if not srcmd5:
        print("VERDICT: UNKNOWN — cannot read the sources of %s: %s" % (who, err or "no srcmd5 in the package log"))
        return 1
    text, err = geectl_run(["remote", "link-target", prj, pkg])
    try:
        target = json.loads(text) if text else None
    except ValueError:
        target = None
    if target is None:
        print("VERDICT: UNKNOWN — cannot read the link of %s: %s" % (who, err or "unparseable"))
        return 1
    origin = scope.origin(target, pkg)
    linked = bool(origin)
    if linked:
        srcmd5 = None
    # Leap 16 is judged only when the stamp's target or --target is a Leap
    # target; for devel or Factory a Leap red is a note. A link origin wins the
    # stamp's target as the reference, never the user's --target
    gp = given.split("/")[0]
    leap = scope.leap_target((st.get("target") or "").split("/")[0]) or scope.leap_target(gp)
    remote = listing(d, prj, pkg)
    if remote is None:
        print("VERDICT: UNKNOWN — cannot read the files OBS lists for %s" % who)
        return 1
    remote = {n: m for n, m in remote.items()
              if n != "_link" and not (n or "").startswith("_service:")}
    mine = st.get("files") if isinstance(st.get("files"), dict) else {}
    if remote != mine:
        odd = sorted(n for n in set(remote) | set(mine) if remote.get(n) != mine.get(n))
        print("VERDICT: RED — OBS holds other files than tree %s (%s): commit this tree, or gate the one OBS holds"
              % (t[:12], ", ".join(odd[:4])))
        return 1

    def red(why):
        cur = load(path)  # as it is now: a review may have been recorded meanwhile
        if cur and cur.get("tree") == t and cur.pop("build", None) is not None:
            save(path, cur)
        print("VERDICT: RED — %s: %s" % (who, why))
        return 1

    def unknown(why):
        print("VERDICT: UNKNOWN — %s: %s; the recorded build stays" % (who, why))
        return 1

    # the wait takes the gate's scope: the leaf wakes on the event bus between polls
    flags = ([] if leap else ["--target", "openSUSE:Factory"]) + \
        [w for opt, v in (("--repos", repos), ("--arches", arches)) if v for w in (opt, v)]
    hint = " ".join([prj, pkg] + ([] if leap else ["--target", "openSUSE:Factory"]) +
                    [w for opt, v in (("--repos", repos), ("--arches", arches)) if v
                     for w in (opt, shlex.quote(v))] + ["--event-bus"])

    def pending(why):
        print("VERDICT: PENDING — %s sources %s: %s; wait with `geectl build verdict %s`, then rerun"
              % (who, srcmd5[:12] if srcmd5 else "(linked)", why, hint))
        return 4

    rc, out, err = geectl_verdict(prj, pkg, flags)
    try:
        payload = json.loads(out) if out else None
    except ValueError:
        payload = None
    if not isinstance(payload, dict):
        if rc == 5:
            return pending("still building after the deadline")
        return unknown("cannot read the build verdict of %s: %s" % (who, err or "unparseable"))
    verdict = payload.get("verdict")
    line = payload.get("line") or ""
    # a payload of another shape than geectl's is not read as a verdict
    shape = {"green": str, "red": dict, "pending": dict, "pre_existing": dict}
    if any(not isinstance(payload.get(f, []), list)
           or any(not isinstance(e, kind) or kind is dict and not isinstance(e.get("label"), str)
                  for e in payload.get(f, []))
           for f, kind in shape.items()):
        return unknown("the build verdict of %s is not of the shape geectl gives: %s" % (who, line or "no line"))
    if verdict == "GREEN" and payload.get("red"):
        return unknown("the build verdict of %s is GREEN but lists a red: %s" % (who, line or "no line"))
    green = [g for g in payload.get("green") or [] if isinstance(g, str)]
    pre = ["%s %s" % (e.get("label"), e.get("code"))
           for e in payload.get("pre_existing") or [] if isinstance(e, dict)]
    if verdict in ("QUEUED-STUCK", "BLOCKED-UPSTREAM"):
        print("VERDICT: %s — %s: %s; never file, the recorded build stays" % (verdict, who, line))
        return 1
    if verdict not in ("GREEN", "PENDING", "FAILED"):
        return unknown("the build verdict of %s is %s: %s" % (who, verdict, line))

    # A red is compared with the link origin, else with the stamp's target when
    # that is another package, else with --target; one on a repo the reference
    # lacks (Factory has no Leap 16 repos) with the devel project the stamp names.
    ref = origin
    if not ref:
        tp, _, tk = (st.get("target") or "").partition("/")
        if tp and (tp, tk or pkg) != (prj, pkg):
            ref = (tp, tk or pkg)
    if given and ref:
        print("note: --target %s %s: the reds are compared with %s/%s, the %s"
              % (given, "judges Leap 16 too" if scope.leap_target(gp) else "judges Factory's scope (no Leap 16)"
                 if not leap and (gp == "openSUSE:Factory" or gp.startswith("openSUSE:Factory:")) else "is not consulted",
                 ref[0], ref[1], "link origin" if origin else "stamp's target"))
    elif given:
        tp, _, tk = given.partition("/")
        ref = (tp, tk or pkg)
    dtp, _, dtk = (st.get("target") or "").partition("/")
    devel = (dtp, dtk or pkg) if ref and dtp and not re.match(r"(openSUSE|SUSE):", dtp) \
        and (dtp, dtk or pkg) not in (ref, (prj, pkg)) else None
    reads, jobs = {}, {}

    def read(rprj, rpkg, what):
        """(codes, details) of rprj/rpkg: a failed read of this package or of
        the link origin is Unreadable, of another reference excuses nothing."""
        if (rprj, rpkg) not in reads:
            res, err = results_of(rprj, rpkg)
            if res is None:
                if what is None:
                    raise Unreadable("cannot read the build results of %s: %s" % (who, err))
                if what == "link origin":
                    raise Unreadable("cannot read the build results of %s/%s, the link origin: %s" % (rprj, rpkg, err))
                print("note: cannot read the build results of %s/%s, the %s: %s; no red is excused%s"
                      % (rprj, rpkg, what, err, " by it" if what == "devel project" else ""))
                res = {}
            reads[(rprj, rpkg)] = (scope.codes(res, rpkg), details(res, rpkg))
        return reads[(rprj, rpkg)]

    def reference_for(k):
        """(project, package, codes, details) the red at k is judged against."""
        rcodes, rdet = read(ref[0], ref[1], "link origin" if origin else "target")
        if k in rcodes or not devel:
            return ref[0], ref[1], rcodes, rdet
        return (devel[0], devel[1]) + read(devel[0], devel[1], "devel project")

    def never_built(rprj, rpkg, repo, arch, flavor):
        """True when rprj's job history of rpkg on repo/arch holds no succeeded
        build, False when it holds one, None when it cannot be read."""
        key = (rprj, rpkg + flavor, repo, arch)
        if key not in jobs:
            text, err = geectl_run(["build", "job-history", rprj, repo, arch, "--package", rpkg + flavor,
                                    "--code", "succeeded", "--limit", "1"])
            try:
                got = json.loads(text).get("entries", []) if text else None
            except (ValueError, AttributeError):
                got = None
            if got is None:
                print("note: cannot read the job history of %s/%s on %s/%s: %s; no red is excused by it"
                      % (rprj, rpkg + flavor, repo, arch, err or "unparseable"))
            jobs[key] = None if got is None else not got
        return jobs[key]

    def excuse(label, code):
        """Why the red at label is not this change's: ("off", project, code) where
        the reference does not build it, ("pre", project, "") for the reference's
        same red, ("pre", project, label) where it never built; None: red."""
        if not ref or code not in REDS:
            return None
        k = cell(label)
        rprj, rpkg, rcodes, rdet = reference_for(k)
        there = rcodes.get(k)
        named = bool(extra and extra.search(k[0]) or wide and wide.search(k[1]))
        if there in scope.OFF:
            return "off", rprj, there
        if there == code and (code != "unresolvable"
                              or same_red(code, read(prj, pkg, None)[1].get(k), there, rdet.get(k), named)):
            return "pre", rprj, ""
        if not named and there not in (None, "succeeded") and never_built(rprj, rpkg, k[0], k[1], k[2]):
            return "pre", rprj, label
        return None

    def pre_notes(pre, src_of):
        for rprj in dict.fromkeys(p for p, w in src_of.values() if not w):
            print("note: PRE-EXISTING, red in %s too (reported, not red): %s"
                  % (rprj, ", ".join(e for e in pre if src_of[e] == (rprj, ""))))
        for e in pre:
            if src_of[e][1]:
                print("note: PRE-EXISTING, never built in %s on %s" % src_of[e])

    def leap_notes(notes):
        """The Leap entries of notes, printed as not blocking, and the rest."""
        lp = [n for n in notes if not leap and scope.LEAP_REPO.fullmatch(n.partition("/")[0])]
        if lp:
            print("note: Leap, not judged for this target (never red or pending): %s" % ", ".join(lp[:8])
                  + (" +%d more" % (len(lp) - 8) if len(lp) > 8 else ""))
        return lp, [n for n in notes if n not in lp]

    def record(done, judged, factory, others, added, pre, built_srcmd5, lp):
        cur = load(path)  # as it is now: a review recorded meanwhile stays
        if not cur or cur.get("verdict") != "GREEN" or cur.get("tree") != t:
            print("VERDICT: UNKNOWN — the stamp of %s changed during the run: rerun --obs-build" % who)
            return 1
        refresh_identity(cur, d, prj, pkg, mine)
        cur["build"] = {"verdict": "GREEN", "kind": "obs", "srcmd5": srcmd5 or built_srcmd5, "builds": done,
                        "repos": sorted(judged), "factory": factory, "others": sorted(others),
                        "added": sorted(added), "preexisting": pre,
                        "scope": "factory+leap16" if leap else "factory", "leap_notes": lp, "time": now()}
        save(path, cur)
        shown = ", ".join(done[:6]) + (" +%d more" % (len(done) - 6) if len(done) > 6 else "")
        pe = "; PRE-EXISTING: %s" % ", ".join(pre) if pre else ""
        print("VERDICT: GREEN — OBS build of tree %s recorded: sources %s, %s%s (summaries: %s)"
              % (t[:12], (srcmd5 or built_srcmd5 or "?")[:12], shown, pe, outdir))
        return 0

    bounds = []

    def current(repo, arch, name, label):
        """(log file, its srcmd5, None) when the build of label is from the
        current sources, else (None, None, why it is older); Unreadable when
        that cannot be told."""
        logf = os.path.join(tmp, "%s-%s-%s.log" % (repo, arch, name.replace(":", "_")))
        with open(logf, "w", encoding="utf-8") as fh:
            # from byte 0: geectl's default read of a log past 4 MiB is its tail,
            # without the Building … srcmd5 line
            _, err = geectl_run(["build", "build-log", prj, name, repo, arch, "--format", "text",
                                 "--start", "0"], out=fh)
        if err:
            raise Unreadable("cannot read the build log of %s: %s" % (label, err))
        with open(logf, encoding="utf-8", errors="replace") as fh:
            m = next((m for m in (SRCMD5.search(ln) for _, ln in zip(range(400), fh)) if m), None)
        if not m:
            return None, None, "%s on unknown sources" % label
        if not linked:
            if m.group(1) != srcmd5:
                return None, None, "%s on %s" % (label, m.group(1)[:12])
            return logf, m.group(1), None
        # the log's srcmd5 is the expanded one: the job counts as current when
        # it started after the newest commit the link's sources can depend on
        # (see link_bound)
        if not bounds:
            bounds.append(link_bound(prj, pkg, origin))
        if bounds[0] is None:
            raise Unreadable("cannot tell the newest commit the link's sources depend on")
        jtext, jerr = geectl_run(["build", "job-history", prj, repo, arch, "--package", name, "--limit", "1"])
        try:
            jentries = json.loads(jtext).get("entries", []) if jtext else []
        except (ValueError, AttributeError):
            jentries = []
        job = jentries[0] if jentries and isinstance(jentries[0], dict) else None
        if jerr or job is None:
            raise Unreadable("cannot read the build job of %s: %s" % (label, jerr or "no job recorded"))
        if (job.get("srcmd5") or "") != m.group(1):
            return None, None, "%s on %s" % (label, m.group(1)[:12])
        try:
            started = int(job.get("starttime") or 0)
        except (TypeError, ValueError):
            started = 0
        if not started:
            raise Unreadable("the build job of %s has no start time" % label)
        if started <= bounds[0]:
            return None, None, "%s on older sources" % label
        return logf, m.group(1), None

    def rejudge():
        """The verdict over the build results, every judged repo/arch/flavor
        green from the current sources, or excused as above."""
        res, err = results_of(prj, pkg)
        if res is None:
            return unknown("cannot read the build results of %s: %s" % (who, err))
        theirs = read(ref[0], ref[1], "link origin" if origin else "target")[0]
        entries, notes = [], []
        for r in res.get("results", []):
            repo, arch = r.get("repository") or "", r.get("arch") or ""
            fac = scope.factory(prj, repo)
            inside = scope.judged(prj, repo, arch, leap, extra, wide)
            for s in r.get("statuses", []):
                name = s.get("package") or ""
                if name != pkg and not name.startswith(pkg + ":"):
                    continue
                label = "%s/%s%s" % (repo, arch, name[len(pkg):])
                code = s.get("code") or ""
                state = "dirty" if r.get("dirty") is True else code or "no code"
                if code in SKIPPED:
                    continue
                if not inside:
                    notes.append("%s %s" % (label, state))
                    continue
                entries.append((repo, arch, name, label, code, state, fac))
        rows, bad, odd, waiting, pre, judged = [], [], [], [], [], set()
        src_of = {}   # a PRE-EXISTING entry: the project that has it too, and where it never built
        for repo, arch, name, label, code, state, fac in entries:
            how = excuse(label, code) if code in REDS else None
            there = theirs.get((repo, arch, name[len(pkg):]))
            if how and how[0] == "off" or not how and there in scope.OFF:
                notes.append("%s %s (%s in %s)" % (label, state, how[2] if how else there, how[1] if how else ref[0]))
                continue
            judged.add(repo)
            if state == "dirty" or code in WAITING:
                waiting.append("%s %s" % (label, state))
            elif how and code == "failed":
                rows.append((repo, arch, name, label, fac, how[1:]))
            elif how:
                pre.append("%s %s" % (label, code))
                src_of[pre[-1]] = how[1:]
            elif code in ("succeeded", "failed"):
                rows.append((repo, arch, name, label, fac, None))
            elif code in REDS:
                bad.append("%s %s" % (label, code))
            else:
                odd.append("%s %s" % (label, state))
        lp, notes = leap_notes(notes)
        if notes:
            print("note: not judged (--repos/--arches REGEX judges one): %s"
                  % (", ".join(notes[:8]) + (" +%d more" % (len(notes) - 8) if len(notes) > 8 else "")))
        if not judged:
            return unknown("no Tumbleweed or Leap 16 repo builds it on x86_64 or aarch64; pass --repos/--arches REGEX for the ones that matter")
        if bad:
            return red(", ".join(bad))
        if odd:
            return unknown("states the gate cannot judge: " + ", ".join(odd[:6]))
        os.makedirs(outdir, exist_ok=True)
        # factory: a Tumbleweed build succeeded; added: a green repo only --repos brought in
        reds, older, done, others, added, factory = [], [], [], set(), set(), False
        built_srcmd5 = None
        for repo, arch, name, label, fac, red_there in rows:
            logf, built, why = current(repo, arch, name, label)
            if why:
                older.append(why)
                continue
            if built_srcmd5 is None:
                built_srcmd5 = built
            if red_there:
                pre.append("%s failed" % label)
                src_of[pre[-1]] = red_there
                continue
            p = subprocess.run([summary, logf], capture_output=True, text=True, cwd=d)
            with open(os.path.join(outdir, label.replace("/", "-").replace(":", "_") + ".txt"), "w", encoding="utf-8") as fh:
                fh.write(p.stdout + p.stderr)
            if p.returncode:
                v = next((ln[len("### VERDICT: "):] for ln in p.stdout.splitlines() if ln.startswith("### VERDICT: ")), "no verdict")
                reds.append("%s %s" % (label, v))
            else:
                done.append(label)
                if fac:
                    factory = True
                else:
                    others.add(repo)
                    if not (leap and scope.LEAP16_REPO.fullmatch(repo)):
                        added.add(repo)
        pre_notes(pre, src_of)
        if reds:
            return red("build-summary.sh: %s (summaries: %s)" % ("; ".join(reds), outdir))
        # Every judged repo/arch/flavor must be green from the current sources:
        # one green build with the rest still building is not the evidence.
        if waiting or older:
            why = []
            if waiting:
                why.append(", ".join(waiting[:6]) + (" +%d more" % (len(waiting) - 6) if len(waiting) > 6 else ""))
            if older:
                why.append("built from older sources: " + ", ".join(older[:6]) + (" +%d more" % (len(older) - 6) if len(older) > 6 else ""))
            if done:
                why.append("green so far: " + ", ".join(done[:6]) + (" +%d more" % (len(done) - 6) if len(done) > 6 else ""))
            return pending("; ".join(why))
        if not done:
            return unknown("no judged build succeeded, only reds %s has too" % ref[0])
        return record(done, judged, factory, others, added, pre, built_srcmd5, lp)

    try:
        if verdict == "FAILED":
            # a red geectl left may be one the references above excuse; the
            # payload then lists no green build, and leaves a failed build beside
            # an unresolvable one unjudged: the build results are judged whole
            reds = ["%s %s" % (e.get("label"), e.get("code"))
                    for e in payload.get("red") or [] if isinstance(e, dict)
                    if not excuse(e.get("label") or "", e.get("code"))]
            if reds or not ref:
                return red(", ".join(reds or ["%s %s" % (e.get("label"), e.get("code"))
                                              for e in payload.get("red") or [] if isinstance(e, dict)])
                           + ("; PRE-EXISTING: " + ", ".join(pre) if pre else ""))
            return rejudge()
        # geectl compared each pre-existing red with the link origin's at that
        # repo/arch (the same code, an unresolvable the same missing names): a
        # repo/arch --repos or --arches names needs the same detail too. One
        # with no origin_code (the origin has no build there) is judged like a
        # red geectl left.
        bad, src_of, off = [], {}, []
        for e in payload.get("pre_existing") or []:
            if not isinstance(e, dict):
                continue
            entry = "%s %s" % (e.get("label"), e.get("code"))
            if e.get("origin_code") is not None and origin:
                repo, arch, _ = cell(e.get("label") or "")
                named = bool(extra and extra.search(repo) or wide and wide.search(arch))
                if e.get("origin_code") != e.get("code") or named and e.get("detail") != e.get("origin_detail"):
                    bad.append(entry)
                else:
                    src_of[entry] = (origin[0], "")
                continue
            how = excuse(e.get("label") or "", e.get("code"))
            if how is None:
                bad.append(entry)
            elif how[0] == "off":
                off.append("%s (%s in %s)" % (entry, how[2], how[1]))
            else:
                src_of[entry] = how[1:]
        if bad:
            return red(", ".join(bad))
        # geectl calls a failed build pre-existing with no job recorded for
        # it: it counts only when built from the current sources
        stale = []
        for e in payload.get("pre_existing") or []:
            entry = "%s %s" % (e.get("label"), e.get("code"))
            if e.get("code") == "failed" and entry in src_of:
                repo, arch, flavor = cell(e["label"])
                why = current(repo, arch, pkg + flavor, e["label"])[2]
                if why:
                    stale.append(why)
    except Unreadable as e:
        return unknown(str(e))
    pre = [e for e in pre if e in src_of]
    if off:
        print("note: not judged: %s" % ", ".join(off))
    pre_notes(pre, src_of)
    if verdict == "PENDING":
        why = "; ".join(["%s %s" % (e.get("label"), e.get("state"))
                         for e in payload.get("pending") or [] if isinstance(e, dict)] + stale)
        return pending(why or line)
    # geectl calls one green build GREEN with the rest still building or built
    # from older sources: every judged build must be green from the current ones
    waits = ["%s %s" % (e.get("label"), e.get("state"))
             for e in payload.get("pending") or [] if isinstance(e, dict)] + stale
    if waits:
        return pending(", ".join(waits[:6]) + (" +%d more" % (len(waits) - 6) if len(waits) > 6 else "")
                       + ("; green so far: " + ", ".join(green[:6]) if green else ""))
    if not green:
        return unknown("no judged build succeeded")
    os.makedirs(outdir, exist_ok=True)
    # factory: a Tumbleweed build succeeded; added: a green repo only --repos brought in
    done, others, added, factory = [], set(), set(), False
    built_srcmd5 = None
    judged = set()
    for label in green:
        repo, _, rest = label.partition("/")
        arch, _, flavor = rest.partition(":")
        name = pkg + (":" + flavor if flavor else "")
        judged.add(repo)
        try:
            logf, built, why = current(repo, arch, name, label)
        except Unreadable as e:
            return unknown(str(e))
        if why:
            return pending("built from older sources: " + why)
        if built_srcmd5 is None:
            built_srcmd5 = built
        r = subprocess.run([summary, logf], capture_output=True, text=True, cwd=d)
        with open(os.path.join(outdir, label.replace("/", "-").replace(":", "_") + ".txt"), "w", encoding="utf-8") as fh:
            fh.write(r.stdout + r.stderr)
        if r.returncode:
            v = next((ln[len("### VERDICT: "):] for ln in r.stdout.splitlines() if ln.startswith("### VERDICT: ")), "no verdict")
            return red("build-summary.sh: %s %s (summaries: %s)" % (label, v, outdir))
        done.append(label)
        if scope.factory(prj, repo):
            factory = True
        else:
            others.add(repo)
            if not (leap and scope.LEAP16_REPO.fullmatch(repo)):
                added.add(repo)
    for kind in ("red", "pending", "pre_existing"):
        for e in payload.get(kind) or []:
            if isinstance(e, dict) and e.get("label"):
                judged.add(e["label"].partition("/")[0])
    lp, not_judged = leap_notes(["%s %s" % (e.get("label"), e.get("code"))
                                 for e in payload.get("not_judged") or [] if isinstance(e, dict)])
    if not_judged:
        print("note: not judged: %s" % ", ".join(not_judged[:8]))
    return record(done, judged, factory, others, added, pre, built_srcmd5, lp)


COPY = re.compile(r"^#\s*Copyright\b(.*)$", re.I)


def holders(path):
    out = {}
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError:
        return out
    for line in text.splitlines():
        m = COPY.match(line)
        if not m:
            continue
        h = re.sub(r"\((c|C)\)|©", " ", m.group(1))
        h = re.sub(r"^[\s,0-9-]+", "", h)
        h = re.sub(r"(,?\s+and\s+contributors)?[\s.]*$", "", h, flags=re.I)
        h = re.sub(r"\s+", " ", h).strip().lower()
        # spec-cleaner and format_spec_file rewrite the SUSE header themselves
        if h and not re.match(r"(suse|novell)\b", h):
            out.setdefault(h, line.strip())
    return out


def copyright(base, work):
    gone = [line for h, line in holders(base).items() if h not in holders(work)]
    for line in gone:
        print("gone: %s" % line)
    return 1 if gone else 0


TAG = re.compile(r"PATCH-(?:(?:FIX|FEATURE)-(?:UPSTREAM|OPENSUSE|SLE)|NEEDS-REBASE)\b")
PATCH = re.compile(r"Patch\d*\s*:\s*(\S+)", re.I)
MACRO = re.compile(r"%\{\??(\w+)\}|%(\w+)")
# a URL; gh#o/r#N, gh#o/r!N, glgo#GNOME/x!N; a bug id (bsc#N, fdo#N, GCC#N, RT#N)
REF = re.compile(r"https?://\S+|\b[a-z][\w-]*#(?:[\w.-]+/)+[\w.-]+[#!]\d+|\b[a-z][a-z0-9]*[#!]\d+", re.I)
HEX = re.compile(r"\b[0-9a-f]{7,40}\b")


def named(name, text):  # the file as a whole token: not notfix.patch, not fix.patch.orig
    return re.search(r"(?<![\w.+-])%s(?![\w+-]|\.\w)" % re.escape(name), text) is not None


def cited(lines, names):
    text = "\n".join(lines)
    for n in names:  # a hash-like file name is no reference
        text = text.replace(n, " ")
    return bool(REF.search(text)) or any(re.search(r"\d", h) and re.search(r"[a-f]", h) for h in HEX.findall(text))


def untouched(against):
    # "strict": every patch counts as touched; "git:REF": the file as REF has
    # it; else a directory listing file (the target's)
    if against == "strict":
        return lambda f: False
    if against.startswith("git:"):
        ref = against[4:]

        def same_git(f):
            return (subprocess.run(["git", "cat-file", "-e", "%s:./%s" % (ref, f)], capture_output=True).returncode == 0
                    and subprocess.run(["git", "diff", "--quiet", ref, "--", f], capture_output=True).returncode == 0)
        return same_git
    md5 = listing_file(against)
    if md5 is None:
        return lambda f: False

    def same(f):
        if f not in md5:
            return False
        h = hashlib.md5()
        try:
            with open(f, "rb") as fh:
                for chunk in iter(lambda: fh.read(1 << 20), b""):
                    h.update(chunk)
        except OSError:
            return False
        return h.hexdigest() == md5[f]
    return same


def spec_macros(lines):
    # Name, Version and plain %define/%global values, the first of each
    macros = {}
    for line in lines:
        m = re.match(r"(name|version)\s*:\s*(\S+)", line, re.I)
        if m:
            macros.setdefault(m.group(1).lower(), m.group(2))
        m = re.match(r"%(?:define|global)\s+(\w+)\s+(\S+)\s*$", line)
        if m:
            macros.setdefault(m.group(1), m.group(2))
    return macros


def spec_values(lines):
    # every Name, Version and plain %define/%global value: a _multibuild spec
    # defines a macro once per flavor, the flavor's often first
    vals = {"nil": [""]}
    for line in lines:
        m = re.match(r"(name|version)\s*:\s*(\S+)", line, re.I)
        if m:
            vals.setdefault(m.group(1).lower(), []).append(m.group(2))
        m = re.match(r"%(?:define|global)\s+(\w+)\s+(\S+)\s*$", line)
        if m:
            vals.setdefault(m.group(1), []).append(m.group(2))
    return vals


def expansions(s, vals, depth=8):
    # every spelling of s those values give it, at most 32; %{?x} is also
    # empty, as rpm makes it where x is not defined (the base build of a
    # flavor that alone defines x)
    m = next((m for m in MACRO.finditer(s)
              if (m.group(1) or m.group(2)) in vals or m.group(0).startswith("%{?")), None)
    if m is None or depth == 0:
        return {s}
    out = set()
    cands = vals.get(m.group(1) or m.group(2), [])[:8]
    for v in cands + [""] * (m.group(0).startswith("%{?") and "" not in cands):
        out |= expansions(s[: m.start()] + v + s[m.end():], vals, depth - 1)
        if len(out) >= 32:
            break
    return out


EMPTY_IF = re.compile(r'%if\s+"%\{?\??(\w+)\}?"\s*==\s*""\s*$')


def base_excluded(lines, vals):
    # ExclusiveArch: do_not_build (or do-not-build) under %if "%{flavor}" == "" (or another macro
    # holding @BUILD_FLAVOR@, as pg_name does): no base package build
    def flavorish(m):
        return m == "flavor" or any("@BUILD_FLAVOR@" in x for x in expansions("%{" + m + "}", vals))

    stack = []
    for line in lines:
        t = line.strip()
        if re.match(r"%if(?:arch|narch|os|nos)?\b", t):
            m = EMPTY_IF.match(t)
            stack.append(bool(m) and flavorish(m.group(1)))
        elif re.match(r"%el(?:se|if)", t) and stack:
            stack[-1] = False
        elif re.match(r"%endif\b", t) and stack:
            stack.pop()
        elif stack and stack[-1] and re.match(r"ExclusiveArch:\s*do[_-]not[_-]build\b", t):
            return True
    return False


def expand_macros(s, macros):
    for _ in range(5):
        t = MACRO.sub(lambda m: macros.get(m.group(1) or m.group(2), m.group(0)), s)
        if t == s:
            break
        s = t
    return s


def verdicts(lines):
    # (line number, patch file, what is wrong with its tag or None) per Patch line
    macros = spec_macros(lines)

    def expand(s):
        return expand_macros(s, macros)

    def base(s):  # a URL Patch names its file after #/, else by its last path part
        return s.split("#/")[-1] if "#/" in s else s.rsplit("/", 1)[-1]

    out = []
    for i, line in enumerate(lines):
        m = PATCH.match(line)
        if not m:
            continue
        f = base(expand(m.group(1)))
        names = {base(m.group(1)), f}
        j = i - 1  # an %if/%ifarch around the Patch line sits between it and its comment
        while j >= 0 and re.match(r"%(if|else|elif|endif)", lines[j].strip()):
            j -= 1
        block = []
        while j >= 0 and lines[j].lstrip().startswith("#"):
            block.insert(0, lines[j])
            j -= 1
        tagged = [k for k, t in enumerate(block) if TAG.search(t)]
        naming = [k for k in tagged if any(named(n, block[k]) for n in names)]
        why = None
        if not tagged:
            why = "%s has no PATCH-* tag in the comment above it" % f
        elif not naming:
            why = "the PATCH-* tag above %s does not name it" % f
        # the reference is this tag's: from its line down, plus the Patch value
        elif "UPSTREAM" in TAG.search(block[naming[-1]]).group(0) and not cited(block[naming[-1]:] + [m.group(1)], names):
            why = "the PATCH-*-UPSTREAM tag of %s cites no reference (URL, gh#owner/repo#N, commit, bug id like bsc#N)" % f
        out.append((i + 1, f, why))
    return out


def read_lines(path):
    with open(path, encoding="utf-8", errors="replace") as fh:
        return fh.read().splitlines()


def tags(spec, against="strict", basespec=""):
    try:
        lines = read_lines(spec)
    except OSError as e:
        print("%s: cannot read it: %s" % (spec, e.strerror))
        return 1
    same = untouched(against)
    kept = set()  # patches the target's spec tags correctly: losing that tag is a change
    if basespec:
        try:
            kept = {f for _, f, why in verdicts(read_lines(basespec)) if why is None}
        except OSError:
            same = untouched("strict")
    bad = 0
    for n, f, why in verdicts(lines):
        if why and same(f) and f not in kept:  # shipped as is: whoever changes it next tags it
            print("note: %s:%d: %s (unchanged from the target)" % (spec, n, why))
        elif why:
            print("%s:%d: %s" % (spec, n, why))
            bad = 1
    return bad




# a section name rpm would read as one: %prep, %build, %files, %post, %pretrans ...
SECTION = re.compile(
    r"(?<!%)%(prep|build|install|check|files|changelog|package|description|conf|generate_buildrequires|"
    r"(?:pre|post)(?:un|trans|untrans)?|verifyscript|(?:trans)?filetrigger(?:in|un|postun)|"
    r"trigger(?:in|un|postun|prein)|sourcelist|patchlist)(?![\w-])"
)
MACROREF = re.compile(r"(?<!%)%[{(A-Za-z_]")


def run_rpm(args, spec=None, timeout=300):
    """args (rpm or rpmspec) in gate.sh's sandbox when one starts here (GATE_SANDBOX:
    its env -i and bwrap words). The spec it reads goes in as a copy in a fresh
    directory, the only place the parse may write, and is named back in what rpm
    prints, so nothing the parse runs reaches the gate's own files."""
    pre = os.environ.get("GATE_SANDBOX", "")
    pre, tmp, copy = (pre.split("\x1f") if pre else []), None, None
    try:
        if spec and pre:
            tmp = tempfile.mkdtemp(prefix="gate-parse-")
            copy = os.path.join(tmp, os.path.basename(spec))
            shutil.copyfile(spec, copy)
            args, pre = [copy if a == spec else a for a in args], pre + ["--bind", tmp, tmp]
        p = subprocess.run(pre + args, capture_output=True, text=True, timeout=timeout)
        if copy:
            p.stdout, p.stderr = p.stdout.replace(copy, spec), p.stderr.replace(copy, spec)
        return p
    finally:
        if tmp:
            shutil.rmtree(tmp, ignore_errors=True)


def rpmspec(path):
    try:
        return run_rpm(["rpmspec", "-P", "--define", "_sourcedir " + os.getcwd(), path], path)
    except (OSError, subprocess.TimeoutExpired):
        return None


def first_error(p):
    errs = [ln.strip() for ln in p.stderr.splitlines() if re.match(r"\s*error:|\S+: invalid option", ln)]
    return "; ".join(errs[:2]) or (p.stderr.strip().splitlines() or ["exit %d" % p.returncode])[-1]


def write(path, lines):
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")


def as_built(lines, flavor=""):
    # OBS sets @BUILD_FLAVOR@ to the _multibuild flavor, empty for the default build
    return [ln.replace("@BUILD_FLAVOR@", flavor) for ln in lines]


def defined(name):
    try:
        out = run_rpm(["rpm", "--eval", "%%{?%s:1}" % name], timeout=60).stdout
    except (OSError, subprocess.TimeoutExpired):
        return True
    return out.strip() == "1"


# rpm's own macros and spec directives: never a package's macro the host lacks
BUILTINS = set("""define global undefine expand lua if ifarch ifnarch ifos ifnos else elif elifarch elifos endif
include patch setup autosetup autopatch dnl echo warn error verbose trace dump getenv basename dirname exists
suffix url2path uncompress quote shescape shrink len upper lower sub gsub rep reverse expr S P nil load
getncpus rpmversion""".split())


def errors(err):
    return [ln for ln in err.splitlines() if "error:" in ln]


def provided(names):
    # every name is something an installed package provides (rpm -q --whatprovides)
    if not names:
        return True
    try:
        return run_rpm(["rpm", "-q", "--whatprovides"] + names, timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def buildrequires(path, lines):
    # the names a spec BuildRequires: rpmspec's own answer when it parses, else the
    # lines outside any %if (a dependency that names a macro is skipped)
    try:
        p = run_rpm(["rpmspec", "-q", "--buildrequires", "--define", "_sourcedir " + os.getcwd(), path],
                    path) if path else None
    except (OSError, subprocess.TimeoutExpired):
        p = None
    if p is not None and p.returncode == 0:
        return [ln.split()[0] for ln in p.stdout.splitlines() if ln.strip() and not ln.startswith("(")]
    names, depth = [], 0
    for ln in lines:
        t = ln.strip()
        if re.match(r"%if", t):
            depth += 1
        elif re.match(r"%endif\b", t):
            depth = max(depth - 1, 0)
        elif not depth and re.match(r"BuildRequires:", t, re.I):
            value = t.split(":", 1)[1].strip()
            if "%" in value:  # what this host's macros make of it; a spec's own macro stays unknown
                try:
                    value = run_rpm(["rpm", "--eval", value], timeout=60).stdout.strip()
                except (OSError, subprocess.TimeoutExpired):
                    continue
                if "%" in value:
                    continue
            words = re.split(r"[\s,]+", value)
            skip = False
            for w in words:
                if skip or not w:
                    skip = False
                elif w in ("<", ">", "=", "<=", ">=", "=="):
                    skip = True  # the version after it
                elif not w.startswith("("):
                    names.append(w)
    return names


def host_parse(lines, err, path):
    # a parse that stops on what only the build root has: a macro a missing
    # BuildRequires defines (Requires: %{apache_mmn} without apache2-devel), or
    # %requires_eq/%pkg_vcmp asking about a package this host lacks, or an
    # interpreter python-rpm-macros finds missing (%if on python314 macros)
    if re.search(r"is obsolete|not specified|invalid option|Unknown option", err):
        return None
    msg = "\n".join(errors(err))
    missing = re.search(r"!!_\{([^}\s]+)\}_not_installed_!!", msg)
    if "does not resolve" in msg or "(~~~" in msg:
        why = "a package %requires_eq or %pkg_vcmp asks about"
    elif missing:
        why = "%s, which is not installed here" % missing.group(1)
    else:
        own = set(re.findall(r"^\s*%(?:define|global)\s+(\w+)", "\n".join(lines), re.M))
        names = [n for n in dict.fromkeys(re.findall(r"%\{?[?!]*([A-Za-z_]\w*)", msg))
                 if n not in BUILTINS and n not in own and not SECTION.fullmatch("%" + n) and not defined(n)]
        if not names:
            return None
        why = "macro %%%s, which no package here defines" % names[0]
    # every BuildRequires installed here: the build root has no more than this host
    return None if provided(buildrequires(None, lines)) else why


def flavors_only(raw):
    # ExclusiveArch: do_not_build directly under %if "%{<flavor macro>}" == ""
    names = set(re.findall(r"^\s*%(?:define|global)\s+(\w+)\s+@BUILD_FLAVOR@", "\n".join(raw), re.M))
    for i, ln in enumerate(raw):
        if not re.match(r"\s*ExclusiveArch:\s*do_not_build\b", ln):
            continue
        depth = 0
        for t in (x.strip() for x in reversed(raw[:i])):
            if re.match(r"%endif\b", t):
                depth += 1
            elif re.match(r"%(?:else|elif)", t) and not depth:
                break
            elif re.match(r"%if", t):
                if depth:
                    depth -= 1
                    continue
                m = re.match(r'%if\s+"%\{?(\w+)\}?"\s*==\s*""$', t)
                if m and m.group(1) in names:
                    return True
                break
    return False


def parse(spec, logdir):
    # rpm expands macros in comments: %prep there broke opencode's
    # build, and a multi-line macro there runs its lines as commands
    try:
        raw = read_lines(spec)
    except OSError as e:
        print("%s: cannot read it: %s" % (spec, e.strerror))
        return 1
    variants = [""] + ((flavors(".") or []) if any("@BUILD_FLAVOR@" in ln for ln in raw) else [])
    # a _multibuild spec may build only its flavors (qmqtt: ExclusiveArch: do_not_build)
    off = len(variants) > 1 and flavors_only(raw)
    bad, primary, host = 0, None, False
    for flavor in variants:
        path = os.path.join(logdir, "flavor-%s.%s" % (flavor or "default", spec))
        write(path, as_built(raw, flavor))
        q = rpmspec(path)
        what = spec + (" (flavor %s)" % flavor if flavor else "")
        if q is not None and q.returncode == 0:
            # %prep and the comment check read the first build OBS runs
            if primary is None and not (off and not flavor and re.search(r"^ExclusiveArch:\s*do_not_build", q.stdout, re.M)):
                primary = (flavor, q)
        elif off and not flavor:
            print("note: %s: the default build does not parse, and the spec builds only its flavors (do_not_build)" % spec)
        elif q is None:
            print("UNKNOWN: rpmspec -P %s did not finish" % what)
            bad = 1
        elif host_parse(raw, q.stderr, path):
            print("UNKNOWN: %s: rpmspec -P stopped on what this host lacks: %s — the build log decides"
                  % (what, host_parse(raw, q.stderr, path)))
            host = True
        else:
            print("%s: rpmspec -P fails: %s" % (what, first_error(q).replace(path, spec)))
            for n in (int(x) for x in re.findall(r"line (\d+):", "\n".join(errors(q.stderr)))):
                if 0 < n <= len(raw) and raw[n - 1].lstrip().startswith("#"):
                    print("%s:%d is a comment, and rpm expands macros in comments: write %%%% for each %% there" % (spec, n))
                    break
            bad = 1
    p = primary[1] if primary else None
    lines = as_built(raw, primary[0] if primary else "")
    if primary:
        write(os.path.join(logdir, "rpm." + spec), lines)
        write(os.path.join(logdir, "flavor." + spec), [primary[0]])
        with open(os.path.join(logdir, "parsed." + spec), "w", encoding="utf-8") as fh:
            fh.write(p.stdout)
    elif host and not bad:
        write(os.path.join(logdir, "hostonly." + spec), [])
    end = next((i for i, ln in enumerate(lines) if re.match(r"%changelog\b", ln)), len(lines))
    cand = []
    for i, line in enumerate(lines[:end]):
        if not line.lstrip().startswith("#"):
            continue
        found = [m.group(1) for m in SECTION.finditer(line)]
        if "prep" in found:
            print("%s:%d: %%prep in a comment: rpm expands macros in comments, and OBS declined opencode "
                  "for one (sr#1394137, Unknown tag: %%prep): write %%%%prep" % (spec, i + 1))
            bad = 1
        elif found:
            # only %prep is proven to break an OBS build
            print("note: %s:%d: %%%s in a comment: rpm may expand it, write %%%%%s" % (spec, i + 1, found[0], found[0]))
        joined = line.rstrip().endswith("\\") or (i and lines[i - 1].rstrip().endswith("\\"))
        if MACROREF.search(line) and not joined:
            cand.append(i)
    if cand and p is not None:
        # each candidate between marker comments: in a script rpm keeps both, so
        # what lies between them is that one line's expansion
        marked, at = [], set(cand)
        for i, line in enumerate(lines):
            marked += ["#GATE-OPEN-%d" % i, line, "#GATE-SHUT-%d" % i] if i in at else [line]
        path = os.path.join(logdir, "marked." + spec)
        write(path, marked)
        q = rpmspec(path)
        if q is None or q.returncode != 0:
            print("note: %s: comment expansions not checked (the marked copy does not parse)" % spec)
            return bad
        pos = {ln: k for k, ln in enumerate(q.stdout.splitlines()) if ln.startswith("#GATE-")}
        for i in cand:
            a, b = pos.get("#GATE-OPEN-%d" % i), pos.get("#GATE-SHUT-%d" % i)
            if a is not None and b is not None and b - a > 2:
                print("%s:%d: the comment's macro expands to %d lines, which rpm runs as commands "
                      "(codenomad's comment ran cargo test): write %%%% for its %%" % (spec, i + 1, b - a - 1))
                bad = 1
    return bad


def flat(text):
    return [" ".join(ln.split()) for ln in text.splitlines()]


def unbraced(line):
    return " ".join(re.sub(r"%\{([!?]*\w+)\}", r"%\1", line).split())


def cleaned(spec, out, logdir):
    # spec-cleaner hunks that only add or drop macro braces must expand as before
    try:
        with open(os.path.join(logdir, "parsed." + spec), encoding="utf-8") as fh:
            want = flat(fh.read())
        with open(os.path.join(logdir, "flavor." + spec), encoding="utf-8") as fh:
            flavor = fh.read().strip()
        a, b = read_lines(spec), read_lines(out)
    except OSError:
        return 0  # the spec does not parse: the rpmspec gate says so
    pairs = []
    for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if tag == "replace" and i2 - i1 == j2 - j1:
            pairs += [(i1 + k, j1 + k) for k in range(i2 - i1)
                      if a[i1 + k] != b[j1 + k] and unbraced(a[i1 + k]) == unbraced(b[j1 + k])]

    def broken(sel):
        lines = list(a)
        for i, j in sel:
            lines[i] = b[j]
        path = os.path.join(logdir, "trial." + spec)
        write(path, as_built(lines, flavor))
        p = rpmspec(path)
        if p is None:
            return ""
        if p.returncode != 0:
            return "does not parse (%s)" % first_error(p).replace(path, spec)
        return "expands differently" if flat(p.stdout) != want else ""

    found = 0
    if pairs and broken(pairs):
        for i, j in pairs:
            why = broken([(i, j)])
            if why:
                fix = ("write the options after `--` (`%cargo_build -- <args>`), which spec-cleaner leaves alone"
                       if "option" in why else "keep the line and name it with --cleaner-deviation")
                print("KNOWN DEFECT: %s:%d: spec-cleaner's `%s` %s, the spec's `%s` does not: a spec-cleaner "
                      "bug, not a missed rule. Do not apply it; %s" % (spec, i + 1, b[j].strip(), why, a[i].strip(), fix))
                found += 1
    if not found:
        path = os.path.join(logdir, "trial." + spec)
        write(path, as_built(b, flavor))
        p = rpmspec(path)
        if p is not None and p.returncode != 0:
            print("KNOWN DEFECT: %s: spec-cleaner's output does not parse (%s) where the spec does: "
                  "do not apply it whole" % (spec, first_error(p).replace(path, spec)))
            found += 1
    return 1 if found else 0


def prepkey(spec):
    # what %prep reads: the spec, every other file but the .changes, and rpm itself
    try:
        v = subprocess.run(["rpm", "--version"], capture_output=True, text=True).stdout
    except OSError:
        return 1
    # the salt: a pass from before %prep ran in the sandbox is no pass
    h = hashlib.sha256(b"sandbox-1\0" + v.encode() + b"\0" + spec.encode())
    for n in sorted(os.listdir(".")):
        if n.startswith(".") or n.endswith(".changes") or not os.path.isfile(n):
            continue
        m = hashlib.md5()
        with open(n, "rb") as fh:
            for chunk in iter(lambda: fh.read(1 << 20), b""):
                m.update(chunk)
        h.update(("%s  %s\n" % (m.hexdigest(), n)).encode())
    print(h.hexdigest())
    return 0


def hostonly(logpath, specpath):
    # a %prep that stopped on what the build root would have: a tool, a file a
    # BuildRequires installs, a source a server-side or buildtime service makes
    try:
        text = read_lines(logpath)
    except OSError:
        return 1
    here = os.getcwd()
    # bash -e stops at the command that failed: only its output counts
    last = max((k for k, ln in enumerate(text) if ln.startswith("+ ")), default=-1)
    lack = None  # what a missing BuildRequires would bring
    for line in reversed(text[last + 1:]):
        m = re.search(r"Architecture is (?:not included|excluded): \S+", line)
        if m:
            print("a build arch (rpm: %s)" % m.group(0))
            return 0
        m = re.search(r"(\S+): command not found$", line)
        if m:
            lack = "%s is not on this host" % m.group(1)
            break
        m = re.search(r"No module named '([^']+)'", line)
        if m:
            lack = "python module %s is not on this host" % m.group(1)
            break
        m = re.search(r"['‘]?(/(?:usr|etc|opt|lib|lib64|bin|sbin)/[^'’:]*)['’]?: No such file or directory", line)
        if m:
            lack = m.group(1)
            break
        m = re.match(r"error: File (\S+): No such file or directory", line)
        if m and os.path.dirname(m.group(1)) == here and services():
            print("%s, which a source service makes" % os.path.basename(m.group(1)))
            return 0
    if lack is None:
        return 1
    try:
        lines = read_lines(specpath)
    except OSError:
        lines = []
    # every BuildRequires is here: the build root would fail the same way
    if provided(buildrequires(specpath, lines)):
        return 1
    print(lack)
    return 0


SOURCE_SERVICES = {"obs_scm", "tar_scm", "tar", "recompress", "download_files", "go_modules", "cargo_vendor",
                   "node_modules"}


def services():
    # a service that makes sources and runs on OBS (no mode, buildtime, serveronly)
    try:
        root = ET.parse("_service").getroot()
    except (OSError, ET.ParseError):
        return False
    return any(s.get("name") in SOURCE_SERVICES and s.get("mode") in (None, "", "buildtime", "serveronly")
               for s in root.findall("service"))


def need(dirname):
    # KiB %prep may unpack: 8 times the sources (nodejs-electron: 2.1 GB of them, 13 GB unpacked)
    total = 0
    for n in os.listdir(dirname):
        p = os.path.join(dirname, n)
        if not n.startswith(".") and os.path.isfile(p):
            total += os.path.getsize(p)
    print(8 * total // 1024 + 1)
    return 0


def excerpt(logpath):
    # the lines before rpm's own summary: the command that failed and its error
    try:
        text = [ln for ln in read_lines(logpath) if ln.strip()]
    except OSError:
        return 1
    for k, ln in enumerate(text):
        if ln.startswith(("RPM build errors:", "RPM build warnings:")):
            text = text[:k]
            break
    for ln in text[-6:]:
        print("  " + ln[:300])
    return 0
SEP = "-" * 67


def entries(path):
    """The entries of a .changes, each its lines with trailing blanks dropped;
    None when there is no such file."""
    try:
        lines = read_lines(path)
    except OSError:
        return None
    out = []
    for line in lines:
        if line == SEP:
            out.append([])
        elif out:
            out[-1].append(line.rstrip())
    for e in out:
        while e and not e[-1]:
            e.pop()
    return [tuple(e) for e in out]


def changed(against):
    """The files that differ from against (a listing, or git:REF), or None
    when they cannot be compared."""
    if against.startswith("git:"):
        p = subprocess.run(["git", "diff", "--relative", "--name-only", against[4:], "--", "."],
                           capture_output=True, text=True)
        return sorted(p.stdout.splitlines()) if p.returncode == 0 else None
    work = files(".")
    if work is None:
        return None
    base = listing_file(against)
    if base is None:
        return None
    base = {n: m for n, m in base.items()
            if n != "_link" and not (n or "").startswith("_service:")}
    return sorted(n for n in set(work) | set(base) if work.get(n) != base.get(n))


def entry(label, against, elabel, basedir, *changes):
    # 0: no file differs from label's copy (against), or a top entry is new
    # against elabel's .changes (in basedir; one missing there is new);
    # 1: the files differ and none is; 2: the files cannot be compared
    diff = changed(against)
    if diff is None:
        print("UNKNOWN: cannot compare the files with %s" % label)
        return 2
    if not diff:
        print("OK: no file differs from %s" % label)
        return 0
    new = []
    for ch in changes:
        work, base = entries(ch), entries(os.path.join(basedir, ch))
        if work and (base is None or work[0] not in base):
            new.append(ch)
    if new:
        print("OK: %s: its top entry is new vs %s" % (", ".join(new), elabel))
        return 0
    few = ", ".join(diff[:4]) + (", …" if len(diff) > 4 else "")
    lacks = "it lacks" if elabel == label else "%s lacks" % elabel
    waive = "" if os.environ.get("ENTRY_FACTORY") else (
        "; only when the user said so or the change is cosmetic, --no-entry REASON")
    print("RED: %s changed vs %s, and no .changes has a top entry %s: add one, or amend"
          " your own top entry Factory lacks with --amend-top (amend, don't stack)%s" % (few, label, lacks, waive))
    return 1


CMT = re.compile(r"\s*#")
# Commented-out spec code and the scan's exception lines, which are no prose.
CMT_CODE = re.compile(r"\s*#\s*(?:%[\w{(!?]|Source-Binary-Exception:|(?:Build)?Requires(?:\(\w+\))?:"
                      r"|Recommends:|Suggests:|Provides:|Obsoletes:|Conflicts:|(?:Source|Patch)\d*:)")
BULLET = re.compile(r"\s*#\s*[-*]\s")
CONT = re.compile(r"\s*#\s{2,}\S")
BARE = re.compile(r"\s*#\s*$")
NOTICE = re.compile(r"Legal-Review-Notice\b[^:]*:")  # "Legal-Review-Notice (boo#N):" too
LONG = 3


def comments(spec, basespec=""):
    """The comment blocks spec adds over basespec (every one without it), the
    header excepted, that run past LONG lines, bare "#" lines not counted; a
    Legal-Review-Notice block may be its notice line, wrapped once, and bullets
    of at most two lines each."""
    try:
        lines = read_lines(spec)
    except OSError as e:
        print("%s: cannot read it: %s" % (spec, e.strerror))
        return 1
    try:
        base = read_lines(basespec) if basespec else None
    except OSError:
        base = None
    if base is None:
        added = set(range(len(lines)))
    else:
        added = set()
        for tag, _, _, j1, j2 in difflib.SequenceMatcher(None, base, lines, autojunk=False).get_opcodes():
            if tag in ("replace", "insert"):
                added.update(range(j1, j2))
        # a comment moved or kept is not added; a bare "#" says nothing either way
        moved = {ln.strip() for ln in base if CMT.match(ln) and not BARE.match(ln)}
        added = {i for i in added if lines[i].strip() not in moved}
    head = 0
    while head < len(lines) and CMT.match(lines[head]):
        head += 1
    if not any(re.search(r"spec file for package|Copyright", ln) for ln in lines[:head]):
        head = 0  # no header: the first comment is the change's too
    bad, i = 0, head
    while i < len(lines):
        if not CMT.match(lines[i]):
            i += 1
            continue
        j = i
        while j < len(lines) and CMT.match(lines[j]):
            j += 1
        block = range(i, j)
        new = {k for k in block if k in added and not CMT_CODE.match(lines[k])}
        why, fix = None, "one line, two at most, saying why"
        if new and any(NOTICE.search(lines[k]) for k in block):
            fix = "the findings as short bullets"
            bullets, cont, wrap = 0, 0, 0
            for k in block:
                if NOTICE.search(lines[k]):
                    wrap = 1
                elif BARE.match(lines[k]):
                    continue
                elif BULLET.match(lines[k]):
                    bullets, cont, wrap = bullets + 1, 0, 0
                elif wrap:
                    wrap = 0  # the notice line, wrapped once
                elif CONT.match(lines[k]) and bullets and not cont:
                    cont = 1
                elif k in added:
                    why = "a Legal-Review-Notice line that is no short bullet: %s" % lines[k].strip()[:60]
                    break
                else:
                    wrap = 0
        elif new:
            run = longest = 0
            for k in block:
                if BARE.match(lines[k]):
                    continue  # neither counts nor splits the comment
                run = run + 1 if k in new else 0
                longest = max(longest, run)
            if longest > LONG:
                why = "a %d-line comment" % longest
        if why:
            print("%s:%d: %s — %s (references/specfile-guidelines.md \"Spec file — general"
                  " rules\")" % (spec, i + 1, why, fix))
            bad = 1
        i = j
    return bad

def listfiles(prj, pkg, out):
    # The expanded files of prj/pkg as a list-files JSON payload, for the
    # shell: 0 written, 1 the package is absent, 2 any other failure.
    try:
        p = subprocess.run(["geectl", "remote", "list-files", prj, pkg, "--format", "json"],
                           capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return 2
    if p.returncode != 0:
        sys.stderr.write(p.stderr)
        return 1 if "not_found" in p.stderr else 2
    try:
        payload = json.loads(p.stdout or "{}")
    except ValueError:
        return 2
    files = remote_files(prj, pkg, first=payload)
    if files is None:
        return 2
    payload = {"project": prj, "package": pkg,
               "files": [{"name": n, "md5": m} for n, m in sorted(files.items())]}
    try:
        with open(out, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, indent=1, sort_keys=True)
            fh.write("\n")
    except OSError:
        return 2
    return 0


def hasfile(path, name):
    # 0 when the listing file names the file, 1 when it does not or cannot be read
    files = listing_file(path)
    if files is None:
        return 1
    return 0 if name in files else 1


FINDING = re.compile(r"^(\S+):(\d+): ([A-Za-z][A-Za-z-]*): (.*)$")


def rule_id(name):
    # geectl 0.4 names a rule in kebab-case (entry-sequence), 0.3 in CamelCase
    return re.sub(r"(?<=[a-z])(?=[A-Z])", "-", name).lower()


def findings(out):
    # The findings `geectl changelog validate` wrote to OUT, as (file, line,
    # rule, message), from its plain lines and its JSON error's context; None
    # when they cannot all be read.
    try:
        text = open(out, encoding="utf-8", errors="replace").read()
    except OSError:
        return None
    lines = text.splitlines()
    for ln in text.splitlines():
        try:
            err = json.loads(ln).get("error")
        except (ValueError, AttributeError):
            continue
        if isinstance(err, dict):
            lines += (err.get("context") or "").splitlines()
    count = next((int(m.group(1)) for m in (re.search(r"(\d+) finding\(s\):", ln) for ln in lines) if m), None)
    found = list(dict.fromkeys((m[1], m[2], rule_id(m[3]), m[4]) for m in map(FINDING.match, lines) if m))
    if not count or len(found) != count:
        return None
    return found


def oldentries(out, entries, baseout="", basedir="", guard=""):
    # 0 when no finding `geectl changelog validate` wrote to OUT is the
    # change's own: an entry-sequence one about an older entry's own header or order, in
    # an entry older than the newest ENTRIES of its .changes, is not judged
    # (old entries are never rewritten), but one there that compares with
    # the target is. One about the end of a .changes is not judged when the
    # base tree's run (BASEOUT, its files in BASEDIR) reports it too, at any
    # line, and that copy ends in no fewer blank lines. A changes-file-format that an older
    # entry differs from the target is not judged when the base tree's copy
    # differs from this one, below the new entries, only by malformed headers
    # repaired there (and blank lines removed at its very end), as
    # changes-guard.sh (GUARD) proves it. One with no entry line
    # (line 0, or a file other than a .changes) is not judged when the base
    # tree's run reports it too, but submission-carries-entry (no entry differs from the target)
    # always is. Prints those. 1 otherwise, or when the findings cannot all
    # be read.
    found = findings(out)
    if found is None:
        return 1
    base = set(findings(baseout) or []) if baseout else set()
    baseends = {(n, r, m) for n, _, r, m in base if m.endswith("at end of file")}

    def blanks(path):
        try:
            text = open(path, encoding="utf-8", errors="replace").read()
        except OSError:
            return None
        return len(text) - len(text.rstrip("\n"))

    def repaired(path, basepath):
        # changes-guard.sh passes PATH over the base's copy by its header-repair rule
        if not guard:
            return False
        try:
            r = subprocess.run(["bash", guard, "--base", basepath, path], capture_output=True, text=True, timeout=60)
        except (OSError, subprocess.TimeoutExpired):
            return False
        return r.returncode == 0 and ": header repaired: " in r.stdout

    def version(d):
        for spec in sorted(glob.glob(os.path.join(d, "*.spec"))):
            try:
                m = re.search(r"^Version:\s*(\S+)", open(spec, encoding="utf-8", errors="replace").read(), re.M)
            except OSError:
                return None
            if m:
                return m.group(1)
        return None

    def renamed(f):
        # An obs_scm bump renames its archive: the base's same files-referenced-in-spec for the file
        # under the previous version's name. That name, else None.
        name, line, rule, msg = f
        new, was = version("."), basedir and version(basedir)
        if rule != "files-referenced-in-spec" or not name.endswith((".obscpio", ".obsinfo")) or not new or not was or new == was \
                or new not in name:
            return None
        oldname = name.replace(new, was)
        return oldname if (oldname, line, rule, msg) in base else None

    bounds, old, judged = {}, [], []
    for f in found:
        name, line, rule, msg = f
        line = int(line)
        if name.endswith(".changes") and line > 0:
            if name not in bounds:
                try:
                    with open(name, encoding="utf-8", errors="replace") as fh:
                        seps = [i for i, s in enumerate(fh, 1) if len(s.rstrip()) >= 3 and set(s.rstrip()) == {"-"}]
                except OSError:
                    return 1
                bounds[name] = seps[int(entries)] if len(seps) > int(entries) else None
            bound = bounds[name]
            prev = re.search(r"the one at line (\d+)", msg)
            own = rule == "entry-sequence" and "target" not in msg
            if own and bound is not None and line >= bound and not (prev and int(prev.group(1)) < bound):
                old.append(("in an older entry", f))
            elif (name, rule, msg) in baseends and basedir and None not in (blanks(name), blanks(os.path.join(basedir, name))) \
                    and blanks(name) <= blanks(os.path.join(basedir, name)):
                old.append(("also on the base", f))
            elif rule == "changes-file-format" and msg.startswith("an older entry differs from the target") and basedir \
                    and repaired(name, os.path.join(basedir, name)):
                old.append(("malformed header repaired", f))
            else:
                judged.append(f)
        elif f in base and rule != "submission-carries-entry":
            old.append(("also on the base", f))
        elif renamed(f):
            old.append(("also on the base, as %s" % renamed(f), f))
        else:
            judged.append(f)
    for why, f in old:
        print("pre-existing, not judged (%s): %s:%s: %s: %s" % ((why,) + f))
    return 1 if judged else 0


def validatebase(dest, kind, a, b="", c=""):
    # The package directory as the target holds it, in DEST/<dir name>, for a
    # validate run whose findings oldentries() takes as pre-existing: KIND
    # "target" reads project A package B from OBS, "ref" the git ref A the
    # caller named (--git-base), "own" A/B from OBS for a working copy of the
    # target itself, only while A/B is still the revision its first commit C
    # was checked out at (a later one may hold the change). validate reads only .spec and .changes, so
    # other files are empty stand-ins. 1 when there is no such base with a
    # spec (a new package) or a read fails or differs from the md5 OBS lists
    # for it: then everything is judged.
    out = os.path.join(dest, os.path.basename(os.getcwd()))
    shutil.rmtree(dest, ignore_errors=True)
    os.makedirs(out)

    def put(name, data):
        with open(os.path.join(out, name), "wb") as fh:
            fh.write(data)

    def wanted(name):
        return name.endswith((".spec", ".changes"))

    if kind == "ref":
        tree = subprocess.run(["git", "ls-tree", "-z", a, "--", "."], capture_output=True)
        if tree.returncode != 0:
            return 1
        names = [os.fsdecode(e.split(b"\t", 1)[1]) for e in tree.stdout.split(b"\0")
                 if b"\t" in e and e.split(b" ")[1] == b"blob"]
        names = [n for n in names if "/" not in n]
        if not any(n.endswith(".spec") for n in names):
            return 1
        for name in names:
            data = b""
            if wanted(name):
                r = subprocess.run(["git", "show", f"{a}:./{name}"], capture_output=True)
                if r.returncode != 0:
                    return 1
                data = r.stdout
            put(name, data)
        return 0
    first = None
    if kind == "own":
        r = subprocess.run(["git", "log", "-1", "--format=%s", c], capture_output=True, text=True)
        m = re.fullmatch(r"geectl base \S+ ([0-9a-f]{32})", r.stdout.strip()) if r.returncode == 0 else None
        first = geectl_json(["remote", "list-files", a, b]) if m else None
        if not first or first.get("srcmd5") != m.group(1):
            return 1
        kind = "target"
    if kind != "target":
        return 1
    files = remote_files(a, b, first=first)
    if not files or not any(n.endswith(".spec") for n in files):
        return 1
    for name in files:
        if "/" in name or name.startswith("."):
            continue
        data = b""
        if wanted(name):
            try:
                r = subprocess.run(["geectl", "remote", "cat", a, b, name, "--format", "text"],
                                   capture_output=True, timeout=60)
            except (OSError, subprocess.TimeoutExpired):
                return 1
            # an answer that exits 0 can still be empty, cut short or an error page
            if r.returncode != 0 or not r.stdout or not files[name] \
                    or hashlib.md5(r.stdout).hexdigest() != files[name]:
                return 1
            data = r.stdout
        put(name, data)
    return 0


cmd, args = sys.argv[1], sys.argv[2:]
fn = {"oldentries": oldentries, "validatebase": validatebase, "link": link, "tracked": tracked, "stamp": stamp, "review": review, "show": show, "obsbuild": obsbuild,
      "buildlogs": buildlogs, "copyright": copyright, "tags": tags,
      "parse": parse, "cleaned": cleaned, "prepkey": prepkey, "hostonly": hostonly, "excerpt": excerpt,
      "need": need, "entry": entry, "comments": comments,
      "listfiles": listfiles, "hasfile": hasfile}[cmd]
sys.exit(fn(*args))
PYEOF
py() { python3 -I -X pycache_prefix="$PYTHONPYCACHEPREFIX" -c "$PY" "$@"; }
# realpath -m is GNU-only (BSD realpath needs the path to exist): python's
# realpath canonicalises a path that does not exist yet, on either.
canon() { python3 -I -c 'import os,sys; print(os.path.realpath(sys.argv[-1]))' -- "$1"; }
dir=.; entries=1; amend=""; squash=""; rewrap=""; target=""; gitbase=""; buildlogs=(); deviation=""; noentry=""; full=0; review=""; nopts=0; show=0
obsbuild=0; repos=""; arches=""
while [ $# -gt 0 ]; do
  case "$1" in --entries|--amend-top|--squash-mine|--rewrap-mine|--target|--git-base|--build-log|--cleaner-deviation|--no-entry|--review|--repos|--arches) [ $# -ge 2 ] || { echo "$1 needs a value" >&2; exit 2; };; esac
  case "$1" in --entries|--amend-top|--squash-mine|--rewrap-mine|--git-base|--build-log|--cleaner-deviation|--no-entry|--full) nopts=$((nopts+1)) ;; esac
  case "$1" in
    -h|--help) awk 'NR>1 { if (!/^#/) exit; print }' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --entries) [[ $2 =~ ^[1-9][0-9]*$ ]] || { echo "gate.sh: --entries takes a positive integer, got '$2'" >&2; exit 2; }
               entries=$2; shift 2 ;;
    --amend-top) amend=$2; shift 2 ;;
    --squash-mine) squash=$2; shift 2 ;;
    --rewrap-mine) rewrap=$2; shift 2 ;;
    --target) target=$2; shift 2 ;;
    --git-base) gitbase=$2; shift 2 ;;
    --build-log) if [ -e "$2" ]; then buildlogs+=("$(realpath -- "$2")"); else buildlogs+=("$2"); fi; shift 2 ;;
    --cleaner-deviation) [ -n "$2" ] || { echo "gate.sh: --cleaner-deviation needs the reason" >&2; exit 2; }
                         deviation=$2; shift 2 ;;
    --no-entry) [ -n "$2" ] || { echo "gate.sh: --no-entry needs the reason" >&2; exit 2; }
                noentry=$2; shift 2 ;;
    --full) full=1; shift ;;
    --review) review=$(canon "$2"); shift 2 ;;
    --obs-build) obsbuild=1; shift ;;
    --show) show=1; shift ;;
    --repos) repos=$2; shift 2 ;;
    --arches) arches=$2; shift 2 ;;
    -*) echo "gate.sh: unknown option $1" >&2; exit 2 ;;
    *) dir=$1; shift ;;
  esac
done
[ "$show" = 0 ] || { [ -z "$review" ] && [ "$obsbuild" = 0 ] && [ "$nopts" = 0 ] && [ -z "$target$repos$arches" ]; } \
  || { echo "gate.sh: --show prints the recorded stamp and runs no gate: it takes DIR only" >&2; exit 2; }
[ -z "$review" ] || { [ "$nopts" = 0 ] && [ -z "$target" ]; } || { echo "gate.sh: --review records a verdict and runs no gate: it takes DIR only" >&2; exit 2; }
[ "$obsbuild" = 0 ] || { [ -z "$review" ] && [ "$nopts" = 0 ]; } \
  || { echo "gate.sh: --obs-build records OBS's build and runs no gate: it takes DIR, --repos, --arches and --target only" >&2; exit 2; }
[ -z "$repos$arches" ] || [ "$obsbuild" = 1 ] || { echo "gate.sh: --repos and --arches go with --obs-build" >&2; exit 2; }
cd -P -- "$dir" || exit 2
# Anywhere else source_validator reports rc=0 over nothing: a green piece of a
# verdict about no package.
specs=( *.spec )
if [ ! -e "${specs[0]}" ] && [ -z "$(git config --get geectl.package 2>/dev/null || true)" ]; then
  echo "gate.sh: $(pwd): no *.spec and no geectl working copy — not a package checkout" >&2
  exit 2
fi
pkg=$(basename "$(pwd -P)"); gpkg=$(git config --get geectl.package 2>/dev/null || true); [ -z "$gpkg" ] || pkg=$gpkg
# A geectl working copy names its project and package in git config geectl.*:
# an OBS-native one stamps the files git tracks, keyed on the git tree; a
# git-backed one (a package OBS syncs from git, geectl.backend "git") keys its
# tree on the files OBS lists, and takes no geectl commit: a change goes by git
# PR, and the stamp is for the forward.
own=""; gitwc=""; backend=""; scm=""
own=$(git config --get geectl.project 2>/dev/null || true)
[ -z "$own" ] || gitwc=1
[ -z "$own" ] || backend=$(git config --get geectl.backend 2>/dev/null || true)
stampf=""; [ -n "$own" ] && [[ $own != */* && $pkg != */* && $pkg != .* ]] \
  && stampf="$HOME/.local/state/opensuse-packaging/gate/obs/$pkg/$own.json"
if [ "$show" = 1 ]; then
  [ -n "$stampf" ] || { echo "gate.sh: --show needs a geectl working copy" >&2; exit 2; }
  py show "$stampf" .; exit $?
fi
if [ -n "$review" ]; then
  [ -n "$stampf" ] || { echo "gate.sh: --review needs a geectl working copy" >&2; exit 2; }
  py review "$stampf" . "$review"; exit $?
fi
if [ "$obsbuild" = 1 ]; then
  [ -n "$stampf" ] || { echo "gate.sh: --obs-build needs a geectl working copy" >&2; exit 2; }
  [ "${target%%/*}" != "$own" ] || { echo "gate.sh: --obs-build --target names the project being judged: a red is compared with another project's build" >&2; exit 2; }
  # the logs go under /var/tmp, not the /tmp tmpfs; the summaries stay with the gate's output
  dl=$(mktemp -d -p /var/tmp "gate-obs-$pkg.XXXXXX") || { echo "VERDICT: UNKNOWN — no scratch directory under /var/tmp"; exit 1; }
  sums="${TMPDIR:-/tmp}/gate-$pkg/obs-build"; rm -rf "$sums"
  py obsbuild "$stampf" . "$own" "$pkg" "$dl" "$sums" "$HERE/build-summary.sh" "$repos" "$arches" "$target"; rc=$?
  rm -rf "$dl"; exit $rc
fi
log="${TMPDIR:-/tmp}/gate-$pkg"; rm -rf "$log"; mkdir -p "$log"
red=()
# %prep's process group and scratch go on every way out; a signal exits 130
prep_pid=""; bp=""
# shellcheck disable=SC2317  # run by the EXIT trap
cleanup() {
  [ -z "$prep_pid" ] || { kill -TERM -- "-$prep_pid" 2>/dev/null; wait "$prep_pid" 2>/dev/null; }
  [ -z "$bp" ] || { chmod -R u+w "$bp" 2>/dev/null; rm -rf "$bp"; }
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
show() {   # $1 name, $2 rc, $3 output file
  printf '## %s: rc=%s\n' "$1" "$2"
  if [ $full -eq 1 ]; then cat "$3"; else tail -n 12 "$3"; fi
  [ "$2" -eq 0 ] || red+=("$1")
}

# The SR target, and whether this checkout's history is the target's. A branch
# of a stale copy in another project, submitted to Factory's devel project,
# deletes the devel entries the copy never had (sr#1392134: hardware's 0.9.5
# copy filed to devel:languages:python at 0.9.8). Only for geectl working
# checkouts; a git checkout names its target with --git-base.
tgt=""; tprj=""; tpkg=""
if [ -n "$own" ]; then
  : > "$log/target.txt"; rc=0
  origin=$(py link . "$own" "$pkg" 2> "$log/link.err"); lrc=$?
  if [ $lrc -ne 0 ]; then
    echo "UNKNOWN: cannot read the checkout's link: geectl remote link-target $own $pkg failed" >> "$log/target.txt"; rc=1
  fi
  oprj=${origin%%/*}; base=${oprj:-$own}; bpkg=$pkg; [ -z "$origin" ] || bpkg=${origin#*/}
  devel=""; drc=-1
  devel_of() { devel=$(timeout 60 "$HERE/devel-of.sh" "$pkg" 2>> "$log/target.txt"); drc=$?; }
  tgt=$target
  if [ -z "$tgt" ]; then
    if [ -n "$oprj" ] && [[ $oprj =~ ^(openSUSE|SUSE): ]] && [ "$oprj" != openSUSE:Factory ]; then
      tgt=$origin                    # maintenance work: the branched update project
    else
      devel_of
      case $drc in
        0) tgt=$devel ;;
        3|4) tgt=${origin:-$own/$pkg}; echo "note: $pkg has no devel project in openSUSE:Factory: target $tgt" >> "$log/target.txt" ;;
        6) echo "RED: $devel (a rename passes --target)" >> "$log/target.txt"; rc=1 ;;
        *) echo "UNKNOWN: Factory's devel project for $pkg could not be read (devel-of.sh exit $drc): pass --target" >> "$log/target.txt"; rc=1 ;;
      esac
    fi
  fi
  if [ -n "$tgt" ]; then
    tprj=${tgt%%/*}; tpkg=$pkg; [[ $tgt == */* ]] && tpkg=${tgt#*/}
    if [ "$tprj" = "$own" ] && [ "$backend" = git ]; then
      echo "OK: $own is the target, by git PR (a scmsync package takes no geectl commit)" >> "$log/target.txt"
    elif [ "$tprj" = "$own" ] && [ -n "$gitwc" ]; then
      echo "OK: $own is the target, by geectl commit" >> "$log/target.txt"
    elif [ "$tprj" = "$own" ]; then
      echo "OK: a direct commit to $own, the target" >> "$log/target.txt"
    elif [ "$tprj" = "$base" ]; then
      echo "OK: the checkout is based on $base, the target is $tprj/$tpkg" >> "$log/target.txt"
    elif [ "$tprj" = openSUSE:Factory ]; then
      [ $drc -ge 0 ] || devel_of
      case $drc in
        0) if [ "${devel%%/*}" = "$base" ]; then
             echo "OK: a forward from Factory's devel project $base to $tprj/$tpkg" >> "$log/target.txt"
           else
             echo "RED: openSUSE:Factory takes $pkg from its devel project ${devel%%/*}; this checkout is based on $base" >> "$log/target.txt"; rc=1
           fi ;;
        3|4) echo "note: $pkg has no devel project in openSUSE:Factory; the checkout is based on $base" >> "$log/target.txt" ;;
        *) echo "UNKNOWN: Factory's devel project for $pkg could not be read (devel-of.sh exit $drc)" >> "$log/target.txt"; rc=1 ;;
      esac
    elif timeout 60 geectl remote package-meta "$tprj" "$tpkg" --format json > /dev/null 2> "$log/target-meta.err"; then
      echo "RED: the checkout is based on $base/$bpkg, the SR goes to $tprj/$tpkg: its .changes history is not the target's — branch the target (geectl branch branch-package --project $tprj --package $tpkg --live), or pass --target $base if $base really is where this goes" >> "$log/target.txt"; rc=1
    elif grep -q 'not_found' "$log/target-meta.err"; then
      # a misspelt project would pass as a new package against the committed copy
      if timeout 60 geectl remote project-meta "$tprj" --format json > /dev/null 2> "$log/target-meta.err"; then
        echo "note: $tprj/$tpkg does not exist: a new package there" >> "$log/target.txt"
      elif grep -q 'not_found' "$log/target-meta.err"; then
        echo "RED: the target project $tprj does not exist — check --target" >> "$log/target.txt"; rc=1
      else
        echo "UNKNOWN: cannot read $tprj/_meta: $(head -n 1 "$log/target-meta.err")" >> "$log/target.txt"; rc=1
      fi
    else
      echo "UNKNOWN: cannot read $tprj/$tpkg/_meta: $(head -n 1 "$log/target-meta.err")" >> "$log/target.txt"; rc=1
    fi
  fi
  show target $rc "$log/target.txt"
fi

# A fresh `geectl mkpac` tracks nothing until `geectl add`, and that tree's key is
# the same whatever the files hold: a review bound to it would bind nothing.
if [ -n "$stampf" ]; then
  py tracked . > "$log/tracked.txt"; show tracked $? "$log/tracked.txt"
fi

# A package never ships a file named like one of this skill's scripts: told to
# "run scripts/gate.sh in the checkout", agents wrote their own there, and one
# printed GREEN for a tree the real gate called red.
: > "$log/skill-scripts.txt"; rc=0
for f in "$HERE"/*.sh "$HERE"/*.py; do
  for c in "scripts/${f##*/}" "${f##*/}"; do
    [ ! -e "$c" ] || { echo "$c: named like the skill's own ${f##*/}: delete it, and run $f itself" >> "$log/skill-scripts.txt"; rc=1; }
  done
done
[ $rc -eq 0 ] && echo "OK: no file named like a skill script" >> "$log/skill-scripts.txt"
show skill-scripts $rc "$log/skill-scripts.txt"

sandbox() {   # sandbox [writable dir]: the bwrap arguments, in sbx (the parses' and %prep's)
  # only /usr and /etc of the host, never / (core dumps, journals, other users'
  # files), and a HOME of its own; run under env -i with HOME=/tmp/home, so not
  # even bwrap's own PID 1 holds the gate's env
  sbx=(--unshare-net --unshare-pid --unshare-ipc --die-with-parent --new-session
       --ro-bind /usr /usr --ro-bind /etc /etc --dev /dev --proc /proc
       --tmpfs /tmp --tmpfs /var/tmp --tmpfs /run --dir /tmp/home)
  local x
  for x in /bin /sbin /lib /lib64 /lib32 /libx32 /var/lib/rpm; do   # usrmerge links, the rpm db
    if [ -L "$x" ]; then sbx+=(--symlink "$(readlink "$x")" "$x")
    elif [ -d "$x" ]; then sbx+=(--ro-bind "$x" "$x"); fi
  done
  sbx+=(--ro-bind "$PWD" "$PWD" --chdir "$PWD")
  [ -z "${1:-}" ] || sbx+=(--bind "$1" "$1")
}
# Every rpm parse here (rpmspec -P of each flavour and of spec-cleaner's output,
# rpmspec -q --buildrequires, rpm --eval of a BuildRequires value) runs in that
# sandbox under env -i, with PATH=/usr/bin:/bin (the caller's could name the
# checkout, as an empty or . entry does), the locale and HOME=/tmp/home: a spec's
# %(...) and Lua see no network, nothing of $HOME, and the checkout read-only,
# with a fresh directory holding its copy of the spec the only place to write.
# Without bwrap, or where it is denied user namespaces (a container), the specs
# parse unsandboxed, as before, and rpmspec says so; any other failure to start
# it is red and nothing parses, so a caller's environment cannot switch it off.
# The denials, in bubblewrap's words on a line of its own ("bwrap: ..."): no user
# namespaces in the kernel (EINVAL) or for this user (EPERM, "creating" in older
# releases), none left (ENOSPC, as user.max_user_namespaces=0 leaves it), and a
# container refusing the uid map, /proc, lo or a slave / with EPERM or EACCES.
# Its generic "Creating new namespace failed: <error>" (EAGAIN under a process
# limit, ENOMEM), and those container steps failing otherwise, are no denial.
USERNS='^bwrap: (Creating new namespace failed, likely because the kernel does not support user namespaces'
USERNS+='|No permissions to (create a|creating) new namespace'
USERNS+='|Creating new namespace failed: nesting depth or /proc/sys/user/max_\*_namespaces exceeded \(ENOSPC\)'
USERNS+='|(setting up uid map|Can.t mount proc on .*|loopback: Failed .*|Failed to make / slave)'
USERNS+=': (Operation not permitted|Permission denied)$)'
nosbx=""; sbxbad=""
if [ ! -x "$BWRAP" ]; then
  nosbx="bwrap is not installed"
elif ! { sandbox; perr=$("$ENVCMD" -i PATH=/usr/bin:/bin HOME=/tmp/home "$BWRAP" "${sbx[@]}" true 2>&1); }; then
  perr=$(printf '%s' "$perr" | python3 -I "$HERE/_sanitize.py")
  if grep -qE "$USERNS" <<<"$perr"; then nosbx=${perr%%$'\n'*}
  else sbxbad=${perr%%$'\n'*}; sbxbad=${sbxbad:-bwrap exited without a word}; fi
else
  pre=("$ENVCMD" -i PATH=/usr/bin:/bin HOME=/tmp/home)
  [ -z "${LANG:-}" ] || pre+=(LANG="$LANG"); [ -z "${LC_ALL:-}" ] || pre+=(LC_ALL="$LC_ALL")
  GATE_SANDBOX=$(printf '%s\037' "${pre[@]}" "$BWRAP" "${sbx[@]}"); export GATE_SANDBOX=${GATE_SANDBOX%$'\037'}
fi
if [ -n "$sbxbad" ]; then sbxsay="nothing parses: the sandbox does not start ($sbxbad)"
elif [ -n "$nosbx" ]; then sbxsay="the parse runs unsandboxed here ($nosbx)"
else sbxsay="the parse itself runs in the sandbox"; fi

# Parse surface: the parse-time code each spec adds over openSUSE:Factory/<pkg>'s
# (_parse_scan.py), read as text, for the review. Information only, never red: a
# text scan cannot see everything rpm runs, which is why the parses below run in
# a sandbox where the host has one. Only a tree with a construct needs Factory's
# copy, read from openSUSE's OBS through geectl's default instance.
: > "$log/parse-surface.txt"; pf=openSUSE:Factory/$pkg; pb="$log/parse-base"; nocmp=""
need=$(timeout 60 python3 -I "$HERE/_parse_scan.py" needs . 2> "$log/parse-needs.err"); nrc=$?
short=$(grep '^incomplete: ' <<< "$need"); need=$(grep -v '^incomplete: ' <<< "$need")
if [ $nrc -ne 0 ] && [ $nrc -ne 4 ]; then
  nocmp="the scan failed (exit $nrc): $(head -n 1 "$log/parse-needs.err")${need%%$'\n'*}"
elif [ -z "$need" ] && [ -n "$short" ]; then
  { printf '%s\n' "$short"
    echo "note: the text scan stopped short (incomplete: above): a spec it did not read may hold parse-time constructs"; } >> "$log/parse-surface.txt"
elif [ -z "$need" ]; then
  echo "OK: no spec holds a parse-time construct the text scan can see" >> "$log/parse-surface.txt"
else
  mkdir -p "$pb"
  py listfiles openSUSE:Factory "$pkg" "$log/parse-factory.json" 2> "$log/parse-factory.err"; lrc=$?
  if [ $lrc -eq 0 ]; then
    while IFS= read -r f; do
      py hasfile "$log/parse-factory.json" "$f" || continue   # Factory lacks it
      if ! timeout 60 geectl remote cat openSUSE:Factory "$pkg" "$f" --format text > "$pb/$f" 2> "$log/parse-factory.err"; then
        rm -f "$pb/$f"
        grep -q -e 'not_found' -e 'returned 404' -e 'returned 410' "$log/parse-factory.err" || nocmp="cannot read its $f: $(head -n 1 "$log/parse-factory.err")"
      fi
    done <<< "$need"
  elif [ $lrc -eq 1 ]; then
    rm -f "$log/parse-factory.json"
    echo "note: $pf does not exist: every construct counts as new" >> "$log/parse-surface.txt"
  else
    nocmp="cannot list it: $(head -n 1 "$log/parse-factory.err")"
  fi
  if [ -z "$nocmp" ]; then
    timeout 120 python3 -I "$HERE/_parse_scan.py" scan . "$pb" "$log/parse-factory.json" > "$log/parse-added.txt" 2>&1; src=$?
    n=$(grep -v '^incomplete: ' "$log/parse-added.txt" | grep -c '^[^ ]')
    case $src in
      0) echo "OK: no new parse-time construct found against $pf (a text heuristic; $sbxsay)" ;;
      1|4) cat "$log/parse-added.txt"
         [ "$n" = 0 ] || echo "note: $n construct(s) of parse-time code $pf lacks verbatim, or whose file or macro changed: information for the review, never red; read them as text"
         ! grep -q '^incomplete: ' "$log/parse-added.txt" \
           || echo "note: the comparison with $pf is incomplete (incomplete: above): what it could not tell is not known to be verbatim" ;;
      124) nocmp="the scan did not finish in 120 s" ;;
      *) nocmp="the scan failed (exit $src): $(head -n 1 "$log/parse-added.txt")" ;;
    esac >> "$log/parse-surface.txt"
  fi
fi
[ -z "$nocmp" ] || printf 'note: no comparison with %s: %s\n' "$pf" "$nocmp" | python3 -I "$HERE/_sanitize.py" >> "$log/parse-surface.txt"
show parse-surface 0 "$log/parse-surface.txt"

if command -v /usr/lib/obs/service/source_validator >/dev/null 2>&1 || [ -x /usr/lib/obs/service/source_validator ]; then
  /usr/lib/obs/service/source_validator --outdir "$log/sv" > "$log/source_validator.txt" 2>&1; rc=$?
  # factory-auto (check_source.py) declines on these although the validator exits 0
  na=$(grep -E 'Attention.*not mentioned' "$log/source_validator.txt")
  [ -z "$na" ] || printf '%s\n' "${na//(W) /ERROR: factory-auto declines this: }" >> "$log/source_validator.txt"
  show source_validator $rc "$log/source_validator.txt"
  [ -z "$na" ] || [ $rc -ne 0 ] || red+=(source_validator)
else
  echo "## source_validator: SKIPPED (not installed)"; red+=(source_validator)
fi

# factory-auto's check_urls: every remote Source downloads and equals the
# committed file. The downloads go under /var/tmp, not the /tmp tmpfs.
if [ -x /usr/lib/obs/service/download_files ]; then
  if dl=$(mktemp -d -p /var/tmp "gate-dl-$pkg.XXXXXX"); then
    /usr/lib/obs/service/download_files --enforceupstream yes --enforcelocal yes --outdir "$dl" \
      > "$log/download_files.txt" 2>&1; rc=$?
    rm -rf "$dl"
  else
    echo "UNKNOWN: no scratch directory under /var/tmp" > "$log/download_files.txt"; rc=1
  fi
  [ $rc -eq 0 ] && echo "OK: every remote source downloads and matches the committed file" >> "$log/download_files.txt"
  show download_files $rc "$log/download_files.txt"
else
  echo "## download_files: SKIPPED (not installed)"; red+=(download_files)
fi

# The spec as rpm reads it. rpmspec -P expands every macro, comments included:
# opencode sr#1394137 was declined for "%prep" in a comment ("Unknown tag:
# %prep"), and codenomad's "# %{cargo_test} ..." comment ran cargo test. Parsing
# runs the spec's %(...): in the sandbox above where the host has one.
# A parse that stops for want of the build root (a macro a BuildRequires
# defines) is UNKNOWN, not red, and named on the verdict line.
hostnote=""
if [ -n "$sbxbad" ]; then
  echo "RED: the sandbox does not start ($sbxbad): nothing parses the specs" > "$log/rpmspec.txt"
  show rpmspec 1 "$log/rpmspec.txt"
elif command -v rpmspec >/dev/null 2>&1; then
  : > "$log/rpmspec.txt"; rc=0
  for s in "${specs[@]}"; do
    [ -e "$s" ] || continue
    py parse "$s" "$log" >> "$log/rpmspec.txt" || rc=1
  done
  [ -z "$nosbx" ] || echo "note: no sandbox here ($nosbx): the specs parse unsandboxed" >> "$log/rpmspec.txt"
  [ $rc -eq 0 ] && ! grep -q '^UNKNOWN' "$log/rpmspec.txt" \
    && echo "OK: every spec parses in each build OBS runs, and no comment expands into a section name or commands" >> "$log/rpmspec.txt"
  # what this host could not judge goes on the verdict line
  while IFS= read -r l; do hostnote+="${hostnote:+; }$l"; done \
    < <(sed -n 's/^UNKNOWN: \(.*\): rpmspec -P stopped on what this host lacks: \(.*\) — the build log decides$/\1: \2/p' "$log/rpmspec.txt")
  show rpmspec $rc "$log/rpmspec.txt"
else
  echo "## rpmspec: SKIPPED (not installed)"; red+=(rpmspec)
fi

# %prep, unless a local build already ran it (--build-log): photocraft's patch
# no longer applied while the gate was GREEN, electron's %prep died on
# "unexpected EOF". %prep is the package's code (nodejs-electron runs a python
# script from its tarball, others ./autogen.sh or ./configure), so rpmbuild -bp
# runs in a bwrap sandbox: no network, only /usr and /etc of the host, $HOME
# empty, the checkout read-only, only the scratch directory under /var/tmp
# writable, no environment but PATH=/usr/bin:/bin and HOME. Without a sandbox that starts it
# does not run at all. A pass is cached by the hash of the spec, the sources and
# rpm's version. What only the
# build root has (a missing BuildRequires' file, tool or module, a source a
# service makes, an arch the spec builds) leaves %prep UNKNOWN, not red.
tmo=${GATE_PREP_TIMEOUT:-900}
if [ ${#buildlogs[@]} -gt 0 ]; then
  echo "note: not run: the --build-log build ran %prep" > "$log/prep.txt"; show prep 0 "$log/prep.txt"
elif ! command -v rpmbuild >/dev/null 2>&1; then
  echo "## prep: SKIPPED (no rpmbuild)"; red+=(prep)
elif [ -n "$sbxbad" ]; then
  echo "RED: %prep not run: the sandbox does not start ($sbxbad)" > "$log/prep.txt"; show prep 1 "$log/prep.txt"
elif [ -n "$nosbx" ]; then
  why="no sandbox ($nosbx)"
  echo "UNKNOWN: %prep not run: $why" > "$log/prep.txt"; hostnote+="${hostnote:+; }%prep: $why"
  show prep 0 "$log/prep.txt"
else
  : > "$log/prep.txt"; rc=0
  # what %prep may unpack, against what /var/tmp has (shared with build roots)
  need=$(py need .); avail=$(df -Pk /var/tmp 2>/dev/null | awk 'NR == 2 { print $4 }')
  for s in "${specs[@]}"; do
    [ -e "$s" ] || continue
    if [ -e "$log/hostonly.$s" ]; then
      echo "UNKNOWN: %prep of $s not run: rpmspec -P stopped on this host" >> "$log/prep.txt"
      hostnote+="${hostnote:+; }$s: %prep not run"; continue
    elif command -v rpmspec >/dev/null 2>&1 && [ ! -e "$log/parsed.$s" ]; then
      echo "$s: not run: the spec does not parse" >> "$log/prep.txt"; rc=1; continue
    fi
    key=$(py prepkey "$s") || key=""
    cache="${XDG_CACHE_HOME:-$HOME/.cache}/opensuse-packaging/prep/$key"
    if [ -n "$key" ] && [ -e "$cache" ]; then
      echo "OK: %prep of $s passed on these sources before (cached)" >> "$log/prep.txt"; continue
    fi
    if ! [[ $avail =~ ^[0-9]+$ ]] || [ "$avail" -lt "$need" ]; then
      why="not enough free space under /var/tmp (${avail:-?} KiB free, %prep may unpack $need KiB)"
      echo "UNKNOWN: %prep of $s not run: $why" >> "$log/prep.txt"; hostnote+="${hostnote:+; }$s: $why"; continue
    fi
    if ! bp=$(mktemp -d -p /var/tmp "gate-prep-$pkg.XXXXXX"); then
      bp=""; echo "UNKNOWN: no scratch directory under /var/tmp for %prep" >> "$log/prep.txt"; rc=1; continue
    fi
    rs="$PWD/$s"; [ ! -e "$log/rpm.$s" ] || rs="$log/rpm.$s"   # @BUILD_FLAVOR@ set as OBS sets it
    cp "$rs" "$bp/rpm.spec"; t0=$SECONDS
    # in the background, so a signal can kill its process group (the EXIT trap)
    sandbox "$bp"
    "$TIMEOUTCMD" -k 30 "$tmo" "$ENVCMD" -i PATH=/usr/bin:/bin HOME=/tmp/home "$BWRAP" "${sbx[@]}" rpmbuild -bp --nodeps --define "_topdir $bp" --define "_sourcedir $PWD" --define "_builddir $bp/BUILD" \
      "$bp/rpm.spec" > "$log/prep.$s.log" 2>&1 &
    prep_pid=$!; wait "$prep_pid"; prc=$?; prep_pid=""
    chmod -R u+w "$bp"; rm -rf "$bp"; bp=""
    if [ $prc -eq 0 ]; then
      echo "OK: %prep of $s ran in $((SECONDS - t0)) s" >> "$log/prep.txt"
      [ -z "$key" ] || { mkdir -p "${cache%/*}" && : > "$cache"; }
    elif [ $prc -eq 124 ] || [ $prc -eq 137 ]; then
      echo "UNKNOWN: %prep of $s did not finish in $tmo s: build it and pass --build-log" >> "$log/prep.txt"; rc=1
    elif why=$(py hostonly "$log/prep.$s.log" "$rs" | python3 -I "$HERE/_sanitize.py"); then
      echo "UNKNOWN: %prep of $s stopped on what this host lacks: $why — the build log decides (--build-log)" >> "$log/prep.txt"
      hostnote+="${hostnote:+; }$s: $why"
    else
      { echo "$s: %prep fails ($log/prep.$s.log):"; py excerpt "$log/prep.$s.log" | python3 -I "$HERE/_sanitize.py"; } >> "$log/prep.txt"; rc=1
    fi
  done
  show prep $rc "$log/prep.txt"
fi

# spec-cleaner as the skill runs it (core directive 3), in every build mode: the
# four policy flags and a fresh -o per spec. A diff is red unless it is named as
# a documented deviation; a run that fails is red, never "no diff". The version is
# printed because the references describe 1.3.0 and older ones rewrite differently.
if command -v spec-cleaner >/dev/null 2>&1; then
  : > "$log/spec-cleaner.diff"; : > "$log/spec-cleaner.defects"; rc=0; changed=0
  scv=$(spec-cleaner --version 2>/dev/null | head -n 1); scv=${scv:-unknown}
  echo "spec-cleaner $scv" > "$log/spec-cleaner.txt"
  [ "$scv" = 1.3.0 ] || echo "NOTE: spec-cleaner $scv is not the documented 1.3.0: a hunk only it makes may be a version difference (references/spec-cleaner.md \"Checking a spec file\")" >> "$log/spec-cleaner.txt"
  for s in "${specs[@]}"; do
    [ -e "$s" ] || continue
    if ! spec-cleaner --remove-groups --pkgconfig --perl --tex -o "$log/cleaned.$s" "$s" > "$log/spec-cleaner.err" 2>&1; then
      echo "UNKNOWN: spec-cleaner failed on $s: $(tail -n 1 "$log/spec-cleaner.err")" >> "$log/spec-cleaner.txt"; rc=1; continue
    fi
    diff -u "$s" "$log/cleaned.$s" >> "$log/spec-cleaner.diff"; d=$?
    # a hunk that breaks a spec rpm parses is spec-cleaner's bug (1.3.2 unbraces
    # %{cargo_build} -p foo into an option error: goose failed in staging)
    if [ $d -eq 1 ]; then changed=$((changed+1))
      [ ! -e "$log/parsed.$s" ] || py cleaned "$s" "$log/cleaned.$s" "$log" >> "$log/spec-cleaner.defects"
    elif [ $d -gt 1 ]; then
      echo "UNKNOWN: could not diff $s against its cleaned copy" >> "$log/spec-cleaner.txt"; rc=1; fi
  done
  lines=$(grep -c '^[-+][^-+]' "$log/spec-cleaner.diff")
  if [ $rc -eq 0 ] && [ $changed -eq 0 ]; then
    echo "OK: spec-cleaner leaves every spec as it is" >> "$log/spec-cleaner.txt"
  elif [ $rc -eq 0 ] && [ -n "$deviation" ]; then
    echo "DEVIATION: $lines changed line(s) kept on purpose — $deviation — the change review judges $log/spec-cleaner.diff" >> "$log/spec-cleaner.txt"
  elif [ $rc -eq 0 ]; then
    apply="apply it (spec-cleaner --remove-groups --pkgconfig --perl --tex -i <spec>)"
    [ ! -s "$log/spec-cleaner.defects" ] || apply="apply the hunks it gets right by hand, not with -i: a KNOWN DEFECT below breaks the spec"
    { echo "spec-cleaner would change $lines line(s) in $changed spec(s): $apply, or name the documented deviation with --cleaner-deviation REASON"
      grep '^[-+][^-+]' "$log/spec-cleaner.diff" | head -n 8; } >> "$log/spec-cleaner.txt"; rc=1
  fi
  cat "$log/spec-cleaner.defects" >> "$log/spec-cleaner.txt"
  show spec-cleaner $rc "$log/spec-cleaner.txt"
else
  echo "## spec-cleaner: SKIPPED (not installed)"; red+=(spec-cleaner)
fi

changes=( *.changes )
if [ -e "${changes[0]}" ]; then
  # The format check is geectl's: `changelog validate` owns the newest-N
  # entries' separators, headers, bullets and author form (changes-file-format), the
  # request/staging/status mentions and the CVE rules (bug-references); the gate adds no
  # author check of its own — generate writes the author, validate checks the
  # form. With a target it also checks the older entries against the target's
  # copy, the .changes count (one entry per SR) and the patch mentions (patches-mentioned-in-changelog);
  # without one it checks the newest entries only.
  # The target validate compares against: --git-base names it explicitly; else
  # the OBS target for a branch (a branched .osc checkout's link origin, or a
  # working copy's), an explicit --target, or the committed copy (.osc/sources)
  # of a direct commit; else a git checkout's upstream, which must exist - a
  # git checkout with no upstream and no --git-base has no target to compare
  # against, so the section goes red. A geectl working copy committed to its
  # own project compares against its first commit (the checkout), the committed
  # copy the old script read; a git-backed one (geectl.backend "git") against
  # its upstream, like any git checkout; with no commit yet the OBS target
  # stands in (a package it does not have is a new package, and validate
  # skips it).
  vargs=(--entries "$entries" --format json); ptarget=""
  if [ -n "$gitbase" ]; then
    vargs+=(--target-git-ref "$gitbase")
  elif [ -n "$tprj" ] && [ "$tprj" != "$own" ]; then
    vargs+=(--target-project "$tprj" --target-package "$tpkg")
  elif [ -n "$target" ]; then
    vargs+=(--target-project "${target%%/*}" --target-package "${target#*/}")
    [[ $target == */* ]] || vargs[${#vargs[@]}-1]="$pkg"
  elif [ -d .osc/sources ]; then
    # A branched checkout compares against its link origin, not the committed
    # copy: after one osc commit the committed copy is the branch's own, so a
    # rename already committed would compare clean. Only a direct commit (no
    # link origin) counts against the committed copy.
    oproj=""; [ -f .osc/_project ] && oproj=$(head -n 1 .osc/_project)
    opkg=""; [ -f .osc/_package ] && opkg=$(head -n 1 .osc/_package)
    if [ -n "$oproj" ] && [ -n "$opkg" ]; then
      olink=$(py link . "$oproj" "$opkg" 2> "$log/link.err"); lrc=$?
      if [ $lrc -ne 0 ]; then
        notarget=1; notarget_msg="cannot read the checkout's link: geectl remote link-target $oproj $opkg failed"
      elif [ -n "$olink" ]; then
        vargs+=(--target-project "${olink%%/*}" --target-package "${olink#*/}")
      else
        vargs+=(--target-dir .osc/sources); ptarget="openSUSE:Factory/$opkg"
      fi
    else
      notarget=1; notarget_msg="cannot read the checkout's project or package from .osc/_project and .osc/_package"
    fi
  elif [ -n "$own" ]; then
    if [ "$backend" = git ]; then
      # A git-backed working copy takes no geectl commit: a change goes by git
      # PR, so it compares against the upstream ref like any git checkout, not
      # its first commit (which would count the package's whole history).
      if ref=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) && [ -n "$ref" ]; then
        vargs+=(--target-git-ref "$ref")
      else
        notarget=1
      fi
    elif root=$(git rev-list --max-parents=0 HEAD 2>/dev/null | head -n 1) && [ -n "$root" ]; then
      vargs+=(--target-git-ref "$root")
      if wlink=$(py link . "$own" "$pkg" 2> "$log/link.err"); then
        ptarget=${wlink:-openSUSE:Factory/$pkg}
      else
        notarget=1; notarget_msg="cannot read the working copy's link: geectl remote link-target $own $pkg failed"
      fi
    elif [ -n "$tprj" ]; then
      # No commit yet: no committed copy, so the OBS target the checkout
      # commits to (its own project) is the baseline; a package the target
      # does not have yet is a new package, and validate skips it.
      vargs+=(--target-project "$tprj" --target-package "$tpkg")
    else
      # No commit and no resolvable target (the target section is already
      # red): no target to compare against, so fail this section closed
      # rather than run targetless and read green inside a red gate.
      notarget=1; notarget_msg="no target to compare the .changes against - the SR target could not be resolved, pass --target"
    fi
  elif git rev-parse --show-toplevel >/dev/null 2>&1; then
    if ref=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) && [ -n "$ref" ]; then
      vargs+=(--target-git-ref "$ref")
    else
      notarget=1
    fi
  else
    notarget=1
  fi
  geectl changelog validate . "${vargs[@]}" > "$log/changelog-validate.txt" 2>&1; rc=$?
  # Only the change's own findings are judged: one in an entry older than the
  # newest --entries is not (old entries are never rewritten), nor one without
  # an entry line that a run over the target's files reports too (--git-base:
  # that ref's; a working copy of the target itself: OBS's, while still its
  # checkout revision). No target to read, a new package, or a failed read:
  # everything is judged.
  if [ $rc -ne 0 ]; then
    : > "$log/changelog-validate-base.txt"; bargs=()
    if [ -n "$gitbase" ]; then bargs=(ref "$gitbase")
    elif [ -n "$tprj" ] && [ "$tprj" != "$own" ]; then bargs=(target "$tprj" "$tpkg")
    elif [ -z "$own" ] && [ -n "$target" ]; then
      # a checkout without geectl.project names its own project in .osc/_project
      oown=""; [ -f .osc/_project ] && oown=$(head -n 1 .osc/_project)
      if [ "${target%%/*}" != "$oown" ]; then
        bargs=(target "${target%%/*}" "$pkg"); [[ $target == */* ]] && bargs[2]=${target#*/}
      fi
    elif [ -n "$own" ] && [ "$tprj" = "$own" ] && [ "$backend" != git ] && [ -n "${root:-}" ] \
        && ! git diff --quiet "$root" -- '*.spec' '*.changes'; then
      # geectl commit and update move the root: with no edit since, the tree is the committed change
      bargs=(own "$own" "$tpkg" "$root")
    fi
    if [ ${#bargs[@]} -gt 0 ] && py validatebase "$log/validate-base" "${bargs[@]}" 2>> "$log/changelog-validate-base.txt"; then
      geectl changelog validate "$log/validate-base/$(basename "$PWD")" "${vargs[@]}" >> "$log/changelog-validate-base.txt" 2>&1
    else
      rm -rf "$log/validate-base"   # a base cut short by a failed read is no base
    fi
    ! py oldentries "$log/changelog-validate.txt" "$entries" "$log/changelog-validate-base.txt" "$log/validate-base/$(basename "$PWD")" "$HERE/changes-guard.sh" \
      >> "$log/changelog-validate.txt" || rc=0
  fi
  # A direct commit counts its entries against the committed copy, but its
  # patches go on to the link origin, else Factory, as factory-auto checks
  # them at the forward: only that run's patch-mention findings are judged.
  if [ -n "$ptarget" ]; then
    geectl changelog validate . --entries "$entries" --format json --target-project "${ptarget%%/*}" --target-package "${ptarget#*/}" \
      > "$log/changelog-validate-patches.txt" 2>&1; prc=$?
    if [ $prc -ne 0 ]; then
      python3 -I -c 'import json, sys
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    try:
        err = json.loads(line).get("error") or {}
    except (ValueError, AttributeError):
        continue
    if err.get("code") == "validation_failed":
        found = [f for f in str(err.get("context", "")).splitlines()[1:] if f.split(": ")[1:2] in (["PatchesMentionedInChangelog"], ["patches-mentioned-in-changelog"])]
        print("\n".join("%s (vs %s)" % (f, sys.argv[2]) for f in found))
        sys.exit(1 if found else 0)
print("UNKNOWN: cannot check the patch mentions against %s: geectl changelog validate failed" % sys.argv[2])
sys.exit(2)' "$log/changelog-validate-patches.txt" "$ptarget" >> "$log/changelog-validate.txt"; prc=$?
      [ $prc -eq 0 ] || [ $rc -ne 0 ] || rc=$prc
    fi
  fi
  if [ -n "${notarget:-}" ]; then
    echo "UNKNOWN: ${notarget_msg:-no target to compare the .changes against - pass --git-base <target-remote>/<branch> for a git checkout with no upstream}" >> "$log/changelog-validate.txt"
    rc=2
  fi
  show changelog-validate $rc "$log/changelog-validate.txt"
  guard=(); [ -n "$amend" ] && guard+=(--amend-top "$amend"); [ -n "$squash" ] && guard+=(--squash-mine "$squash")
  # changes-guard checks a rewrap against Factory only: allowed only when the
  # target is Factory's devel project, so Factory is where the change goes next.
  norewrap=(--no-rewrap)
  if [ -n "$rewrap" ]; then
    guard+=(--rewrap-mine "$rewrap")
    if [ -n "$own" ] && [ -n "$tprj" ]; then
      [ "$drc" -ge 0 ] || devel_of
      [ "$drc" -eq 0 ] && [ "${devel%%/*}" = "$tprj" ] && norewrap=()
    fi
  fi
  if [ -n "$tprj" ] && [ "$tprj" != "$own" ]; then
    # Against the target's copy, not the checkout's own committed one: a branch
    # commits its base, so its own copy is no evidence of what the target has.
    mkdir -p "$log/target-base"; : > "$log/changes-guard.txt"; rc=0
    for ch in "${changes[@]}"; do
      if timeout 60 geectl remote cat "$tprj" "$tpkg" "$ch" --format text > "$log/target-base/$ch" 2> "$log/target-base/$ch.err"; then
        echo "### $ch vs $tprj/$tpkg" >> "$log/changes-guard.txt"
        "$HERE/changes-guard.sh" "${guard[@]+"${guard[@]}"}" --base "$log/target-base/$ch" --no-rewrap "$ch" >> "$log/changes-guard.txt" 2>&1 || rc=1
      elif grep -q -e 'not_found' -e 'returned 404' -e 'returned 410' "$log/target-base/$ch.err"; then
        echo "### $ch: not in $tprj/$tpkg, vs the committed copy" >> "$log/changes-guard.txt"
        "$HERE/changes-guard.sh" "${guard[@]+"${guard[@]}"}" "${norewrap[@]+"${norewrap[@]}"}" "$ch" >> "$log/changes-guard.txt" 2>&1 || rc=1
      else
        echo "UNKNOWN: geectl remote cat $tprj $tpkg $ch failed: $(head -n 1 "$log/target-base/$ch.err")" >> "$log/changes-guard.txt"; rc=1
      fi
    done
  else
    "$HERE/changes-guard.sh" "${guard[@]+"${guard[@]}"}" "${norewrap[@]+"${norewrap[@]}"}" "${changes[@]}" > "$log/changes-guard.txt" 2>&1; rc=$?
  fi
  show changes-guard $rc "$log/changes-guard.txt"
else
  echo "## changelog-validate / changes-guard: no *.changes in $(pwd)"; red+=(changes)
fi

# The resolved target, except a direct commit to the checkout's own project:
# its entries count against the committed copy. changes-range takes the same
# target args, without --entries — both when both apply, as the old cp_args
# did: it reads --target on a working copy or .osc checkout and --git-base
# on a git checkout, and ignores --git-base elsewhere.
range_args=(.)
if [ -n "$tprj" ] && [ "$tprj" != "$own" ]; then range_args+=(--target "$tprj/$tpkg")
elif [ -n "$target" ]; then range_args+=(--target "$target"); fi
[ -n "$gitbase" ] && range_args+=(--git-base "$gitbase")

# Releases the bump crosses that the new entries never name, or describe again:
# a note, never red, as it reads free-text headings.
timeout 120 "$HERE/changes-range.py" "${range_args[@]}" > "$log/changes-range.txt" 2>&1; rc=$?
printf '## changes-range: rc=%s (a note, never red)\n' "$rc"
if [ $full -eq 1 ]; then cat "$log/changes-range.txt"; else tail -n 12 "$log/changes-range.txt"; fi

# Each --build-log in any form build-summary.sh takes (a log, a build root, its
# name, repo-arch); the log file it read is the one checked and recorded.
blogs=()
if [ ${#buildlogs[@]} -gt 0 ]; then
  : > "$log/build-summary.short.txt"; rc=0
  for i in "${!buildlogs[@]}"; do
    out="$log/build-summary.txt"; [ "$i" = 0 ] || out="$log/build-summary.$i.txt"
    "$HERE/build-summary.sh" "${buildlogs[$i]}" > "$out" 2>&1 || rc=1
    { grep -m1 'VERDICT' "$out"; grep -A1 '^### rpmlint' "$out" | tail -1; } >> "$log/build-summary.short.txt"
    f=$(sed -n 's/^log: \(.*\)  (last written .*)$/\1/p' "$out" | head -n 1)
    if [ -n "$f" ] && [ -f "$f" ]; then blogs+=("$(realpath -- "$f")")
    else echo "RED: no build log behind --build-log ${buildlogs[$i]}: $(tail -n 1 "$out")" >> "$log/build-summary.short.txt"; rc=1; fi
  done
  if [ $rc -eq 0 ]; then py buildlogs . "${blogs[@]}" >> "$log/build-summary.short.txt" || rc=1; fi
  show build-summary $rc "$log/build-summary.short.txt"
fi

# One itemised # Legal-Review-Notice: per License: tag; several read as
# separate claims to the legal reviewer.
: > "$log/spec-notices.txt"; rc=0
for s in "${specs[@]}"; do
  [ -e "$s" ] || continue
  n=$(grep -c '^#[[:space:]]*Legal-Review-Notice:' "$s"); l=$(grep -ci '^License:' "$s")
  if [ "$n" -gt 1 ] && [ "$n" -gt "$l" ]; then
    echo "$s: $n Legal-Review-Notice blocks for $l License: tag(s) — merge them into one itemised block above the tag" >> "$log/spec-notices.txt"; rc=1
  fi
done
[ $rc -eq 0 ] && echo "OK: at most one Legal-Review-Notice per License: tag" >> "$log/spec-notices.txt"
show spec-notices $rc "$log/spec-notices.txt"

# One "# spec file for package" header per spec (rpmcrab shipped two), and
# every copyright holder the target's spec names besides SUSE survives: a
# format_spec_file or spec-cleaner run replaced a maintainer's own line (bluetui).
: > "$log/spec-header.txt"; rc=0
for s in "${specs[@]}"; do
  [ -e "$s" ] || continue
  n=$(grep -c '^# spec file for package' "$s")
  [ "$n" -le 1 ] || { echo "$s: $n '# spec file for package' headers — keep one" >> "$log/spec-header.txt"; rc=1; }
  b="$log/base.$s"; rm -f "$b"; from=""
  if [ -n "$tprj" ] && [ "$tprj" != "$own" ]; then
    if timeout 60 geectl remote cat "$tprj" "$tpkg" "$s" --format text > "$b" 2> "$b.err"; then from="$tprj/$tpkg"
    elif grep -q -e 'not_found' -e 'returned 404' -e 'returned 410' "$b.err"; then rm -f "$b"
    else echo "UNKNOWN: geectl remote cat $tprj $tpkg $s failed: $(head -n 1 "$b.err")" >> "$log/spec-header.txt"; rc=1; rm -f "$b"; fi
  elif [ -n "$gitwc" ] && root=$(git rev-list --max-parents=0 HEAD 2>/dev/null | head -n 1) && [ -n "$root" ] \
       && git show "$root:./$s" > "$b" 2>/dev/null; then from="the committed copy"
  elif ref=${gitbase:-$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)} && [ -n "$ref" ] \
       && git show "$ref:./$s" > "$b" 2>/dev/null; then from=$ref
  else rm -f "$b"; fi
  if [ -n "$from" ]; then
    if ! py copyright "$b" "$s" > "$log/copyright.txt"; then
      sed "s|^gone: |$s: a copyright line of $from is gone: |" "$log/copyright.txt" >> "$log/spec-header.txt"; rc=1
    fi
  else
    echo "note: $s: no target or committed copy to compare the copyright lines with" >> "$log/spec-header.txt"
  fi
done
[ $rc -eq 0 ] && echo "OK: one spec header, and every copyright holder of the target kept" >> "$log/spec-header.txt"
show spec-header $rc "$log/spec-header.txt"

# A spec comment says why in a line or two (references/specfile-guidelines.md
# "Spec file — general rules"): 9-line %check comments and 10-line prose
# Legal-Review-Notices were hard to review. Only the comment lines the change
# adds count, against the target's spec spec-header saved (all without one).
: > "$log/spec-comments.txt"; rc=0
for s in "${specs[@]}"; do
  [ -e "$s" ] || continue
  b=""; [ ! -e "$log/base.$s" ] || b="$log/base.$s"
  py comments "$s" "$b" >> "$log/spec-comments.txt" || rc=1
done
[ $rc -eq 0 ] && echo "OK: no comment block the change adds runs past 3 lines" >> "$log/spec-comments.txt"
show spec-comments $rc "$log/spec-comments.txt"

# A patch the change adds or edits carries a PATCH-* tag naming its file, and
# an UPSTREAM tag says where upstream has it (references/patches.md): a devel
# reviewer asked for them on sr#1385879, which no gate had checked. One the
# target ships unchanged only gets a note. Without the target's files (a new
# package, a failed lookup) every patch counts as changed.
: > "$log/patch-tags.txt"; rc=0; against=strict
if [ -n "$tprj" ] && [ "$tprj" != "$own" ]; then
  py listfiles "$tprj" "$tpkg" "$log/target-files.json" 2> "$log/target-files.err"; lrc=$?
  if [ $lrc -eq 0 ]; then
    against="$log/target-files.json"
  elif [ $lrc -ne 1 ]; then
    echo "note: cannot list $tprj/$tpkg ($(head -n 1 "$log/target-files.err")): every patch counts as changed" >> "$log/patch-tags.txt"
  fi
elif [ -n "$gitbase" ]; then
  against="git:$gitbase"                   # named by the caller: always the base
elif [ -n "$gitwc" ] && [ "$tprj" = "$own" ] && root=$(git rev-list --max-parents=0 HEAD 2>/dev/null | head -n 1) && [ -n "$root" ]; then
  against="git:$root"                      # a geectl working copy: against the base revision
elif { [ -z "$own" ] || [ -n "$scm" ] || [ -n "$gitwc" ]; } && ref=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) && [ -n "$ref" ]; then
  # a pushed fork or topic branch holds the change itself: it says nothing
  # about the target. The remote's default branch does (uncommitted edits).
  remote=$(git for-each-ref --format='%(upstream:remotename)' "$(git symbolic-ref -q HEAD)" 2>/dev/null)
  default=""; [ -z "$remote" ] || default=$(git symbolic-ref -q --short "refs/remotes/$remote/HEAD" 2>/dev/null)
  if [ "$ref" != "$default" ] && git merge-base --is-ancestor HEAD "$ref" 2>/dev/null; then
    echo "note: $ref already holds HEAD: every patch counts as changed (a fork PR passes --git-base <target ref>)" >> "$log/patch-tags.txt"
  else
    against="git:$ref"
  fi
fi
for s in "${specs[@]}"; do
  [ -e "$s" ] || continue
  # the target's spec (spec-header saved it): a patch it tags correctly must stay tagged
  b=""; [ "$against" = strict ] || [ ! -e "$log/base.$s" ] || b="$log/base.$s"
  py tags "$s" "$against" "$b" >> "$log/patch-tags.raw" || rc=1
done
# notes first, so the red lines stay in the 12 lines show prints
{ grep '^note:' "$log/patch-tags.raw"; grep -v '^note:' "$log/patch-tags.raw"; } >> "$log/patch-tags.txt" 2>/dev/null
[ $rc -eq 0 ] && echo "OK: every changed patch tagged by name, every UPSTREAM tag with its reference" >> "$log/patch-tags.txt"
show patch-tags $rc "$log/patch-tags.txt"

# factory-auto declines a request whose .changes files all equal the target's
# ("No changelog"; sr#1394259 and 16 more: vendor strips filed with the
# .changes left as it was passed every gate). A tree that differs from the
# target needs a top entry the target lacks; when the target is Factory's
# devel project, a tree that differs from Factory needs one Factory lacks,
# since the change goes there next. With --amend-top or --squash-mine, an
# entry Factory lacks is the draft that describes the change.
if [ -e "${changes[0]}" ]; then
  : > "$log/changes-entry.txt"; rc=0; tlist=""; tlabel=""; tbase="$log/entry-target"; fbase="$log/entry-factory"
  rm -rf "$tbase" "$fbase"; mkdir -p "$tbase" "$fbase"
  if [ -n "$tprj" ] && [ "$tprj" != "$own" ]; then
    tlabel="$tprj/$tpkg"
    if [ "$against" = "$log/target-files.json" ]; then
      tlist=$against
      for ch in "${changes[@]}"; do   # changes-guard fetched them
        if [ -s "$log/target-base/$ch" ]; then cp "$log/target-base/$ch" "$tbase/"
        elif ! grep -q -e 'not_found' -e 'returned 404' -e 'returned 410' "$log/target-base/$ch.err" 2>/dev/null; then
          echo "UNKNOWN: no copy of $ch from $tlabel" >> "$log/changes-entry.txt"; rc=2; fi
      done
    elif grep -q 'not_found' "$log/target-files.err" 2>/dev/null; then
      echo "note: $tlabel does not exist: a new package there, no entry to compare" >> "$log/changes-entry.txt"
    else
      echo "UNKNOWN: cannot list $tlabel" >> "$log/changes-entry.txt"; rc=2
    fi
  elif [ "${against#git:}" != "$against" ]; then
    tlist=$against; ref=${against#git:}
    # A geectl working copy compares against its base revision, the root
    # commit: that is the committed copy, not a branch the user named.
    if [ "$ref" = "$(git rev-list --max-parents=0 HEAD 2>/dev/null | head -n 1)" ]; then
      tlabel="the committed copy"
    else
      tlabel=$ref
    fi
    for ch in "${changes[@]}"; do git show "$ref:./$ch" > "$tbase/$ch" 2>/dev/null || rm -f "$tbase/$ch"; done
  else
    echo "note: no target or base ref to compare the files with" >> "$log/changes-entry.txt"
  fi
  fbound=0; fseen=0; fac=openSUSE:Factory/$pkg
  if [ $rc -eq 0 ] && [ -n "$own" ] && [ -n "$tprj" ] && [ "$tprj" != openSUSE:Factory ]; then
    [ $drc -ge 0 ] || devel_of
    [ $drc -eq 0 ] && [ "${devel%%/*}" = "$tprj" ] && fbound=1
    if [ $fbound = 1 ] || [ -n "$amend$squash" ]; then
      py listfiles openSUSE:Factory "$pkg" "$log/factory-files.json" 2> "$log/factory-files.err"; lrc=$?
      if [ $lrc -eq 0 ]; then
        fseen=1
        for ch in "${changes[@]}"; do
          if timeout 60 geectl remote cat openSUSE:Factory "$pkg" "$ch" --format text > "$fbase/$ch" 2> "$log/factory-cat.err"; then :
          elif grep -q -e 'not_found' -e 'returned 404' -e 'returned 410' "$log/factory-cat.err"; then rm -f "$fbase/$ch"
          else echo "UNKNOWN: geectl remote cat openSUSE:Factory $pkg $ch failed: $(head -n 1 "$log/factory-cat.err")" >> "$log/changes-entry.txt"; rc=2; fi
        done
      elif [ $lrc -eq 1 ]; then
        fseen=2; fbound=0   # not in Factory: every entry is new there
      else
        echo "UNKNOWN: cannot list $fac: $(head -n 1 "$log/factory-files.err")" >> "$log/changes-entry.txt"; rc=2
      fi
    fi
  fi
  tofac=""; [ "$tprj" != openSUSE:Factory ] || tofac=1   # factory-auto declines it whatever the reason
  if [ $rc -eq 0 ] && [ -n "$tlist" ]; then
    ebase=$tbase; elabel=$tlabel
    [ -z "$amend$squash" ] || [ $fseen = 0 ] || { ebase=$fbase; elabel=$fac; }
    ENTRY_FACTORY=$tofac py entry "$tlabel" "$tlist" "$elabel" "$ebase" "${changes[@]}" >> "$log/changes-entry.txt"; erc=$?
    [ $erc -eq 0 ] || rc=$erc
  fi
  if [ $rc -eq 0 ] && [ $fbound = 1 ] && [ $fseen = 1 ]; then
    py entry "$fac" "$log/factory-files.json" "$fac" "$fbase" "${changes[@]}" >> "$log/changes-entry.txt"; erc=$?
    [ $erc -eq 0 ] || rc=$erc
  fi
  # rc 1: an entry is missing, which --no-entry may waive but for Factory; 2: a lookup failed, which it never does
  if [ $rc -eq 1 ] && [ -n "$noentry" ] && [ -n "$tofac" ]; then
    echo "NO ENTRY refused: openSUSE:Factory is the target, and factory-auto declines a request with no new entry (\"No changelog\") whatever the reason" >> "$log/changes-entry.txt"
  elif [ $rc -eq 1 ] && [ -n "$noentry" ]; then
    echo "NO ENTRY: $noentry — the change review judges it" >> "$log/changes-entry.txt"; rc=0
  fi
  show changes-entry $rc "$log/changes-entry.txt"
fi

[ -z "$hostnote" ] || hostnote=$(printf '%s' "$hostnote" | python3 -I "$HERE/_sanitize.py")
if [ ${#red[@]} -eq 0 ]; then
  t=""; ne=""; grep -q '^NO ENTRY' "$log/changes-entry.txt" 2>/dev/null && ne=$noentry
  if [ -n "$stampf" ]; then
    if t=$(GATE_NO_ENTRY=$ne py stamp "$stampf" . "$own" "$pkg" "${tprj:+$tprj/$tpkg}" "${blogs[@]}"); then
      echo "${t#*$'\n'}"; t=" for tree ${t:0:12}"
    elif [ "$backend" = git ]; then t=" (no tree stamped: the checkout does not hold the files OBS lists, see tracked)"
    elif [ -n "$gitwc" ]; then t=" (no tree stamped: no tracked files in the working copy, see tracked)"
    else t=" (no tree stamped: see tracked)"; fi
  fi
  [ -z "$ne" ] || t+=", no new .changes entry: $ne"
  [ -z "$hostnote" ] || t+=", not proven on this host: $hostnote"
  if [ -n "$deviation" ] && grep -q '^DEVIATION' "$log/spec-cleaner.txt" 2>/dev/null; then
    echo "VERDICT: GREEN — all gates passed$t, spec-cleaner deviation: $deviation (diff: $log/spec-cleaner.diff; full output: $log/)"; exit 0
  fi
  echo "VERDICT: GREEN — all gates passed$t (full output: $log/)"; exit 0
fi
[ -z "$stampf" ] || rm -f "$stampf"
echo "VERDICT: RED — ${red[*]}${hostnote:+, not proven on this host: $hostnote}$review (full output: $log/)"; exit 1
