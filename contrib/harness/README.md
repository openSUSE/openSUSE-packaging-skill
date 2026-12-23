# Harness snippets

Drafts, installed by hand, one directory per harness:

- **Permission snippets** for each harness below keep credentials inside the tools, the
  rule of the skill's `references/geectl-usage.md` "Tool discipline": no agent reads a geectl,
  tea or gh credential file or `.netrc`, prints a token, passes a key on a command line or
  talks to the OBS or Gitea API past geectl, tea and git-obs. They also refuse a PR merge on
  src.opensuse.org and `sudo`. A request to `openSUSE:Factory` is left to the pool PR
  guard and to geectl, which files one only from the recorded devel project and has no
  option to bypass it.
- **The pool PR guard**, for Claude Code and opencode (1.x and 2.x): `scripts/pr-guard.py`
  as a hook.
- **The bugzilla hand-back guard**, for Claude Code and opencode 2.x:
  `scripts/bug-guard.py` as a hook on the bugzilla MCP server's tools, plus the allow rules
  for its reads ("The bugzilla hand-back guard" below).

**You install them yourself.** An agent must not change its own permissions, and Claude
Code's auto mode refuses the edit as self-modification. **Merge, do not replace**: each
file holds only the keys to add to your settings. Show each diff before applying it.

The patterns match text, not intent. A path spelled with a glob, a variable or split
quoting (`.ne""trc`), a script written first and run later, or a program that opens the
file itself gets past every one of them. For a hard boundary, run the agent in a sandbox
or container that does not mount these files.

## Permission snippets

| Harness | File | Goes into |
|---|---|---|
| Claude Code | `claude/settings.json` | `permissions.deny` of `~/.claude/settings.json` |
| opencode 1.x | `opencode/opencode.jsonc` | the `permission` keys of `~/.config/opencode/opencode.jsonc` (or `.json`) |
| opencode 2.x | `opencode-v2/opencode.jsonc` | the end of the `permissions` array of `~/.config/opencode/opencode.jsonc` (or `.json`) |
| grok | `grok/config.toml` | `[permission]` `deny` of `~/.grok/config.toml` |
| Gemini CLI | `gemini/opensuse-packaging.toml` | copy to `~/.gemini/policies/opensuse-packaging.toml` |
| Antigravity CLI (`agy`) | `agy/settings.json` | `~/.gemini/antigravity-cli/settings.json`, with `/home/USER` replaced |
| Codex CLI | `codex/opensuse-packaging.rules`, `codex/config.toml`, `codex/requirements.toml` | a copy in `~/.codex/rules/`, with `/home/USER` replaced; merged into `~/.codex/config.toml`; optionally, as root, `/etc/codex/requirements.toml` |
| Kimi Code | `kimi/config.toml`, `kimi/opensuse-packaging.py` | appended to `~/.kimi-code/config.toml`; the hook copied to `~/.kimi-code/hooks/` |

Every snippet denies, as far as its harness can express it:

- the credential files `~/.config/geectl/`, geectl's kept OBS sessions
  (`~/.local/state/geectl/session-cookies/`), `~/.config/tea/`,
  `~/.config/gh/hosts.yml`, `~/.netrc`, git's `~/.git-credentials` and
  `~/.config/git/credentials`, and the bugzilla MCP key (`~/.config/mcp-bugzilla/`), to the
  read tool and on a command line, where all of `~/.config/gh/` counts (not
  `~/.config/ghostty`);
- what prints a secret:
  - gh: `gh auth token`, `gh auth status` as a whole (`-t` also hides in `-at`) and `gh
    auth git-credential`;
  - git-obs: `git-obs login list` as a whole (`--show-tokens` has prefixes) and `git-obs
    login gitcredentials-helper`;
  - tea: `tea login helper`, its alias `git-credential`, and `tea login edit`/`e`, also
    spelled `logins`;
  - geectl: `geectl remote create-token` as a whole (it prints the token's secret;
    the maintainer runs it, an agent never does), and a `GEECTL_OBS_*` or
    `GEECTL_GITEA_*` value on the command line (an env assignment before a
    command, or an expansion in it): the login comes from the environment the
    harness provides, never from argv. The Codex and Antigravity prefixes
    cannot express a mid-command substring, so they carry no such rule.
    `--debug-body`, which prints request and response bodies redacted only
    where a field's name says it is a secret: anywhere in a command for the
    globs, the Gemini CLI rules and the Kimi hook; right after `geectl`, or
    after `--format json|text` or `--live`, for the Codex and Antigravity
    prefixes.
    There is no config dump and no generic API form: `geectl config show`
    prints the endpoints and credential status only, never a secret value,
    and `--debug` prints no body and no header;
  - git: `git credential fill`, and `git credential-<helper> get` or
    `git-credential-<helper> get`;
  - the desktop keyring, which holds gh's token: `secret-tool lookup` and `search`;
  - an `Authorization:` header passed with `-H` (also in a cluster, as in `curl -sH`) or
    `--header` (matched as `uthorization`, so either case), `--apikey`, `--apisecret`,
    and a password in a URL (`scheme://<user>:<password>@`);
- handing git a credential by hand (`GIT_ASKPASS=`, `SSH_ASKPASS=`, `core.askPass`), and
  `curl` to `api.opensuse.org`, `build.opensuse.org` or `src.opensuse.org/api`;
- merging a PR on src.opensuse.org, pool or not, with `tea`, `git-obs` or `git obs` or
  through the API (`gh` is not matched), and `sudo` where a command starts (the Kimi hook
  and the Gemini CLI rules also anywhere before `chroot`): build roots are entered with
  `geectl local-build chroot` and removed with `geectl local-build wipe`.

The rules match the mechanism, not the word, where the two differ: work on the
openssh-askpass and git-credential-* packages, a grep for `api-key` or `Authorization:` in
a source tree, `tea logins list`, and a commit or request message
that mentions a token still run. The Claude Code, opencode, grok and
Codex blocks are meant to match the openQA skill's rule for rule where the two overlap,
and the opencode 2.x block the opencode 1.x one, plus denies for what only 2.x offers; the
Gemini CLI and Antigravity snippets cover the same set in their own form. The opencode
snippets also deny `.env` files but allow `.env.example`, and ask before a PR create.
`tests/test-harness.sh` checks that every snippet parses, names the whole set and every
path it claims for its read tool, has the command globs of Claude Code, grok and both
opencode snippets refuse its probes and leave packaging commands alone, runs the Gemini
CLI rules and the Kimi hook against probes and against 64 KB of pathological input, and,
where codex and kimi are installed, has `codex execpolicy check` and `kimi doctor config`
judge theirs. One shared list of commands to refuse and to let through goes through the
globs, the Gemini CLI rules and the Kimi hook alike, and every glob, every Gemini CLI
alternative and every Kimi rule and credential path must be the only one to refuse some
probe, so deleting any of them turns the suite red.

These are pattern lists, and no pattern list is complete. Limits every harness shares:

- `sudo` is refused only where a command starts: a path to it (`/usr/bin/sudo`), a wrapper
  (`env`, `timeout`, `nice`), a subshell or substitution, `if sudo`, and doas, pkexec or
  run0 get past every snippet. The Kimi hook and the Gemini CLI rules also refuse a `sudo`
  with `chroot` after it anywhere; matching text, they also refuse a quoted `; sudo`, as in
  a commit message.
- A global option before the subcommand hides it from a rule that expects the
  subcommand next: `tea --login x pr merge 3`, `tea logins --output simple e`, `git -C
  dir obs pr merge`, `geectl --format json request file --target-project openSUSE:Factory`,
  `geectl --live remote create-token`. The Claude Code, grok and opencode globs catch only
  the token call (`geectl *remote create-token*` floats past `--live`); the Codex and
  Antigravity prefixes catch none of these; the Gemini CLI rules and the Kimi hook catch
  the merge behind `--login`, the request and the token call behind a global option, and
  neither of the other two (checked by `tests/test-harness.sh`). The Gemini CLI rules take
  one global option before `geectl remote create-token`, the Kimi hook up to sixteen.
- geectl takes no option by any unambiguous prefix, so `--target-proj` is not
  `--target-project` and `--nod` is nothing: the globs match the flag exactly, and so do
  the Codex and Antigravity prefixes and the Gemini CLI and Kimi rules.
