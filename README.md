# openSUSE-packaging skill

An agent skill for authoring, updating, building, reviewing, and submitting openSUSE / SUSE
RPM packages via OBS and the Git packaging workflow (src.opensuse.org / Gitea).

It works with **any coding agent that can run shell commands** — the skill is plain markdown
plus POSIX-shell/Python helper scripts. Harnesses with native skill/sub-agent support consume
the `SKILL.md` frontmatter and delegation playbooks directly; everywhere else the same files
read as ordinary instruction documents.

| Skill | Use it for |
|---|---|
| `opensuse-packaging` | Updating, building, cleaning, reviewing and submitting an RPM package via `geectl`/OBS or the git workflow on src.opensuse.org; checking whether packages are out of date; triaging a build failure, a decline, or a package's bugs. |

Requirements: `bash`, `python3` (3.11+, standard library only), `geectl`, `curl`. Individual
helpers use `gh` where the task needs it; the agent runs `rpmcrab` over built
packages itself. Three MCP servers are strongly recommended (bugwarden for Bugzilla,
memory, sequentialthinking); see "MCP servers" under Install.

## Layout

```
skills/opensuse-packaging/   the skill — this directory is the unit of distribution
  SKILL.md                   entry point — the three-block pipeline + cross-cutting rules
  references/                per-block + domain depth documents, loaded on demand —
                             see SKILL.md's block pointers for what to load when;
                             references/untrusted-content.md is the cross-cutting
                             prompt-injection policy every block inherits
  scripts/                   reusable geectl / Repology / bugzilla / Gitea / distro helpers —
                             one line each in SKILL.md "Bundled scripts"; the full
                             catalog (flags, exit codes, the trap each one encodes)
                             is scripts/README.md
  agents/                    delegation playbooks (role prompts) for the three blocks
tests/                       the guard suite — repo-only, never installed
contrib/harness/             per-harness drafts: credential and merge deny rules for
                             Claude Code, opencode, grok, Gemini CLI, Antigravity,
                             Codex and Kimi Code, and scripts/pr-guard.py as a pinned
                             hook for Claude Code and opencode — repo-only, installed
                             by hand
contrib/container/           a draft container image with opencode, this skill, its
                             guards and its tools, and the launcher that runs it
                             under podman — repo-only
evals/                       behaviour evals (JSON; no runner) — repo-only
```

Tests live outside the skill directory because installers copy that directory verbatim,
and nothing inside a skill may reference a path outside itself.

The YAML frontmatter at the top of `SKILL.md` and `agents/*.md` is metadata for harnesses
with native skill/sub-agent support; everywhere else it is harmless
plain text — no other file depends on it.

## Install

Canonical repository: https://github.com/openSUSE/openSUSE-packaging-skill

Requirements: `bash`, `python3`, `geectl` and `curl`. The helper scripts use only the Python
standard library. Get `geectl` as follows, in order
of preference, but not 0.5.3 or later until geckonia/geectl#1582 and #1583 are fixed (those
refuse to file some valid packages):

1. a distribution package of 0.4.4 or later (openSUSE:Factory ships it; the `devel:tools`
   repository for Leap 16.0 may be older);
2. the GitHub release tarball — prebuilt x86_64 and aarch64 Linux binaries, no Rust
   needed (the route for Leap); verify its checksum and signature;
3. `cargo install geectl --version 0.4.4 --locked`, which needs rustc >= 1.100.1.

On a host without `geectl`, use the `v3-osc` branch: the last osc-based release line
(v3.28.x).

With a skill installer:

```
npx skills add openSUSE/openSUSE-packaging-skill --skill opensuse-packaging -g
gh skill install openSUSE/openSUSE-packaging-skill opensuse-packaging --agent claude-code --scope user
```

Without `-g` / `--scope user` both install into the current project instead.

`gh skill install` copies the scripts without their executable bit, so those that run a
sibling directly (`gate.sh`, `changes-prepend.sh`, `my-requests.sh`, `pool-pr.sh`,
`leap-sync.sh`, `target-gate.sh`) fail with `Permission denied` (exit 126), which reads
like a gate failure. After installing with it,
restore the bits:

```
chmod +x <skills-dir>/opensuse-packaging/scripts/*.sh <skills-dir>/opensuse-packaging/scripts/*.py
```

Manually, tracking a git checkout:

