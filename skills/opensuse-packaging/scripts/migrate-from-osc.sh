#!/bin/bash
# Carry an osc-only setup over to geectl, as far as an agent safely can, and
# name exactly what is left for the user. Read-mostly and idempotent: run it
# any number of times; the only write is the instance-mapping import, and only
# with --live.
#
# Steps (each prints one state: OK, DONE, WOULD, USER, INFO or FAIL):
#   a. geectl on PATH, at least the version references/geectl-usage.md's
#      Install paragraph names; missing or older: the ways to install it in
#      that paragraph's order (package, tarball for this arch, cargo), with
#      cargo named unusable when rustc is absent or below the floor named there
#   b. instances: with none in `geectl config show` and an oscrc file
#      present (tested for existence only, never opened by this script),
#      `geectl config import-oscrc` copies the alias -> API URL mapping, one
#      run per URL when the file holds several logins; dry run unless --live
#   c. logins: per instance, the exact GEECTL_* variables to set when
#      `config show` reports no OBS or Gitea login (secrets are the user's)
#   d. identity: the author geectl puts on .changes entries, and its override
#   e. --checkouts DIR: counts the .osc/ package checkouts under DIR by verdict
#      (below) and names the changed ones; moves nothing, even with --live
#      (never scans $HOME unasked)
#   f. the old client still installed: a note
#
# --checkout DIR runs none of the above: it migrates ONE .osc/ package checkout
# (a directory with .osc/_package), offline. geectl has no leaf that adopts an
# .osc/ checkout, so a clean one is moved aside and checked out afresh:
#   CLEAN    every file .osc/_files lists equals its pristine copy in .osc/sources/,
#            nothing added or removed against .osc/_files, no pending
#            add/delete/conflict marker; --live moves DIR to
#            <area>/.osc-old/<project>/<package> (never deleted; refused when
#            that exists) and runs `geectl checkout PRJ PKG --live` from <area>
#            (DIR's grandparent when DIR's parent is named after the project,
#            else its parent)
#   CHANGED  anything else: the changed, added and removed files and a diff
#            against the pristine copies (200 lines at most); nothing moves.
#            Carrying the changes over happens only on the user's word.
#   UNKNOWN  no pristine store (an older .osc/ format): handled as CHANGED
#
# Usage: migrate-from-osc.sh [--live] [--checkouts DIR] | --checkout DIR [--live]
#   --live          perform the import or the move (default: report only)
#   --checkouts     report the .osc/ checkouts under DIR (default: none)
#   --checkout      migrate the one .osc/ package checkout DIR
#
# Verdict line + exit code:
#   0  VERDICT: READY   — nothing to do (--checkout: DIR has no .osc/)
#   1  VERDICT: ACTION  — something was done, would be done with --live, or is
#                         left for the user (listed); re-run after it
#      VERDICT: CHANGED — (--checkout) local changes: show them to the user
#   2  VERDICT: CANNOT-PROCEED — usage, a missing tool, a move it refuses, or
#                         geectl failed or answered something unreadable
#                         (never read as ready)
set -uo pipefail
usage() { awk 'NR>1 { if (!/^#/) exit; print }' "$0"; }
live=0
checkouts=""
one=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    --live)
      live=1
      shift
      ;;
    --checkouts)
      [ $# -ge 2 ] || {
        echo "--checkouts needs a value" >&2
        exit 2
      }
      checkouts="$2"
      shift 2
      ;;
    --checkout)
      [ $# -ge 2 ] || {
        echo "--checkout needs a value" >&2
        exit 2
      }
      one="$2"
      shift 2
      ;;
    *)
      echo "unknown arg: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done
SDIR="$(cd "$(dirname "$0")" && pwd)"
todo=()
cannot() {
  echo "FAIL: $*"
  echo "VERDICT: CANNOT-PROCEED - $*"
  exit 2
}
[ -n "$one" ] && [ -n "$checkouts" ] && cannot "--checkout and --checkouts are separate modes"

