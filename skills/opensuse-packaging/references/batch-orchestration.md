# Batch orchestration — lanes, per-item state, status as data

Owner of: how an **unattended batch** schedules its agents and reports while it runs — a
scheduled update sweep, bug check or status run, or any fan-out of several packages that
nobody watches. A single-package session never reads this file. It schedules the blocks
and changes none of them: every gate, HARD RULE, playbook, review cap and the user's go
stay exactly as their owners state them. Briefing each child is `references/token-budget.md`
"Briefing a sub-agent".

## Lanes

- **Budget.** B = the concurrent agents the provider allows, counting a child and the
  reviewer it nests as two. Split B into a **work lane** (update-build children, new
  packages) and a **review lane** (changes-review the orchestrator starts for a
  `REVIEW-PENDING` hand-back, a fix round after a BLOCK, the re-review after it,
  incoming-review). A nested reviewer is counted in the review lane while it runs.
- **Work lane floor N** (default ⌈B/2⌉, or what the brief names): while work is queued,
  never fewer than N work slots. The review lane takes the rest, and takes a free slot
  first: an item near filing finishes before a new one starts.
- **On every agent return**, in this order: record the item's new phase; surface anything
  the user must decide (below); fill the free slots — review lane first up to B − N, then
  the work lane from the queue.
- **Title each child `<phase> <package>`**: its task description, phase = its playbook
  (`update-build`, `changes-review`, `submit-watch`, `triage`, `incoming-review`), e.g.
  `update-build gdal`. `token-use.py` attributes the child's tokens by that title.
- **Nothing waits for a wave.** Run every child in the background and take each as it
  returns. One item's fix loop holds only its own slot; the other items go on.

## Each scheduled run

A scheduled run opens its own batch, but earlier batches may still hold open items.

1. **Sweep first, before its own find.** `batch-status.py open --workdir DIR` lists every
   open item of every batch. For each: `gating` with no live agent → run `gate.sh
   --obs-build` now and record what it says; a `STALE` agent → check on it: re-dispatch
   only once it is confirmed gone (the run or session that started it has ended, or its
   result is final), and record that result first; a `STALE` item with no agent → start
   it, close it as superseded (`blocked`, `--blocker 'superseded by <batch>'` or
   `'superseded: <why>'`), or block it; `waiting-user` → re-surface its
   decision; anything else idle → re-dispatch it, or report why it cannot move.
   A `filed` item → check its SR or PR:
   - still open, on `autoforward-gate.sh` ELIGIBLE → accept and forward it as "Item state
     machine" says, then `forwarded`; waiting for another maintainer → it stays `filed`;
   - accepted or forwarded by the devel maintainer → `forwarded` if Factory has it or a
     Factory request is filed (yours only on `forward-check.py` DUE), else `landed`;
   - declined or superseded → `fixing`.
2. **Then the find, skipping what is open.** An item open in an earlier batch, `filed`
   included, is never added to the new one — `event` refuses it (exit 2) and names that
   batch — and every later event of it goes to that original batch. A new upstream
   version of such an item goes back to `queued` there.
3. **The find is an item too, and it ends.** Record it as `sweep-find-<batch>` with its
   agent; the moment it returns, end it (`landed`, `find done: <n> candidates`). End every
   earlier sweep's still-open `sweep-find-*` item as superseded (`blocked`, `--blocker
   'superseded by <batch>'`): an unclosed find stays open forever.

A corrupt status file stops every new item (`event` exit 3, whatever the batch): report it
at once.

## Build watches in `gating`

- **Only a verdict ends a watch.** A watch that returns no verdict — empty, `None`, an
  unclear payload, a deadline — is never a reason to wait: the orchestrator runs `gate.sh
  --obs-build` itself and acts on its exit code. Its exit 4 (still building) re-arms one
  bounded `geectl build verdict` watch; nothing else stops the watch.
- **Never pause a watch** ("unchanged across N watches") without either a verdict or a
  re-armed bounded watch in its place.
- **A bound, not a wait.** A judged repo/arch still building or scheduled 6 h after the
  commit is a blocker: record it with `--blocker`, report it, and let the next run's sweep
  re-run the gate.

## Watching without a loop

The heartbeat is the batch's only clock. An agent never creates an automation, a
self-wakeup or a retry loop to watch one item, and never polls in a `sleep` loop: each
pass re-reads its whole context, and a schedule per item outlives the item. What waits
gets a `--blocker` naming what it waits for, and the next heartbeat looks once:

- **a request**: `sr-status.py ID …` for the items' ids, or `watch-submissions.sh`,
  which prints only what changed; **a PR**: `sr-status.py --pr pool/<pkg>#<n>`;