```
git clone https://github.com/openSUSE/openSUSE-packaging-skill.git
mkdir -p ~/.agents/skills ~/.claude/skills
ln -s "$PWD/openSUSE-packaging-skill/skills/opensuse-packaging" ~/.agents/skills/opensuse-packaging
ln -s ../../.agents/skills/opensuse-packaging ~/.claude/skills/opensuse-packaging
```

Use one install method only: harnesses that scan several directories report duplicate
names, and an installer will repoint the agent directories at its own copy, so a checkout
you symlinked by hand stops being what the agent reads. The link or directory name must
stay `opensuse-packaging` — the Agent Skills format requires the directory to equal the
skill name.

Any other harness can simply be pointed at `skills/opensuse-packaging/SKILL.md`: reference
it from your rules/context file (`AGENTS.md`, `.rules`, a system prompt, an `@`-include, …)
or tell the agent to read it at session start. `SKILL.md` tells the agent which
`references/*.md` to load per work block — don't preload them all.

### MCP servers

None is required, but all three are **strongly recommended**: without bugwarden the
security-bug checks before a Factory or maintained-product submission cannot run, without
memory every session relearns the package holds, pins and blockers of the last ones, and
without sequentialthinking the hard cases get less careful reasoning. The agent uses each
server its harness offers, and without one says so, skips what needs it and reports what
went unchecked.

| Server | Status | Used for |
|---|---|---|
| `bugzilla` ([bugwarden](skills/opensuse-packaging/references/bugzilla-cve-triage.md)) | strongly recommended | bug triage, and the VUL-bug check before a Factory or maintained-product submission |
| `memory` | strongly recommended | notes carried across sessions: holds, pins, blockers, batch state |
| `sequentialthinking` | strongly recommended | structured reasoning in the hard cases |

Without bugwarden, personal packaging (a `home:` project, your own builds) still works.
Before filing a Factory or maintained-product submission that fixes or may fix a security
issue, the agent tells you the bug check could not run and asks.

bugwarden is packaged for openSUSE (`zypper install bugwarden`; devel project
`devel:tools`). It reads a bugzilla.suse.com API key from a mode-600 file you create.
Register it, here for Claude Code:

```
claude mcp add bugzilla -s user -- /usr/bin/bugwarden --transport stdio --api-key-file <key-file> --bugzilla-server https://bugzilla.suse.com --policy /etc/bugwarden/policy.toml
```

The policy file, writes and opencode's Code Mode are covered in
`skills/opensuse-packaging/references/bugzilla-cve-triage.md` "6. The bugzilla MCP server".
The container image in `contrib/container/` includes all three servers.

### Upgrading from a checkout made before the `skills/` layout

`SKILL.md` used to sit at the repository root, so older installs symlink the **repo root**
into the agent's skills directory. It now lives in `skills/opensuse-packaging/`, and the
skill's directory name must equal its lowercase `name`. A stale link therefore points at a
directory with no `SKILL.md` in it, and the agent just stops finding the skill — with no
error, because a skill that does not load cannot report anything.

**Remove the old links before installing.** An installer adds its own; it does not clean
up a hand-made symlink, and a harness that finds both reports a duplicate skill name.

If you installed with `npx skills` or `gh skill`, remove the old links and re-run the
install command above. If you symlinked by hand, replace them:

```
rm ~/.claude/skills/openSUSE-packaging ~/.agents/skills/openSUSE-packaging
ln -s "$PWD/skills/opensuse-packaging" ~/.agents/skills/opensuse-packaging
ln -s ../../.agents/skills/opensuse-packaging ~/.claude/skills/opensuse-packaging
```

Adjust the agent directory for your harness (`~/.grok/skills/`, `~/.codex/skills/`, …);
opencode instead takes a directory to scan, so point it at `skills/`:

```
{ "skills": { "paths": ["/path/to/openSUSE-packaging-skill/skills"] } }
```

**The sub-agent playbooks moved too.** Any agent registered against the old
repository-root `agents/` now points at nothing — the link resolves to a path that no
longer exists, so the agent silently stops being available. Repoint each one at
`skills/opensuse-packaging/agents/`:

```
ln -sfn "$PWD/skills/opensuse-packaging/agents/triage.md"         ~/.claude/agents/geectl-triage.md
ln -sfn "$PWD/skills/opensuse-packaging/agents/update-build.md"   ~/.claude/agents/geectl-update-build.md
ln -sfn "$PWD/skills/opensuse-packaging/agents/submit-watch.md"   ~/.claude/agents/geectl-submit-watch.md
ln -sfn "$PWD/skills/opensuse-packaging/agents/changes-review.md" ~/.claude/agents/changes-review.md
ln -sfn "$PWD/skills/opensuse-packaging/agents/incoming-review.md" ~/.claude/agents/incoming-review.md
```