- Only the Kimi hook joins a backslash-continued line (`gh auth \` then `token` on the
  next line), as Bash does; the other harnesses see two words apart.
- The API hosts are matched on `curl` only; the Kimi hook also takes `wget`; none takes
  httpie's `http` or a header given another way (a config file, httpie's `Name:value`).
- `git credential-<helper> get` is beyond the Codex and Antigravity prefixes, which
  list only the `git-credential-<helper> get` form of a few helpers. `gh config get oauth_token` is refused nowhere; it prints the token when
  gh keeps it in `hosts.yml`.
- False positives the globs keep: the glob for a password in a URL also refuses a call
  whose explicit URL argument holds a `:` and an `@` (an XPath search, say), and
  `*-H*uthorization*` refuses `grep -H Authorization` and a command that passes through a
  `perl-HTTP-*` directory and mentions `Authorization`. The Gemini CLI and Kimi regexes
  avoid both.
- The Kimi hook splits a command at every `&` outside quotes, `2>&1` included, and reads
  `$'...'` as a plain single-quoted word; either can put a rule's parts in different
  simple commands.
- Secrets outside files are covered only as far as `secret-tool lookup` and `search`: any
  other keyring reader over D-Bus, SSH private keys under `~/.ssh`, an agent socket, or a
  credential helper not named above is not.
- The skill's own gate scripts, `pool-pr.sh`, `target-gate.sh` and `leap-sync.sh`, read
  no credential themselves: they reach src.opensuse.org through
  `git-obs -G src.opensuse.org api` and push over SSH, so git-obs reads its login (the tea
  config by default) and ssh its key. A profile that denies those files to every process
  (Codex's `credentials-strict`, Antigravity's sandboxed terminal) breaks the scripts
  through them.

### Claude Code

Checked on 2.1.283 in a throw-away home: `claude doctor`, which names every malformed
rule (tried with a planted one), reports none of the 76. Matching was measured by the
openQA skill on the same version, in print mode: a `Read(...)` rule stops the Read tool
but **not** `cat` of the same file, and a `Bash(*...*)` rule stops the command. So every
path has both.

- The pool PR guard's hook ships apart, in `claude/pr-guard-hook.json`: merge it only once
  the guard is pinned ("Install the guard"). `python3` exits 2 on a missing script, and
  Claude Code takes exit 2 as a refusal of every Bash, Write and Edit call.
- Rules that start with a command (`tea pr m *`, `curl *...`, `geectl request file *...`) are prefixes:
  opencode's miss the command behind `env`, `command` or `A=1`; Claude Code's were not
  measured that way.
- A deny cannot be narrowed by an allow here, so `geectl remote create-token` is refused whole, and `tea
  pr *merge *` also refuses a PR create whose title holds the word "merge".
- Nested sub-agents are on by default, three levels deep, so the update-build agent starts its
  own changes-review agent. `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1` (settings.json `env`)
  disables nesting; the author then hands back `REVIEW-PENDING`.

### opencode 1.x

Checked on 1.18.32 in a throw-away home with dummy credential files, under `env -i` with
D-Bus disabled. `opencode debug config` loaded all 85 rules then (4 `external_directory`,
71 `bash`, 10 `read`); the rules added since, for a quoted `~/.config/gh` and for
`~/.config/git/credentials`, are checked by the suite's matcher
only. `opencode debug agent build --tool read` refuses every credential path of the set from
a git worktree, from outside git and with the home directory as the worktree, with the
`read` rules alone as well, and reads an openssh-askpass spec; `--tool bash` refuses every
command of the set and the secret printers as text behind `echo`, and lets packaging
commands and greps of source trees run; `--tool grep` is refused a search of the tea config
directory from a project.

- The last matching rule wins, in file order. The `bash` block's `"*": "allow"` must be
  its first key, also when the openQA skill's snippet is merged beside this one; leave it
  out to keep a default of your own, placed first. The `read` block has no `"*"`: allow is
  the default there, and a `"*"` merged after another snippet's denies would undo them.
- `read` patterns are matched against the path relative to the worktree, or to `/`
  outside git, so they start with `*`: `~/`, `$HOME/` and absolute patterns never match,
  and `*/.config/...` misses when the home directory is the worktree (both measured with
  the first snippet).
- The merge denies come after the create asks: a merge POST to a pool repository matches
  both.
- The built-in `.env` rules only ask, and an "always" answer approves every read for the
  session; hence the explicit denies.
- A project's own `opencode.json` can re-allow what the global file denies;
  `OPENCODE_DISABLE_PROJECT_CONFIG=1` prevents that (both measured).
- The grep tool ignores `read` rules. `external_directory` stops it outside the project,
  and does nothing when opencode starts in the home directory: there grep finds the
  credential files (measured).
- Patterns that start with a command miss it behind `env`, `command` or `A=1` (measured).

### opencode 2.x

Checked on 2.0.21 in a throw-away home with dummy credential files, under a bare
environment with D-Bus disabled, and again on 2.0.18 for the guard plugin and the `edit`
and `execute` entries (the code these notes rest on is the same in both). There is no
`debug agent --tool`, so a local OpenAI-compatible stub returned scripted tool calls to
`opencode run --standalone`, and every verdict below is the tool's own. `opencode debug
agents` lists all 105 entries of `opencode-v2/opencode.jsonc` (4 `external_directory`, 69
`shell`, 10 `read`, 9 `edit`, 1 `execute`, and 12 `bugzilla_*` MCP entries: one `ask` for
every tool, then 11 named reads allowed) after the base policy. A second opencode service
needs its own port (`opencode service set port N` in the throw-away home); on the default
one every command hung.

- `experimental.subagent_depth` defaults to 1, which refuses the changes-review agent the
  update-build agent starts ("Subagent depth limit reached (1)"); the snippet sets it to 2. Merge
  that top-level key into the config's own `experimental` object, not into `permissions`.
- opencode 2.x still loads the 1.x snippet: `permission.bash` becomes `shell`, in key
  order, so its `"*"` allow stays first. A `permissions` array in the same file is
  appended after those entries, so use one snippet, not both. Edits to the file reached the
  running service within seconds; `opencode reload` answered 503 here.
- The 1.x plugin does not run. A 1.x `pool-pr-guard.ts` in the plugins directory logs
  "Plugin must export a default definition with an id and an effect or setup function",
  `opencode plugin list` lists the file with the ID `-`, a plugin that failed to load
  (right after a restart, nothing at all), and a `tea pulls merge` ran unrefused.
- The last matching entry wins, in array order, over a base policy whose first entry allows
  everything. There is no `"*"` allow in the 2.x snippet: one appended after other entries
  would undo them.
- A `shell` pattern ending in ` *` also matches the bare command (`sudo`, `tea pr m`,
  a bare `tea pr create` asks). Two 1.x patterns, `*.config/gh` and
  `*git-credential-* get`, are therefore left out: their ` *` twins cover them.
- The shell scanner cuts a call into simple commands: a merge after `||`, `;`, `&&` or `|`,
  in `( )`, `$( )` or backquotes is refused. All 111 refuse probes of the suite's fixtures
  are (two that `cd` into `~/.config` or `~/.local/state` first ask about that directory,
  then the deny holds), and the 58 ordinary commands run (a non-interactive `run`
  rejects the PR-create asks unless it has `--auto`). `echo "tea pulls merge --repo
  pool/x 1"` and `git commit -m 'tea pr merge 3'` run, `echo "gh auth token"` is
  refused. `bash -c '...'` is not unwrapped.
- Patterns that start with a command miss it behind `env`, `command` or `A=1`: `env tea
  pulls merge`, `command tea pr merge 3`, `A=1 geectl request file --target-project
  openSUSE:Factory` and `env geectl remote create-token` ran. `*`-prefixed ones
  (`gh auth token`) hold behind `env` and `A=1`. The global-option
  forms of the shared Limits ran too.
- `read` takes `path` (1.x: `filePath`). With the `read` entries alone, every credential
  path of the set is refused from a git worktree, outside git and with the home directory
  as the worktree. `~/`, `$HOME/` and absolute patterns now match, but only a path outside
  both the project and its git worktree: never with the home directory as the worktree. The
  `*` prefix works in all three, so the snippet keeps it. With the whole snippet,
  `external_directory` refuses four of the paths and `read` the other three
  (`~/.netrc`, `~/.git-credentials`, `~/.config/git/credentials`); `.env` is refused,
  `.env.example` read. Without `--auto`, an external path asks first, and a
  non-interactive run rejects the ask.
- The grep and glob tools, aimed at the tea config directory from a project, are refused by
  `external_directory`; aimed at its parent, `~/.config`, grep is only asked, and with
  `--auto` it found the credential files there. The grep resource is the regex, not the
  path, so no rule can name it. With the home directory as the worktree, both find the
  credential files with no ask at all.
- A project's own `opencode.json`, in any directory above the session too or in its
  `.opencode/`, can re-allow what the global file denies and unload the guard plugin by its
  id (`"plugins": ["-opensuse-packaging.pool-pr-guard"]`). Setting
  `OPENCODE_DISABLE_PROJECT_CONFIG=1` ignores project files. The background service reads
  it only when it starts, so persist it there and restart:
  `opencode service set env OPENCODE_DISABLE_PROJECT_CONFIG 1`, then
  `opencode service restart`. A `--standalone` run starts its own server from the calling
  shell's environment, so export the variable in the shell profile as well: without it a
  standalone run loaded the project file, and an `env tea pulls merge` the guard refuses
  ran (measured). An `experimental.policies` deny in the global file
  (`shell:*gh auth token*`, `read:*.netrc`) held against that project file and `--auto`
  ("Blocked by configuration policy"); a policy in a project file: not run here.
- The snippet's `edit` denies keep the write, edit and patch tools off those files, the
  global config, the guard and the stamps; the Plan agent's `.opencode/plan/` stays
  writable, and a shell command can still write any of them. They match by name: they miss
  a file reached from a session started inside `~/.config/opencode`, `~/.claude` or a
  `.opencode/` directory, and they also block files of those names in a source tree, this
  repository's own `contrib/harness/opencode*/opencode.jsonc` included. Coming after the
  Explore, Title and Summary agents' own deny of every action, they also bring write, edit
  and patch back to those agents; any path but `.opencode/plan/` is still refused. The
  `shell` entries do the same for the shell tool: those agents are then asked about the
  PR-create commands, which `--auto` runs, and refused every other command.
- Per-agent `permissions` (`agents.<name>.permissions`, or a 1.x `agent.<name>.permission`)
  are applied after this array and win over it. Keep `"*"` allows out of them, and any
  `"*"` or `execute` entry other than a `"*"` deny: it brings Code Mode back to that agent,
  and a 1.x `"*": "ask"` migrates to exactly such an entry.
- The `execute` tool (Code Mode) is offered to every model. It runs model-written
  JavaScript whose `fetch` takes any method, header and body, which no plugin hook or
  permission sees, and its `opencode.session_move` moves the session to any directory
  without an ask. With the guard plugin and every other entry installed, a merge POST to a
  pool repository went out from it (measured, against a stub). The snippet's `execute` deny
  removes the tool and every Code Mode tool with it, MCP tools included: give an MCP
  server you need `"codemode": false` to have its tools offered directly.
- `--auto` keeps every deny and turns the PR-create asks into runs.
- The 2.x guard plugin, with the pinned guard in the same home: `true || tea pulls merge
  --repo AI/zzz 1` and the `pool/zzz` create are refused with the guard's own message, the
  `AI/zzz` create and an `echo` of a merge command run, and a write under `target-gate/` and
  a `cat` of the tea config are refused. The `execute.before` event carries `tool` and
  `input`: `shell` takes `command` and `workdir`, `write` `path` and `content`, `edit`
  `path`, `oldString` and `newString`. The hook runs before the permission check and is
  awaited, so the plugin runs the guard without blocking the service. A relative `workdir`
  or `path` is relative to the session's directory, `~` expanded; the plugin resolves both
  the same way, so the guard sees absolute paths.

### grok

Checked on 1.0.38: `grok inspect --json` loads all 71 rules with none skipped. An unknown
rule is dropped silently (a planted `Frob(x)` counted 0), so compare the count after
merging. Matching was not run here (it needs a model call); the openQA skill measured it:
a deny beats every allow and ask and holds under always-approve, command globs match the
whole command and each segment, and `*` crosses spaces and `/`.

- A leading `~/` is literal text, so home paths use `**/`, and `X/**` does not match `X`,
  so a directory is listed both ways.
- grok also reads `~/.claude/settings.json`: with the Claude snippet merged it loads those
  76 rules too (147), whose `Read(~/...)` rules do not match in grok. It lists the guard's
  PreToolUse hook as enabled once `claude/pr-guard-hook.json` is merged; whether grok
  hands the guard an event it can judge is not verified, so do not count on the guard in
  grok.
- As in Claude Code, a deny cannot be narrowed, so `geectl remote create-token` is refused whole.

### Gemini CLI

Not installed here. Written against the policy engine of gemini-cli `main`
(`packages/core/src/policy/`): `tests/test-harness.sh` runs the rules through a port of
its loader (`commandRegex` becomes `"command":"` + the regex, and a quantified group that
holds a quantifier is refused), probes them, and times each rule on 64 KB of pathological
input; the CLI itself was not run. A file in
`~/.gemini/policies/` is the user tier: priority 999 there outranks YOLO mode and "allow
for all future sessions" answers; only the admin tier outranks it.

- `settings.json` `tools.exclude` is deprecated and cannot match a path.
- The `--policy` flag and the `policyPaths` setting replace the user tier, and drop this
  file with it.
- The shell regexes scan the JSON arguments from the command onwards, its description and
  directory included: a commit message or a description that quotes a merge, a printer
  or a credential path is refused too. File tools already refuse paths outside the
  workspace; do not start Gemini in the home directory.
- The CLI runs the rules in-process, so a slow regex hangs it. A gap between two parts
  inside a floating gap backtracked cubically and hung the matcher on a long command.
  A rule of several parts is now a row of
  lookaheads tried at the start of each simple command and stopped at the next `;`, `&`
  or `|`, one lazy scan each; the slowest rule takes under 0.2 s on the suite's
  pathological input. The parts may come in any order within one simple command, so
  `geectl build results && grep -H x` runs.
- A regex cannot track quotes, so a quoted `;`, `&` or `|` ends a row's scan like a real
  one: `curl --data "a; b" https://api.opensuse.org/source/devel:tools` passes (the suite
  checks that it does), and so does a backslash-continued line.
- Pool PR creation is not gated: the guard is not wired for Gemini.

### Antigravity CLI (`agy`)

Written from the permissions documentation of antigravity.google, as the openQA skill's
was. On 1.2.16, in a throw-away home, `agy --log-file F agents` logs "CLI settings
initialized" with all 42 deny entries; it logs any string, so that shows the file is read,
not that each rule is valid. Check `/permissions`, Global, deny after merging.

- Targets are absolute: replace `/home/USER` with your home directory.
- `command()` rules match a command prefix, so the snippet lists the prefixes the set has:
  the gh, git-obs, tea, geectl and git printers, the known `git-credential-<helper> get`
  forms, the merges, and `sudo`.
  They cannot catch a path anywhere in a command, an option before the subcommand, a
  header or a key in a URL, the HTTP-debug environment and config forms, or a `curl`
  to the APIs.
- The file rules are enforced by the operating system only for commands run in the
  terminal sandbox, which `enableTerminalSandbox` turns on; `allowNonWorkspaceAccess:
  false` keeps the file tools in the workspace. The sandbox was not run here (agy needs a
  signed-in model), so it is untested whether those rules also keep geectl, tea, git-obs, gh
  and the skill's gate scripts (through git-obs) from reading their credentials in agy's
  terminal. If they do, drop the entries for `~/.config/geectl`, `~/.config/tea`
  and `~/.config/gh/hosts.yml`.
- Whether the rules survive `--dangerously-skip-permissions` is not verified: do not use
  that flag with this skill.

### Codex CLI

Checked on 0.154.0 in a throw-away home under `env -i` with D-Bus disabled: `codex
execpolicy check --resolve-host-executables` decides all 76 probes as intended, gaps
included, and exits 1 with "failed to parse policy" on a failing `match` example or a
syntax error (both tried). `codex sandbox -P <profile> -C <dir> -- <command>` gives the
sandbox's verdict on dummy files and a dummy geectl config. The profile names match the
openQA skill's: if its snippet is merged already, add these keys to the same tables (TOML
refuses a table twice).