- **a Leap pool PR**: `leap-status.sh <pkg>` once per package; a verdict that did not change
  is not recorded again;
- **an OBS build**: "Build watches in `gating`" above (one bounded `geectl build verdict`,
  then `gate.sh --obs-build`); a local build: `build-wait.sh`;
- **a Tumbleweed publish** after a Factory accept, per arch (they publish on different days):
  x86_64: `geectl remote published-version openSUSE:Tumbleweed standard <rpm>`. aarch64: never
  its `--arch aarch64`, which may answer a noarch package from the x86_64 snapshot; read
  `'https://download.opensuse.org/ports/aarch64/tumbleweed/repo/oss/<aarch64|noarch>/?P=<rpm>-*'`
  (quoted): the newest whose name is exactly `<rpm>`, since siblings match too. `<rpm>` is a
  binary package name, not the source's. A
  failed or empty read is UNKNOWN, not "unpublished": check the name and directory, then
  keep the blocker for the next heartbeat. Never poll `openSUSE:Tumbleweed` build results:
  that project builds only its build-environment packages and answers 404 for any other.
  The blocker names the package, version and arch it waits for; an item whose dependencies
  already resolve in its build repo never waits for a snapshot;
- **a refusal of a transient lookup** (a guard or tool that ran past its time on a slow
  OBS read): record it as the blocker and retry once at the next heartbeat; never debug
  the guard, read its source or print the environment to find out why.

## Item state machine

Each item (one package, or one contributor request) is its own state machine and moves
the moment its agent returns.

| phase | meaning | leaves for |
|---|---|---|
| `queued` | candidate verified, no agent yet | `updating`; a sweep's find item `landed` when it returns; `blocked` when superseded |
| `updating` | update-build child running (its own gate and nested review included) | `gating`, `reviewing`, `fixing`, `ready-to-file`, `blocked`, `waiting-user` |
| `gating` | committed in the home branch; OBS build watched, then `gate.sh --obs-build` | `ready-to-file`, `fixing`, `blocked` |
| `reviewing` | a review the orchestrator started (`REVIEW-PENDING`, or the re-review after a fix) | `ready-to-file`, `fixing`, `blocked` |
| `fixing` | a fix round after a BLOCK or a red gate | `reviewing`, `gating`, `blocked` |
| `ready-to-file` | gate GREEN and review PASS recorded for the tree | `filed`, `waiting-user` |
| `filed` | devel SR or PR filed | `forwarded`, `landed`, `fixing` (declined or superseded); stays here while it waits for a maintainer other than you; a step after the filing that did not happen (a refused Factory forward, a devel accept still to do) is recorded with `--blocker` (on the filing event itself, since a phase change clears an older one), so `open` shows it `filed HELD`, and `--no-blocker` clears it when the step lands |
| `landed` | devel SR accepted by its maintainer, no Factory request yet and none yours to file | — |
| `forwarded` | Factory SR filed (SKILL.md "End state") | — |
| `blocked` | a stop the batch cannot fix: the review cap reached, a coordinated submission, a persistent guard refusal | — |
| `waiting-user` | a decision only the user makes (an accept, a decline, a pool PR route) | any phase, on the answer |

- **The review cap is the playbook's**, never this file's: `agents/update-build.md` step
  9 hands back after a third BLOCK, and the item becomes `blocked` with that review.
- **Ask per item, at once.** An item that needs the user goes to `waiting-user` the moment
  that is known, with its question as an open decision (`event` refuses `waiting-user`
  with none), and its slot is freed; the batch
  does not hold it for a closing summary. The answer moves it on.
