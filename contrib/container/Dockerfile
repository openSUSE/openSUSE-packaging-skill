#!UseOBSRepositories
#!BuildTag: opensuse-packaging-agent:latest

# skill.tar holds this repository under skill/.
FROM opensuse/tumbleweed:latest AS src
ADD skill.tar /src/

# geectl is not shipped on OBS, and an OBS build has no network: the release
# tarballs come with the build context (on OBS, download_url services of the
# package), and the one for this arch is checked against the SHA-256 pinned
# here, not against a sums file from the same release; no toolchain in the
# image. An unknown arch, a missing tarball or a mismatch stops the build. A
# version bump changes all three ARGs and the two tarballs together.
FROM opensuse/tumbleweed:latest AS geectl
# 0.4.0 to 0.4.3 cannot file a package with URL sources without podman (geckonia/geectl#1327)
ARG GEECTL_VERSION=0.4.7
ARG GEECTL_SHA256_X86_64=31a32514dd7f03ce9a26733449a0937a3db745b5e0375015a3d40081b1827471
ARG GEECTL_SHA256_AARCH64=734b13ba1e127b7396bd1d5f0e54db7836dcf7853f240ac0bf1914f13559d7fd
RUN zypper -n in --no-recommends tar gzip \
    && zypper clean -a
# A glob: a build for one arch needs only that arch's tarball.
COPY geectl-*-unknown-linux-gnu.tar.gz /tmp/geectl/
RUN set -eu; \
    case "$(uname -m)" in \
      x86_64) sum=$GEECTL_SHA256_X86_64 ;; \
      aarch64) sum=$GEECTL_SHA256_AARCH64 ;; \
      *) echo "unsupported arch $(uname -m)" >&2; exit 1 ;; \
    esac; \
    asset=geectl-$GEECTL_VERSION-$(uname -m)-unknown-linux-gnu.tar.gz; \
    cd /tmp/geectl; \
    [ -f "$asset" ] || { echo "no $asset in the build context" >&2; exit 1; }; \
    echo "$sum  $asset" | sha256sum -c -; \
    tar -xzf "$asset" -C /usr/local/bin geectl; \
    rm -rf /tmp/geectl

# freshcrab, for the heartbeat check's report-only feed: as geectl above.
FROM opensuse/tumbleweed:latest AS freshcrab
ARG FRESHCRAB_VERSION=0.1.3
ARG FRESHCRAB_SHA256_X86_64=c3b3464dbe11659babde8f460473b6cc3060499a68f0bc182f60ec5064ae5f12
ARG FRESHCRAB_SHA256_AARCH64=1cba732e1266088a4379cf08c8201d075f73c80334d94b11b4ca6247f1a63ce7
RUN zypper -n in --no-recommends tar gzip \
    && zypper clean -a
COPY freshcrab-*-unknown-linux-gnu.tar.gz /tmp/freshcrab/
RUN set -eu; \
    case "$(uname -m)" in \
      x86_64) sum=$FRESHCRAB_SHA256_X86_64 ;; \
      aarch64) sum=$FRESHCRAB_SHA256_AARCH64 ;; \
      *) echo "unsupported arch $(uname -m)" >&2; exit 1 ;; \
    esac; \
    asset=freshcrab-$FRESHCRAB_VERSION-$(uname -m)-unknown-linux-gnu.tar.gz; \
    cd /tmp/freshcrab; \
    [ -f "$asset" ] || { echo "no $asset in the build context" >&2; exit 1; }; \
    echo "$sum  $asset" | sha256sum -c -; \
    tar -xzf "$asset" -C /usr/local/bin freshcrab; \
    rm -rf /tmp/freshcrab

FROM opensuse/tumbleweed:latest

LABEL org.opencontainers.image.title="openSUSE packaging agent"
LABEL org.opencontainers.image.description="opencode with the openSUSE-packaging skill, its guards and the tools it calls"
LABEL org.opencontainers.image.source="https://github.com/openSUSE/openSUSE-packaging-skill"