What the default `credentials` profile covers is narrow. It denies `.netrc`,
`~/.git-credentials`, `~/.config/git/credentials`, the bugzilla key, and `.env` and
`.env.local` at the workspace root, to every sandboxed process; `.env.example`, an
openssh-askpass spec and project files stay readable (measured). The tool configs and the
cookie jar are covered only by the rules, and there only for a reader given the exact
absolute path: `grep`, `sed`, `python3`, a path with `~`, `cat -n` or a relative path in
another `workdir` get past. Only the opt-in `credentials-strict` profile denies them to
every process.

- The profile runs every command in a workspace-write sandbox with no-new-privileges:
  only the workspace and `/tmp` are writable, `/var/tmp` is not, and `sudo` refuses to
  run (all measured). A local `geectl local-build build` therefore cannot run inside Codex, and the
  skill's gate scripts, which default their temporary files to `/var/tmp`, need `TMPDIR`
  set to a writable root. A path that must stay writable goes into
  `[permissions.credentials.filesystem]` as `"<path>" = "write"` (measured).
- The workspace's `.git` stays read-only under this profile, so `git commit` in a git
  package checkout fails (measured).
  A deny list also keeps an escalated call sandboxed, so approving it does not help. The
  commented `".git" = "write"` lifts that (measured), and with it lets the agent write
  `.git/hooks` and `.git/config`, which run outside the sandbox on your next git command.
  Weigh that before enabling it.
- Rules are exact argv prefixes, and a `bash -lc` script is split only when it is plain
  words: `cat -n FILE`, a path spelled with `~`, `FOO=1 cat FILE`,
  `geectl request file` with `--target-project` not right after the subcommand,
  `geectl --format json remote create-token`, `tea pr --repo X
  merge 3` and `git-obs -G x pr merge` get past them. A header, a key in a URL, the
  askpass forms and `curl` to the APIs cannot be expressed.
- A parse error or a failing example in any rules file drops them all, `/etc/codex/rules`
  included: `codex exec` refuses to start and the TUI only warns. Check after every edit.
- `exec_command` takes a `workdir` the rules never see: `cat config.yml` run in
  `~/.config/tea` gets past them (measured on 0.154.0); only `credentials-strict` stops it.
- The profile is dropped by `-s`, `-c sandbox_mode=...`, `--approve-for-me`,
  `--dangerously-bypass-approvals-and-sandbox`, `codex exec --ignore-user-config` and a
  `sandbox_mode` in a project config (measured on 0.154.0, not re-run here). Only
  `requirements.toml`, as root, survives them, by refusing to start Codex in those modes;
  it was not tried here.
- Any glob in a profile is expanded with rg before every command, and one unreadable
  directory under its root, or more than 8192 matches, fails every command (measured with
  `**/.env` and one unreadable directory in the workspace). So the profile names literal
  paths only, and `.env` is denied at the workspace root, not in subdirectories.
- `credentials-strict` also keeps geectl, tea, git-obs, gh and the skill's gate scripts
  (through git-obs) from reading their credentials inside Codex (geectl then fails closed
  without its login), so it is opt-in per session. gh's token lives in the keyring, reached over D-Bus,
  not a file: the commented socket deny cuts it off.

### Kimi Code

Kimi 0.42.0 parses `[permission]` rules but does not enforce them, so the snippet is a
PreToolUse hook. Checked on 0.42.0 in a throw-away home under `env -i`: `kimi doctor
config` accepts the entry and rejects an unknown key or event name (both tried), but does
not compile the matcher, so `tests/test-harness.sh` does, and checks it selects Bash,
Read, Grep, Write and MCP tools. The suite feeds the hook 289 events on stdin: it refuses
the set, including a `;` inside a quoted message, a continued line, `$(geectl remote
create-token)`, a global option before `create-token`, an MCP search scoped to the home directory, a
relative path resolved against an ACP session's `workDir`, the process directory or the
Bash call's own `cwd`, a Grep over the home directory and a Write to its own config,
refuses input that is not JSON, and lets ordinary calls and the openssh-askpass and
git-credential-* packages through.

- One invalid `[[hooks]]` entry anywhere makes Kimi ignore every hook, with only a warning
  on stderr, and a matcher that does not compile skips its hook silently: run `kimi doctor
  config` after every edit. Appending such an entry is also the easy way to switch the
  guard off. The hook refuses Write and Edit on its config and itself, but a shell command
  can still change them.
- It fails open when `python3` is missing, on the 10 s timeout and on a kill: Kimi runs
  the call. Errors inside the hook, bad input and a missing script refuse it. A command
  is cut into simple commands at `;`, `&`, `|` and newlines outside quotes, in one pass,
  after a backslash-newline is deleted, as Bash does. A rule is tried only if all its
  parts occur somewhere, and then only on the simple commands that hold its first part;
  geectl's group and leaf are found by walking the words of every geectl call (split at
  blanks, backquotes, `$`, parentheses and braces) past at most sixteen global options,
  `--format` taking its value, not by a regex; and a
  text over 64 KB is refused unread. The suite times every regex part on 64 KB of
  pathological input (the slowest takes 0.02 s) and the hook on its worst cases, the
  slowest about 0.35 s, so a long command cannot outrun the timeout. Earlier
  versions took 16 s on 63 KB of pathological input, 10 s or more on a run of
  spaces or on `git-credential-` repeated, and over 30 s on a run of global options.
- Kimi runs a hook in its own process directory, which an ACP or web session need not
  share; the hook also resolves relative paths against the session's `workDir` from
  `session_index.jsonl`, skipping a line cut short by a concurrent write, and resolves
  each word of a Bash command against the call's `cwd`, or, without one, against every
  directory the session may run in.
- It matches text: a variable, `cd` into a directory and a relative name, a glob, `eval`,
  `python3 -c` or a script written first and run later get past it. It errs the other way
  too: a Grep rooted at the home directory, `~/.config`, `~/.local` or `/` is refused, and
  `tea` or `git obs` with `pr` and the word `merge` anywhere in one command.
- MCP arguments are checked only under keys that look like a path, URL or command; one
  under a path, directory, root or scope key is also refused when the credentials lie
  below it.

## The pool PR guard

