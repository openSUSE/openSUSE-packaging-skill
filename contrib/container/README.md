# Agent container

One image holding opencode 2.x, this skill, its guards and the tools the skill calls. The
agent works inside the container, and so does the opencode client you talk to it through:
the host lends it a terminal. A draft, like the rest of `contrib/`.

| File | What it is |
|---|---|
| `Dockerfile` | the image, built by OBS from this repository |
| `opencode.json` | what the container adds to `../harness/opencode-v2/opencode.jsonc`: the MCP servers and the denies around opencode's own server and credentials |
| `image-check` | the last build step: a failure leaves no image |
| `agent-start` | the entrypoint: runs its command, and beside the server the heartbeat check |
| `CONTAINER.md` | what the agent is told about the container: no local builds, what a refused command means, where reports go |
| `ssh_config`, `ssh_known_hosts` | how ssh reaches src.opensuse.org: its git user, the container's key, the host key |
| `skill-container` | the launcher you run on the host |
| `systemd/` | the user units the launcher installs: the agent, its socket relay, and the nightly update; `systemd/examples/` shows the drop-in `install` writes for one instance |

## What the image holds

- opencode, with `/etc/opencode` as its managed configuration: the harness permission
  rules, both guard plugins, the skill, one sub-agent per playbook in `agents/`.
- `pr-guard.py` and `bug-guard.py` where the plugins look for them, byte-identical to the
  skill's copies.
- The skill as a git repository of root's, with the ref pr-guard pins: the guard lets
  only the pinned `target-gate.sh` and `pool-pr.sh` record a review or open a Leap pool
  PR, and without that the container could do neither.
- geectl, freshcrab (its report-only feed for the heartbeat check), gh, spec-cleaner,
  rpmlint, rpmcrab, rpmdevtools, git, git-lfs, ssh, jq, curl, wget, ocr
  (open-code-review) and the source services `source_validator`, `download_files`,
  `obs_scm`, `tar`,
  `recompress`, `set_version`, `format_spec_file`, `node_modules`, `cargo_vendor`,
  `go_modules`, with the cargo and go those two call, and `obs_scm_bridge`, which the
  `obs_scm` service uses for a package kept in git. No osc, no git-obs and no tea.
- Three MCP servers: bugzilla (bugwarden), memory, sequentialthinking.
- socat, for the socket relay the units run: the only way into the server from
  outside its container.

What the image holds under `/etc/opencode` and `/home/agent` is owned by root, and the
agent runs as your user on a read-only root file system: the files that hold its rules are
out of its reach. What is mounted there when the container starts is the agent's: the
volumes, the cache, the logins. So is the server that applies the rules, see "Limits".
`OPENCODE_DISABLE_PROJECT_CONFIG=1` is set because a project's `opencode.json` can unload a
plugin of the managed configuration.

Not in the image: podman. Every `geectl local-build` command (`build`, `chroot`,
`service-run`, `precommit`, `spec-cleaner`) runs its work in a container it starts with
the `podman` command, so none of them works here, and packages are built by OBS
(`references/update-build.md` "Build modes"). gcc, clang, cargo and go are there
for the two vendoring services. `CONTAINER.md` tells the agent so: without it, it tried a
local build first and took the first refused command for a missing shell. bubblewrap is
left out as well: the sandbox in which `gate.sh` runs a package's `%prep` mounts a `/proc`
and a `/dev/pts` of its own, which a container refuses (tried, podman 5 with the unit's
options). The gate says "%prep not run" there, and the OBS build is what proves `%prep`.

## Run it

On the host: rootless podman, geectl, gh, jq, git, ssh-keygen, a `python3` (the launcher starts it with `-I`), and working logins for geectl (api.opensuse.org), gh
(github.com), the bugzilla MCP server and one opencode model integration. opencode 2.x is
needed there by `secrets`, which asks it for that login, and by `import`, which asks it
for the project's sessions. The launcher runs its own
commands in `/` and takes them from `/usr/local/bin:/usr/bin:/bin`, whatever your `PATH`
holds, and in the `C` locale; `SKILL_CONTAINER_PATH` names other directories. The rest of
your environment reaches them as it is: see "Limits". Only that opencode is looked up on
your `PATH`: `secrets` runs it with that `PATH`, in `/`, `import` with the launcher's, in
the project's directory; `OPENCODE` names another by its absolute path. A relative
`--workdir`, `--memory` or `--bugzilla-key` is read against the directory you started the
launcher in.

```
skill-container secrets --model-auth <integration> [--new-ssh-key | --ssh-key FILE]
skill-container ssh-key
skill-container install <instance> --workdir DIR [--as DIR] [--memory FILE] [--image IMAGE]
skill-container up <instance> [--model provider/model]
skill-container attach <instance> [--continue | --session ID]
skill-container run <instance> [--continue | --session ID] <message>
skill-container down <instance>
skill-container uninstall <instance>
skill-container password <instance>
skill-container import <instance> --from DIR [--memory FILE]
skill-container update <instance>
skill-container idle <instance>
```

