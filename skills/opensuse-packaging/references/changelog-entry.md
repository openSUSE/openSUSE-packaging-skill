# Adding a `.changes` entry — the mechanics

Owner of: the entry skeleton, the prepend-is-an-insertion HARD RULE, and the
`changes-prepend.sh` / `geectl changelog validate` / `changes-guard.sh --amend-top` mechanics.

The *format and content* rules — thematic grouping, the condense-auto-generated-changelog drop/keep list, the no-URL rule, CVE mining and the preferred security-bullet layout, the umbrella-bullet norm, and the sanctioned exceptions to editing an older entry — live in `references/changelog-rules.md` "Changelog (`*.changes`)".

Create the entry with `geectl changelog generate --write` (see "The entry skeleton" below).

## The entry skeleton

`geectl changelog generate --write` writes the entry (separator, timestamp, author, bullets) and refuses an incomplete draft. For a packaging-only change, pass `-m`/`--message` bullets — they replace the TODO summary slot.

The entry's day is space-padded: `Thu Jul  9`, never `Jul 09`.

## Author line — HARD RULE: always the full `Full Name <email>` form

The header line is `<date> - Full Name <email>` (e.g. `Jane Packager <jane@example.com>`), never a
bare email. Your own entries carry **exactly what `geectl changelog generate` writes** — the same name and the
same address — not your git identity, and not an address an
older entry happens to use (real case: sr#1385844 shipped the git address under the right name).
If a source service (`changesgenerate`) stamps the entry
with just a bare email, rewrite it to the full form before committing.

## Prepend is an *insertion*, never a rewrite — HARD RULE

**You MUST verify the old entries survived.** Insert your block immediately *above* the first
`-------` separator (with an exact-anchor edit tool, if your harness has one), or read the whole
file into a variable and write `new_entry + old_content` as **two separate statements**.

**NEVER** prepend with a single truncate-then-read expression —
`open(f,"w").write(header + open(f).read())` (Python), `echo "$new" > f` after capturing,
`sed`-in-place gone wrong: the write handle truncates the file to empty *before* the read runs, so
**every previous entry is silently deleted**.

After writing, **always verify**: the previous top entry is still present, the `-------` separator
count went up by exactly one (`grep -c '^----' <name>.changes`), and `geectl diff`/the PR diff shows a
**pure insertion**. Losing prior entries is a guaranteed Factory decline (*"please preserve
changelog entries"*). (Real case: the fastmcp/bugzilla-mcp cone — a
`open(f,"w").write(hdr+open(f).read())` one-liner truncated all three `.changes`, dropping the
`Initial package` entries; the reviewer declined all three SRs.)

## The scripts — `changes-prepend.sh`, `geectl changelog validate`, `changes-guard.sh`

- **`scripts/changes-prepend.sh` mechanizes the prepend + verification — prefer it over
  hand-editing**, because the block it emits is canonical by construction (separator count and
  insertion-only are checked; it restores the file on failure). It refuses a file that already
  differs from its committed version — see
  `references/changelog-entry.md` "One `.changes` entry per change — amend, don't stack".
- Whichever way you write it, re-run **`geectl changelog validate --entries <n>`** afterwards — the
  pre-SR format gate (`source_validator` does **not** check `.changes` format).
- **`scripts/changes-guard.sh`** is the integrity gate: the committed baseline must remain an exact
  byte-suffix of the new file, so nothing already committed can be overwritten, folded in,
  reordered or deleted. Run it at every commit gate, not just before the SR.
- **`changes-guard.sh --amend-top "<Your Name> <you@example.com>"`** is how you legitimately edit
  your OWN top entry while it is committed to devel (or pushed to an open PR/SR branch) but **not
  yet accepted into Factory** — on a git branch the auto-detected baseline is the *branch HEAD*,
  which already contains your unmerged entry. AUTHOR is always your own name: the guard checks the
  entry against your resolved identity (`geectl changelog identity` prints it) and Factory's copy, and refuses another packager's entry, an entry
  Factory already has, any change from the second entry down, and emptying the entry. Stop using
  it once the submission is accepted; the entry is history then.
- **`changes-guard.sh --squash-mine "<Your Name>"`** (and `gate.sh --squash-mine`) folds the run of
  YOUR OWN unaccepted entries at the top into ONE new entry, for when the user asks for "one entry
  from me". Each entry it folds must pass the `--amend-top` checks, and every entry below the run
  stays byte-identical. Build the file as the new entry followed by the baseline from the first
  entry you keep, never by rewriting the file: swift-lang's first attempt overwrote the whole
  `.changes` and deleted the other packagers' entries, and the second stacked a twentieth entry.
- **A bug/CVE reference added to an older entry** passes the guard only when that is the entry's
  only change and a new entry on top carries it (e.g. `- Reference boo#N for CVE-…`), and only for a bug this update fixes.
- Full flag/exit-code detail and the repair of a malformed old header the guard passes:
  `scripts/README.md` "`changes-guard.sh`" and `references/changelog-rules.md`
  "Sanctioned exception 2".

## One `.changes` entry per change — amend, don't stack

Pair edits with entries in the same turn: a `.spec` edit and its `.changes` edit land together
before the task is reported done.

On every later edit in the session **amend it**: refresh the timestamp to the new current time, and add the new bullet (nested `*` under an existing dash when it fits thematically, else a new `-`). If a previous turn already stacked a second entry that should have been an amendment, merge them under the later timestamp, preserving all bullets. Version bumps stay a separate top-level bullet within that one entry.

**The unit is the change, not the session.** While your top entry is not yet accepted (its SR or PR still open, or declined and being refiled), a later session's fix to the same change — review feedback, a reword, a forgotten bullet — amends that entry too; `changes-guard.sh --amend-top "<Name> <email>"` permits exactly that and nothing below it. When the user asks for a single entry instead, `--squash-mine` folds your own run of them into one; other packagers' entries stay.

## `.changes` records net change, not the journey

The bullet describes what a *consumer* of the package observes (different files installed,
different runtime behaviour, different ABI, different deps), not what the packager did during the
session. The test: *if I diffed the previous build's RPM contents against this build's RPM
contents, would anything differ?* If no — no bullet. Concretely, omit:

- reverted-to-status-quo experiments (tried dropping `-j1`, hit upstream's race, restored it — the
  in-spec comment recording *why* is the entire artefact);
- pure spec-comment additions/rewordings;
- whitespace/spec-cleaner-style rewrites;
- `%files` hygiene that ships the identical file set (expanding `%{_bindir}/*` to explicit names,
  adding `%dir`, hardening a glob);
- rpmlint-warning silencing with an unchanged RPM.

But don't suppress the changelog for a visible cleanup — that still gets its brief umbrella bullet,
and almost every SR must carry an entry (see `references/specfile-guidelines.md`
"Changelog (`*.changes`)" for both rules).