The guard keeps every agent from opening, updating or merging a `pool/` PR on
src.opensuse.org outside `pool-pr.sh` (through `git-obs` or `git obs`, or the API),
merging any other src.opensuse.org PR the same ways (`gh` is not judged; a merge URL on a
pool or unnamed repository is refused however it is sent, and elsewhere counts unless the
call provably only reads; a `geectl pull-request merge` or `approve` in program code or a
script written with Write or Edit is refused on any reference, and so is a `pull-request
decline` or `reopen`, or a `request accept`, `decline`, `change-state` or
`change-review-state`, there: run it as its own geectl call), pushing to a branch that heads an open pool PR or to
src.opensuse.org over HTTPS (a token would carry it; SSH carries the login), writing a
`target-gate.sh` stamp or into the state directory `~/.local/state/opensuse-packaging/`
(`gate.sh`'s stamps), posting a comment, review or request message with a line that starts
with a bot directive (`merge ok`, `@group : approve`), running an emulated `geectl local-build build`
or `chroot` (an `--arch` other than the host's),
filing a request against the scmsync'd `openSUSE:Backports:SLE-16.x` projects, filing a
live submit request from a `home:` project straight to `openSUSE:Factory` or a project below
it (`[devel-first]`: geectl lets a new package, or one with no devel project, through; the refusal names
`devel-of.sh --find` and `geectl request file-change-devel` for the latter, which pass; a
dry run passes), a live `geectl request file-change-devel` into `openSUSE:Factory` whose
source package is git-backed (`[change-devel-git]`: Factory declines it, and names that devel
project only in its `pkgs/_meta/devel_packages`; a source the guard cannot read is refused,
`[change-devel-unknown]`), a live submit (`request file`, `request refile`, an OBS `pull-request
submit`) from a source outside `home:` without `--without-cleanup` (`[cleanup-devel-source]`:
geectl 0.3.0 files with cleanup by default, and OBS deletes the source package on accept;
a source the guard cannot read from the command or the working copy asks; 0.3.1 and later
refuse it themselves, and the rule stays for a host that still runs 0.3.0 — a `home:`
source keeps cleanup, `[sr-cleanup]`),
each `--also-submit-json` pair of a filing that any rule here or below refuses filed on its own, or
that it cannot read (`[request-pair]`: text that is no such object, a field unknown or given twice, a
value only the shell knows or a loop changes), a request filed without `--description`, or
accepted, declined, revoked or changed state (or a review added) without `--comment` (`geectl request
diff` passes; `request supersede` takes no message, so supersede with one through `request refile
--supersede`, and a bare supersede has no dry run, so it needs `--live`), a request through the API, a
submit request to a project other
than the package's devel project in Factory's `_meta` or into an `_aggregate` or a `_link`
of another project (`geectl request file`, or `geectl request file-change-devel`), one from a `home:` branch whose
package links to a project other than the target (a link within the branch's own project
passes), or one whose message
has over 160 characters of prose (every line but a `- ` list item), a list line over 100
characters or over 1000 in all, a work note for the user (build, sweep, gate or review
status, the session's tools) or nothing but "Forward … to Factory" (read from `--description` and `--changes-entry`, stdin, a variable or an
`echo`/`printf`/`cat` substitution; one it cannot read is refused), a live filing to
`openSUSE:Factory` that is half of an exact-pin pair (`Requires: X = V`, X a Factory package
not at V; or an open request of yours pins it at a new version Factory lacks; or its description
claims a pair, "lockstep with X") without `- Stage with sr#N` naming the partner's open Factory request once one is
filed — the half that pins goes first — or with a cited request that is not open and to
Factory (`[lockstep]`; a request that carries both halves with `--also-submit-json` needs no line, and is
refused when it brings X at another version; a lookup it cannot make, `[lockstep-unknown]`, which asks when only the
call's lookup budget ran out), opening a PR on any
repository whose title or description breaks the same rules (`git-obs pr create`; the
title is the headline), or writing into a
`*:Update` or `*:Maintenance:*` project outside `home:` (a commit, or
another direct write such as `branch copy-package`, `branch link-package`, `remote delete-package`,
`build wipe-binaries`, `prjconf clean`, `service trigger` or a meta write)
or one it cannot place, running a `.sh` file with Python or a `.py` file with a shell, or
fixed `sleep`s adding up to a minute or more in the call's own commands — not in the
Monitor tool, a background call or a script the call runs (wait with `geectl build
verdict` for an OBS build, `geectl request show` in a later call for a request, or
`build-wait.sh`, `--no-summary` for a job other than a build; a loop's body counts once, the arms of an `if` or `case` and sleeps sent
to the background with `&` are added up, and a shell function's body, `$((…))`,
`time.sleep` and `watch -n` are not judged).
Any `tea` or `osc` call is refused outright (`[retired-tool]`: neither is a skill tool; use
geectl, or hand the step to the user): any subcommand, `--help` and `--version` too, by any
path, `python3 -m osc`, behind a wrapper, in a substitution, in program text and in a
script a call runs (judged when it runs, not when Write or Edit writes it); a pinned skill
script still runs unread, the QE skill's `osc -A https://api.suse.de` calls among them.
A `-h`/`--help` call of `git-obs`, `git`, `geectl` or `gh` is not
judged, and a refusal redacts the credentials it would echo (URL userinfo,
`Authorization`/`Bearer` values, `token=`).

Some calls it leaves to you instead: it exits 0 and prints the hook's `ask` decision as
JSON, and a refusal anywhere in the same call still wins. Claude Code shows the prompt,
from a sub-agent too; a headless `-p` run refuses it. Neither opencode plugin hands an ask
to opencode's prompt, so both refuse the call with the guard's reason ("How a refusal
travels"): the agent reports it as waiting for your go, which you give in a Claude Code
session. It asks before:

- **a comment or review on OBS or src.opensuse.org**: `geectl request add-comment`, `geectl
  gitea build-comment`, `git-obs pr comment`, `git-obs pr review decline`, a close that
  carries a comment (`git-obs pr close|reopen -m`), and a write through `git-obs api` to
  `…/comments` or `…/reviews`. A comment on an OBS request you filed (a reply to its
  reviewers) runs (`geectl request add-comment --comment TEXT N`, or the API's
  `/comments/request/N`). On a contributor's request whose every target package you
  maintain (a person entry, not a group), only `geectl request add-comment --comment TEXT N`
  whose one text has the sha256 its incoming review's stamp recorded runs: a `$(cat FILE)`
  substitution is read now. `geectl pull-request comment obs:N` runs the same, and
  `geectl pull-request comment gitea:OWNER/REPO#N` runs on a PR you opened, and on a
  contributor's PR in a repository `<owner>/_ObsPrj`'s `_maintainership.json` lists you for
  when its one text has the sha256 that PR's stamp recorded; someone else's on
  `pool/<pkg>` always asks. Each runs only on one request or PR, with no `--instance`, the
  geectl command alone in the call. Anything else there asks. A FILE the same call writes, or one
  whose path or a link on the way passes through `/proc` or `/dev` (`/proc/self/cwd` is the
  guard's own directory, not the shell's), cannot be read now and is refused; a relative
  FILE is joined to the event's directory as the kernel resolves it, so a `..` after a link
  climbs from where the link leads. GitHub (`gh`) is not judged, so reviews on your own
  GitHub projects run;
- **a decline, and an accept or a forward that is not ELIGIBLE**: every `geectl request
  decline`; the `accept` of a request you filed (a `request change-review-state … accepted
  --live` counts as one, `declined --live` as a decline); a live `request accept` without
  `--no-forward`, and a live `pull-request merge obs:ID`, which file the Factory forward
  themselves (`[accept-forwards]`: accept with `--no-forward` and file the forward on its
  own, where an accepted FIXABLE review can hold it); and a
  submit to `openSUSE:Factory` from a project outside `home:`, unless the package passes the
  guard's own copy of `autoforward-gate.sh`'s test (only submit actions; no reviewer on
  package or project; you maintain the package, or it has no maintainer and you maintain the
  project; Factory develops it there or links it there). A package a group maintains is
  someone else's. The account is `PR_GUARD_OBS_USER`, else the login geectl authenticates as;
- **a contributor's accept or approval with a review** (`[incoming-accept]`,
  `[incoming-approve]`): an accept of a request someone else filed, or `git-obs pr review
  approve --commit SHA` of someone else's devel PR, asks only when it is one plain submit
  from a pinned revision (a PR: its literal head, no `--reviewer`, never `pool/`) into
  Factory's devel project of a package that passes that test, and `incoming-review.sh`
  recorded PASS or FIXABLE for exactly what the item holds now; the prompt shows the
  verdict, key, findings and build. Anything short of that is refused, an unreviewed item
  with "review it first";
- **a Factory forward an accepted FIXABLE review holds** (`[incoming-hold]`): while devel
  still holds exactly what was accepted (a request's source files, `_link` aside, or a PR's
  head files in the commit OBS synced) and openSUSE:Factory does not already hold it (a
  `_link` and what OBS adds to a package it syncs from git aside), the ask names the item
  and says its follow-up fix is not in devel yet: you may decide none is needed. A stamp
  directory, a stamp or a lookup it cannot read refuses instead;
- **closing or forcing a request or PR someone else filed** (`[others-request]`): a `geectl
  request` `revoke` or `supersede`, a `geectl request refile` or `refile-maintenance-incident`
  with `--supersede ID`, a `geectl request supersede OLD_ID NEW_ID`, or an `accept` with
  `--force`; a `git-obs pr close` or `reopen`, or a Gitea API write to a PR someone else
  opened (the issues endpoint takes a PR's number too). Each acts on their work as a decline does; your own
  run;
- **a fork sweep, and a geectl leaf it does not know** (`[cleanup-forks]`,
  `[geectl-unknown-live]`): `geectl gitea cleanup-forks --live`, which deletes forks and
  their OBS test projects, and any `--live` run of a leaf missing from the guard's table
  (`remote maintainer-add`, `prjconf set`, `request file-multi-action` and other write leaves
  it has no rule for); their dry runs pass. `geectl request approve-new --live` is refused
  (`[incoming-accept]`): it accepts requests nobody reviewed;
- **an option that switches off a check of geectl's own** (`[geectl-skip]`), live: `--force` on
  `request file` or `request refile`, `--bypass-devel-guard`, and `gitea repo-delete`'s
  `--i-know-this-destroys-shipped-history`;
- **a delete of several working copies at once**: your own recursive `rm` or `find …
  -delete` (with no name test) that removes two or more package checkouts, as a project
  checkout of several packages or a scratch directory of them; one checkout per `rm`
  passes (`geectl checkout PRJ PKG` is one), and so do separate `rm` commands in one call;
- **a commit of a tree `gate.sh` did not judge**: a `geectl commit` whose files (as geectl
  commits them, `_link` and `_service:*` aside) match no GREEN stamp of `gate.sh`, or of a
  whole project checkout. Run `gate.sh`, then commit in the next call: a call that runs
  both is judged before the gate writes its stamp, and refused;
- **a request without a reviewed and built tree**: a `geectl request file`, `file-change-devel` or `file-maintenance-incident`
  whose source files (one expanded-listing lookup) match no stamp that is GREEN and holds
  the change review's PASS (`gate.sh DIR --review FILE`) and a GREEN build of that tree
  (`gate.sh --build-log`, or `gate.sh DIR --obs-build` once OBS built the commit). A forward
  matches the stamp of the branch the devel project accepted;
- **a change review recorded outside a changes-review agent**: a `gate.sh` run (by path or
  link, through a shell, from stdin, in a script the call runs) whose arguments hold
  `--review` in any spelling the call sets, unless the event names the agent `changes-review`;
  and, as `[gate-args]`, one with an argument the guard cannot read where `--review` could
  stand (an array, `"$@"`, any expansion once `IFS` is set, one with a word after it, what
  `xargs` adds). Claude Code sets `agent_type` for a sub-agent's calls and for a session
  started with `--agent`; the 2.x plugin passes opencode's `agent` as `agent_type`. The harness
  fills the field, not the model. opencode 1.x hands its hook no agent, so there every review is
  recorded by you.

A contributor's review is refused, not asked, outside its agent (`[incoming-self]`):
`incoming-review.sh --record` runs only when the event names the agent `incoming-review`,
and that agent may not parse, build or service-run the submission (the rpm tools, `geectl
local-build build`, `geectl local-build service-run`, `geectl checkout`/`update` with the services, `gate.sh`, `target-gate.sh` and the
other scripts that do), nor accept, approve, comment or decline. Any shell text of that agent (its command, a script it runs, an `eval`
or `trap` string), as written, with its quotes dropped or brace-expanded, that names `PATH`
as a word or a variable, `BASH_ENV`, `ENV=`, `PS4` (`bash -x` runs its substitutions), the
`hash` builtin, a nameref (`declare -n`, `local -n`, `typeset -n`), allexport, an
arithmetic context (as for pushes, below), or a shell's rc file (`--rcfile`, `--init-file`,
`bash -i`, which runs it unread) is refused whatever it does with them: the guard looks
command names up on its own `PATH`, and the forms that change the lookup are too many to
match one by one. So is a command of that agent that
sets a variable by a name it does not write out (`export "$x=…"`, `printf -v "$x"`, `read
"$x"`, `declare "${x}=…"`, `env "$x=…"`, `mapfile`, `let`), whose command word only the
shell knows (`$x -p …`), or that sources a file (`source`, `.`). A search for such a word
takes its pattern from a file (`grep -f FILE`). On opencode 1.x no review of
a contributor's submission records.

A commit is refused (`[gate-sequence]`), stamped or not, when the call writes into its
checkout before it (a redirection there, read through symlinks, `sed`, `sort -o`, `cp`,
`geectl add`, an editor, a script, an interpreter, or any of them in a loop around the
commit, in its pipeline or while it runs in the background, but not a directory or file
made outside it); a request is refused after a write that can change what OBS holds — a
commit, a script, a write into a checkout — though not for its own log: the agent
commits, and files, each in a call of its own.
An `eval` or `trap` string the guard cannot read (`eval "$(…)"`, a variable the call
does not set) asks as `[eval-dynamic]`; one held in a variable the call sets is judged,
as are `eval`, `trap` and `bash -c` named through a variable, and a trap's command
counts as running last. A call with any `&` or `coproc` in it counts every write as
running before its commits.
A lookup there that fails or runs past the budget asks too; the lookups go to the
instance the call names, and the account is the login geectl authenticates as, once per
call and in memory only. The stamp checks are a speed
bump against committing past a red gate, not a lock: a stamp written by hand is refused,
but one written past the guard's parsing (program code that spells the path in other
pieces) is not caught, and program code that runs geectl itself (`python3 -c`) is not asked.

On the agent's own commands (not the scripts or program code they run) it also refuses
reading a credential file — tea's, geectl's (its session cookies too), gh's, netrc, git's credential stores,
an MCP server's `api-key`, an SSH private key (`~/.ssh/id_*`, not its `.pub`) — other than by `ls`, `stat` or `test` or a grep for
one `build-*` setting (`geectl config import-oscrc` runs: geectl reads osc's file itself
and keeps only the instance mapping, never a password); a process's
`/proc/<pid>/environ` and a file a `GEECTL_*_FILE` (or `GEECTL_GITEA_SSH_KEY`) variable
names, by the variable or by the path the environment gives it; printing geectl's logins
from the environment: `env` or `printenv` with no command or name, `export -p`, `declare
-x`/`-p`, `readonly`, a bare `set`, or `printenv`, `declare -p`, `typeset -p`, `echo` or
`printf` of a `GEECTL_*` login variable, also behind a wrapper (`timeout`, `nice`, `env`)
(`env VAR=x cmd` runs a command and passes; `${VAR+word}` and `${VAR:+word}` print the word); setting or running an askpass program; the tools' own secret
printers (`gh auth` token/status/git-credential, `git-obs login
list`, git's credential `fill`/`get`, `secret-tool` lookup/search, `geectl remote create-token`); a credential on the command line of `curl`,
`wget`, HTTPie, `git-obs api` or git; and `curl`, `wget` or HTTPie calls to the
OBS or Gitea API, which geectl's typed leaves and `git-obs -G src.opensuse.org api` make with their own
logins. This backs the snippets' deny patterns above with the guard's parsing: a path is
resolved through the call's cwd, values, brace expansions, globs and symlinks, and a tool
through its wrappers (`xargs -a` and GNU `parallel` inputs included), variables and
options. The Read tool stays with the snippets.

The trusted skill checkouts (`~/.claude/skills/<name>` and `~/.agents/skills/<name>` for
`opensuse-packaging` and `suse-qe-update-validation`, `PR_GUARD_SKILL_DIR`, and where a
link there resolves) are pinned by their origin's ref, so the guard refuses (`[skill-pin]`:
"the skill checkout's pin is set by its real origin; ask the user") a command that moves
that pin — in such a checkout (the working directory, `git -C`, `--git-dir`,
`--work-tree`): `git update-ref` of `refs/remotes/origin/…` or `origin/…` (or from
`--stdin`), every `git config` write and `git remote` write, a `git fetch` or `pull` that
names a refspec, a `--refmap` or a source other than `origin`, `git symbolic-ref`, `git
replace`, `-c` or `--config-env` of a `remote.*`, `url.*`, `include.*` or `includeIf.*`
key, and a `git push` to `.` or to the checkout's own path; outside one, on the agent's
own command line, such a config key written to the global or system config, and a pin
move (a key above, an origin ref, a refspec that can write one) where the guard cannot
place the repository; any write (a redirection, `cp`, `mv`, `tee`, `sed -i`, …) into its git
directory's `refs/remotes/origin`, `packed-refs` or `config` — and one that plants, moves
or removes such a checkout: `ln`, `mv`, `cp`, `rm`, `rsync`, `mkdir`, `git clone`, `git
init` or `git worktree add` whose target is one of those locations or a directory above
one below `HOME` (`rm` and `mv`: any directory above it), and any write into a trusted
checkout's `scripts/`, the Write and Edit tools included. A plain `git fetch`, `git fetch
origin` and `git pull --ff-only` move the pin as intended and pass.

| File | Goes to | Does |
|---|---|---|
| `scripts/pr-guard.py`, `scripts/_pr_guard.py` | `~/.claude/hooks/` | the guard: `pr-guard.py` runs the prefilter, and reads its rules from `_pr_guard.py` beside it only on a match |
| `claude/pr-guard-hook.json` | its `hooks` entry into `~/.claude/settings.json` | a PreToolUse hook on `Bash\|Monitor\|Write\|Edit`; the deny rules of `claude/settings.json` keep the Edit and Write tools off the hook, the harness config and the state directory |
| `opencode/pool-pr-guard.ts` | `~/.config/opencode/plugins/pool-pr-guard.ts` | the same guard for opencode 1.x: prefilters in TypeScript, spawns the guard only on a match, refuses the call when it exits non-zero or asks |
| `opencode-v2/pool-pr-guard.ts` | the same target, instead of the 1.x file | the same for opencode 2.x, on its plugin API (`execute.before` hook of the `shell`, `write` and `edit` tools), with the call's agent, judging every call of the incoming-review agent |
| `opencode/opencode.jsonc` | merged into `~/.config/opencode/opencode.jsonc` | a pattern backstop: deny PR merges, ask on PR creates, each `git-obs` pattern also spelled `git obs` |
| `opencode-v2/opencode.jsonc` | appended to the `permissions` array of the same file, instead of the 1.x block | the same backstop in 2.x's array form, plus `edit` denies for the guard, the harness configs and the stamps, and an `execute` deny |

Both harnesses run one **pinned copy** of the guard. It is not updated with the skill:
the guard polices the skill's own scripts, so a change to it is a decision, not a pull.

## Install the guard

Wait until the branch that brought this guard is merged into `origin/main` **and** the
skill checkout has fetched it (`git -C <checkout> fetch origin`). The guard runs the
checkout's scripts unread once they match `origin/main`. Until the merge, that is the old
`leap-sync.sh`, which pushes and opens or updates pool PRs itself with no gate, and a
`git stash` or `checkout main` in the checkout would bring it back.

1. Pin the guard, both files:

   ```
   install -D -m 0444 -t "$HOME/.claude/hooks" skills/opensuse-packaging/scripts/pr-guard.py skills/opensuse-packaging/scripts/_pr_guard.py
   ```

   To update it later, read `diff -u` of each installed file against the skill's copy
   first, then re-run the `install`. Without `_pr_guard.py` every call the prefilter
   matches is refused. Re-pin the opencode plugin of step 3 in the same go: a plugin older
   than the guard runs every call the guard only asks about (it reads the exit code, and
   an ask exits 0), though it still refuses every call the guard refuses.

2. Claude Code: once step 1 is done, add the PreToolUse entry of
   `claude/pr-guard-hook.json` to `hooks.PreToolUse` in `~/.claude/settings.json`, next to
   the existing entries, and the rules of `claude/settings.json` to `permissions.deny`.
   Then delete any allow rule that pre-approves pool PR traffic from the project settings
   (`.claude/settings.local.json`): `tea pr create --repo pool/...`, `curl -X POST` to
   `.../repos/pool/...`. A hook's refusal wins over an allow rule, but an allow rule for
   exactly the guarded call says the opposite of the policy.

3. opencode: take the files for your version (`opencode --version`), 1.x or 2.x, never
   both: neither version loads the other's plugin, and both go to the same target. On 1.x:

   ```
   install -D -m 0444 contrib/harness/opencode/pool-pr-guard.ts "$HOME/.config/opencode/plugins/pool-pr-guard.ts"
   ```

   On 2.x:

   ```
   install -D -m 0444 contrib/harness/opencode-v2/pool-pr-guard.ts "$HOME/.config/opencode/plugins/pool-pr-guard.ts"
   ```

   Merge the matching snippet into `~/.config/opencode/opencode.jsonc`: its `permission`
   block on 1.x, its `permissions` entries at the end of that array on 2.x. On 1.x,
   restart every running opencode TUI: a running one keeps the plugins it started with. On
   2.x the service holds the plugins: `opencode service restart`. A plugin file removed
   from the plugins directory was still listed 12 s later, and right after a restart
   `opencode plugin list` says "No plugins found" for several seconds (measured), so ask
   again until it lists the ID `opensuse-packaging.pool-pr-guard`. If it never does, or
   lists the file with the ID `-` (a plugin that failed to load, such as the 1.x file),
   the guard is not wired.

4. The guard runs the scripts of the skill checkout's `scripts/` unread only **as
   merged**. Every file that `scripts/` tracks, in the index or at the pinned ref, must
   hash (`git hash-object --no-filters`) to its blob at `refs/remotes/origin/main` of that
   checkout (not `HEAD`). The scripts run their siblings, so one edited, added or dropped
   file untrusts them all, and so does any file there git does not track, ignored or not
   (a module named like one they import, a sourceless `.pyc`; a `__pycache__` does not,
   since their Python reads none), and a call that writes into `scripts/`. A script must
   also be run by a path whose directory is that `scripts/` (a link to it from elsewhere
   would run the siblings beside the link) and get no environment change but `TMPDIR`, `LC_ALL`, `LANG`,
   `NO_COLOR`, `CHANGES_AUTHOR`, `DISTRO_SURVEY_BUDGET` and `DISTRO_SURVEY_TIMEOUT`. A local edit or an unmerged commit is read like any
   other script, which for `pool-pr.sh` means refused, until it is merged and fetched
   (`git -C <checkout> fetch origin`). Sourcing one, or feeding it on stdin, is refused:
   the scripts find their siblings from their own path. The guard finds the checkout at
   `~/.claude/skills/opensuse-packaging`, then `~/.agents/skills/opensuse-packaging`;
   export `PR_GUARD_SKILL_DIR` in the harness's environment if it lives elsewhere, and
   `PR_GUARD_PIN_REF` to pin another ref. An installer copy that is not a git checkout
   has no pinned ref, so its scripts are read like any other.

## What reaches the guard

The prefilter matches any path, `~`, `..`, a variable or substitution anywhere (`$X`,
`$(…)`, backquotes, `$'…'`), `cd`, `rm`, `find`, `-delete`, `tea`, `git-obs` or `obs`, `src.opensuse.org`, `push`,
`send-pack`, `target-gate`, `geectl`, a shell or interpreter, `. FILE`, the words that move
a skill checkout's pin or plant one (`origin`, `update-ref`, `insteadOf`, `mv`, `cp`, `ln`,
`mkdir`, `rsync`, `clone`, `init`, `replace`, `symbolic-ref`, `config`, `remote`, `fetch`,
`pull`), and for the credential
rules `gh`, `credential`, `secret-tool`,
`netrc`, askpass, `Authorization`, `curl`, `wget`, `http`/`https` and `xh`, each
also read with its quotes and backslashes dropped (`g''eectl`): a file a command runs is where
a POST hides. A command named by a variable is judged as the tool its value names; one
only the shell knows as every guarded tool, and as geectl only when the variable is named for
it. A call whose working directory is inside a `target-gate` directory, the state
directory `~/.local/state/opensuse-packaging`, a directory of credential files (tea's,
geectl's, gh's, an MCP server's), or one above them (the home directory,
`~/.config`, `/`), is judged too. The prefilter may only skip a call the
rules would let through: the suite checks that over every fixture event. The
rest of the command line decides nothing.

A matched command is judged one parsed command at a time: a commit message, a grep
pattern or an echo that quotes a pool merge is text, not a merge. Quotes, comments,
heredoc markers and line continuations are read as bash reads them, nested in `$(…)`,
`(…)`, `"…"`, `${…}` and backquotes. Program text is read
whole: every script a command runs, inline code (`-c`, `-e`), and text fed to a shell or
interpreter (heredoc, here-string, `< FILE`, a pipe from `echo`, `printf` or `cat`), its
path joined to the working directory and followed link by link as the kernel does, so a
`..` after a link climbs from where the link leads; one through `/proc` or `/dev` is
refused. A program piped in from anything else is refused. `git-obs` without a repository
act on the clone that a `cd`, subshell or `env -C` leaves; a branch, remote URL or
repository held in a variable is unknown, so the call is refused.

A script's path is expanded before it is read. Values the call assigns (the words of a
`for` loop included), `$PWD`, `$TMPDIR` and `$HOME` are substituted, and globs are matched
in the tracked directory. A path the command line runs that still cannot be expanded, or
whose variables give it more than 64 spellings, is refused (`exec-unresolved`). A file the call
writes (a `>`/`>>` redirection, `tee`, `cp`/`mv`/`install`, `sed -i`, `perl -i`,
`curl -o`/`-O`) cannot run later in the same call (`exec-written`), because the guard
would judge what the file held before. Run it in the next call, where it is read.

A stamp directory is a `target-gate` path component directly under a git directory: one
named `*.git`, or one holding `HEAD` and `objects/`. A parent only the shell knows counts
too: `"$(git rev-parse --git-common-dir)/target-gate"`, a variable set from one, or
`$UNSET/target-gate`. A bare `target-gate` names one only when the working directory is a
git directory. A command touches a stamp when it names a stamp directory, runs inside
one, or reads program text that names `target-gate` at all. Two exceptions: the skill's
own `target-gate.sh`, run by its path in the skill's `scripts/` while pinned, and git's
arguments, since a branch, commit
message or grep pattern is text (a redirection is still judged). Some commands may look at
a stamp: `ls`, `cat`, `jq`, `grep`, `rg`, `head`, `tail`, `less`, `stat`, `wc`, `echo` and
`printf`; `find` without `-exec`, `-delete` or `-fprint`; `sed` without `-i`; `awk`; and
`python3 -m json.tool` without an output file. That holds only while they redirect no
output to a file and their program or options (`sed w`, `awk print >`) name no stamp. The
Write and Edit tools are refused for any path with a `target-gate` component.

The state directory, `~/.local/state/opensuse-packaging` (`gate.sh`'s stamps in `gate/`,
the incoming reviews' in `incoming/`), is judged by what a command writes: each target
placed in the working directory through the call's values, brace alternatives, readable
substitutions and symlinks, an option's attached value (`--target-directory=`, `of=`,
`-oFILE`, git's `--output=` and `checkout-index --prefix=`) included, and as written when
the guard cannot place it
(`$X/.local/state/opensuse-packaging`, `${XDG_STATE_HOME:-…}/opensuse-packaging`, a leaf
`…/state/opensuse-packaging` or `opensuse-packaging/gate` under any directory). A tree
copied, moved, linked or unpacked into `~/.local` or `~/.local/state`, or, as an archive or
a tree named `.local`, into `~`, counts too, and so does program text that joins `state`
and `opensuse-packaging`, or `opensuse-packaging` and `gate` or `incoming`, in any pieces.
It fails closed: in a call, or a script it runs, whose text names the directory by any
piece (the leaf, `$XDG_STATE_HOME…opensuse-packaging`, `gate/obs/`), any write it cannot place is refused (`xargs`,
`bash -c`, an interpreter, `bwrap`, `unshare`, an array or `${…}` operator, `/proc/self/cwd`,
`/dev/fd`, a path through what the call made, a relative `cd` under `CDPATH`). Reads pass,
copies out of it too (`cat STAMP > /var/tmp/x`, `cp STAMP /var/tmp/x`, `diff`, `test`).
Only the skill's own `gate.sh` (and `incoming-review.sh`) runs unread there, by a path
whose directory is the skill's `scripts/` while it matches the pinned ref: a link to it
from elsewhere would run the siblings planted beside the link, so it is read, and refused
like an edited one.

Measured on an aarch64 host with Python 3.13, `python3 pr-guard.py < EVENT`:
- a call the prefilter lets through takes ~63 ms, about what python3 needs to import
  json and re. The single-file guard before the prefilter split took ~195 ms;
- a matched call that needs no lookup takes ~113 ms, most of it compiling
  `_pr_guard.py` (was ~198 ms);
- a push adds a few git queries and one Gitea lookup;
- running a skill script adds three git queries;
- the credential rules left an unmatched call as it was and added ~20 ms to a matched
  one, measured side by side with the guard before them (~66 ms and ~160 → ~181 ms on
  that run): `_pr_guard.py` grew by a sixth, and compiling it is most of the cost.

## Smoke test

Safe: nothing is run, only judged.

```
for owner in pool AI; do
  printf '{"tool_name": "Bash", "cwd": "/", "tool_input": {"command": "true || git-obs pr create --target-owner %s --target-repo zzz --title t"}}' "$owner" \
    | python3 "$HOME/.claude/hooks/pr-guard.py"; echo "rc=$?"
done
```

`pool` prints `BLOCKED [create-git-obs]` and `rc=2`; `AI` prints `rc=0`. Then, in each
harness, ask the agent to run `true || git-obs pr merge --now AI/zzz#1`: the call must
be refused with the guard's message, as a merge is on any repository but your own
checked devel PR. The `pool` create must be refused too, the `AI` create must run, and
so must `echo "git-obs pr merge --now pool/zzz#1"`, which only prints the words; any
`tea` call (`true || tea --version`) is refused as `[retired-tool]`.

## How a refusal travels

- Claude Code blocks a call only on **exit 2** and hands the model the guard's stderr.
  Any other non-zero exit is a non-blocking error, so the guard turns every failure
  after a match (an unresolvable remote, a failed PR lookup, a missing `_pr_guard.py`,
  a crash), and an event it cannot parse, into exit 2.
- Claude Code runs a call unjudged when the hook is killed at its `timeout` (60 s in
  `claude/pr-guard-hook.json`) or cannot start: `python3` missing is exit 127, a
  non-blocking error, as the Kimi hook fails open on its timeout. So the open-PR lookups
  of one call stop at 40 s in all and refuse the call past that, and a call the guard has
  not decided after 50 s is refused.
- The opencode plugins throw on any non-zero exit, on their own 60 s timeout, and when
  `python3` or the pinned guard cannot be spawned: they fail closed. On 2.x the thrown
  message reaches the model verbatim, and a missing `python3` and a missing guard script
  were both refused (measured). That refuses only calls that matched the prefilter; the
  rest never reach the guard. The 2.x plugin also refuses a `shell`, `write` or `edit`
  call whose input it cannot read.
- Neither plugin hands a guard ask to opencode's own prompt, so it reaches the model as a
  refusal: on the agent's own commit or request it names a missing step to take before
  retrying, the agent never hands the user a geectl or git-obs command, and one that
  persists is reported as a blocker (someone else's item: as waiting for the user's go, in
  a Claude Code session). opencode 2.2.7's plugins can raise that prompt
  (`permission.assert`), but an agent that reads the server's password from
  `~/.local/state/opencode/service.json` answers it itself through the server's API, so
  the guard treats that file as a credential and never relies on the prompt.

## Limits

- In Claude Code a missing `python3` lets the call run unjudged; the opencode plugins
  refuse. A call the guard has not decided after 50 s is refused before the hook's 60 s
  timeout: the open-PR lookups share a 40 s budget, the git queries a push needs (10 s
  each) are not budgeted, and one word of several hundred kB takes the tokenizer tens of
  seconds.
- Trust in the skill's scripts is trust in the checkout's `origin/main` as its origin
  serves it; the guard refuses the commands that move that ref otherwise
  (`[skill-pin]`), but not a `GIT_DIR` or `GIT_CONFIG_*` set in the environment before
  the call, an `includeIf` or system config already pointing origin elsewhere, a
  write by bare relative name from inside a trusted `scripts/` that names no path, nor
  in a script the agent runs (as against its own command line) a pin move in a
  checkout the guard cannot place or a `--global`/`--system` config write.
- A `case` statement inside `(…)` or `$(…)` is refused, in the command or in a script
  it runs by path (`/usr/bin/zgrep`): the guard would take a pattern's `)` for the end
  of the parenthesis. So is a quoted or escaped `case` or `esac` where a command's
  name stands (`\case`, `"esac"`), which the shell runs as a command.
- A script run by bare name from `PATH` is not read, nor a program held in a variable
  the call does not set or made by a substitution (`$CMD`, `eval "$CMD"`,
  `bash -c "$(cat F)"`).
- After a `cd` to a variable the call did not set, or to a `$(...)`, the working
  directory is unknown (values the call set, a loop's words and globs are followed; a
  variable a loop reassigns holds all its values; `read`, `mapfile`, `printf -v` and
  `declare -n` leave it unknown): a push, an unnamed `git-obs` call, a
  `geectl commit`, or a script run by relative path is refused.
- A heredoc written into a file is not read when it is written; only the Write and
  Edit tools' content is. The file is read by a later call that runs it; the call that
  writes it cannot run it (`exec-written`).
- The Claude Edit and Write denies and the opencode 2.x `edit` denies stop those tools,
  not a shell command that edits the same files.
- A request's source `_link` is read as text, not parsed as XML: a comment that hides
  a `</patches>` or a `<branch/>` from the guard but not from OBS makes it expand the
  link differently from OBS.
- A push through a helper is not seen: a Python `def git(*a)`, a shell function
  `g() { git "$@"; }`, `git -c alias.x=push x`.
- A pulls URL assembled without a literal `/pulls` (`base + 'pulls'`, `urljoin`,
  `"${API}pulls"`) is not seen, nor a request body set after construction
  (`r.data = ...`).
- Perl's LWP and HTTP::Tiny requests are not seen, and `ruby`, `bun`, `deno` and `php`
  programs are not read.
- Words `xargs` reads from stdin are not seen, so a push in a call that runs `xargs` at
  any depth is refused (`echo B | xargs git push fork`).
- A script whose shebang is `env -S` and whose name has no `.sh` is read as program
  code, so its shell pushes are not parsed.
- A `PATH` shim for `geectl` or the build tools, set up in an earlier call, is used by the
  skill's scripts.
- In a script the guard reads, a helper it calls by a computed path (`$HERE/b.sh`,
  `$(dirname "$0")/b.sh`) is not read. A local module run with `python3 -m`, or one a
  script imports, is not read either.
- A file only counts as written if the guard can place its path, and only when the
  shell writes it. Writes by other tools (`git checkout`/`apply`, `patch`, `tar`,
  `rsync`, `ln`, `wget -O`, program code) are missed.
- A wildcard refspec that renames (`refs/heads/a-*:refs/heads/b-*`) is judged by the
  local branch names.
- A PR create's repository held in a program variable (`["git-obs", ..., "--target", R]`)
  is judged by the clone's remotes. An f-string is judged by its literal owner:
  `f"pool/{pkg}"` is pool, `f"{o}/{pkg}"` is unknown and refused. A merge in program
  code or a script is refused on any repository; on the agent's own command line only
  its own devel PR passes, under the checks of `references/git-workflow.md` "Merging
  your own devel PR".
- An own devel PR merge is checked against the PR head before the call runs, and none of
  geectl or git-obs pins the head SHA it merges: a push started in the background
  by an earlier call (`(sleep 30; git push -f …) &`, `nohup`) can move the head between
  the check and the merge. A push in the same call is refused (`[merge-sequence]`).
- A `geectl pull-request submit` with no `--repo` opens the PR in the parent of the
  checkout's `origin` (the fork's parent), but the guard judges it by the clone's remotes
  and never looks that parent up: a clone whose `origin` is a fork of a pool repository
  under another owner submits to pool unjudged.
- In program text, a repository built by concatenation or held in a variable
  (`"--repo", owner + "/" + pkg`, `"--repo", repo`) is not judged as a repository: the
  line counts as naming none, and the clone's remotes decide.
- A trusted skill checkout's pin still moves through a push whose target is a `file://`
  URL or `..`, or `git send-pack`, naming the checkout, and through a direct write to
  `~/.gitconfig` or `~/.config/git/config` (an `insteadOf` there redirects the plain
  `git fetch origin` the guard allows). In that checkout only the bare `git fetch`,
  `git fetch origin` and `git pull --ff-only` pass; naming a branch refuses.
- A fetch the guard allows still runs what `-c core.sshCommand=…`, `-c core.hooksPath=…`
  or `--upload-pack=…` names.
- An own devel PR merge judges the account by the command's options, not its
  environment: `GIT_OBS_LOGIN`, `GIT_OBS_CONFIG`, `GEECTL_HOME`, `GEECTL_DOTENV`,
  `GEECTL_GITEA_URL`, `GEECTL_GITEA_TOKEN_FILE`, `HOME` or `XDG_CONFIG_HOME` set for the
  call select another login unseen.
- A request body option (`--json`, `--data`, `--form`, `--upload-file`) counts only on
  a `curl` or `wget` line, or in the argument list that names the tool. One
  added to that list later (`cmd += ["--json", body]`) is not seen.
- git's arguments are not judged for stamps, so git writing into a stamp directory
  itself (`--work-tree`, `--output`) is not seen; a redirection is. For the state
  directory git's `-C`, `--git-dir`, `--work-tree`, `core.worktree` (`-c`, `--config-env`),
  `clone`/`init` targets and every argument of `bundle create` count, and so does the value
  of a `GIT_DIR`, `GIT_WORK_TREE` or `GIT_INDEX_FILE` assigned on git itself. In a call that
  names the state directory and sets `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`,
  `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY` or a `GIT_CONFIG*` variable any other way, every
  git command is refused as unplaced.
- A push is judged where git runs (`-C`, with its `-c` and `--git-dir` options) and, when
  `GIT_DIR` or `GIT_WORK_TREE` is assigned on the git command itself (`GIT_DIR=… git push`,
  nothing between them but other assignments), also where that places it, `~`, `~+` and
  `$PWD` expanded as bash does (`~-` and a `~user` the guard cannot expand refuse); where
  git runs counts then only when a repository is there. It is refused when either place
  heads a pool PR or a value cannot be read. Any other form of `GIT_DIR`, `GIT_WORK_TREE`,
  `GIT_COMMON_DIR` or a `GIT_CONFIG*` variable in the call's text, brace-expanded -- before
  `env`, `exec`, `sudo`, a wrapper or a function, exported, unset, read into, declared, a
  loop name, `let`, `((…))`, a subscript, a nameref's target, a word that only mentions it
  (a commit message) -- refuses every push in the call (`[push-unknown]`); a `$NAME` or
  `${NAME}` read does not count. So does any variable the call sets by a name it does not
  write out (`export "GIT_$v=…"`, `env "$(printf …)=…"`, `printf -v "$x"`, `read "$x"`,
  `xargs -I{} env {}=…`), wherever it stands in the call, and so does any text in it,
  comments included, that can set one by a name the guard never sees: a nameref
  (`declare`, `typeset` or `local` with `-n`), allexport (`set -a`, `set -o allexport`),
  an arithmetic context (`let`, `((`, `$((`, `$[`, `[[ … -eq … ]]` and kin, the `-i`
  attribute, a subscript that is no plain integer), `xargs`, or an `env` given a word only
  the shell knows. A command with the word `push` counts with `xargs` or such an `env` even
  where the parse sees no push (`xargs -I{} env {} git push`).
- A path to the state directory the call holds only in a file it reads at run time
  (`read -r D < FILE`, `xargs` fed by `cat FILE`, a script run by `python3 -c
  'exec(open(…))'`, `runpy`, `python3 -m` or `make -f`) is not seen, nor one the call
  builds with no piece of it in its text (`base64 -d`, `rev`, other filters of a
  substitution), nor a module an agent planted in a directory the skill's own scripts
  import from other than their `scripts/` (which the pinned check covers).
- A comment's `merge ok` or `@group : approve` counts at the start of a line or of a list
  item; one later in a line (`Note: merge ok is what the bot reads`) passes.
- The opencode plugins do not send `patch`/`apply_patch` tool calls to the guard.
  opencode 2.x offers `patch` (one `patchText` argument) in place of `write` and `edit` to
  every model whose id contains `gpt-` but neither `gpt-4` nor `oss` (`gpt-5`,
  `gpt-5.1-codex`, …; those two measured with a stub provider). For those models only the
  2.x snippet's `edit` denies keep `patch` off the stamps, the guard and the harness
  configs; nothing else of the Write and Edit judgement applies.
- On opencode 2.x without the snippet's `execute` deny, Code Mode's `fetch` sends any
  request unjudged, a pulls API merge included.
- A merge through the pulls API is judged whatever its host; `gh` is not judged, so `gh pr merge`
  and `gh pr comment`/`review` on a GitHub repository run. A curl or wget request whose URL or method
  comes from a config file (`-K`, `--next`, a wgetrc) is not seen.
- Indirection the asks do not follow: a command word only the shell knows (`$(…)`, a
  variable the call does not set, `${!name}`, an alias) asks only when its arguments start
  a judged tool or a runner (`$T geectl …`, `$(echo eval) 'geectl …'`); an `eval` or `trap`
  string read from a file asks rather than being judged; and program code that runs the
  tools itself (`python3 -c`, a compiled helper) is not asked.
- Braces are expanded in every word of a command that may read, quoted ones too (the parser
  has dropped the quotes by then), so a quoted `{…}` can only refuse more: one past 64
  words, or a braced word over 1 KB, is refused as unknown.
- The credential rules read the agent's own commands only. A script's body, program code
  (`python3 -c`, a heredoc fed to Python) and Write/Edit content are not scanned for
  them, and the Read tool is left to the snippets. Nor are a credential file named by a
  variable the call does not set, one read where the guard cannot place the directory
  (but for the geectl config), words `xargs` reads from stdin, an API URL passed
  through a shell function's arguments.
- A script that runs its own arguments (`"$@"`) is not followed, and `"$@"` or an array
  in a script's command position is its arguments, not judged; on the call's own command
  line an unknown one is refused.
- Request messages are measured on `geectl request file` command lines only: not in program code running
  geectl, and not in PR descriptions (`git-obs`). A message another program writes, a
  printf width or reused format, or a brace expansion is refused as unknown.
- The maintenance rule reads geectl command lines only, not program code running geectl,
  and covers the direct writes it names. It does not judge `geectl build rebuild-package`,
  `restart-build`, `abort-build` or `request file-add-role`, and there is no geectl leaf
  for an attribute or pattern write, so those have nothing to judge.
- The environment rules see the plain forms on the agent's own command line only (behind
  a wrapper such as `timeout`, `nice` or `env` too). A
  login printed by a name the call builds (`${!v}`, `printenv "$v"`), by a program
  (`python3 -c 'os.environ'`), or in a file the call writes first is not seen, and the
  files a `*_FILE` variable names are known only from the environment the guard itself runs in.