RUN zypper -n in --no-recommends \
        opencode gh bugwarden spec-cleaner rpmlint \
        obs-service-source_validator obs-service-download_files obs-service-obs_scm \
        obs-scm-bridge \
        obs-service-tar obs-service-recompress obs-service-set_version \
        spec-cleaner-format_spec_file obs-service-node_modules obs-service-cargo \
        obs-service-go_modules rpmcrab rpmdevtools wget open-code-review \
        git-core git-lfs openssh-clients python3-base jq curl hostname procps socat time \
        mcp-server-memory mcp-server-sequential-thinking \
    && zypper clean -a

COPY --from=src /src/skill/contrib/harness/opencode-v2/opencode.jsonc /etc/opencode/
COPY --from=src /src/skill/contrib/harness/opencode-v2/pool-pr-guard.ts \
                /src/skill/contrib/harness/opencode-v2/bug-guard.ts /etc/opencode/plugins/
COPY --from=src /src/skill/skills/opensuse-packaging/ /etc/opencode/skills/opensuse-packaging/
COPY --from=src /src/skill/skills/opensuse-packaging/scripts/pr-guard.py \
                /src/skill/skills/opensuse-packaging/scripts/_pr_guard.py \
                /src/skill/skills/opensuse-packaging/scripts/bug-guard.py /home/agent/.claude/hooks/
COPY --from=src /src/skill/contrib/container/CONTAINER.md /etc/opencode/
COPY --from=src /src/skill/contrib/container/ssh_known_hosts /etc/ssh/ssh_known_hosts
COPY --from=src /src/skill/contrib/container/ssh_config /etc/ssh/ssh_config.d/50-src-opensuse.conf
COPY --from=src /src/skill/contrib/container/agent-start /usr/local/bin/agent-start
COPY --from=src /src/skill/contrib/container/memory-prune /usr/local/bin/memory-prune
COPY --from=geectl /usr/local/bin/geectl /usr/local/bin/geectl
COPY --from=freshcrab /usr/local/bin/freshcrab /usr/local/bin/freshcrab
COPY opencode.json /etc/opencode/
COPY image-check /usr/local/bin/

# opencode reads the whole "experimental" object from the highest layer that has
# one, and /etc/opencode outranks your settings file: the harness's is taken out,
# so that experimental (subagent_depth, automations) and compaction come from the
# settings file `up` seeds, where you can change them. The sed takes one line, so
# what is left must still parse without the key: an object that spans lines would
# leave its other lines behind. The parse drops whole-line // comments only, as the
# file writes them; a block comment, a comment after a value or a trailing comma
# fails it.
RUN sed -i '/^  "experimental": {/d' /etc/opencode/opencode.jsonc \
    && ! grep -q '^ *"experimental"' /etc/opencode/opencode.jsonc \
    && python3 -c 'import json, re, sys; d = json.loads(re.sub(r"(?m)^[ \t]*//.*$", "", open(sys.argv[1]).read())); sys.exit("experimental" in d and "opencode.jsonc still sets experimental")' /etc/opencode/opencode.jsonc

