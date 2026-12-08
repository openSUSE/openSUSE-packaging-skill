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
- **Nothing waits for a wave.** Run every child in the background and take each as it
  returns. One item's fix loop holds only its own slot; the other items go on.

## Item state machine

Each item (one package, or one contributor request) is its own state machine and moves
the moment its agent returns.

| phase | meaning | leaves for |
|---|---|---|
| `queued` | candidate verified, no agent yet | `updating` |
| `updating` | update-build child running (its own gate and nested review included) | `gating`, `reviewing`, `fixing`, `ready-to-file`, `blocked`, `waiting-user` |
| `gating` | committed in the home branch; OBS build watched, then `gate.sh --obs-build` | `ready-to-file`, `fixing`, `blocked` |
| `reviewing` | a review the orchestrator started (`REVIEW-PENDING`, or the re-review after a fix) | `ready-to-file`, `fixing`, `blocked` |
| `fixing` | a fix round after a BLOCK or a red gate | `reviewing`, `gating`, `blocked` |
| `ready-to-file` | gate GREEN and review PASS recorded for the tree | `filed`, `waiting-user` |
| `filed` | devel SR or PR filed | `forwarded`; ends here only while it waits for a maintainer other than you |
| `forwarded` | Factory SR filed (SKILL.md "End state") | — |
| `blocked` | a stop the batch cannot fix: the review cap reached, a coordinated submission, a persistent guard refusal | — |
| `waiting-user` | a decision only the user makes (an accept, a decline, a pool PR route) | any phase, on the answer |

- **The review cap is the playbook's**, never this file's: `agents/update-build.md` step
  9 hands back after a third BLOCK, and the item becomes `blocked` with that review.
- **Ask per item, at once.** An item that needs the user goes to `waiting-user` the moment
  that is known, with its question as an open decision, and its slot is freed; the batch
  does not hold it for a closing summary. The answer moves it on.
- **Where an item ends is SKILL.md "End state", not this table.** On `autoforward-gate.sh`
  ELIGIBLE a `filed` devel SR goes on: accept it with `--no-forward`, file the forward on
  `forward-check.py` DUE, and only then is the item `forwarded`. A `filed` item ends
  for this batch only when the gate says not eligible and the SR waits for its maintainer;
  `forwarded` and `blocked` end it too. The batch is done when every item ends or waits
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
  (`--agent`) and end (`--no-agent`), each blocker, each question (`--ask`, which parks the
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
