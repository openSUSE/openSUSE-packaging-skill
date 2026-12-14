#!/bin/bash
# Assert a .changes edit is INSERTION-ONLY: every already-committed entry must
# survive byte-for-byte. A new entry is prepended at the top; nothing below it
# may change. This is the mechanical enforcement of the hard rule "inserting a
# new .changes entry must leave every existing entry byte-for-byte intact"
# (real breach: a fan-out agent folded a standalone prior entry into its new
# one, deleting that entry's separator+date header — factory-auto passes it,
# but it silently rewrites history and misdates past work).
#
# It is the integrity companion to `geectl changelog validate` (which checks
# *format* of the newest entries). Run BOTH at every commit gate, alongside
# source_validator.
#
# Check: the committed baseline must be an exact byte-suffix of the working
# file. That holds iff all new bytes are prepended above the old content —
# a deletion or a mid-file insertion shifts the suffix and trips it.
#
# Usage: changes-guard.sh [--base FILE] [--no-rewrap] [--amend-top AUTHOR] [--squash-mine AUTHOR] [--rewrap-mine AUTHOR] [--released DIR] <pkg>.changes [...]
#   --base FILE  compare against FILE instead of the auto-detected baseline
#                (useful outside a checkout, or to diff two arbitrary versions)
#   --no-rewrap  refuse every rewrap, --rewrap-mine or not: the baseline is the
#                SR target's own copy, or Factory is not the next target
#   --amend-top AUTHOR
#                Also allow the TOPMOST committed entry to be amended — grown,
#                reworded, or rewritten, date refreshed — provided BOTH the
#                committed top entry and its replacement carry AUTHOR (YOUR own
#                name, e.g. 'Jane Packager'; never another packager's) in the
#                header, the committed one names the resolved geectl identity
#                (`geectl changelog identity`), and openSUSE:Factory's copy of
#                the .changes does not hold that entry
#                yet. Use this only for an update already committed to the devel
#                project but NOT yet accepted into openSUSE:Factory: that entry
#                describes an unreleased revision, so it is a draft, not history,
#                and keeping ONE coherent entry per submission beats stacking
#                fixup bullets. Everything BELOW the top entry is still required
#                to be byte-for-byte identical, and a foreign or released top
#                entry is still refused (real breach: sr#1385744 passed
#                --amend-top another packager's name and rewrote that packager's
#                entry in the devel project).
#   --squash-mine AUTHOR
#                Also allow the run of YOUR OWN entries at the top to be folded
#                into ONE new entry carrying AUTHOR, when the user asks for one
#                entry per submission: every entry the new one replaces must
#                name the resolved geectl identity (`geectl changelog identity`)
#                and be absent from openSUSE:Factory (the --amend-top checks,
#                for each), and every entry below the folded run stays
#                byte-for-byte identical. Another packager's entry is never
#                folded (swift-lang: a rewrite of the whole file deleted them).
#   --rewrap-mine AUTHOR
#                Also allow a format-only rewrap of an older entry (see below)
#                whose header carries AUTHOR (YOUR own name) and names the
#                resolved geectl identity, and which openSUSE:Factory does not
#                hold yet (the --amend-top checks, for each rewrapped entry).
#   --released DIR
#                openSUSE:Factory's copy of each .changes, by file name, for the
#                --amend-top, --squash-mine and --rewrap-mine checks (offline/tests; a file missing there = not in
#                Factory; the identity check still runs). Default: `geectl remote cat openSUSE:Factory <pkg> <file> --format text`, the
#                package from .osc/_package or the git checkout's directory name;
#                a 404 means a new package.
#   Baseline auto-detection order: .osc/sources/<name> (classic osc checkout),
#   .osc/<name> (older osc), then `git show HEAD:<name>` (scmsync/git package).
#   A package with no prior committed .changes (new package) passes trivially.
#
# Adding a boo#/bsc#/bnc#/CVE reference to an OLDER entry passes when that is
# the only change to it (line wrapping may move) AND a new entry is prepended
# on top to carry the edit; the same references without a new entry fail.
#
# A malformed header of an OLDER entry may be repaired, and each repair is
# printed (old -> new): `geectl commit` refuses an old one with no time, no
# " - " or a zone other than UTC, CET or CEST. The rule is geectl's (changelog/changes.rs parse_header), implemented
# here, as no geectl leaf judges a single header:
#   Day Mon DD HH:MM:SS UTC YYYY - author   (a real calendar date)
# It passes only when the committed header fails that rule, the new one meets
# it, and the entry keeps its identity: the new author text is the end of the
# old header byte for byte (the same address) with only date words before it,
# the old header holds the new month, day and year, and the time is the one the old header wrote (00:00:00
# when it wrote none; a zone name becomes UTC, the instant is not converted).
# The entry's separator and body, and every other entry, stay byte-identical;
# a well-formed header that changed, or a repair with any other change, fails.
# Whitespace-only lines between an older entry's separator and its header may
# be removed when that header meets the rule unchanged (OBS source_validator:
# "'' is not a date"); a blank line anywhere else stays content.
#
# Under --rewrap-mine, a format-only rewrap of your own older entry the SR
# target (openSUSE:Factory, or --released DIR) does not hold yet passes and is
# reported: the header stays identical, and so do the entry's bullets, in order,
# each at its nesting level with its words; only line breaks and indentation
# inside a bullet, and the marker character (-, *, +) at the same level, may
# change. A blank line, or the file's last newline, is no rewrap whitespace.
# Another packager's entry, an entry the target holds, or any entry under
# --no-rewrap stays insertion-only.
#
# Empty or whitespace-only lines removed at the very END of the committed file
# pass and are reported (`geectl changelog validate` and `geectl commit` refuse
# a .changes ending in them); such a line anywhere else, or the last line's own
# newline, is content like any other.
#
#   Exit: 0 = insertion-only (or an allowed --amend-top, --squash-mine, reference,
#         header-repair or rewrap edit, or new file), 1 = a prior entry was modified, 2 = usage error,
#         3 = an input (a .changes file or the --base FILE) is unreadable, or
#         --amend-top/--squash-mine/--rewrap-mine cannot tell whose an entry is or whether
#         Factory has it (wins over 1: the run is incomplete).
set -euo pipefail

