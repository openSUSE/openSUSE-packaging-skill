# This container

You run in the openSUSE packaging container. What differs from a workstation:

- **The skill** is at `/etc/opencode/skills/opensuse-packaging`. A path to it in
  older session history (`~/.agents/skills`, `~/.claude/skills`) does not exist here.
- **No local builds here.** Every `geectl local-build` command (`build`, `chroot`, `service-run`, `precommit`, `spec-cleaner`) starts a podman container, and this container has no podman: each one fails. Builds run on OBS: use the skill's OBS-ONLY build mode (`references/update-build.md` "Build modes"), and for a Leap pool tree `target-gate.sh --remote`, never `--build`. `gate.sh` says "%prep not run: no sandbox" here every time: the sandbox needs user namespaces, which do not exist inside a container, so from here the OBS build is what proves `%prep`.
- **"Permission denied: shell" refuses one command, not the shell.** The command's
  text named a login file or directory (geectl, gh, the SSH key, the Bugzilla
  key), a process environment under `/proc`, the server password, `sudo`, or an
  opencode server subcommand. Say it without that text and go on.
- **Write files with the write tool, not a shell heredoc.** A heredoc's text is
  judged as a command, so a report that mentions one of the above is refused.
- **Pushes to src.opensuse.org** use the container's own SSH key. ssh is set up for
  it: pass no `-i` and no known-hosts option.
- **GitHub:** `gh` is logged in as the user's own account. Open upstream PRs for
  patches from it (`references/git-workflow.md` "Upstreaming patches (foreign forges)").
- **Reports go under `reports/` in the work directory.** The user cannot open
  `/var/tmp` or `/tmp` of the container; `/var/tmp` survives a restart, `/tmp` does not.
- **Sub-agents:** start an update with `geectl-update-build`, a review with
  `changes-review`, a submission with `geectl-submit-watch`, the review of a
  contributor's submission with `incoming-review`. The agent `general`
  cannot start a review. Sub-agents nest three levels deep here
  (`experimental.subagent_depth` 3): a scheduled job's find agent starts a
  package agent, which starts its reviewer.
- **A scheduled or unattended batch** (an update sweep, a bug check, a status
  run) schedules its agents by `references/batch-orchestration.md` "Lanes" and
  keeps its status with `scripts/batch-status.py event --workdir reports`
  (`reports/status/<batch-id>.json`, `.md`, `.events.jsonl`), where the user
  reads it on the host. It never calls the `question` tool: nobody answers, and
  the session blocks until someone does. A decision for the user is an
  `event … --ask`, reported in the run's output, and the run goes on. A
  **HEARTBEAT** prompt (an automation the user set up) is a checklist: do every
  step it names, in order, and reply with its one line.
- **Memory and sequential thinking are configured here**: the `memory` and
  `sequentialthinking` MCP servers. The memory graph lives in this instance's
  memory volume (`~/.local/share/mcp-memory`): it survives a restart and an
  image update. Use both as the skill says (`references/token-budget.md`
  "Memory and sequential thinking"): read memory at the start of each block,
  write each landing as it lands.
  Pass `observations` to `add_observations` as a real array of objects, never a
  quoted string; on `Expected array`, retry once with a real array, and if it
  still fails put the exact arguments echo in the report.
- **No accept, approval or decline of a contributor's submission here.** The
  guard refuses every call it would ask the user about, a comment on it too:
  report the verdict and the recorded comment, and the item as waiting for the
  user's go, which they give on the host.