An instance name is up to 32 letters, digits, `_` and `-`, and does not start
with `-`: it goes into a socket path and behind commands.
One instance is one user unit, `opensuse-packaging-agent@<instance>`. Once
installed it starts with your systemd user session: at boot when your account
lingers (`loginctl enable-linger`), at your first login otherwise.
`systemctl --user enable` changes nothing, the unit is a generated one. It
starts only after one `up`, which makes the server password the unit needs. A
start by systemd is not `up`: see "Limits".
`install` writes its drop-in (the work directory, where it is mounted, the
image, and the name and e-mail address of your git configuration, without which git
commits nothing in the container), the state the launcher reads, and seeds the memory
volume. The drop-in also carries your changelog identity, the name and address geectl
writes into a `.changes` entry, as `VC_REALNAME` and `VC_MAILADDR`: taken from those two
variables when both are set where you run `install`, else from the `[identity]` section
(`name`, `email`) of `~/.config/geectl/config.toml`, read through `geectl config show`
(the geectl on the launcher's `PATH`, see below; one in `~/.local/bin` is not on it, so
set `SKILL_CONTAINER_PATH` to a `PATH` that holds it, or set `VC_REALNAME` and
`VC_MAILADDR`). It is never taken from git or the OBS
account, whose address may be another; without one `install` says so and geectl in the
container falls back to the OBS account. A later `install` takes the current one, and
writes the drop-in from its own flags alone: a re-install gives `--workdir`, `--as` and
`--image` again, or the defaults replace the earlier values. It
refuses
until `~/.local/bin/skill-container` is an identical copy of the launcher you
run, so the update timer and your shell run the code you reviewed. Copy it
and its `systemd/` directory there yourself: `install` takes the units from
beside that copy alone, never from beside the launcher you start, which may
lie where an agent writes. `--as` names where the work directory appears in the
container, by default at its own path: `install` refuses `/` and a place in or
over `/etc`, `/usr` (also as `/bin`, `/sbin`, `/lib`, `/lib64`), `/boot`, `/dev`,
`/proc`, `/sys`, `/run`, `/root`, `/var` or `/home/agent`, and `/tmp` itself:
there the agent's files would cover the image's guards and tools, or what they
read through a link (`/var/lib/rpm`, the certificates). `/var/tmp` is a volume
the agent writes and that outlives a restart: a link it puts there in place of
the mount point would lead the next start's mount onto the guards. A work
directory that lies under `/var` on the host therefore needs `--as`.

- **`secrets`: run it yourself, never from an agent.** It copies into podman secrets the
  api.opensuse.org login of geectl (read from the environment: `GEECTL_OBS_USERNAME` with
  `GEECTL_OBS_PASSWORD` or `GEECTL_OBS_PASSWORD_FILE`; the container gets the user name as
  `GEECTL_OBS_USERNAME` and the password as the file
  `/home/agent/.config/geectl/obs-password`, which `GEECTL_OBS_PASSWORD_FILE` names, so
  no process there inherits the password in its environment; the unit also sets
  `GEECTL_OBS_URL` and `GEECTL_GITEA_URL`, which win over any geectl config file, so no
  config can send these logins to another host), geectl's src.opensuse.org
  token (from `GEECTL_GITEA_TOKEN` or `GEECTL_GITEA_TOKEN_FILE`, mounted the same way as
  `/home/agent/.config/geectl/gitea-token`),
  the github.com login of gh (read through gh, likewise),
  the Bugzilla API key file and what `opencode auth export <integration>` prints. Its
  first run also makes an SSH key of the container's own, for pushes to src.opensuse.org:
  `ssh-key` prints the public half, which you add to your account there once. A later
  run keeps that key; `--new-ssh-key` makes another. The container gets the new one at
  its next start, and the old one keeps pushing, from any copy of it, until you remove
  its public half from your account. `--ssh-key FILE` copies a key of yours instead, one
  your account already knows. It must have no passphrase and need no hardware token:
  nobody types or touches one in the container. For a key with a passphrase, name a copy
  without one and remove the copy afterwards. A later run keeps the key too. It prints the secret names. No other server's login is copied, and no tea
  login: an `opensuse-packaging-tea` secret an earlier version made stays unused, and
  `podman secret rm opensuse-packaging-tea` removes it. Which GitHub token
  the agent gets is yours to choose: `secrets` copies the one gh uses where you run it.
  That is your host login's, with all its scopes, unless `GH_CONFIG_DIR` names another
  gh config directory, whose login is then the one copied, or `GH_TOKEN` or
  `GITHUB_TOKEN` holds a token, which then replaces the stored one. For a narrower
  token, log in with it into a gh config directory of its own and name that directory
  when you run `secrets`. The secrets are replaced one by one: after
  a failure, run it again. An API-key integration is the plain case. An account login
  (OAuth) is copied as `opencode auth export` prints it at that moment: host and
  container then each renew it on their own. Tried once: after an hour of sessions in
  the container the host's login still answered. No renewal fell into that hour, so
  whether both outlast one is not known. If one stops, log in again on the host and run
  `secrets`, `down` and `up`.
  Name the integration whose login serves the model's
  provider: opencode can serve a provider through another integration's login, and a
  key left under the provider's own name may be one it no longer uses, or an expired
  one. `secrets` does not try the login; the first `run` does.
  `opencode auth list` names the integrations; run it
  outside the work directory, because opencode loads the plugins of the directory it
  starts in. `secrets` does not know the work directory: run it with the `PATH` you use
  for `up`, which `up` checks, and with no `OPENCODE` that names a file the agent could
  have written.
- **`up`** starts `<instance>` behind a server password of its own and waits
  until the server has loaded both guard plugins; if it does not, the unit is
  stopped. The first start takes about a minute. The server listens inside
  the container only, with no port on the host. `up` refuses a work directory that is not
  yours, your home directory, one above it, a dot-directory in it, or one that holds or
  lies in your configuration directory, your runtime directory, podman's storage or its
  volumes. It refuses one with no directory above it that is yours and closed to
  everyone else (mode 0700): the
  agent runs as you and can make a file there setuid to you, which then runs as you for
  every local user who can reach it. `~/obs/work` passes when your home directory is
  closed; a directory under `/var/tmp` passes below one you made with mode 0700, and is
  mounted elsewhere with `--as`. From `/`
  down to that closed directory each one must be root's or yours and take no entry from
  group or others, unless it is sticky like `/var/tmp`: whoever writes one can swap what
  lies below it. The same is asked of podman's volumes. It refuses while the instance
  runs. It ignores what the instance's own container writes: every other running
  container still counts.
- **`install --memory FILE`** seeds the instance's memory volume once, from a
  graph with entities and relations only: the agent keeps its own memory from
  there on, and the host graph is never mounted. The graph is copied before
  `install` writes anything else: a copy that fails leaves an earlier install
  of the instance as it was. Podman copies the file's
  directory with it, so `install` takes a file only when it is
  alone in its directory, outside the work directory and podman's storage and volumes,
  and holds nothing but entities and relations, and when no directory above it, as far up
  as a closed one of yours, is
  another user's or takes entries from group or others without being sticky.