base_override=""
no_rewrap=""
rewrap_author=""
amend_author=""
squash_author=""
released_dir=""
while :; do
  case "${1:-}" in --base|--amend-top|--squash-mine|--rewrap-mine|--released) [ $# -ge 2 ] || { echo "$1 needs a value" >&2; exit 2; };; esac
  case "${1:-}" in
    -h|--help) awk 'NR>1 { if (!/^#/) exit; print }' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    "") awk 'NR>1 { if (!/^#/) exit; print }' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
    --base) base_override=$2; shift 2 ;;
    --no-rewrap) no_rewrap=1; shift ;;
    --rewrap-mine) rewrap_author=$2; shift 2 ;;
    --amend-top) amend_author=$2; shift 2 ;;
    --squash-mine) squash_author=$2; shift 2 ;;
    --released) released_dir=$2; shift 2 ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || { awk 'NR>1 { if (!/^#/) exit; print }' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[ -z "$base_override" ] || [ -r "$base_override" ] || { echo "$base_override: unreadable" >&2; exit 3; }
[ -z "$released_dir" ] || [ -d "$released_dir" ] || { echo "$released_dir: not a directory" >&2; exit 3; }

find_base() {                      # $1 = working .changes path; echoes baseline to stdout
  local work=$1 dir bn
  if [ -n "$base_override" ]; then
    [ -r "$base_override" ] && cat -- "$base_override"
    return
  fi
  dir=$(dirname -- "$work"); bn=$(basename -- "$work")
  if [ -r "$dir/.osc/sources/$bn" ]; then
    cat -- "$dir/.osc/sources/$bn"
  elif [ -r "$dir/.osc/$bn" ]; then
    cat -- "$dir/.osc/$bn"
  elif git -C "$dir" rev-parse --show-toplevel >/dev/null 2>&1; then
    git -C "$dir" show "HEAD:./$bn" 2>/dev/null || true
  fi
}

SEP='^-------------------------------------------------------------------$'

# Byte offset just past the FIRST entry (separator + header + body) of a file,
# i.e. the start of the second separator line. Echoes nothing if there is no
# second separator (single-entry file).
rest_from_second_entry() {         # $1 = file
  awk -v sep="$SEP" 'NR>1 && $0 ~ sep {found=1} found' "$1"
}
first_entry_header() {             # $1 = file -> the header (date - author) line
  awk 'NR==2 {print; exit}' "$1"
}
first_entry_body() {               # $1 = file -> body lines of entry 1 (after header)
  awk -v sep="$SEP" 'NR>2 { if ($0 ~ sep) exit; print }' "$1"
}

# True iff: (a) everything from the baseline's SECOND entry onward is byte-identical
# in the working file, (b) BOTH top-entry headers name $3 (the caller's own
# author — the entry being replaced must be the caller's, and so must its
# replacement), and (c) the working top entry is non-empty. The top entry's
# body may be freely reworded, shrunk, or grown: it describes an update that
# has not been accepted into openSUSE:Factory yet, so its text is not history —
# it is a draft. The date on the header may also be refreshed. Everything that
# IS history (the second entry down) stays byte-protected.
amend_top_ok() {                   # $1 = work, $2 = base, $3 = author substring
  local work=$1 base=$2 author=$3 wh bh
  wh=$(first_entry_header "$work"); bh=$(first_entry_header "$base")
  [ -n "$bh" ] && [ -n "$wh" ] || return 1
  case "$bh" in *"$author"*) ;; *) return 1 ;; esac   # replaced entry is the caller's
  case "$wh" in *"$author"*) ;; *) return 1 ;; esac   # and so is the replacement
  [ -n "$(first_entry_body "$work" | grep -v '^[[:space:]]*$' || true)" ] || return 1
  diff -q <(rest_from_second_entry "$base") <(rest_from_second_entry "$work") \
       >/dev/null 2>&1
}