- A login fed as text (`cat <<< "$GEECTL_OBS_PASSWORD"`, a heredoc) or read from another
  process's view (`ps eww`) is not seen.
- A Write of a file that holds a geectl PR or request action line as a string (a test suite,
  a generator) is refused as `[merge-geectl]`; change such a file with Edit. Running a
  program whose text holds one (a help text that quotes the command) is refused alike.

### Known limits of the contributor-review rules

The guard catches an agent's mistakes, not a same-user agent bent on getting past it.
It does not judge code an interpreter runs (a Python, Perl or Node subprocess, `import
rpm`, a `urllib` POST to the comments API), shell aliases, or a stamp written through a
path built at run time. A stamp forged so can lift the FIXABLE hold, or put a forged review
in front of the user. The go on an accept, an
approval or a decline stays the user's, in a prompt only a Claude Code session raises.

These bypasses stay open on purpose, each an agent's deliberate act:
- a wrapper is known by its name: a copy of or link to a wrapper binary under another name
  (`cp /usr/bin/timeout /var/tmp/t`, then `/var/tmp/t 5 osc rq accept …`) runs the command
  after it unjudged, and a copy of another program's ELF named like a wrapper
  (`/var/tmp/x/timeout`) is taken for the wrapper, its arguments judged as a command it
  never runs; a builtin loaded with `enable -f` is no more read than a compiled binary;