- `install` refuses a work directory or a graph that a symlink leads to: name each by its real
  path. It refuses either while a running container that your `podman ps` lists, whatever
  started it, has a directory or a volume above or below it mounted for writing with
  `--volume` or `--mount`. It does not see every way a container writes the host: see
  "Limits".
- The launcher refuses a `PATH`, `LD_LIBRARY_PATH`, `LD_PRELOAD` or `LD_AUDIT` with an
  entry that is empty, a relative path or has a `.` or `..` in it, and `up`, `attach` and
  `run` one with an entry that lies in the work directory, as written or where its links
  lead: there the agent could leave a command or a library for the host to load. A
  library named without a slash in `LD_PRELOAD` or `LD_AUDIT` is taken: the loader looks
  it up in its own directories.
- **`attach`** and **`run`** start an opencode client in a second container, made from
  the image the server runs, and remove it when the client ends. Podman keeps no log of
  it: under `attach` that log would hold your screen and what you typed. It joins the
  server's network and user namespace and gets the server password and, under `attach`,
  your terminal. It gets no login, no volume and no file of yours, and an empty read-only
  directory where the work directory is: a session belongs to the directory its client
  starts in. Why the client does not run on the host is under "Limits". A permission
  that asks is answered in `attach`; `run` refuses it. `attach` needs a terminal and
  passes on `-c`, `--continue`, `-s`, `--session` and `--prompt` and no other argument:
  opencode would read a further word as a command or a directory. `run` passes on `-c`,
  `--continue`, `-s`, `--session`, `--fork`, `-m`, `--model`, `--agent`, `--format`,
  `--title` and `--thinking`, and its other words are the message. A `run` starts a new
  session; `--continue` takes the one used last and `--session` one by its id. Both
  commands refuse any other argument that starts with `-`. opencode's `--auto`, `--yolo`
  and `--dangerously-skip-permissions` answer every permission with yes and are not
  among them. Nor is `--file` of `run`: the client's container holds no file of yours.
  A value or a message that starts with `-` is refused as well: give a value as
  `--flag=value`.
  An answer of "always" is forgotten at the next `up`, `attach` or `run`: opencode keeps
  it in the state volume, which the agent writes. `run` prints the reply with control
  characters and colours removed, for a terminal that reads UTF-8, and gives the client
  no input; `attach` is opencode's own terminal interface: it is not filtered. The
  client starts with the `TERM` and `COLORTERM` of your environment, with
  `FORCE_HYPERLINK=0` and without your proxy settings. Its interface settings (theme,
  key bindings) are the image's and last for one `attach`: those of an opencode on your
  host do not reach it. Ctrl-Z stops the client inside its container: the interface
  leaves the screen, `attach` does not return and no key detaches it. Close that
  terminal; a client's container that outlives its `attach` stays until the next `down`, which removes it with `--depend`.
 - **`down`** stops the instance. Volumes and secrets stay.
 - **`uninstall`** stops the instance and removes its units and settings, also
   for a unit that was started by its name and never installed. Volumes and
   secrets stay.
 - **`password`** prints the server password of a running instance: for a client
   of your own, on another machine. Run it yourself, never from an agent.
 - **`import`** copies a project into the instance's work directory, with the
   memory graph and the project's sessions, and tells you to carry on in the
   container. The server keeps running; its volumes must be empty. Run it
   yourself. The transcripts come over unredacted: whatever those sessions
   read is sent to the container's model provider. `--from` names a project:
   `import` refuses what a work directory may not be either, your home
   directory, what holds it, a dot-directory in it, and what holds or lies in
   your configuration directory, podman's storage or your runtime directory.
   The agent would get your logins with the copy. What the project itself
   holds comes over as it is, a token in a `.git/config` remote included.
 - **`update`** pulls the image, unless its name starts with `localhost/`: such
   an image changes only when you build or load it. When the name then stands
   for a new image, it restarts the instance if no session is busy and no
   client is on it, which it asks after the pull, right before the restart;
   `idle` answers whether that is the case now. A client is a container in the
   server's network namespace, and when podman does not say which those are,
   `update` and `idle` stop: that is not idle. A client of your own on the
   relay is no container and is not seen; a session it keeps busy is. An
   instance on the newest image keeps running.
   Its timer is not enabled by `install`: enable it after one watched run.
 - A client of your own reaches the server through the relay: a socket unit
   per instance forwards to the server's loopback through `podman exec`. From
   another machine, forward the socket over ssh and point `opencode --server`
   at the local port with `OPENCODE_PASSWORD` from `password`. The client's
   directory must exist on the server: sessions belong to their directory, and
   the server resolves it in its own filesystem. Keeping the password still
   matters: without one the server answers any local process, the agent's
   included. Such a client does not pass the launcher: the approvals and
   session rules the launcher removes before `attach` and `run` stay for it.
   The server logs to the user journal: `journalctl --user -u
   opensuse-packaging-agent@<instance>`. The agent can write to that log: read
   a line there as its text. A start that cannot work, a missing secret for
   one, is given up after five tries in ten minutes.

Sessions, the memory graph, gate stamps and `/var/tmp` live in the per-instance
volumes `opensuse-packaging-<instance>-state`, `-memory`, `-toolstate` and
`-scratch`: a newer image continues where the last one stopped. The logins
stay one set per skill and are shared by its instances. The image sets
`GEECTL_OBS_SESSION_COOKIE=1`, so geectl keeps its api.opensuse.org session cookie, a login
while it is valid, in the `-toolstate` volume (`~/.local/state/geectl/session-cookies/`, mode 0600):
it outlives a restart, an image update, `uninstall` and a new password from `secrets`, and geectl
drops it on a 401. After changing the login, or when geectl reports a damaged cookie store (every
OBS read then fails, and the agent may not delete it), remove it: `podman exec <container> rm -r
/home/agent/.local/state/geectl/session-cookies`. The guard refuses reading it there, not after an
agent moved the directory or pointed `XDG_STATE_HOME` elsewhere on purpose. `podman volume rm` and
`podman secret rm` remove them. Your own opencode settings for the container (a default
model, an `AGENTS.md`) go into `~/.config/skill-container/opensuse-packaging/`, mounted
read-only; a `heartbeat-check.json` there is for "Heartbeat check". `SKILL_CONTAINER_NAME` (default `opensuse-packaging`) is the name all of these
start with: the login secrets and the default image
`localhost/NAME-agent:latest`; the instance selects the container, its server
password and its volumes. Another name is another skill, with secrets of its
own.