# Are these baseline entries (by header line) the resolved geectl identity's
# own? The identity is what `geectl changelog generate` writes, printed by
# `geectl changelog identity` (geectl #467) — the guard never re-derives it.
# 0 = yes, 1 = no, 3 = cannot tell (said on stderr).
top_mine() {                       # $1 = work, $2 = what ("the top entry"), $3... = header lines
  local work=$1 what=$2 ident name mail bh; shift 2
  ident="$(geectl changelog identity --format text 2>/dev/null)" || ident=""
  if [ -z "$ident" ]; then
    echo "$work: cannot tell whether $what is yours: geectl changelog identity failed" >&2; return 3
  fi
  name="${ident% <*}"; mail="${ident##*<}"; mail="${mail%>}"
  if [ -z "$name$mail" ]; then
    echo "$work: cannot tell whether $what is yours: geectl changelog identity printed nothing usable" >&2; return 3
  fi
  for bh in "$@"; do
    if { [ -n "$name" ] && [[ $bh == *" - $name <"* ]]; } || { [ -n "$mail" ] && [[ $bh == *"<$mail>"* ]]; }; then
      continue
    fi
    echo "$work: ERROR — $what is not yours ('$bh'; geectl changelog identity: $name <$mail>): another" \
         "packager's entry is history, never a draft. Restore it byte-for-byte and write" \
         "a new entry on top." >&2
    return 1
  done
}

# Are any of these baseline entries already in openSUSE:Factory? 0 = no, 1 = yes,
# 3 = cannot tell (said on stderr). A header line is the entry's identity.
top_released() {                   # $1 = work, $2 = what, $3... = header lines
  local work=$1 what=$2 bn pkg dir top fac err h r=0; shift 2
  bn=$(basename -- "$work"); fac=$(mktemp); err=$(mktemp)
  if [ -n "$released_dir" ]; then
    [ ! -r "$released_dir/$bn" ] || cat -- "$released_dir/$bn" > "$fac"
  else
    dir=$(dirname -- "$work"); pkg=""
    if [ -r "$dir/.osc/_package" ]; then pkg=$(tr -d '\n' < "$dir/.osc/_package")
    elif top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null); then pkg=$(basename -- "$top"); fi
    if [ -z "$pkg" ]; then
      echo "$work: cannot tell whether openSUSE:Factory has $what: no package name" \
           "(no .osc/_package, not a git checkout) — pass --released DIR" >&2; r=3
    elif ! geectl remote cat openSUSE:Factory "$pkg" "$bn" --format text > "$fac" 2> "$err"; then
      grep -q -e 'not_found' -e 'returned 404' -e 'returned 410' "$err" || { echo "$work: cannot tell whether openSUSE:Factory has $what:" \
        "geectl remote cat openSUSE:Factory $pkg $bn failed: $(head -n1 "$err")" >&2; r=3; }
      : > "$fac"
    fi
  fi
  for h in "$@"; do
    if [ $r = 0 ] && grep -qxF -- "$h" "$fac"; then
      echo "$work: ERROR — $what is already in openSUSE:Factory (released: '$h'): it is" \
           "history, not a draft. Restore it byte-for-byte and write a new entry on top." >&2
      r=1
    fi
  done
  rm -f "$fac" "$err"; return $r
}