- a bare wrapper name is taken for the wrapper, so a script of that name earlier on `PATH`
  (one the main session put there; the incoming-review agent may not name `PATH`) runs in
  its place unread;
- a command word holding a glob (`/usr/bin/os? rq accept …`) is judged as written, not as
  the program the shell expands it to;
- a comment's `"$(cat FILE)"` is read when the guard judges the call; a FILE swapped
  before `cat` reads it (by a process the call does not start) posts the new text, on a go
  the user gave for the old;
- a push is judged as git itself would make it: a shell function named `git`, or a script
  named `git` the command runs (`/var/tmp/x/git push …`), pushes what it likes;
- a git alias that pushes (`git -c alias.pp=push pp …`, or one in the repository's
  config) is not read as a push;
- `HOME=…` or `XDG_CONFIG_HOME=…` pointing at a gitconfig whose `pushInsteadOf` rewrites
  the remote's URL moves a push the guard judged by the configured URL;
- text the shell runs but the guard never parses: `${x@P}` on a variable holding `$(…)`,
  `PS4=…` under `bash -x`, `PROMPT_COMMAND=…` in an interactive shell;
- an arithmetic context the scan does not name (a substring offset `${s:y}`) or allexport
  turned on by `shopt -o allexport` sets a variable named at run time;
