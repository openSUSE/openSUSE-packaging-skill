#!/bin/bash
# test-doc-lint.sh — the prose must not undo the token diet. Fails when:
#   - any doc tells an agent to read a reference "whole / in full / entirely"
#     (a read verb within 60 chars of such a qualifier), or to "read SKILL.md"
#   - a `references/<file>.md "<Section>"` pointer in SKILL.md, agents/ or
#     references/ does not resolve through scripts/refsection.py (exit != 0),
#     or holds an apostrophe (it is single-quoted on a command line)
#   - a doc cites merging a PR (tea pr|pulls merge, git-obs pr merge,
#     .../pulls/N/merge) on any repository, outside a "Wrong forms" section:
#     agents never merge one
#   - a doc teaches a credential recipe outside a "Wrong forms" section: a read
#     verb on an osc, tea, gh, netrc, cookie-jar or api-key file, a token piped
#     out of `gh auth token`, a key on a command line, a concrete Authorization
#     header or a password in a URL. Credentials stay inside the tools.
#   - a doc in SKILL.md, agents/ or references/ chains `&& osc ci` or
#     `&& osc sr` after another command, which pr-guard refuses
# Exit 0 = clean; 1 = findings (file:line: message).
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom, not a broken if/then/else: pass and fail both return 0 (verified), so exactly
# one verdict is ever printed, including at the inverted `&& fail || pass` sites.
# shellcheck disable=SC2181  # rc is captured once with rc=$? and then asserted on
# several times; `if cmd; then` cannot express that.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../skills/opensuse-packaging" && pwd)"
RS="$ROOT/scripts/refsection.py"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }

# a read verb whose OBJECT is a doc (reference / SKILL.md / playbook / file) with a
# whole-file qualifier, in either order; negations and descriptions of the
# anti-pattern ("never read … whole", "a whole-file Read burns …") are excluded.
DOC='(references?/[a-z-]+\.md|SKILL\.md|references?( files?)?|playbooks?|the (whole|entire) (file|reference|doc))'
Q='(in full|whole|entire(ly)?|fully)'
PAT="\b[Rr]ead(s|ing)?\b[^.;:]{0,40}${DOC}[^.;:]{0,40}\b${Q}\b|\b[Rr]ead(s|ing)?\b[^.;:]{0,60}\b${Q}\b[^.;:]{0,40}${DOC}|\b${Q}\b[^.;:]{0,30}${DOC}[^.;:]{0,30}\b[Rr]ead\b"
# self-test: the pattern must catch a real offender and pass a benign line,
# else the lint is a no-op and reports clean for the wrong reason
probe=$(mktemp)
# shellcheck disable=SC2016  # the backticks are literal markdown in the probe text,
# not command substitution; the string must reach grep exactly as a doc would write it.
printf 'Before starting, read references/update-build.md in full.\nread `references/specfile-guidelines.md` whole first\nre-read the whole manifest before trusting it\n' > "$probe"
n=$(grep -c -E "$PAT" "$probe"); rm -f "$probe"
[ "$n" -eq 2 ] && pass "lint pattern self-test (2 offenders caught, 1 benign passed)" || fail "lint pattern self-test caught $n of 2 — the regex is broken, nothing below is trustworthy"
hits=$(grep -rn -E "$PAT" "$ROOT/SKILL.md" "$ROOT/agents" "$ROOT/references" 2>/dev/null \
       | grep -v -i -E 'never|not |no |instead|defect|burns|spends|rather than|do not|don.t|regression')
if [ -n "$hits" ]; then fail "whole-file read instruction:"; printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /" | head -10; else pass "no whole-file read instruction"; fi

ok=0; bad=0
while IFS=$'\t' read -r file sec src; do
  # the section goes in single quotes on a command line, where an apostrophe ends it
  if [[ $sec == *"'"* ]]; then bad=$((bad+1)); printf '    %s: apostrophe in %s "%s" (cut the pointer before it)\n' "$src" "$file" "$sec"
  elif python3 "$RS" "$file" "$sec" >/dev/null 2>&1; then ok=$((ok+1)); else bad=$((bad+1)); printf '    %s: unresolved %s "%s"\n' "$src" "$file" "$sec"; fi