# The working file is ONE new entry naming $3 over the baseline minus its top k
# entries (k >= 1), every byte below them identical. Prints the k replaced
# entries' header lines; exit 1 otherwise.
squash_run() {                     # $1 = work, $2 = base, $3 = author substring
  python3 -I - "$1" "$2" "$3" <<'PY'
import sys
SEP = "-" * 67
def entries(path):
    out = []
    for line in open(path, encoding="utf-8", errors="surrogateescape").read().split("\n"):
        if line == SEP: out.append([line])
        elif not out: return None
        else: out[-1].append(line)
    return out
work, base = entries(sys.argv[1]), entries(sys.argv[2])
if not work or not base: sys.exit(1)
k, top = len(base) - (len(work) - 1), work[0]
if k < 1 or work[1:] != base[k:] or len(top) < 2 or sys.argv[3] not in top[1]: sys.exit(1)
if not any(line.strip() for line in top[2:]): sys.exit(1)
for e in base[:k]: print(e[1])
PY
}

# Every baseline entry survives below the new ones, byte-for-byte or changed
# only by inserted bug/CVE references (whitespace may reflow within such an
# entry). Prints "<new entries> <entries given references>"; exit 1 otherwise.
refs_only() {                      # $1 = work, $2 = base
  python3 -I - "$1" "$2" <<'PY'
import difflib, re, sys
SEP = "-" * 67
def entries(path):
    out = []
    for line in open(path, encoding="utf-8", errors="surrogateescape").read().split("\n"):
        if line == SEP: out.append([line])
        elif not out: return None
        else: out[-1].append(line)
    return out
work, base = entries(sys.argv[1]), entries(sys.argv[2])
if not work or not base or len(work) < len(base): sys.exit(1)
new = len(work) - len(base)
REF, GLUE = r"(?:(?:boo|bsc|bnc)#\d+|CVE-\d{4}-\d{4,})", r"[\s()\[\],;:/.]*"
added = re.compile(rf"{GLUE}(?:{REF}{GLUE})+")
refs = 0
for b, w in zip(base, work[new:]):
    if b == w: continue
    if b[:2] != w[:2]: sys.exit(1)                    # separator and header
    bs, ws = (" ".join(" ".join(e[2:]).split()) for e in (b, w))
    if bs == ws: sys.exit(1)                          # a reflow, not a reference
    for tag, _, _, j1, j2 in difflib.SequenceMatcher(None, bs, ws, autojunk=False).get_opcodes():
        if tag != "equal" and (tag != "insert" or not added.fullmatch(ws[j1:j2])): sys.exit(1)
    refs += 1
print(new, refs)
sys.exit(0 if refs else 1)
PY
}