# opencode drops an agent file whose frontmatter it cannot read, and the playbooks
# carry another harness's: each gets a wrapper that points at it. A sub-agent
# hands back instead of asking: a question it asked would hold its parent's run.
# One with Write but not Edit (a reviewer) writes its report under /var/tmp only,
# and the harness's edit denies follow that allow again, since the last match wins.
RUN set -eu; skill=/etc/opencode/skills/opensuse-packaging; mkdir /etc/opencode/agent; \
    hd=$(python3 -c 'import json, re, sys; d = json.loads(re.sub(r"(?m)^[ \t]*//.*$", "", open(sys.argv[1]).read())); print("\n".join(r["resource"] for r in d["permissions"] if r.get("action") == "edit" and r.get("effect") == "deny"))' /etc/opencode/opencode.jsonc); \
    [ -n "$hd" ]; \
    for f in "$skill"/agents/*.md; do \
        name=$(sed -n '2,/^---$/s/^name: //p' "$f"); \
        { echo ---; sed -n '2,/^---$/{/^description: /p}' "$f"; echo "mode: subagent"; \
          printf 'permission:\n  question: deny\n'; \
          if grep -q '^tools:.*Edit' "$f"; then :; \
          elif grep -q '^tools:.*Write' "$f"; then printf '  edit:\n    "*": deny\n    "/var/tmp/*": allow\n'; \
            printf '%s\n' "$hd" | while IFS= read -r r; do printf '    "%s": deny\n' "$r"; done; \
          else printf '  edit: deny\n'; fi; \
          echo ---; \
          echo "Read $f in full, then follow it exactly."; \
          echo "The skill root, the base of every scripts/ and references/ path in it, is $skill."; \
        } > "/etc/opencode/agent/$name.md"; \
    done

# pr-guard takes the skill's scripts for the real ones only as a git checkout at
# its pinned ref, and only those may write a gate stamp or open a pool PR. The
# copy becomes such a checkout, which the agent cannot write; git reads a
# repository of another owner only when the system config names it.
RUN set -eu; skill=/etc/opencode/skills/opensuse-packaging; \
    git -C "$skill" init -q -b main; \
    git -C "$skill" add -A; \
    git -C "$skill" -c user.name=image -c user.email=image@localhost commit -q -m image; \
    git -C "$skill" update-ref refs/remotes/origin/main HEAD; \
    printf '[safe]\n\tdirectory = %s\n' "$skill" > /etc/gitconfig

# A push to github.com over https takes the gh login the container was given, and
# no other host gets it. `gh auth setup-git` would write this into a home that is
# read-only here.
RUN printf '[credential "https://github.com"]\n\thelper =\n\thelper = !/usr/bin/gh auth git-credential\n' >> /etc/gitconfig

# The agent runs as the caller's user: nothing baked here may be writable by it.
# .config/geectl is the mount point of geectl's login files.
RUN mkdir -p /work /home/agent/.config/geectl \
        /home/agent/.config/mcp-bugzilla /home/agent/.config/opencode \
        /home/agent/.local/share/mcp-memory /home/agent/.config/gh \
        /home/agent/.config/git /home/agent/.ssh \
    && echo 'version: "1"' > /home/agent/.config/gh/config.yml \
    && echo 'unset OPENCODE_PASSWORD' > /etc/opencode/shell-env \
    && chown -R root:root /etc/opencode /home/agent /usr/local/bin/image-check /usr/local/bin/agent-start /usr/local/bin/memory-prune \
    && chmod -R a+rX,go-w /etc/opencode /home/agent \
    && chmod 0644 /etc/ssh/ssh_known_hosts /etc/ssh/ssh_config.d/50-src-opensuse.conf \
    && chmod 0755 /home/agent /usr/local/bin/image-check /usr/local/bin/agent-start /usr/local/bin/memory-prune

# BASH_ENV: the server runs each command in a bash, which reads that file first
# and so starts without the server password.
ENV HOME=/home/agent \
    BASH_ENV=/etc/opencode/shell-env \
    MEMORY_FILE_PATH=/home/agent/.local/share/mcp-memory/memory.jsonl \
    OPENCODE_DISABLE_AUTOUPDATE=1 \
    OPENCODE_DISABLE_PROJECT_CONFIG=1 \
    OPENCODE_DISABLE_CLAUDE_CODE_SKILLS=1 \
    PR_GUARD_SKILL_DIR=/etc/opencode/skills/opensuse-packaging
# Each geectl call is a process of its own: without a kept session every OBS read
# logs in again, ~10 s each, and pr-guard's lookups run out of time.
ENV GEECTL_OBS_SESSION_COOKIE=1
# opentui 0.9 (opencode 2.4.4 on) hangs an attached client under tmux or screen.
ENV OPENTUI_IMAGE_PROTOCOL=blocks
WORKDIR /work

RUN image-check

# Runs the command it is given, the unit's Exec too, and beside the server the
# heartbeat check (README "Heartbeat check").
ENTRYPOINT ["/usr/local/bin/agent-start"]
CMD ["opencode", "serve", "--hostname", "127.0.0.1", "--port", "4096"]