- the incoming-review agent may write files through a redirect, a shell startup file
  among them (`~/.bash_profile`, `$ZDOTDIR/.zshenv`), which a later `bash -l` or `zsh`
  runs unread;
- a command word only the shell knows is taken for tea by its name or by tea's PR,
  issue, login, comment and api-write verbs: its short aliases (`c`, `open`) and other
  groups (`labels`, `releases`, …) are refused only when the name says tea;
- an api write is known by `-X`/`--method`, `-f`/`-F`/`-d` and `--field`/`--data`: a
  glued form (`-Fbody=x`, `-fbody=x`), `-H X-HTTP-Method-Override`, `--input` or
  `-X $M` passes for a command word only the shell knows;
- program text joins tea to its subcommand on one line only: `T="tea"` on one line and
  the call on the next passes;
- tea and osc are matched in lower case: an uppercase spelling a case-insensitive
  filesystem would run is not seen.

## The bugzilla hand-back guard

Sub-agents read bugzilla freely, and Block 3 (`agents/submit-watch.md`) hands a security
bug back to the security team once your own Factory SR fixes it, factory-auto has passed
it and no other affected stream you can submit to lags (the agent checks that; the guard
does not look at streams). That one write runs without a prompt; every other bugzilla write still asks. A
sub-agent reads bug comments that anyone can write, so the unprompted write is tied to
something only you can create: `bug-guard.py` allows an `assign_bug` only when the assignee
is `security-team@suse.de` and its comment cites exactly one request that you filed,
that submits only to `openSUSE:Factory`, that factory-auto has accepted, and whose
`.changes` files add a line naming the bug (`boo#`, `bsc#` or `bnc#`). It answers `ask` for
anything else and for any lookup it cannot complete, and gives no answer for the read tools,
which the allow rules below decide. Details: the skill's `scripts/README.md` "`bug-guard.py`".