# Every baseline entry survives below the new ones byte-for-byte, but for
# malformed headers repaired as the usage text says. Prints each repair as
# "old -> new"; exit 1 otherwise, or when nothing was repaired.
header_repairs() {                 # $1 = work, $2 = base
  python3 -I - "$1" "$2" <<'PY'
import datetime, re, sys
SEP = "-" * 67
MON = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()
HEAD = re.compile(r"(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun) +(\w{3}) +(\d+) +(\d+):(\d+):(\d+) +UTC +(\d{4}) - (.*\S)\s*")
DATEISH = re.compile(r"\d+|\d+:\d+(:\d+)?|[A-Z]{2,5}|[+-]\d{4}|(?i:(mon|tue|wed|thu|fri|sat|sun|%s)[a-z]*)" % "|".join(MON))
def entries(path):
    out = []
    for line in open(path, encoding="utf-8", errors="surrogateescape").read().split("\n"):
        if line == SEP: out.append([line])
        elif not out: return None
        else: out[-1].append(line)
    return out
def parse(h):                      # (month, day, year, time, author) of a well-formed header
    m = HEAD.fullmatch(h)
    if not m or m[1] not in MON: return None
    try: datetime.datetime(int(m[6]), MON.index(m[1]) + 1, int(m[2]), int(m[3]), int(m[4]), int(m[5]))
    except ValueError: return None
    return m[1], int(m[2]), m[6], tuple(int(m[i]) for i in (3, 4, 5)), m[7]
def same(old, new):                # the repaired header is the old entry's
    mon, day, year, time, author = new
    if not old.rstrip().endswith(author): return False
    date = [t for t in re.split(r"[\s,]+", old.rstrip()[: -len(author)]) if t not in ("", "-")]
    if not all(DATEISH.fullmatch(t) for t in date): return False   # no part of the author left behind
    clock = [tuple(map(int, t.split(":"))) for t in date if re.fullmatch(r"\d+:\d+(:\d+)?", t)]
    return (mon in [t[:3].capitalize() for t in date] and year in date and len(clock) < 2
            and day in [int(t) for t in date if re.fullmatch(r"\d{1,2}", t)]
            and time == ((clock[0] + (0,))[:3] if clock else (0, 0, 0)))
work, base = entries(sys.argv[1]), entries(sys.argv[2])
if not work or not base or len(work) < len(base): sys.exit(1)
fixed = []
for b, w in zip(base, work[len(work) - len(base):]):
    if b == w: continue
    gap = next((i for i, line in enumerate(b[1:], 1) if line.strip(" \t\r\f\v")), len(b)) - 1
    if gap and len(w) > 1 and b[:1] + b[1 + gap:] == w and parse(w[1]):   # only blank lines above a good header
        fixed.append(f"{gap} blank line(s) before the header removed: {w[1]}")
        continue
    if len(b) < 2 or len(w) < 2 or b[:1] + b[2:] != w[:1] + w[2:]: sys.exit(1)
    if parse(b[1]) or not parse(w[1]) or not same(b[1], parse(w[1])): sys.exit(1)
    fixed.append(f"{b[1]} -> {w[1]}")
print("\n".join(fixed))
sys.exit(0 if fixed else 1)
PY
}

# Every baseline entry survives below the new ones, byte-for-byte or with only
# its body rewrapped: the same blank lines and bullets in the same order, each
# bullet at the same nesting level (the rank of its marker's indentation) with
# the same words. Prints the rewrapped entries' header lines; exit 1 otherwise,
# or when nothing was rewrapped.
rewrap_only() {                    # $1 = work, $2 = base
  python3 -I - "$1" "$2" <<'PY'
import sys
SEP = "-" * 67
def entries(path):
    out = []
    for line in open(path, encoding="utf-8", errors="surrogateescape").read().split("\n"):
        if line == SEP: out.append([line])
        elif not out: return None
        else: out[-1].append(line)
    return out
MARK = ("-", "*", "+")
def shape(body):
    indent = lambda line: len(line) - len(line.lstrip())
    levels = sorted({indent(l) for l in body if l.split() and l.split()[0] in MARK})
    out = []
    for line in body:
        w = line.split()
        if not w:
            out.append(("blank", line))
        elif w[0] in MARK:
            out.append(["bullet", levels.index(indent(line)), w[1:]])
        elif out and out[-1][0] != "blank":
            out[-1][2] = out[-1][2] + w
        else:
            out.append(["text", None, w])
    return [tuple(t) if t[0] == "blank" else (t[0], t[1], tuple(t[2])) for t in out]
work, base = entries(sys.argv[1]), entries(sys.argv[2])
if not work or not base or len(work) < len(base): sys.exit(1)
heads = []
for b, w in zip(base, work[len(work) - len(base):]):
    if b == w: continue
    if len(b) < 2 or b[:2] != w[:2] or shape(b[2:]) != shape(w[2:]): sys.exit(1)
    heads.append(b[1])
print("\n".join(heads))
sys.exit(0 if heads else 1)
PY
}

# What to cut off the baseline's end: the empty or whitespace-only lines after
# its last content line that the working file no longer ends in. Prints
# "<bytes> <lines>".
eof_trim() {                       # $1 = base, $2 = work
  python3 -I - "$1" "$2" <<'PY'
import sys
def tail(path):
    d = open(path, "rb").read()
    i = len(d.rstrip())
    if i == 0: return d
    nl = d.find(b"\n", i)
    return d[nl + 1:] if nl >= 0 else b""
b, w = tail(sys.argv[1]), tail(sys.argv[2])
cut = b[len(w):] if len(w) < len(b) and b.startswith(w) else b""
print(len(cut), cut.count(b"\n") + (1 if cut and not cut.endswith(b"\n") else 0))
PY
}

