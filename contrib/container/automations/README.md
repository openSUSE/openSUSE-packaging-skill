# Example automations

Scheduled prompts for the container's opencode server, as the body of a
`POST /api/experimental/automation`. They are examples: the image creates
none, and nothing runs until you create one yourself. A session needs a
heartbeat (`skills/opensuse-packaging/scripts/heartbeat.py`, run on the host)
as well as these checks; see `references/batch-orchestration.md` "Heartbeat".

| file | schedule | what it does |
|---|---|---|
| `package-update-check.json` | every 3 hours | the unattended update batch: find, then one agent per package through the pipeline to the Factory request |
| `merge-request-status.json` | every 3 hours | reports your open requests and PRs and what changed; files nothing |
| `bug-check.json` | daily | your Bugzilla queue, security first; fixes go through the pipeline, the only write is the proven hand-back |
| `leap-sync.json` | daily | the Leap sync list: status, then `leap-sync.sh` / `target-gate.sh` / `pool-pr.sh` for the eligible ones |
| `project-check.json` | daily | upkeep of one project you watch (`<PROJECT>`): lockstep updates and red builds, inside that project only |

Each file has three placeholders: `<SESSION>`, the session that gets the
prompt (one per check keeps their contexts apart); `<DIR>`, that session's
directory (`GET /api/session/<SESSION>` → `location.directory`; the server
refuses another with "session is in another project"); and, in
`project-check.json`, `<PROJECT>`. A cron trigger runs in UTC unless you add
a `"tz"` (an IANA zone such as `"Europe/Berlin"`) to it. Read the prompt before you create it:
what it asks for is what the agent will try, with the container's logins.

Automations must be switched on in the instance's settings file
(`~/.config/skill-container/<instance>/opencode.json`, see the container
README); `up` adds `"automations": true` there unless the file says
otherwise. Then, on the host (instance `work`, `$workdir` the session's directory):

```
sed -e 's|<SESSION>|ses_...|' -e "s|<DIR>|$workdir|" package-update-check.json |
  podman exec -i opensuse-packaging-work-agent sh -c \
  'opencode api POST /api/experimental/automation --server http://127.0.0.1:4096 -d "$(cat)"'
```

There is no edit: to change one, create the new one and
`DELETE /api/experimental/automation/<id>` the old. `heartbeat.py list` shows
them all with the state of each target session. Automations live in the
server's database on the container's volume, so they survive a restart.