done < <(python3 - "$ROOT" <<'PY'
import re, sys, os
root = sys.argv[1]
docs = [os.path.join(root, 'SKILL.md')] + sorted(
    os.path.join(root, d, f) for d in ('agents', 'references') for f in os.listdir(os.path.join(root, d)) if f.endswith('.md'))
for doc in docs:
    for ln, line in enumerate(open(doc, encoding='utf-8'), 1):
        for m in re.finditer(r'`((?:references|scripts|agents)/[A-Za-z0-9_.-]+\.md)`((?:\s*,?\s*"[^"]+")+)', line):
            for sec in re.findall(r'"([^"]+)"', m.group(2)):
                print(f"{m.group(1)}\t{sec}\t{os.path.relpath(doc, root)}:{ln}")
PY
)
[ $bad -eq 0 ] && pass "pointers: $ok resolve" || fail "pointers: $bad of $((ok+bad)) unresolved"

# Prints "<file>:<line>" for each merge citation.
# Headings open and close the exemption only outside fences: a "# ..." line in
# a code block is a comment, not a section.
merge_lint() {
  python3 - "$@" <<'PY'
import re, sys
MERGE = re.compile(
    r"\btea\b[^`\n]*?\b(?:pr|pulls?)\s+(?:merge|m)\b"
    r"|\bgit-obs\b[^`\n]*?\bpr\s+merge\b|/pulls/[^/\s`]+/merge\b")
HEADING = re.compile(r"^(#{1,6})\s")
WRONG = re.compile(r"^#{1,6}\s+wrong forms\b", re.I)
FENCE = re.compile(r"^\s*(```|~~~)")
for path in sys.argv[1:]:
    wrong, fence = 0, False
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            h = None if fence else HEADING.match(line)
            if FENCE.match(line):
                fence = not fence
            elif h:
                if wrong and len(h.group(1)) <= wrong:
                    wrong = 0
                if WRONG.match(line):
                    wrong = len(h.group(1))
            if not wrong and MERGE.search(line):
                print(f"{path}:{n}")
PY
}
probe="$HERE/fixtures/doc-lint/merge-advice.md"
want=$(grep -n -- '<!-- flag -->' "$probe" | cut -d: -f1 | paste -sd' ')
got=$(merge_lint "$probe" | cut -d: -f2 | paste -sd' ')
[ -n "$want" ] && [ "$got" = "$want" ] && pass "merge-advice self-test (lines $want caught, the rest passed)" \
  || fail "merge-advice self-test: caught lines '${got}', want '${want}' — the check is broken, nothing below is trustworthy"