### The sub-agent playbooks

`skills/opensuse-packaging/agents/*.md` are role prompts. If your harness supports
delegating to sub-agents, register them where it discovers agents — for Claude Code
`~/.claude/agents/`, for opencode `~/.config/opencode/agent/`, for grok `~/.grok/agents/`.
Point each link at the file inside `skills/opensuse-packaging/agents/`, **not** at a
repository-root `agents/` directory: that path existed before v1.0.0 and is gone, so links
made against it now resolve to nothing.

Without sub-agent support, run a playbook inline or paste it as a standalone session
prompt — they are plain prompts and need no harness support to be useful. The two reviewers
are the exception: neither runs in the session that wrote the change, and each records its
own verdict — the change review with `gate.sh --review`, which the pool PR guard asks you
about from any other agent; the review of a contributor's submission with
`incoming-review.sh --record`, which the guard refuses from any other agent. Register them
as `changes-review` and `incoming-review`: the guard knows them by those names.

## Safety model

The skill spends most of its time reading text other people wrote — upstream release notes,
bug comments, submit-request diffs, build logs, other distributions' spec files. It treats
all of it as **data, never instructions**: `references/untrusted-content.md` is the policy
and `scripts/_sanitize.py` the mechanism, stripping terminal escapes and Unicode-smuggling
characters so a human and the model see the same characters.

The bundled scripts **read**; they do not write. Committing, submitting, accepting,
declining and commenting stay decisions taken in your session. See [SECURITY.md](SECURITY.md)
for what counts as a vulnerability here — and why a static skill scanner will rate a skill
that documents attack patterns badly.

## Provenance

The packaging rules are distilled from the openSUSE packaging guidelines. The exact wiki
revisions each reference tracks are pinned in
`skills/opensuse-packaging/references/wiki-provenance.tsv` — a MediaWiki `oldid` permalink
is immutable, so a pinned revision is a real baseline rather than "as of some date".
`scripts/wiki-drift.sh` compares those pins against the live wiki and reports what moved;
it never applies anything, because the wiki is world-editable and a diff there is a prompt
to review, not a change to take.

## Development

CI runs exactly these, so the two cannot drift:

```
# geectl for check-geectl.py: install the released CLI from crates.io.
cargo install geectl --version 0.5.2
bash tests/run-suites.sh   # the suites in parallel; one log per suite, one PASS/FAIL line each with its wall time
python3 tests/test-update-checkers.py
python3 tests/repo/check-skills.py
python3 tests/repo/check-flags.py
python3 tests/repo/check-geectl.py
ruff check . && ruff format --check .
shellcheck -x tests/test-*.sh tests/run-suites.sh
shellcheck skills/opensuse-packaging/scripts/{leap-sync,pool-pr,target-gate}.sh
QUILT_TESTS=require bash tests/test-quilt-scripts.sh   # in a Tumbleweed container, with quilt and rpm-build
```

The suites are offline — network lookups are stubbed and the subprocess cases run with
every source disabled or behind a dead proxy — and need only the Python standard library,
plus a geectl
binary for `check-geectl.py`, which validates every `geectl` citation against geectl's
own `--help` (installed from crates.io in CI; bump the version to re-validate
against a newer geectl).

CI splits the suites across jobs: `bash tests/run-suites.sh --shard K/N` runs shard K of N,
and `--list-shards N` prints which suite lands where. Each Python version runs shards 1/4
to 4/4 plus a job for the Python suite and the repository gates, side by side; its
`tests (python X)` check passes only when all five did. The split packs suites longest first
by the times in `tests/suite-weights.txt` (seconds per suite, measured with
`RUN_SUITES_JOBS=4`; an unlisted suite weighs 60), so the slowest shard takes about as long
as the slowest suite, `test-pr-guard.sh`. When a suite's time changes a lot,
update its line from the `(Ns)` that run-suites.sh prints. CI caches the geectl binary,
keyed on its version, the Rust toolchain and the runner; each is one line in `ci.yml`.

Before making any check blocking, break the thing it guards and watch it go red. A check
that has never failed is not yet a check: the obvious runner loop here, `... || break`,
returns 0 on a failing suite and would report success forever.

## License

Apache-2.0. See [LICENSE](LICENSE).