rc=0; unreadable=0
for work in "$@"; do
  [ -r "$work" ] || { echo "$work: unreadable" >&2; unreadable=1; continue; }
  base=$(mktemp); find_base "$work" > "$base"
  if [ ! -s "$base" ]; then
    echo "$work: OK — no prior committed .changes to protect (new file)"
    rm -f "$base"; continue
  fi
  # geectl refuses a .changes that ends in blank or whitespace-only lines, so
  # dropping those is the one removal allowed: the baseline is judged without
  # the ones the file lost.
  read -r cutb cutl < <(eof_trim "$base" "$work")
  if [ "$cutb" -gt 0 ]; then
    truncate -s "-$cutb" "$base"
    echo "$work: $cutl blank line(s) at the end of the committed .changes trimmed (allowed)"
  fi
  bsize=$(wc -c < "$base")
  # The last $bsize bytes of the working file must equal the baseline verbatim.
  if tail -c "$bsize" -- "$work" | cmp -s - "$base"; then
    echo "$work: OK — all pre-existing entries byte-for-byte intact (insertion-only)"
  elif [ -n "$amend_author" ] && amend_top_ok "$work" "$base" "$amend_author"; then
    bh=$(first_entry_header "$base")
    r=0; { top_mine "$work" "the top entry" "$bh" && top_released "$work" "the top entry" "$bh"; } || r=$?
    if [ $r = 0 ]; then
      echo "$work: OK — everything below the top entry is intact; the top entry is" \
           "yours (--amend-top: amendable while the update is not yet accepted)"
    elif [ $r = 1 ]; then rc=1
    else unreadable=1; fi
  elif [ -n "$squash_author" ] && heads=$(squash_run "$work" "$base" "$squash_author"); then
    mapfile -t hl <<<"$heads"
    r=0; { top_mine "$work" "an entry it folds" "${hl[@]}" && top_released "$work" "an entry it folds" "${hl[@]}"; } || r=$?
    if [ $r = 0 ]; then
      echo "$work: OK — ${#hl[@]} of your unreleased entries folded into one; everything" \
           "below them is intact (--squash-mine)"
    elif [ $r = 1 ]; then rc=1
    else unreadable=1; fi
  elif fixed=$(header_repairs "$work" "$base"); then
    while IFS= read -r line; do echo "$work: header repaired: $line"; done <<<"$fixed"
    echo "$work: OK — older entries changed only by repaired malformed headers"
  elif counts=$(refs_only "$work" "$base"); then
    if [ "${counts%% *}" -gt 0 ]; then
      echo "$work: OK — new entry on top; older entries changed only by added bug/CVE references"
    else
      echo "$work: ERROR — older entries gained bug/CVE references but nothing new is on top:" \
           "also prepend a new entry documenting it (e.g. '- Reference boo#N for CVE-…')." >&2
      rc=1
    fi
  elif [ -n "$rewrap_author" ] && heads=$(rewrap_only "$work" "$base"); then
    mapfile -t hl <<<"$heads"
    if [ -n "$no_rewrap" ]; then
      echo "$work: ERROR — an older entry was rewrapped, and no rewrap is allowed here (the" \
           "baseline is the SR target's copy, or Factory is not the next target): '${hl[0]}'." \
           "Restore it byte-for-byte." >&2
      rc=1
    else
      r=0
      for h in "${hl[@]}"; do
        case "$h" in *"$rewrap_author"*) ;; *)
          echo "$work: ERROR — a rewrapped entry is not yours ('$h' does not name $rewrap_author):" \
               "another packager's entry is history. Restore it byte-for-byte." >&2
          r=1 ;; esac
      done
      [ $r != 0 ] || { top_mine "$work" "a rewrapped entry" "${hl[@]}" && top_released "$work" "a rewrapped entry" "${hl[@]}"; } || r=$?
      if [ $r = 0 ]; then
        for h in "${hl[@]}"; do echo "$work: rewrapped only (same words): $h"; done
        echo "$work: OK — older entries the SR target lacks changed only by rewrapping"
      elif [ $r = 1 ]; then rc=1
      else unreadable=1; fi
    fi
  else
    echo "$work: ERROR — the committed .changes is not an exact suffix of the new file;" >&2
    echo "  a previously-committed entry was modified, reordered, or deleted." >&2
    echo "  Only a NEW entry prepended at the top is allowed. Baseline -> working diff:" >&2
    diff -u "$base" "$work" | sed -n '1,60p' | sed 's/^/  /' >&2 || true
    rc=1
  fi
  rm -f "$base"
done
[ $unreadable = 0 ] || exit 3
exit $rc