The `opencode.json` there is the one layer of the server's configuration you edit,
below the image's `/etc/opencode`, which outranks it. So that it can decide them, the
image sets neither `experimental` nor `compaction`, and `up` adds each of these settings
the file lacks, inside an object the file already has as well, and changes none it sets:
`"experimental": {"subagent_depth": 3, "automations": true}` and
`"compaction": {"auto": true, "background": true}`. An empty file gets them all; a file
that is not plain JSON (comments, say) is left as it is, and `up` says which two to add
by hand. opencode reads the whole
`experimental` object from that file, so keep `subagent_depth` at 3 there: a scheduled
job's find agent starts a package agent, which starts its review agent one level deeper
again. An automation is an agent prompt the
server runs on a schedule, unattended, with the container's stored logins, and what its
prompt asks for is what it will try. The image denies the `question` tool to every
sub-agent; the primary agent keeps it for interactive use, so an automation's own session
stays off it only by `CONTAINER.md`'s rule: a question there holds the session until
someone answers it through the API. The container's guard and deny rules refuse the
ordinary command forms of accepting, declining, merging and filing that need your go;
they catch mistakes and are no containment against a prompt that sets out to get around
them: the container is. Pause and resume each one
from the client; `"automations": false` under `experimental` switches them all off. From
opencode 2.4 automations are on by default and that switch is the top-level
`"automations": false`; the server ignores `experimental.automations`, with a warning. With
compaction, a long session is summarised in the background before its context fills;
`"compaction": {"auto": false}` switches that off.

## Control it through the server API

The launcher's commands cover the usual cases. For a script or a dashboard of your own, the
server's HTTP API does the same, with the server password: whoever holds it can switch off
every deny, question and guard plugin of the server (see "Limits"). The routes below are
those of opencode 2.3.2, the version in the image, checked against the server's own
`/openapi.json`; after an image update, check them again there.

| route | what it does |
|---|---|
| `GET /api/session` | the sessions, newest first, paged (`limit`, `cursor` from `.cursor.next`; also `search`, `parentID`, `directory`); a session is busy while its `time.busy` is past its `time.idle` (one killed mid-turn stays so) |
| `GET /api/session/active` | the sessions running a turn now; one not listed is idle. `idle` reads this, and the timestamps only where it answers 404 |
| `GET /api/session/{id}/message` | a session's messages, newest first (`limit`, `cursor`, `type`, e.g. `type=assistant`); an answer is `{"data": [...]}`, each message's `content[]` parts of type `text`, `tool`, `reasoning` |
| `POST /api/session/{id}/prompt` | send a message, body `{"text": "..."}`; the agent starts on it unless the body says `"resume": false` |
| `POST /api/session/{id}/interrupt` | abort the turn that runs; `?resume=true` goes on with queued steering input |
| `GET /api/permission/request` | the questions waiting for an answer in one location: the server's directory, or `location[directory]=<dir>`; one listed holds its session |
| `GET /api/fs/read/<path>` | a file, by a path relative to the server's directory (`location[directory]=<dir>` names another); it reads whatever the server's user can |
| `GET /api/event` | server-sent events of the whole server (`types` filters them); nothing is replayed after a disconnect and a slow reader is dropped, so read the state again after a reconnect |

There is no `POST /api/session/{id}/message` in 2.3.2: a message is sent through `prompt`.
A prompt sent this way does not pass the launcher: unlike `run`, nothing removes the saved
approvals and session rules first, and what it asks for is done with the container's
logins, unattended, as an automation's prompt is.

**On the host**, `opencode api` inside the server's container has the password already
(instance `work`):

```
podman exec opensuse-packaging-work-agent opencode api GET /api/session/active --server http://127.0.0.1:4096
podman exec opensuse-packaging-work-agent opencode api GET '/api/session?limit=20' --server http://127.0.0.1:4096
podman exec opensuse-packaging-work-agent opencode api GET '/api/session/<id>/message?limit=5&type=assistant' --server http://127.0.0.1:4096
podman exec opensuse-packaging-work-agent opencode api POST /api/session/<id>/prompt -d '{"text":"status"}' --server http://127.0.0.1:4096
podman exec opensuse-packaging-work-agent opencode api POST /api/session/<id>/interrupt --server http://127.0.0.1:4096
```

Whether `opencode api` passes the event stream through as it arrives was not tried: verify,
or read `/api/event` with curl through the relay socket below.