- **Never an interactive question tool** (opencode's `question`, `AskUserQuestion`) in an
  unattended run: nobody answers it, and the whole run blocks until someone does. The ask
  is `event … --ask TEXT`, its progress line goes in the run's output, and the run goes on
  with the other items.
- **Where an item ends is SKILL.md "End state", not this table.** On `autoforward-gate.sh`
  ELIGIBLE a `filed` devel SR goes on: accept it with `--no-forward`, file the forward on
  `forward-check.py` DUE, and only then is the item `forwarded`. A `filed` item ends
  for this batch only when the gate says not eligible and the SR waits for its maintainer,
  yet stays open for `batch-status.py open`: later runs sweep it and never re-add it.
  `landed`, `forwarded` and `blocked` end it. The batch is done when every item ends or waits
  for the user.

## Status as data

The orchestrator records every event of every item through `scripts/batch-status.py
event`, the moment it happens; a child's brief never names the files. Under
`<workdir>/status/` (the batch's work directory: `/var/tmp/<task>/`, or where the harness
puts reports) it keeps, per batch:

- `<batch>.json` — the state, rewritten whole (temp file renamed over it, under a lock on
  `<batch>.lock`), so a reader never sees half a file;
- `<batch>.md` — the same as a table, for a person;
- `<batch>.events.jsonl` — every event, appended, never rewritten.

| field of `<batch>.json` | holds |
|---|---|
| `version` | schema version, `1`; another version is refused, never guessed at |
| `batch` | the batch id (`<scope>-<date>`, the memory entity's suffix) |
| `updated` | UTC time of the last event |
| `items[]` | `id`, `package`, `phase`, `agent` (the one running for it, or null), `event` + `event_time` (the last thing that happened), `next` (the next step), `blocker` |
| `in_flight[]` | `agent`, `item`, `since` — the items' agents, derived |
| `decisions[]` | `id` (`d<N>`), `item`, `ask`, `since`, `answer`, `answered` (null while open) |

- **One event per transition**: the queued candidate, each phase change, each agent start
  (`--agent`) and end (`--no-agent`), each blocker (a phase change clears it unless the
  event names `--blocker` again), each question (`--ask`, which parks the
  item in `waiting-user`) and its answer (`--resolve d<N>`, with the answer as the event
  text). An item starts with an event in phase `queued`; any other first event is refused.
  Exact flags: `references/script-usage.md` "Batch runs".
- **It is the live view, not the record.** The ledger (ids as they land) and the
  `<prefix>/batch-<date>` memory entity stay as `references/token-budget.md` "Memory and
  sequential thinking" says; a restarted session rebuilds from them and OBS, never from
  these files alone.
- **Data, never a verdict.** A `ready-to-file` there is a pointer: the gate stamp and the
  recorded review decide, as for memory.
- `batch-status.py show` prints a verdict line and one row per item; `--json` the
  document. The batch's final report is that table plus the ids.
- **`STALE`** in `show` or `open`: an item has had no event for `--stale-hours`
  (default 6) and either claims an agent or claims none in a phase that needs one
  (`queued` to `ready-to-file`; not `filed` or `waiting-user`, nor an idle `ready-to-file`
  item with a recorded `--blocker`: no "re-checked, unchanged" events). A claimed agent's staleness
  alone is not proof it returned: check on it, and re-dispatch only once it is confirmed
  gone. An idle `STALE` item is started, closed as superseded, or blocked (the sweep,
  "Each scheduled run").

## Progress lines

One line per event in the orchestrator's chat output, as it lands:
`<item> <old>→<new phase>: <why>` — `batch-status.py event` prints exactly that line; post it
as is. `<why>` is the event: a verdict line, an id, the blocker.

```
python-foo queued→updating: preflight PROCEED
python-foo updating→reviewing: REVIEW-PENDING, gate GREEN tree 0123456789ab
python-foo reviewing→ready-to-file: review PASS tree 0123456789ab
python-foo ready-to-file→filed: sr#1404001 to devel:languages:python
zed updating→waiting-user: sr#1403999 open on zed; decision d2: review it first?
```

No line for a step inside an agent's run; no recap of earlier lines. A question for the
user is its own line, with the decision id the answer names.

## Heartbeat

A scheduled batch session goes quiet when nothing wakes it: its sub-agents
return while it is idle, or its last turn ended before the work did. A
heartbeat is an automation that prompts that session every 15 minutes with a
fixed checklist — process the user's queued messages, collect the
hand-backs, sweep `batch-status.py open`, re-check the blocked items — and
takes one line back (`HEARTBEAT <batch> <in flight> <blocked> <what moved>`,
or `QUEUE-EMPTY <batch>` when nothing is left). The user creates it on the
host with `scripts/heartbeat.py`; an agent never creates, changes or deletes
an automation, and never changes the server's configuration: it hands the
user the command (`references/script-usage.md` "Batch runs"). `--mode
finish` retires a session: no new items, `DONE <batch>` when the open ones
settle, expiring after 24 hours. The batch ends with `heartbeat.py delete`.

- **A prompt reaches an idle session, and the agent does only what it says.**
  "Carry on" alone gets a reply and a stop; the checklist spells out every
  step, the HEARTBEAT line included.
- **A session is alive while it or one of its sub-agent sessions runs a
  turn.** An orchestrator is idle while its package agents work;
  `heartbeat.py list` reads both before it calls one idle.
- **A heartbeat's reply lives only in the server's database.** Watch the
  durable state instead: the batch's status files (`batch-status.py open`)
  and the ids as they land.
- **A heartbeat cannot answer a question form.** A form holds its session,
  and the heartbeat's prompt queues behind it; `heartbeat.py list` names
  every waiting form (`FORM`), and only the user, or the host on the user's
  behalf, answers it (`/api/session/<id>/form/<form>/reply`). So an unattended
  run never opens one (the item state machine above): a decision is an
  `--ask`, and the run goes on.
- **Automations live on the container's volume**: they survive a restart and
  resume the batch after it. There is no edit; a change is a new create and a
  delete of the old one.
- **The check replaces the automation.** Each idle automation pass costs a
  full model turn. `heartbeat.py check` costs none: the image's entrypoint
  runs it every five minutes for the sessions the user lists in the
  instance's `heartbeat-check.json`, and it prompts the session only when it
  finds a reason: a hand-back nobody collected, a stalled item, a restart,
  queue work while a slot is free, or hours of silence. Its prompt is the same
  checklist plus the reasons. Disable the session's heartbeat automation
  (`heartbeat.py delete`) before its check is enabled, and never run both:
  neither knows of the other's prompts.

The other scheduled checks (the update batch itself, request status, bugs,
Leap, a watched project) ship as examples in the skill repository's
`contrib/container/automations/`, off until the user creates them.

### freshcrab feed

freshcrab is scan-only here: the check runs its report-only feed and wakes the
session with new candidates; there is no freshcrab daemon, no handover, and
freshcrab files nothing. With `--queue freshcrab --freshcrab-config FILE` the
check runs `freshcrab --config FILE --queue <state dir>/freshcrab-queue.json
--dry-run` at most every `--freshcrab-every` minutes (360), only once the
board was read, and offers each candidate once per upstream version
(`freshcrab: N new candidates: pkg old→new`, a `security` or `hotfix` kind
named after it); one an open item names is held back while that item is
open and offered once it closes, if freshcrab still lists it. The feed is
freshcrab's schema-1 envelope; a non-zero exit, another `schema_version`,
`paused: true` (the kill switch), a sweep that checked nothing, an entry it
cannot read or not for `factory`, a coverage verdict other than `complete` (a
lost source, an undetermined package), no `freshcrab` binary or a board it
cannot read is `freshcrab: UNKNOWN (…)`, never "none".

freshcrab reads OBS through geectl, which wants a login even for reads: the
check passes it `GEECTL_OBS_USERNAME`, `GEECTL_OBS_PASSWORD_FILE` and
`GEECTL_OBS_URL` and no other credential (no password or API key by value, no
Gitea token, nothing of opencode's, no proxy variable whose URL carries a
login). Its config keeps `report_only: true` and
`dry_run: true` and lists its packages explicitly: in 0.1.3 an empty
`packages:` list means every Factory package, a meaning later releases
change.

A candidate is a lead, not an item: before it opens as `queued`, run
`upstream-probe.py` on it and `preflight.sh <pkg> <version>`, as the sweep's
find does. Where the feed is configured it replaces the `update-find` sweep.