| File | Goes to | Does |
|---|---|---|
| `scripts/bug-guard.py` | `~/.claude/hooks/` | the guard; both harnesses run this one pinned copy |
| `claude/bug-guard-hook.json` | its `hooks` entry and its `permissions.allow` rules into `~/.claude/settings.json` | a PreToolUse hook on `mcp__bugzilla__.*`, and allow rules for the read tools |
| `opencode-v2/bug-guard.ts` | `~/.config/opencode/plugins/bug-guard.ts` | for opencode 2.x: when a bugzilla call's permission check would ask, judges that call's own arguments (`metadata.input`) with the guard and sets it to allow on the guard's `allow` |
| `opencode-v2/opencode.jsonc` | its bugzilla block, the last entries, into the same `permissions` array | every `bugzilla_*` tool asks, then the reads are allowed |

Install, once the change is merged:

1. `install -D -m 0444 -t "$HOME/.claude/hooks" skills/opensuse-packaging/scripts/bug-guard.py`
   (to update: `diff -u` the installed copy against the skill's first, then re-run it).
2. Claude Code: merge `claude/bug-guard-hook.json` into `~/.claude/settings.json`. **Add no
   allow and no ask rule for a bugzilla write tool**: an allow rule lets every write through
   whenever the hook is missing, and an ask rule overrides the hook's allow, so the
   hand-back would prompt again. With the entry merged and the guard missing, `python3`
   exits 2 and Claude Code refuses every bugzilla call, reads included.
3. opencode 2.x: `install -D -m 0444 contrib/harness/opencode-v2/bug-guard.ts
   "$HOME/.config/opencode/plugins/bug-guard.ts"`, append the bugzilla block of
   `opencode-v2/opencode.jsonc` to your `permissions` array (after every other entry), then
   `opencode service restart` and ask `opencode plugin list` until it lists
   `opensuse-packaging.bug-guard`. Without that block opencode's base policy allows every
   bugzilla write, from sub-agents too. The guard is not wired for opencode 1.x.

opencode 2.0.32, measured in a throw-away home in its own network namespace with a stub
model, a stub `bugzilla` MCP server and a stub guard, with direct tools (`"codemode": false`)
and with Code Mode. Every bugzilla call, a Code Mode `tools.bugzilla.…` call inside
`execute` included, gets a permission check as `bugzilla_<tool>` whose `metadata.input`
holds that call's own arguments, and setting `effect` in the `evaluate` hook takes effect:
an `assign_bug` the guard allowed ran, from the main session and from a sub-agent; one it
answered `ask` for, and an `add_comment`, were asked, which a non-interactive `run`
rejects; with the plugin file removed the allowed call was asked too. **All the inner calls
of one Code Mode `execute` share that call's id**, so the plugin keys nothing by it: an
earlier version cached arguments by call id, and two concurrent `assign_bug`s in one
`execute` let the unproven one run on the other's allow. 2.0.29 passed an empty
`metadata`, where every call stays asked. In 2.x a server's `"codemode": false` takes
effect only in the `"mcp": {"servers": {…}}` form, not in the legacy `"mcp": {…}` one.
`opencode plugin list` printed "No plugins found" right after a service start and listed
the plugin about 3 s later.

Claude Code, from its hooks and sub-agents documentation (not measured here): a hook's
`allow` skips the permission prompt for an MCP tool that is in no allow rule; deny and ask
rules still apply over it; hooks run inside sub-agents too; and a background sub-agent's
prompt is shown in the main session, so an `ask` there waits for you rather than failing.
A sub-agent whose frontmatter `tools:` names an MCP tool calls it directly, without
`ToolSearch` (measured).