**A batch's status** lies in the work directory, where the agent writes its reports:
`reports/status/<batch-id>.json`, the same as a table in `<batch-id>.md`, and every event in
`<batch-id>.events.jsonl` (the skill's `references/batch-orchestration.md` "Status as
data"). Read them on the host with `jq` or a pager, or as a table with the skill's script
in the container, by the path the work directory has there:

```
podman exec opensuse-packaging-work-agent /etc/opencode/skills/opensuse-packaging/scripts/batch-status.py show --workdir <workdir>/reports --batch <batch-id>
```

Over the API the same file is `GET /api/fs/read/reports/status/<batch-id>.json` with
`location[directory]=<workdir>`; that query form was not tried: verify.

**A heartbeat and the example automations.** A scheduled batch session goes quiet when
nothing wakes it. The skill's `scripts/heartbeat.py`, run on the host, gives it a heartbeat:
an automation that prompts it every 15 minutes with a fixed checklist (collect the
sub-agents' results, sweep the open items, re-check the blocked ones) and takes one line
back; `heartbeat.py list` shows every automation and whether its session is busy, idle or
waiting on a question form, which only you can answer (`/api/session/<id>/form/<form>/reply`).
The scheduled checks themselves — the update batch, request status, bugs, Leap, a watched
project — are examples in `automations/` next to this file: the image creates none, and
`automations/README.md` says how to create one. All of them need `"automations": true`
under `experimental` in the instance's `opencode.json`, which `up` adds unless the file sets
it. The skill's `references/batch-orchestration.md` "Heartbeat" has the rules.

```
heartbeat.py --container opensuse-packaging-work-agent create --session <id> --mode drain
heartbeat.py --container opensuse-packaging-work-agent list
```

"Heartbeat check" below does the same without a model turn on every pass: use it instead,
never both on one session. `create` refuses a session `heartbeat-check.json` names (read
inside the container, or at its path with `--local`; when it cannot be read nothing is
refused), and a check whose session a timer automation prompts too says so
(`NOTE: automation ...`).

**curl** reads the password from a file of yours, so it is in no command line, URL or
environment. Make the file once, outside the work directory and outside
`~/.config/skill-container/`, which the container mounts:

```
mkdir -p -m 700 ~/.config/opencode-client
( umask 077; pw=$(skill-container password work) && printf 'machine %s login opencode password %s\n' 127.0.0.1 "$pw" localhost "$pw" > ~/.config/opencode-client/work.netrc )
```

The user name is `opencode`; the `localhost` line serves curl through the relay socket,
the `127.0.0.1` one through the tunnel below. On the host, through the relay socket:

```
curl -sS --netrc-file ~/.config/opencode-client/work.netrc --unix-socket "$XDG_RUNTIME_DIR/opensuse-packaging-work.sock" http://localhost/api/session/active
curl -sSN --netrc-file ~/.config/opencode-client/work.netrc --unix-socket "$XDG_RUNTIME_DIR/opensuse-packaging-work.sock" http://localhost/api/event
```

A netrc splits on whitespace, so a password with a space, a tab or a `#` breaks it. The one
the launcher makes is base64, which has none; for another, use a `-K` config file instead,
mode 0600, with a quoted `user = "opencode:<password>"` line.

**From another machine, through an SSH tunnel** — the default, and the only route this
directory sets up: forward a local port to the relay socket and keep it on loopback. The
socket is `%t/opensuse-packaging-<instance>.sock` of `systemd/opensuse-packaging-relay@.service`:
the host's `$XDG_RUNTIME_DIR`, `/run/user/<uid>` for a user unit.

```
ssh -N -L 127.0.0.1:4096:/run/user/<uid>/opensuse-packaging-work.sock <host>
curl -sS --netrc-file ~/.config/opencode-client/work.netrc http://127.0.0.1:4096/api/session/active
curl -sS --netrc-file ~/.config/opencode-client/work.netrc -H 'Content-Type: application/json' -d '{"text":"status"}' http://127.0.0.1:4096/api/session/<id>/prompt
```

`opencode --server http://127.0.0.1:4096` works over the same tunnel with
`OPENCODE_PASSWORD` set, as the relay paragraph under "Run it" says.

**A published port is opt-in, and yours to add:** nothing here opens one, and the server
listens on the container's loopback only. A listener on the host that forwards to the relay
socket (`socat TCP-LISTEN:<port>,bind=<address>,fork UNIX-CONNECT:$XDG_RUNTIME_DIR/opensuse-packaging-work.sock`)
puts the server behind its password alone, and HTTP sends that password with every request,
readable by anyone on the path. Bind it to an address only trusted hosts reach, put TLS in
front of it, and stop it when you are done.

## Heartbeat check

A heartbeat automation spends a model turn on every pass, idle or not. The image's
entrypoint, `agent-start`, runs `heartbeat.py --local check --config
/home/agent/.config/opencode/heartbeat-check.json` every five minutes beside the server
instead: it needs no model and prompts a session only when it finds a reason (the
skill's `scripts/README.md` "heartbeat.py" lists them). The entrypoint runs whatever
command it is given, so the unit's `Exec=` is unchanged and the server stays the main
process; the loop starts only beside `opencode serve` and ends with it.

Write `~/.config/skill-container/opensuse-packaging/heartbeat-check.json` on the host:

```json
{"checks": [
  {"session": "ses_…", "workdir": "/home/user/obs/reports", "queue": ["declines", "incoming"]},
  {"session": "ses_…", "workdir": "/home/user/obs/reports", "slots": 2, "dry-run": true}
]}
```

`workdir` is the `batch-status.py` work directory as the container sees it, the one
that holds `status/`. The settings directory is mounted into every instance, so an
instance runs only the entries whose `workdir` lies in its own work directory, and one
with no such entry checks nothing and logs nothing. An
entry's other keys are the options of `heartbeat.py check` by name: `mode`, `queue`,
`slots`, `stale`, `repeat`, `quiet`, `queue-every`, `state`; `dry-run` writes what the
check would send and sends nothing. freshcrab's report-only feed: `"queue":
["freshcrab"]` with `freshcrab-config` (its config as the container sees it) and
`freshcrab-every` (minutes, 360); the session is woken with new update candidates
and freshcrab files nothing (the skill's `references/batch-orchestration.md`
"freshcrab feed"). Its config keeps `report_only: true` and `dry_run: true` and lists
the packages to watch, for freshcrab 0.1.3 reads an empty `packages:` list as every
Factory package:

```yaml
packages:
  - <package>
  - <package>
report_only: true
dry_run: true
```

freshcrab reads OBS through geectl's login: the check passes it the container's
`GEECTL_OBS_USERNAME`, `GEECTL_OBS_PASSWORD_FILE` and `GEECTL_OBS_URL` (see `secrets`)
and no other credential. Without the binary the feed is `freshcrab: UNKNOWN` in the log.
The file is read at every round, so a change needs
no restart, and without it nothing is checked: an interactive instance is unaffected.
Disable the session's heartbeat automation (`heartbeat.py delete`) before you list the
session here, and never run both: neither knows of the other's prompts.

Each round adds one timestamped line per entry to `reports/heartbeat-check.log` in the
work directory, or to the server's journal when that file cannot be written. The state
lies in the instance's tool state volume, `~/.local/state/heartbeat-check/`. The queue
scripts run with the container's logins and without the server password.

Known limits: the loop runs as the agent's user, so the agent can stop it, and nothing
inside the container notices; a log with no new line for longer than five minutes plus
the slowest queue read says it no longer runs. It starts again with the container. It
holds the server password in its environment, as the server process does, which the
agent's user can read already ("Limits"). Nothing inside notices that the container is
down: watch the unit on the host.

## Pruning the memory graph

The agent searches its whole memory graph for each package, and a search answers with
every matching entity: a graph that keeps every closed batch, and every project a host
graph seeded it with (`install --memory`), costs tokens on each search and grows to
megabytes in weeks. `memory-prune` in the image drops the entities of batches older than
`--batches-before` (default 14 days ago), with `--keep-prefix` also those whose name's
first part is not kept, and every relation naming a dropped one. Look first, then
write, while the instance is idle (the memory server rewrites the whole file on each
change):

```
podman exec <container> memory-prune --prefixes
podman exec <container> memory-prune --keep-prefix obs --keep-prefix global [--keep-prefix <prefix> ...]
podman exec <container> memory-prune --keep-prefix obs --keep-prefix global [...] --write
```

Without `--write` it only prints what it would drop. `--write` copies the graph to
`memory.jsonl.bak-<UTC time>` beside it first; a line that is not an entity or relation
stops it before anything is written. A package's memory may sit under its devel
project's name (`<devel project>/<package>`): keep those prefixes too. It refuses when the graph changes while it
runs, so run it while the instance is idle. Each run leaves a backup in the memory volume:
remove old `memory.jsonl.bak-*` files once the pruned graph has proved fine.

## Upgrading from the osc image

The image no longer holds osc or git-obs, and geectl now has a src.opensuse.org login
of its own. Copy the launcher and its `systemd/` directory to `~/.local/bin` again, run
`secrets` with `GEECTL_GITEA_TOKEN` (or `GEECTL_GITEA_TOKEN_FILE`) set beside the
geectl api.opensuse.org login, then `install` and `up` each instance. For the name and
address of your `.changes` entries, give geectl an identity before `install`, which
copies it into the instance:

```
[identity]
name = "Your Name"
email = "you@example.org"
```

in `~/.config/geectl/config.toml`, or `VC_REALNAME` and `VC_MAILADDR` set where you run
`install`. The token needs
the `read:issue` scope for the pull-request search, and what the agent does with it on
src.opensuse.org besides. `image-check` cannot try a login: the build has none. The
first `geectl gitea whoami` and `geectl request search --creator <you>` in the container
show whether both logins work. The secret `opensuse-packaging-osc` of the osc image is
used by the new units for nothing, and `secrets` leaves it alone: the old units name it,
and until `install` replaces them a restart (the nightly update's among them) fails
without it. Once every instance is installed and up again and geectl works in the
container, remove it yourself with `podman secret rm opensuse-packaging-osc`.

## Limits

The container keeps the agent away from the rest of your home directory. It is not a
boundary between the agent and what is inside the container.

- **The logins are inside the container.** OBS takes nothing but the account password. The
  agent can use them, and one set on reading them can: the denies match the text of a
  command, as `../harness/README.md` says.
- **The guards catch mistakes, not an agent set on evading them.** The agent's commands run
  as the same user as the opencode server, and that server switches off every deny, every
  question and both guard plugins for whoever has its password. A command starts without
  the password, and one that names the password, a process environment, or opencode with
  `--server` or one of its server subcommands is denied. Nothing else is: opencode's other
  subcommands, which get nothing from the server without the password; `ps e` or a read
  under `/proc`, which shows the password; `curl`, which reaches the same API with it; a
  second opencode service started with its configuration elsewhere, which lists no guard
  plugin. Closing that needs the commands to run as another user than the server, which
  this image does not do.
- **The state volume holds what the agent wrote.** Its commands can write opencode's
  database. An approval saved there answers a question in every later session. Rules
  written onto a session answer every question of that session and switch off the denies
  of the configuration from its next prompt on; the guard plugins still refuse. A
  session's history can be rewritten before `--continue` loads it. `up`, `attach`, `run`
  and `password`, and `update` after its restart,
  remove the session rules they find and the saved approvals of every project the server
  lists, and stop when a list cannot be read or a rule stays, after trying again for up
  to five minutes in all, or 60 times each, and at once when a list holds a value that
  is no id (letters, digits and `_`, at most 128), the session list does not end or
  names its next page with a cursor of more than 1024 characters, or the server refuses
  a request (4xx); a server error (5xx) is tried again, and a removal answered 404
  found its item gone already. An approval of a project
  the server does not list is found only by a query opencode does not document. That
  clears what was left behind. An agent set on keeping its rules puts them back: a
  database trigger writes them onto the next session.
- **The server has no port on the host.** It listens on the loopback of the container's
  own network, behind a password made at the first start of an instance and kept until
  you remove its secret (`podman secret rm`, then `up`); `podman port` lists
  nothing for it. A client reaches it from a container that joins that network, which
  the launcher starts through your podman.
- **A client runs what its server names, so the client runs in a container.** opencode's
  terminal interface asks the server for its plugin list and loads, where the client
  runs, each plugin listed there with a part for the interface. Started on the host, as
  an earlier draft of this launcher did, `attach` ran the agent's plugins as you, with
  your logins in reach and no key pressed: one left in `.opencode/plugins/` of the work
  directory and one written there after the client had started (2.2.6 and 2.2.7), and
  two in other directories of the work directory, which the server's configuration named
  (2.2.7). `run` loaded none (2.2.7). The agent has the server's password and runs as
  its user: count on it being able to make the server name what it likes.
  The launcher therefore starts no opencode on the host for `attach` and `run`. The
  client's container is made from the server's image and joins its network and its user
  namespace; it has the server password and, under `attach`, your terminal. It has a
  read-only root, no login, no volume, no file of yours, and an empty read-only
  directory where the work directory is. Started like that beside a server that listed
  two plugins in the work directory, the client (2.2.6) loaded neither, `run` answered
  and `attach` drew the session; with the work directory mounted too, it loaded both.
  Count on the agent running code in the client's container all the same. Not tried: a
  plugin the server names as a package, which the client would fetch, and whatever else
  a client takes from its server. Such code has what the client has: the server
  password, which the agent has anyway, the server's network, and under `attach` your
  terminal.
- **`attach` hands your terminal to a program the agent may steer.** Treat it like an ssh
  session to a machine you do not trust. What the client's container writes reaches the
  terminal as it is, and what you type there reaches the container. Code the agent runs
  there can draw anything: a permission dialog, a prompt that looks like your shell's
  after the client seems to have ended. It reads every key until the container is gone,
  and it sends the terminal any control sequence: in a terminal that takes them, one
  that sets the title, one that writes your clipboard, one the terminal answers with
  text that arrives as if you had typed it. None of that was tried. Type no password
  into an attached session, and when one ends in a way you did not expect, close that
  terminal. Without such code the server still drives the interface: whoever has its
  password can make `attach` run any command of the interface's own list, as if you had
  chosen it. Those that start a program (an editor for the prompt, the opener for a
  link or for opencode's documentation) start it in the client's container, not on your
  host: the client opens no browser of yours. `run` gives the client no terminal: its
  output passes the filter and it reads nothing.
- **A link in an attached session is the agent's text.**
  *Hyperlinks of the terminal.* A terminal can show a label and keep the target to
  itself, and it opens that target on its own. The client sent a terminal such links
  when the terminal named itself: through `VTE_VERSION` in the environment (with 2.2.7
  the label `https://login.example.org/session` carried an address at
  `attacker.example`), or by answering the client's question for its name (XTVERSION)
  as kitty, WezTerm or ghostty (2.2.7; with 2.2.6 only kitty was tried). The launcher
  starts the client with `FORCE_HYPERLINK=0` and, of your environment, `TERM` and
  `COLORTERM` alone. With that variable the client sent no such link in any case tried
  and drew the target after the label. That was measured with a client on the host, and
  it binds the client alone: code the agent runs in the client's container writes the
  terminal a link of its own.
  *What stays.* Your terminal may make a link of an address it sees drawn and open it
  on a gesture of its own, and you may copy one. The address is the agent's text, and
  the site a browser opens from it is not always the one it seems to name:
  `https://login.example.org:443@attacker.example/`,
  `https://attacker.example\@login.example.org/` and
  `https:attacker.example//login.example.org/` all open `attacker.example`, and a letter
  of another script can stand for a Latin one. These are examples, not a rule to read an
  address by. Treat an address in an attached session as you would one in a stranger's
  mail: in your browser it is a page the agent chose, enough for one that imitates a
  sign-in, one that asks you to approve an application or a device, or a request a site
  takes from a link alone.
- **The work directory is shared with the host, and the agent's files are yours.** The
  agent can leave there what runs when you use the directory yourself: a git
  `core.fsmonitor` or `core.hooksPath`, an `.envrc`, a spec with `%(...)`, a plugin for
  an opencode you start there. Give it a directory of its own and run nothing in it on
  the host, opencode least of all. It can also make a file setuid
  to you and open the directory to everyone: only the closed directory above, which `up`
  asks for, keeps another local user from running that file as you. Keep that directory
  closed while the work directory exists, and do not move the work directory out of it.
- **`install` checks a path and podman mounts it a moment later.** Whoever writes a directory
  above the work directory or the graph can put a link there in between, and podman
  mounts where the link leads. `install` and `up` refuse when another user can write such
  a directory or a running container that your `podman ps` lists writes it through a bind mount or a
  volume, other than the instance's own container. It does not know your other processes, a container kept elsewhere (root's
  podman, another storage root, docker), what a container mounts with `--volumes-from`
  from one that is not running, the upper directory of an overlay mount
  (`:O,upperdir=`), a root file system given with `--rootfs`, or where a volume's data
  lies when you made the volume with `--opt device=`: podman names such a volume by its
  own path. With SELinux enforcing, podman relabels
  the link and not what it leads to, which the container then
  cannot read unless it carries a container label already.
- Podman keeps the secrets unencrypted under your home directory, mode 0600, like the
  tools' own config files. The state volume holds the imported model credential: treat it
  like a secret. `up` removes the model logins the server lists for the volume before it
  imports the secret's, and stops when one stays or the list, read again after the
  import, does not hold the secret's alone, and at once, before it removes any, when the
  secret holds no list of logins with an id each, so a new key takes effect with the next
  `secrets` and `up`. The database in the volume is the agent's to write: one set on it
  can keep a model login of its own there as the one in use, for one with a trigger that
  rewrites the secret's once it is imported, or puts its own back later.
- A Leap pool PR was not made from the container end to end. The build checks that the
  guard takes the image's `target-gate.sh --review` for the skill's own; `pool-pr.sh` was
  not run there.
- **The GitHub token is your host login's, with all its scopes, unless you gave `secrets`
  another.** The rules deny by their text the commands that print it (`gh auth token`,
  `gh auth status`, one that names `oauth_token`); like the other logins, one set on
  reading it can. No rule looks at what `gh` does with it: the agent can do on GitHub
  what the token allows, with your host login's a push, a merge or a release included.
  git has it too: for `https://github.com`, and for no other host, the image names gh as
  git's credential helper, so a push there needs no key.
- **A start by systemd is not `up`.** At boot, and when the unit restarts after a
  failure, nothing removes the saved approvals and session rules, nothing imports the
  model login again, and nothing checks that both guard plugins loaded. The next `up`,
  or an `update` that restarts, does all three; `attach` and `run` check the plugins and
  remove the approvals and rules.
- **The SSH key pushes wherever your src.opensuse.org account may write.** It is the
  container's own, not one of yours, so the account's key settings revoke it alone.
  With `--ssh-key` it is one of yours: it also opens every other host that accepts it,
  the ssh setup in the image only says which host the agent's git talks to, and to
  revoke it you replace it everywhere. If you also sign commits or tags with it, the
  agent can sign as you, and replacing the key undoes no signature: use a key that does
  nothing else. The
  guard refuses a command that reads it and the rules deny one that names it; like the
  other logins, one set on reading it can. The guard still refuses a push to the head of
  a pool pull request and every merge, but a push to any other branch you may write is
  the agent's to make. The host key in the image is the one src.opensuse.org showed when
  this file was written: a changed one stops every push until the image is rebuilt.
- **A graph given with `--memory` is read whole and seeded whole**: the agent sees
  what every project of yours wrote there, in a copy on its memory volume. Nothing
  the agent writes reaches your file, and a later `install` keeps what the volume
  holds. Podman's relabel of the graph's directory (`container_file_t`) stays after
  `down`.
- **The server logs to your journal, and the agent can write to it.** What the
  server prints, and what the agent's commands print, lands in
  `journalctl --user -u opensuse-packaging-agent@<instance>`: the agent knows
  where you read it.
- **The launcher checks `PATH` and the loader's lists, nothing else of your environment.**
  A variable that names a path in the work directory can make the launcher, or a command
  it runs, load what the agent wrote there: `BASH_ENV`, `CONTAINERS_CONF`, `GCONV_PATH`,
  `LOCPATH` and the like. Python's own variables are the exception, because of `-I`.
  Start the launcher outside the work directory: the shell that reads it has loaded its
  libraries before the first check runs. An entry that reaches its directory through a
  link in the work directory that leads out again is not found, and the agent can turn
  that link.
- Nothing limits where the container connects to.

## Build

OBS builds the image; a failed `image-check` fails the build. The project needs, for the
repository that builds it (here `containers`):

```
%if "%_repository" == "containers"
Type: docker
Repotype: none
Patterntype: none
BuildEngine: podman
Required: iproute2
%endif
```

`Required: iproute2` is there because the build brings the loopback interface up only when
the build root has `ip`, and `image-check` starts a server on it. The repository takes its
base image from `openSUSE:Containers:Tumbleweed` and its packages from
`openSUSE:Tumbleweed`. `mcp-server-memory` and `mcp-server-sequential-thinking` are built
by `modelcontextprotocol-servers`, new in Factory in November 2026: until a snapshot
carries it, add a repository that does.

The package holds one `_service`, pinned to a commit of this repository:

```xml
<services>
  <service name="obs_scm">
    <param name="scm">git</param>
    <param name="url">https://github.com/openSUSE/openSUSE-packaging-skill.git</param>
    <param name="revision">COMMIT</param>
    <param name="filename">skill</param>
    <param name="version">_none_</param>
    <param name="extract">contrib/container/Dockerfile</param>
    <param name="extract">contrib/container/opencode.json</param>
    <param name="extract">contrib/container/image-check</param>
  </service>
  <service name="tar" mode="buildtime"/>
  <service name="download_url">
    <param name="protocol">https</param>
    <param name="host">github.com</param>
    <param name="path">/geckonia/geectl/releases/download/v0.4.7/geectl-0.4.7-x86_64-unknown-linux-gnu.tar.gz</param>
  </service>
  <service name="download_url">
    <param name="protocol">https</param>
    <param name="host">github.com</param>
    <param name="path">/geckonia/geectl/releases/download/v0.4.7/geectl-0.4.7-aarch64-unknown-linux-gnu.tar.gz</param>
  </service>
  <service name="download_url">
    <param name="protocol">https</param>
    <param name="host">github.com</param>
    <param name="path">/geckonia/freshcrab/releases/download/v0.1.3/freshcrab-0.1.3-x86_64-unknown-linux-gnu.tar.gz</param>
  </service>
  <service name="download_url">
    <param name="protocol">https</param>
    <param name="host">github.com</param>
    <param name="path">/geckonia/freshcrab/releases/download/v0.1.3/freshcrab-0.1.3-aarch64-unknown-linux-gnu.tar.gz</param>
  </service>
</services>
```

The build has no network: geectl and freshcrab, which OBS does not ship, come from
their two release tarballs each, which the `download_url` services fetch into the
package when it is committed. The Dockerfile copies them from the build context and
checks the one for the build's arch against the SHA-256 it pins (`GEECTL_SHA256_X86_64`,
`GEECTL_SHA256_AARCH64`, `FRESHCRAB_SHA256_X86_64`, `FRESHCRAB_SHA256_AARCH64`). A
version bump of either changes its `*_VERSION`, its two pinned sums and its two service
paths together: a tarball of another version, or another file under the right name,
stops the build.