# classify DIR: a .osc/ package checkout against its own pristine store, offline.
# Sets cls (CLEAN|CHANGED|UNKNOWN), prj, pkg and the changed, added, removed
# and pending lists.
classify() {
  local d=$1 s="$1/.osc" n unknown=0
  local -A tracked=()
  changed=() added=() removed=() pending=()
  prj="$(head -n 1 "$s/_project" 2>/dev/null | tr -cd 'A-Za-z0-9:._+-')"
  pkg="$(head -n 1 "$s/_package" 2>/dev/null | tr -cd 'A-Za-z0-9:._+-')"
  for n in _to_be_added _to_be_deleted _in_conflict; do
    [ -s "$s/$n" ] && pending+=("$n: $(tr '\n' ' ' <"$s/$n")")
  done
  { [ -f "$s/_files" ] && [ -d "$s/sources" ]; } || unknown=1
  while IFS= read -r n; do
    n="$(printf '%s' "$n" | sed 's/&lt;/</g; s/&gt;/>/g; s/&quot;/"/g; s/&apos;/'"'"'/g; s/&amp;/\&/g')"
    [ -n "$n" ] || continue
    tracked[$n]=1
    if [ ! -e "$d/$n" ]; then
      removed+=("$n")
    elif [ ! -f "$s/sources/$n" ]; then
      unknown=1
    elif ! cmp -s "$s/sources/$n" "$d/$n"; then
      changed+=("$n")
    fi
  done < <(sed -n 's/.*<entry name="\([^"]*\)".*/\1/p' "$s/_files" 2>/dev/null)
  # The tree below DIR: a checkout tracks no subdirectory, so whatever sits in
  # one is added (an empty directory counts too).
  while IFS= read -r -d '' n; do
    n="${n#./}"
    [ -n "${tracked[$n]:-}" ] || added+=("$n")
  done < <(cd "$d" && find . -mindepth 1 -path ./.osc -prune -o \( ! -type d -o -empty \) -print0)
  if [ "$unknown" = 1 ]; then
    cls=UNKNOWN
  elif [ "${#changed[@]}${#added[@]}${#removed[@]}${#pending[@]}" != 0000 ]; then
    cls=CHANGED
  else
    cls=CLEAN
  fi
}

if [ -n "$one" ]; then
  [ -d "$one" ] || cannot "--checkout $one is not a directory"
  d="$(cd "$one" && pwd)"
  if [ ! -d "$d/.osc" ]; then
    echo "checkout:      OK - $d has no .osc/: not a .osc/ checkout"
    echo "VERDICT: READY"
    exit 0
  fi
  [ -f "$d/.osc/_package" ] || cannot "$d/.osc is no package checkout (no _package): run --checkout on one package directory"
  classify "$d"
  if [[ ! $prj =~ ^[A-Za-z0-9] ]] || [[ ! $pkg =~ ^[A-Za-z0-9] ]]; then
    cannot "$d/.osc names no usable project or package"
  fi
  echo "checkout:      $cls - $d ($prj/$pkg)"
  if [ "$cls" != CLEAN ]; then
    [ "$cls" = UNKNOWN ] && echo "      no complete pristine store in .osc/: cannot prove it clean, so it counts as changed"
    for n in "${pending[@]}"; do echo "      pending:  $n"; done
    for n in "${changed[@]}"; do echo "      changed:  $n"; done
    for n in "${added[@]}"; do echo "      added:    $n"; done
    for n in "${removed[@]}"; do echo "      removed:  $n"; done
    if [ "${#changed[@]}" -gt 0 ]; then
      patch="$(for n in "${changed[@]}"; do diff -u --label "a/$n" --label "b/$n" "$d/.osc/sources/$n" "$d/$n"; done)"
      total="$(printf '%s\n' "$patch" | wc -l)"
      printf '%s\n' "$patch" | head -n 200
      [ "$total" -gt 200 ] && echo "      ... $((total - 200)) more diff lines"
    fi
    echo "      nothing was moved; carrying these changes into a fresh geectl checkout happens only on the user's word"
    echo "VERDICT: CHANGED - $prj/$pkg has local changes: show them to the user"
    exit 1
  fi
  parent="$(dirname "$d")"
  area="$parent"
  [ "$(basename "$parent")" = "$prj" ] && area="$(dirname "$parent")"
  dest="$area/.osc-old/$prj/$pkg"
  [ -e "$dest" ] && cannot "$dest already exists: move it out of the way yourself, then re-run"
  if [ "$live" != 1 ]; then
    echo "      --live moves it to $dest, then runs from $area: geectl checkout $prj $pkg --live"
    echo "VERDICT: ACTION - $prj/$pkg is clean; re-run with --live to migrate it"
    exit 1
  fi
  command -v geectl >/dev/null 2>&1 || cannot "geectl is not on PATH: run migrate-from-osc.sh without --checkout first"
  if ! { mkdir -p "$(dirname "$dest")" && mv -n "$d" "$dest" && [ ! -e "$d" ]; }; then
    cannot "could not move $d to $dest"
  fi
  echo "      DONE - moved to $dest"
  if ! out="$(cd "$area" && geectl checkout "$prj" "$pkg" --live 2>&1)"; then
    cannot "geectl checkout $prj $pkg --live failed in $area ($(printf '%s' "$out" | head -n 2 | tr '\n' ' ')); the old checkout is at $dest, re-run that command from $area"
  fi
  echo "      DONE - geectl checkout $prj $pkg --live, from $area"
  echo "VERDICT: ACTION - $prj/$pkg migrated; re-run with --checkout $area/$prj/$pkg to confirm"
  exit 1