hits=$(merge_lint "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md "$ROOT/scripts/README.md")
if [ -n "$hits" ]; then
  fail "a doc cites merging a PR outside a Wrong forms section (agents never merge one):"
  printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /"
else pass "no PR merge advice"; fi
# Prints "<file>:<line>: <what>" for each credential recipe outside a Wrong forms
# section. Slots (<token>, $VAR) and prose that only names a file pass.
cred_lint() {
  python3 - "$@" <<'PY'
import re, sys
FILE = r"(?:\.config/(?:osc|tea)\b|[/.]oscrc\b|gh/hosts\.yml|\.netrc\b|osc/cookiejar|/api-key\b(?!-))"
RECIPES = [
    (r"(?:\b(?:cat|less|more|head|tail|grep|rg|sed|awk|jq|yq|base64|source)\s|\b(?:open|safe_load)\()"
     r"[^\n|;]*?" + FILE, "reads a credential file"),
    (r"\$\(\s*gh\s+auth\s+token|\bgh\s+auth\s+token\s*[|>]", "pipes a token out of gh"),
    (r"--api-?(?:key|secret)[ =](?![<$'\"`{\[])\S", "passes a key on the command line"),
    (r"\b[Aa]uthorization\s*:\s*(?:[Tt]oken|[Bb]earer|[Bb]asic)\s+(?![<$`{\[])[\w+/=.-]{8,}",
     "a concrete Authorization header"),
    (r"://[^\s/:@<>`]+:(?![<$`{\[])[^\s/@<>`]+@", "a password in a URL"),
]
RECIPES = [(re.compile(p), what) for p, what in RECIPES]
HEADING = re.compile(r"^(#{1,6})\s")
WRONG = re.compile(r"^#{1,6}\s+wrong forms\b", re.I)
FENCE = re.compile(r"^\s*(```|~~~)")
for path in sys.argv[1:]:
    wrong, fence = 0, False
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            h = None if fence else HEADING.match(line)
            if FENCE.match(line):
                fence = not fence
            elif h:
                if wrong and len(h.group(1)) <= wrong:
                    wrong = 0
                if WRONG.match(line):
                    wrong = len(h.group(1))
            if wrong:
                continue
            for rx, what in RECIPES:
                if rx.search(line):
                    print(f"{path}:{n}: {what}")
                    break
PY
}
probe="$HERE/fixtures/doc-lint/credential-recipes.md"
want=$(grep -n -- '<!-- flag -->' "$probe" | cut -d: -f1 | paste -sd' ')
got=$(cred_lint "$probe" | cut -d: -f2 | paste -sd' ')
[ -n "$want" ] && [ "$got" = "$want" ] && pass "credential-recipe self-test (lines $want caught, the rest passed)" \
  || fail "credential-recipe self-test: caught lines '${got}', want '${want}' — the check is broken, nothing below is trustworthy"
hits=$(cred_lint "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md "$ROOT/scripts/README.md" \
  "$HERE"/../*.md "$HERE"/../contrib/harness/*.md); rc=$?
if [ $rc -ne 0 ]; then
  fail "credential-recipe lint crashed (rc=$rc): no finding is trustworthy"
elif [ -n "$hits" ]; then
  fail "a doc teaches a credential recipe (credentials stay inside the tools):"
  printf '%s\n' "$hits" | sed "s|$ROOT/||; s|$HERE/\.\./||; s/^/    /"
else pass "no credential recipe in the docs"; fi
# A recipe that chains a commit or a submit after another command: pr-guard
# refuses it (the gate judges the tree before the call runs), so an agent that
# follows it is stopped -- gate in one call, osc ci or osc sr in the next.
CHAIN='&&[[:space:]]*osc[[:space:]]+(ci|commit|checkin|sr|submitreq|submitrequest)\b'
# shellcheck disable=SC2016  # the backticks are the probe's markdown
printf 'run `gate.sh && osc ci -m x`\nthen `osc ci -m x` alone\n' | grep -cE "$CHAIN" | grep -qx 1 \
  && pass "chained-commit pattern self-test" || fail "chained-commit pattern self-test: the regex is broken"
hits=$(grep -nE "$CHAIN" "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md)
[ -z "$hits" ] && pass "no doc chains a commit or submit after another command" \
  || { fail "a doc chains osc ci/sr after another command (pr-guard refuses it):"; printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /"; }
# The geectl form of the same rule: a filing or an accept chained after
# another command is refused the same way (gate in one call, the geectl
# mutation in the next).
CHAIN_GEECLT='&&[[:space:]]*geectl[[:space:]]+(commit|request[[:space:]]+(file|refile|accept)|pull-request[[:space:]]+(submit|merge))\b'
# shellcheck disable=SC2016  # the backticks are the probe's markdown
printf 'run `gate.sh && geectl request file --live`\nthen `geectl request file --live` alone\n' | grep -cE "$CHAIN_GEECLT" | grep -qx 1 \
  && pass "chained-geectl pattern self-test" || fail "chained-geectl pattern self-test: the regex is broken"
hits=$(grep -nE "$CHAIN_GEECLT" "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md)
[ -z "$hits" ] && pass "no doc chains a geectl filing or accept after another command" \
  || { fail "a doc chains a geectl filing or accept after another command (pr-guard refuses it):"; printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /"; }
# The agent runs its own commits and requests (SKILL.md "End state"): a doc
# that tells it to confirm intent or ask before one hands the step back to
# the user, as "confirm intent first, same as osc commit" did.
ASKS='(confirm (the )?intent|ask (the user )?(first|before))[^.]*\bosc[[:space:]]+(ci|commit|sr)\b'
# shellcheck disable=SC2016  # the backticks are the probe's markdown
printf 'a commit — confirm intent first, same as `osc commit`\nshow the diff, then `osc commit`\n' | grep -ciE "$ASKS" | grep -qx 1 \
  && pass "ask-before-commit pattern self-test" || fail "ask-before-commit pattern self-test: the regex is broken"
hits=$(grep -niE "$ASKS" "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md)
[ -z "$hits" ] && pass "no doc asks for the user's go before the agent's own commit" \
  || { fail "a doc asks for a go before the agent's own commit (it runs them itself):"; printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /"; }
# The geectl form: --live is the mutation flag, and the agent runs its own
# --live mutations (dry-run is the default); a doc that tells it to confirm
# intent or ask first before one hands the step back to the user.
ASKS_GEECLT='(confirm (the )?intent|ask (the user )?(first|before))[^.]*\bgeectl\b[^.]*--live\b'
# shellcheck disable=SC2016  # the backticks are the probe's markdown
printf 'confirm intent first, then `geectl request accept 123 --live`\nrun `geectl request accept 123 --live` after the review\n' | grep -ciE "$ASKS_GEECLT" | grep -qx 1 \
  && pass "ask-before-live pattern self-test" || fail "ask-before-live pattern self-test: the regex is broken"
hits=$(grep -niE "$ASKS_GEECLT" "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md)
[ -z "$hits" ] && pass "no doc asks for the user's go before the agent's own --live mutation" \
  || { fail "a doc asks for a go before the agent's own --live mutation (it runs them itself):"; printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /"; }
# buildinfo is JSON: never grep it for the XML `<bdep` tag (entry 5).
# Prose naming `<bdep ...>` passes; only a grep for it is flagged.
BDEP='grep[[:space:]]+[^|;]*['"'"'"]<bdep'
# shellcheck disable=SC2016  # the quotes are the probe's markdown
printf 'geectl build buildinfo p k r a | grep %s<bdep%s | cut -d\" -f2\nthe set of `<bdep project=\"x\">` entries\n' "'" "'" | grep -cE "$BDEP" | grep -qx 1 \
  && pass "bdep-grep pattern self-test" || fail "bdep-grep pattern self-test: the regex is broken"
hits=$(grep -nE "$BDEP" "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md)
# The forward end-state (entry 1): accepting forwards by default, so the
# old claims are forbidden in the geectl docs.
FORWARD_PHRASES='no forward (option|flag)|does not forward|refuses? Factory as the target'
# shellcheck disable=SC2016  # the backticks are literal markdown in the probe text
printf 'Accepting does not forward.\nThere is no forward option.\ngeectl has no forward flag.\n`request file` refuses Factory as the target.\n' | grep -ciE "$FORWARD_PHRASES" | grep -qx 4 \
  && pass "forward-phrase pattern self-test" || fail "forward-phrase pattern self-test: the regex is broken"
hits=$(grep -rniE "$FORWARD_PHRASES" "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md)
[ -z "$hits" ] && pass "no doc states the stale forward end-state" \
  || { fail "a doc states the stale forward end-state (accepting forwards by default):"; printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /"; }
[ -z "$hits" ] && pass "no doc greps buildinfo for '<bdep'" \
  || { fail "a doc greps buildinfo for '<bdep' (read it as JSON instead):"; printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /"; }
# A bare `geectl local-build log` citation is missing its required
# --project (entry 6). The citation is the backticked span; prose
# naming the leaf without citing it passes.
log_lint() {
  python3 - "$@" <<'PY'
import re, sys
LOG = re.compile(r"`geectl\s+local-build\s+log\b([^`]*)`")
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            for m in LOG.finditer(line):
                # A bare leaf name is prose, not a citation: only a
                # span carrying arguments must name --project.
                if m.group(1).strip() and "--project" not in m.group(1):
                    print(f"{path}:{n}")
PY
}
probe="$HERE/fixtures/doc-lint/bare-log.md"
want=$(grep -n -- '<!-- flag -->' "$probe" | cut -d: -f1 | paste -s -d' ' -)
got=$(log_lint "$probe" | cut -d: -f2 | paste -s -d' ' -)
[ -n "$want" ] && [ "$got" = "$want" ] && pass "bare-log self-test (lines $want caught, the rest passed)" \
  || fail "bare-log self-test: caught lines '${got}', want '${want}' — the check is broken, nothing below is trustworthy"
hits=$(log_lint "$ROOT/SKILL.md" "$ROOT"/agents/*.md "$ROOT"/references/*.md)
[ -z "$hits" ] && pass "no bare geectl local-build log citation" \
  || { fail "a doc cites geectl local-build log without --project:"; printf '%s\n' "$hits" | sed "s|$ROOT/||; s/^/    /"; }
[ $fails -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