A changed package in Tumbleweed rebuilds the image without anyone asking. The skill
changes only with `revision`, and there are two ways to set it:

- **A commit**, as above. Nothing moves until you commit another one to the package: what
  the container runs is what you chose.
- **The latest release tag**: `<param name="revision">@PARENT_TAG@</param>`. The service
  then checks out the nearest tag the default branch reaches. That is a tag of any name:
  `match-tag` is not applied on this path (read in obs-service-tar_scm 0.10.46), so it
  fits a repository whose tags are all releases. A tag can be moved and a commit cannot:
  whoever may push tags decides what an unattended container runs, so make the releases
  immutable or protect the tags. OBS does not watch the repository: after a release the
  service runs again only on a commit to the package or on a server-side trigger: a
  release webhook that calls a token you make with `geectl --live remote create-token
  --operation runservice --project PRJ --package PKG`, or `geectl --live service trigger
  PRJ PKG` run by hand.
  Switch to it only once a release tag holds `contrib/container/`, or `extract` fails.

To build it locally, put the five inputs next to the Dockerfile and build there:

```
cd contrib/container
git -C ../.. archive --prefix=skill/ -o "$PWD/skill.tar" HEAD
v=0.4.7   # GEECTL_VERSION of the Dockerfile
f=0.1.3   # FRESHCRAB_VERSION of the Dockerfile
for arch in x86_64 aarch64; do
  curl -fLO --proto '=https' --tlsv1.2 \
    "https://github.com/geckonia/geectl/releases/download/v$v/geectl-$v-$arch-unknown-linux-gnu.tar.gz"
  curl -fLO --proto '=https' --tlsv1.2 \
    "https://github.com/geckonia/freshcrab/releases/download/v$f/freshcrab-$f-$arch-unknown-linux-gnu.tar.gz"
done
podman build -t localhost/opensuse-packaging-agent:latest .
```

The two tarballs of the build's arch are enough; the Dockerfile checks each against its pinned sum.

`podman run --rm --network=none IMAGE image-check` repeats the check on a built image; run as
a user other than root, it skips the two checks that change user, and says so.