fi
command -v jq >/dev/null 2>&1 || cannot "jq is not installed"

# ---- a. geectl present and new enough ----------------------------------------
# The geectl minimum and the Rust floor of its cargo build are read from the
# Install paragraph, so the doc and this script cannot disagree.
usage_md="$SDIR/../references/geectl-usage.md"
min="$(sed -n 's/.*(version \([0-9][0-9.]*\) or later).*/\1/p' "$usage_md" | head -n 1)"
floor="$(sed -n 's/.*needs rustc \([0-9][0-9.]*\) or later.*/\1/p' "$usage_md" | head -n 1)"
if [ -z "$min" ] || [ -z "$floor" ]; then
  cannot "no geectl minimum or rustc floor in references/geectl-usage.md (Install paragraph)"
fi
older() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]; }
install_hint() {
  local arch rv alt cargo="cargo install geectl --version $min --locked --root ~/.local"
  arch="$(uname -m)"
  echo "      install it, the first way that fits (a user step; this script installs nothing):"
  echo "        1. your distribution's geectl package, where one exists (openSUSE Tumbleweed: zypper install geectl)"
  case $arch in
    x86_64 | aarch64)
      echo "        2. the release tarball, no Rust needed:"
      echo "           https://github.com/geckonia/geectl/releases/download/v$min/geectl-$min-$arch-unknown-linux-gnu.tar.gz"
      echo "           verify it against its .sha256 (or SHA256SUMS) and .asc signature, put geectl on PATH"
      ;;
    *) echo "        2. no release tarball for $arch: only a package or cargo can install geectl here" ;;
  esac
  if ! command -v rustc >/dev/null 2>&1; then
    echo "        3. $cargo -- cargo is not available here (no rustc on PATH; it needs rustc $floor or later)"
    return
  fi
  rv="$(rustc --version 2>/dev/null | awk 'NR == 1 { print $2 }')"
  if [[ ! $rv =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
    echo "        3. $cargo -- needs rustc $floor or later; rustc --version gave no version"
  elif older "$rv" "$floor"; then
    alt="use the tarball"
    [[ $arch == x86_64 || $arch == aarch64 ]] || alt="use a package, or a newer Rust"
    echo "        3. $cargo -- cannot work on this host: rustc $rv is older than $floor, $alt"
  else
    echo "        3. $cargo (rustc $rv, $floor or later is needed)"
  fi
}
if ! command -v geectl >/dev/null 2>&1; then
  echo "a. geectl:     USER - not on PATH (need $min or later)"
  install_hint
  echo "VERDICT: ACTION - install geectl $min or later, then re-run"
  exit 1
fi
have="$(geectl --version 2>/dev/null | awk 'NR == 1 { print $2 }')"
[[ $have =~ ^[0-9]+(\.[0-9]+)*$ ]] || cannot "geectl --version gave no version"
if [ "$(printf '%s\n%s\n' "$min" "$have" | sort -V | head -n 1)" != "$min" ]; then
  echo "a. geectl:     USER - $have is older than $min"
  install_hint
  echo "VERDICT: ACTION - upgrade geectl to $min or later, then re-run"
  exit 1
fi
echo "a. geectl:     OK - $have (need $min or later)"

# ---- b. instances ------------------------------------------------------------
show() { # show [--instance ALIAS]: config show JSON in $cfg, or CANNOT-PROCEED
  cfg="$(geectl config show --format json "$@" 2>&1)" || cannot "geectl config show $* failed: $(printf '%s' "$cfg" | head -n 3)"
  jq -e 'type == "object" and (.instances | type == "object")' >/dev/null 2>&1 <<<"$cfg" ||
    cannot "geectl config show $* answered no readable config"
}
show
ninst="$(jq '.instances | length' <<<"$cfg")"
if [ "$ninst" -gt 0 ]; then
  echo "b. instances:  OK - $(jq -r '.instances | to_entries | map("\(.key) = \(.value)") | join(", ")' <<<"$cfg")"
else
  xdg="$HOME/.config"
  [[ ${XDG_CONFIG_HOME:-} == /* ]] && xdg="$XDG_CONFIG_HOME"
  new="$xdg/osc/oscrc"
  old="$HOME/.oscrc"
  src=()
  if [ -e "$new" ]; then
    :
  elif [ -e "$old" ]; then
    src=(--oscrc "$old")
  fi
  if [ -e "$new" ] || [ -e "$old" ]; then
    # import <args...>: one import-oscrc run; its JSON in $imp, rc in $irc
    import() {
      imp="$(geectl config import-oscrc "${src[@]}" "$@" 2>/dev/null)"
      irc=$?
    }
    report() { # report <dry|live>: one import's outcome line
      local alias url set_user outcome
      alias="$(jq -r '.alias // empty' <<<"$imp")"
      url="$(jq -r '.apiurl // empty' <<<"$imp")"
      outcome="$(jq -r '.outcome // empty' <<<"$imp")"
      set_user="$(jq -r '.set_username // empty' <<<"$imp")"
      if [ -z "$alias" ] || [ -z "$url" ]; then
        cannot "geectl config import-oscrc answered no alias or URL"
      fi
      if [ "$1" = live ]; then
        echo "b. instances:  DONE - imported $alias = $url ($outcome); the username stays in the environment: $set_user"
      elif [ "$outcome" = already_present ]; then
        echo "b. instances:  OK - $alias = $url already present"
      else
        echo "b. instances:  WOULD - import $alias = $url ($outcome); re-run with --live"
        todo+=("import $alias with --live")
      fi
    }
    why() { jq -r '.error.context // .error.message // empty' <<<"$imp" 2>/dev/null; }
    finish() { # finish [--apiurl URL]: after a good dry run, --live when asked
      if [ "$live" = 1 ]; then
        import "$@" --live
        [ "$irc" = 0 ] || cannot "geectl config import-oscrc $* --live failed: $(why)"
        report live
      else
        report dry
      fi
    }
    import
    if [ "$irc" = 0 ]; then
      finish
    else
      ctx="$(jq -r '.error.context // empty' <<<"$imp" 2>/dev/null)"
      code="$(jq -r '.error.code // empty' <<<"$imp" 2>/dev/null)"
      if [ "$code" != config_error ] || [[ $ctx != *"pass --apiurl to pick one: "* ]]; then
        cannot "geectl config import-oscrc failed: ${ctx:-${code:-rc $irc}}"
      fi
      urls="${ctx##*pick one: }"
      echo "b. instances:  several logins in the oscrc, importing each: $urls"
      # geectl joins the URLs with ", "; one per line, read on fd 3 so the
      # imports cannot eat the list.
      while IFS= read -r u <&3; do
        [ -n "$u" ] || continue
        import --apiurl "$u"
        [ "$irc" = 0 ] || cannot "geectl config import-oscrc --apiurl $u failed: $(why)"
        finish --apiurl "$u"
      done 3< <(printf '%s\n' "${urls//, /$'\n'}")
    fi
    [ "$live" = 1 ] && show
  else
    echo "b. instances:  OK - none configured and no oscrc to import; geectl uses $(jq -r '.obs_url' <<<"$cfg")"
  fi
fi

# ---- c. logins ---------------------------------------------------------------
default_url="$(jq -r '.obs_url // empty' <<<"$cfg")"
login() { # login <label> <status JSON> <vars to set>
  local st
  st="$(jq -r '.status // empty' <<<"$2")"
  case "$st" in
    configured) echo "c. login:      OK - $1" ;;
    not_configured)
      echo "c. login:      USER - $1 not configured; set $3"
      todo+=("login for $1")
      ;;
    error)
      echo "c. login:      USER - $1 misconfigured: $(jq -r '.message // .code' <<<"$2")"
      todo+=("fix the login for $1")
      ;;
    *) cannot "no readable login status for $1" ;;
  esac
}
login "OBS $default_url (default)" "$(jq -c '.obs_auth' <<<"$cfg")" \
  "GEECTL_OBS_USERNAME and GEECTL_OBS_PASSWORD_FILE (or GEECTL_OBS_APIKEY_FILE)"
while IFS= read -r alias <&3; do
  [ "$(jq -r --arg a "$alias" '.instances[$a]' <<<"$cfg")" = "$default_url" ] && continue
  base="$cfg"
  show --instance "$alias"
  up="$(printf '%s' "$alias" | tr '[:lower:]' '[:upper:]')"
  login "OBS $(jq -r '.obs_url' <<<"$cfg") (instance $alias)" "$(jq -c '.obs_auth' <<<"$cfg")" \
    "GEECTL_OBS_USERNAME_$up and GEECTL_OBS_PASSWORD_FILE_$up (or GEECTL_OBS_APIKEY_FILE_$up)"
  cfg="$base"
done 3< <(jq -r '.instances | keys[]' <<<"$cfg")
login "Gitea $(jq -r '.gitea_url // "src.opensuse.org"' <<<"$cfg")" "$(jq -c '.gitea_auth' <<<"$cfg")" \
  "GEECTL_GITEA_TOKEN_FILE (or GEECTL_GITEA_TOKEN)"
if [ "${#todo[@]}" -gt 0 ] && printf '%s\n' "${todo[@]}" | grep -q '^login'; then
  echo "      put each password or token alone in a file only you can read (chmod 0600), export the"
  echo "      _FILE variable naming it in the environment the agent runs in; never paste a secret into a chat or a command"
fi

# ---- d. identity -------------------------------------------------------------
ident="$(jq -r '.identity // empty' <<<"$cfg")"
if [ -n "$ident" ]; then
  echo "d. identity:   OK - $ident (from $(jq -r '.identity_source // "?"' <<<"$cfg")); .changes entries carry it"
else
  echo "d. identity:   USER - none resolved locally for .changes entries"
  todo+=("identity")
fi
echo "      override: [identity] name/email in $(jq -r '.config_file // "the geectl config"' <<<"$cfg"), or VC_REALNAME + VC_MAILADDR"

# ---- e. .osc/ checkouts -------------------------------------------------------
if [ -n "$checkouts" ]; then
  [ -d "$checkouts" ] || cannot "--checkouts $checkouts is not a directory"
  nclean=0 nchanged=0 nunknown=0 changed_list=()
  while IFS= read -r -d '' f; do
    wc="${f%/.osc/_package}"
    classify "$wc"
    case $cls in
      CLEAN) nclean=$((nclean + 1)) ;;
      CHANGED) nchanged=$((nchanged + 1)) changed_list+=("$wc") ;;
      *) nunknown=$((nunknown + 1)) changed_list+=("$wc") ;;
    esac
  done < <(find "$checkouts" -maxdepth 5 -path '*/.osc/_package' -print0 2>/dev/null)
  if [ $((nclean + nchanged + nunknown)) -gt 0 ]; then
    echo "e. checkouts:  INFO - .osc/ checkouts under $checkouts: $nclean clean, $nchanged changed, $nunknown unknown (moved: none)"
    for wc in "${changed_list[@]}"; do echo "      changed or unknown: $wc"; done
    echo "      each is migrated when next touched: migrate-from-osc.sh --checkout DIR"
  else
    echo "e. checkouts:  OK - no .osc/ checkout under $checkouts"
  fi
else
  echo "e. checkouts:  INFO - not scanned (--checkouts DIR reports .osc/ checkouts; --checkout DIR migrates one)"
fi

# ---- f. osc ------------------------------------------------------------------
if type -P osc >/dev/null 2>&1; then
  echo "f. osc:        INFO - still installed; it may stay for your own use, but this skill uses geectl only and the harness guard refuses it for agents"
fi

if [ "${#todo[@]}" -gt 0 ]; then
  msg="$(printf '%s; ' "${todo[@]}")"
  echo "VERDICT: ACTION - ${msg%; }"
  exit 1
fi
[ "$live" = 1 ] && [ "$ninst" = 0 ] && [ "$(jq '.instances | length' <<<"$cfg")" -gt 0 ] && {
  echo "VERDICT: ACTION - imported; re-run to confirm"
  exit 1
}
echo "VERDICT: READY"
exit 0
