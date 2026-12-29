#!/bin/bash
# test-migrate-from-osc.sh — migrate-from-osc.sh offline: a fake `geectl` on PATH
# answers `config show` and `config import-oscrc` from per-case fixture files and
# logs its argv; each case has its own HOME under the temp dir, whose oscrc
# holds a marker that no output and no geectl argv may ever carry (the script
# tests the file's existence only). The --checkout cases build .osc/ package
# checkouts in the temp dir. MIGRATE_SH runs the suite against another copy of
# the script. Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
MF="${MIGRATE_SH:-$HERE/../skills/opensuse-packaging/scripts/migrate-from-osc.sh}"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails + 1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
MARK=MARKER-oscrc-content
USAGE_MD="$(dirname "$MF")/../references/geectl-usage.md"

# PATH is a farm of the tools the script needs plus stubs, so the host's own
# geectl, rustc and uname never answer; `uname -m` reads $FIX/arch.
SYS="$work/tools:$work/sys"
mkdir -p "$work/bin" "$work/nobin" "$work/tools" "$work/sys" "$work/rust"
for t in bash cat awk sed sort head grep tr find cmp diff mkdir mv rm wc dirname basename touch jq; do
  ln -s "$(command -v "$t")" "$work/sys/$t"
done
cat >"$work/tools/uname" <<'EOF'
#!/bin/bash
cat "$FIX/arch" 2>/dev/null || echo x86_64
EOF
cat >"$work/rust/rustc" <<'EOF'
#!/bin/bash
echo "rustc $(cat "$FIX/rustc") (stub)"
EOF
chmod +x "$work/tools/uname" "$work/rust/rustc"
cat >"$work/bin/geectl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$FIX/calls"
[ "$1" = --version ] && { echo "geectl $(cat "$FIX/version" 2>/dev/null || echo "$STUB_VERSION")"; exit 0; }
case "$1 $2" in
  "config show")
    [ -e "$FIX/show-fail" ] && { echo '{"error":{"code":"config_error","context":"bad config"}}'; exit 9; }
    f=show; [ -e "$FIX/imported" ] && f=show-after
    [ "${5:-}" = --instance ] && f="show-$6"
    cat "$FIX/$f"; exit 0 ;;
  "config import-oscrc")
    case " $* " in *" --format json "*) ;; *) echo "fake geectl: no --format json: $*" >&2; exit 99 ;; esac
    shift 2; url="" live=0
    while [ $# -gt 0 ]; do
      case $1 in --apiurl) url=$2; shift ;; --live) live=1 ;; esac; shift
    done
    [ -e "$FIX/import-fail" ] && { echo '{"error":{"code":"config_error","context":"/x/oscrc: no oscrc section carries a username; nothing to import"}}'; exit 9; }
    # As 0.3.3: every login section in one run; a single import also carries
    # imports[0]'s fields at the top level, a multi-import only `imports`.
    urls=$url
    [ -n "$urls" ] || urls=https://api.opensuse.org
    [ -z "$url" ] && [ -e "$FIX/import-multi" ] && urls="https://api.suse.de https://api.opensuse.org"
    [ "$live" = 1 ] && touch "$FIX/imported"
    one() {
      local a; a=$(printf '%s' "${1#https://}" | tr -c 'A-Za-z0-9\n' _)
      printf '{"outcome": "added", "alias": "%s", "apiurl": "%s", "username": "tester", "set_username": "GEECTL_OBS_USERNAME_%s=tester"}' \
        "$a" "$1" "$(printf %s "$a" | tr a-z A-Z)"
    }
    imports=$(for u in $urls; do one "$u"; echo; done | jq -s -c .)
    jq -c --argjson live "$([ "$live" = 1 ] && echo true || echo false)" \
      '{live: $live, imports: .} + (if length == 1 then .[0] else {} end)' <<<"$imports"
    exit 0 ;;
  "adopt "*)
    [ -e "$FIX/adopt-fail" ] && { echo '{"error":{"code":"invalid_input","context":"the osc checkout has conflicted files (foo.spec); resolve them first"}}'; exit 4; }
    [ -e "$FIX/adopt-noop" ] && exit 0
    rm -rf "$2/.osc" && mkdir "$2/.git"; exit 0 ;;
esac
echo "fake geectl: unexpected $*" >&2; exit 99
EOF
chmod +x "$work/bin/geectl"

# show <file> <instances JSON> <obs status> <gitea status> [identity]
show() {
  local id=null
  [ -n "${5:-}" ] && id="\"$5\""
  printf '{"config_file": "/c/config.toml", "obs_url": "https://api.opensuse.org", "gitea_url": "https://src.opensuse.org", "instances": %s, "obs_auth": {"status": "%s"}, "gitea_auth": {"status": "%s"}, "identity": %s, "identity_source": "git"}\n' \
    "$2" "$3" "$4" "$id" >"$1"
}
READY_ID="Jane Packager <jane@example.com>"
ONE='{"api_opensuse_org": "https://api.opensuse.org"}'
TWO='{"api_opensuse_org": "https://api.opensuse.org", "api_suse_de": "https://api.suse.de"}'

# setup <case> [new|old|both|none]: a case dir with HOME and fixtures
setup() {
  C="$work/$1"; mkdir -p "$C/home"; : >"$C/calls"
  case ${2:-none} in
    new | both) mkdir -p "$C/home/.config/osc" && echo "$MARK" >"$C/home/.config/osc/oscrc" ;;
  esac
  case ${2:-none} in
    old | both) echo "$MARK" >"$C/home/.oscrc" ;;
  esac
}
# run_ <path> [args]: the script with the case's HOME and fixtures; sets out, rc
run_() {
  local p=$1; shift
  out="$(env -u XDG_CONFIG_HOME HOME="$C/home" FIX="$C" STUB_VERSION="$MIN" PATH="$p" bash "$MF" "$@" 2>&1)"; rc=$?
  printf '%s\n' "$out" >>"$C/outputs"
}
called() { grep -qF -- "$1" "$C/calls"; }
verdict() { [ "$rc" = "$1" ] && grep -q "^VERDICT: $2" <<<"$out"; }
show_() { printf '%s\n' "$out" | sed 's/^/    /'; }

echo "--- a. geectl missing or too old"
# The minimum and the Rust floor as the Install paragraph states them: the
# script must print these, and the paragraph's cargo line must ask for $MIN.
MIN="$(sed -n 's/.*(version \([0-9][0-9.]*\) or later).*/\1/p' "$USAGE_MD" | head -n 1)"
FLOOR="$(sed -n 's/.*needs rustc \([0-9][0-9.]*\) or later.*/\1/p' "$USAGE_MD" | head -n 1)"
[ -n "$MIN" ] && [ -n "$FLOOR" ] && grep -qF "cargo install geectl --version $MIN --locked" "$USAGE_MD" \
  && pass "Install paragraph: geectl $MIN, rustc $FLOOR, cargo line asks for $MIN" \
  || fail "Install paragraph: minimum '$MIN', floor '$FLOOR', or its cargo line disagree"
# order <out>: package, then tarball, then cargo
order() { awk '/ 1\. /{a=NR} / 2\. /{b=NR} / 3\. /{c=NR} END{exit !(a && b > a && c > b)}' <<<"$1"; }
setup missing
run_ "$work/nobin:$SYS"
verdict 1 ACTION && order "$out" && grep -qF "zypper install geectl" <<<"$out" \
  && grep -qF "2. the release tarball, no Rust needed:" <<<"$out" \
  && grep -qF "https://github.com/geckonia/geectl/releases/download/v$MIN/geectl-$MIN-x86_64-unknown-linux-gnu.tar.gz" <<<"$out" \
  && grep -qF "cargo install geectl --version $MIN --locked" <<<"$out" \
  && grep -qF "cargo is not available here (no rustc on PATH; it needs rustc $FLOOR or later)" <<<"$out" \
  && pass "geectl missing, no rustc: package, tarball, cargo named unavailable" || { fail "geectl missing, no rustc: rc=$rc"; show_; }
setup rust-old; echo 1.98.0 >"$C/rustc"
run_ "$work/nobin:$work/rust:$SYS"
verdict 1 ACTION && order "$out" && grep -qF "cannot work on this host: rustc 1.98.0 is older than $FLOOR, use the tarball" <<<"$out" \
  && pass "rustc older than the floor: cargo named unusable, tarball first" || { fail "rustc older than the floor: rc=$rc"; show_; }
setup rust-new; echo "$FLOOR" >"$C/rustc"
run_ "$work/nobin:$work/rust:$SYS"
verdict 1 ACTION && order "$out" && grep -qF "(rustc $FLOOR, $FLOOR or later is needed)" <<<"$out" \
  && ! grep -qF "cannot work" <<<"$out" \
  && pass "rustc at the floor: cargo offered as usable" || { fail "rustc at the floor: rc=$rc"; show_; }
setup arch; echo riscv64 >"$C/arch"; echo 1.98.0 >"$C/rustc"
run_ "$work/nobin:$work/rust:$SYS"
verdict 1 ACTION && grep -qF "no release tarball for riscv64: only a package or cargo" <<<"$out" \
  && ! grep -qF ".tar.gz" <<<"$out" && grep -qF "use a package, or a newer Rust" <<<"$out" \
  && pass "unsupported arch: no tarball offered" || { fail "unsupported arch: rc=$rc"; show_; }
setup aarch; echo aarch64 >"$C/arch"
run_ "$work/nobin:$SYS"
grep -qF "https://github.com/geckonia/geectl/releases/download/v$MIN/geectl-$MIN-aarch64-unknown-linux-gnu.tar.gz" <<<"$out" \
  && pass "aarch64: the aarch64 tarball" || { fail "aarch64: rc=$rc"; show_; }
setup old; echo 0.2.9 >"$C/version"
run_ "$work/bin:$SYS"
verdict 1 ACTION && grep -qF "0.2.9 is older than $MIN" <<<"$out" && ! called "config" && order "$out" \
  && pass "geectl too old: upgrade, nothing else run" || { fail "geectl too old: rc=$rc"; show_; }
# The Install paragraph may exclude the newer versions until an issue is fixed.
BAD="$(sed -n 's/^\*\*Install\*\*.*but not \([0-9][0-9.]*\) or later.*/\1/p' "$USAGE_MD" | head -n 1)"
if [ -n "$BAD" ]; then
  for v in "$BAD" "$BAD.1" 99.0; do
    setup "bad-$v"; echo "$v" >"$C/version"
    run_ "$work/bin:$SYS"
    verdict 1 ACTION && grep -qF "USER - $v refuses to file" <<<"$out" && grep -qF "not including, $BAD" <<<"$out" \
      && ! called "config" && order "$out" \
      && pass "geectl $v, excluded: another version asked for" || { fail "geectl $v, excluded: rc=$rc"; show_; }
  done
fi

echo "--- b. instances"
setup none none; show "$C/show" '{}' configured configured "$READY_ID"
run_ "$work/bin:$SYS"
verdict 0 READY && ! called import-oscrc \
  && pass "no instances, no oscrc: ready, no import" || { fail "no instances, no oscrc: rc=$rc"; show_; }

setup one-dry new; show "$C/show" '{}' configured configured "$READY_ID"
run_ "$work/bin:$SYS"
verdict 1 ACTION && grep -qF "WOULD - import api_opensuse_org = https://api.opensuse.org" <<<"$out" \
  && called "config import-oscrc" && ! called --live && ! called --oscrc \
  && pass "one section, dry run: plan only" || { fail "one section, dry run: rc=$rc"; show_; }

setup one-live new; show "$C/show" '{}' configured configured "$READY_ID"
show "$C/show-after" "$ONE" configured configured "$READY_ID"
run_ "$work/bin:$SYS" --live
verdict 1 ACTION && grep -qF "DONE - imported api_opensuse_org" <<<"$out" && called "config import-oscrc --live" \
  && pass "one section, --live: imported" || { fail "one section, --live: rc=$rc"; show_; }
: >"$C/calls"
run_ "$work/bin:$SYS" --live
verdict 0 READY && ! called import-oscrc \
  && pass "re-run after the import: ready, no import" || { fail "re-run after the import: rc=$rc"; show_; }

# One run imports every section and reports them only in `imports`.
setup multi new; touch "$C/import-multi"; show "$C/show" '{}' configured configured "$READY_ID"
run_ "$work/bin:$SYS"
verdict 1 ACTION && [ "$(grep -c 'import-oscrc' "$C/calls")" = 1 ] && ! called --apiurl && ! called --live \
  && grep -qF "WOULD - import api_suse_de = https://api.suse.de" <<<"$out" \
  && grep -qF "WOULD - import api_opensuse_org = https://api.opensuse.org" <<<"$out" \
  && pass "several sections: one dry run names each" || { fail "several sections, dry: rc=$rc"; show_; }
: >"$C/calls"; show "$C/show-after" "$TWO" configured configured "$READY_ID"
show "$C/show-api_suse_de" "$TWO" configured configured "$READY_ID"
run_ "$work/bin:$SYS" --live
verdict 1 ACTION && called "config import-oscrc --live" && ! called --apiurl \
  && grep -qF "DONE - imported api_suse_de" <<<"$out" && grep -qF "DONE - imported api_opensuse_org" <<<"$out" \
  && pass "several sections, --live: one import, each named" || { fail "several sections, --live: rc=$rc"; show_; }

setup oldpath old; show "$C/show" '{}' configured configured "$READY_ID"
run_ "$work/bin:$SYS"
verdict 1 ACTION && called "config import-oscrc --oscrc $C/home/.oscrc" \
  && pass "only the old path: imported with --oscrc" || { fail "only the old path: rc=$rc"; show_; }

setup import-fail new; touch "$C/import-fail"; show "$C/show" '{}' configured configured "$READY_ID"
run_ "$work/bin:$SYS"
verdict 2 CANNOT-PROCEED && ! grep -q '^VERDICT: READY' <<<"$out" \
  && pass "import refused otherwise: exit 2" || { fail "import refused otherwise: rc=$rc"; show_; }

echo "--- c. logins"
setup logins; show "$C/show" "$TWO" not_configured not_configured "$READY_ID"
show "$C/show-api_suse_de" "$TWO" not_configured not_configured "$READY_ID"
run_ "$work/bin:$SYS"
verdict 1 ACTION && grep -qF "set GEECTL_OBS_USERNAME and GEECTL_OBS_PASSWORD_FILE" <<<"$out" \
  && grep -qF "GEECTL_OBS_USERNAME_API_SUSE_DE and GEECTL_OBS_PASSWORD_FILE_API_SUSE_DE" <<<"$out" \
  && grep -qF "GEECTL_GITEA_TOKEN_FILE" <<<"$out" && grep -qF "chmod 0600" <<<"$out" \
  && called "config show --format json --instance api_suse_de" \
  && pass "logins not configured: variable names, alias suffix" || { fail "logins not configured: rc=$rc"; show_; }

# An alias is one line of the list, a space in it included.
setup alias-space; SPACED='{"api_opensuse_org": "https://api.opensuse.org", "my obs": "https://obs.example.org"}'
show "$C/show" "$SPACED" configured configured "$READY_ID"
show "$C/show-my obs" "$SPACED" configured configured "$READY_ID"
run_ "$work/bin:$SYS"
verdict 0 READY && called "config show --format json --instance my obs" && grep -qF "(instance my obs)" <<<"$out" \
  && pass "an alias with a space: one instance" || { fail "an alias with a space: rc=$rc"; show_; }

echo "--- d. identity"
setup noident; show "$C/show" "$ONE" configured configured
run_ "$work/bin:$SYS"
verdict 1 ACTION && grep -qF "VC_REALNAME + VC_MAILADDR" <<<"$out" \
  && pass "no identity: left for the user, override named" || { fail "no identity: rc=$rc"; show_; }

echo "--- already migrated, and geectl failing"
setup migrated both; show "$C/show" "$ONE" configured configured "$READY_ID"
run_ "$work/bin:$SYS" --live
verdict 0 READY && ! called import-oscrc && ! called checkout && grep -qF "OK - $READY_ID" <<<"$out" \
  && pass "already migrated: ready, no mutation" || { fail "already migrated: rc=$rc"; show_; }
setup err new; touch "$C/show-fail"
run_ "$work/bin:$SYS"
verdict 2 CANNOT-PROCEED && ! grep -q '^VERDICT: READY' <<<"$out" \
  && pass "config show failing: exit 2" || { fail "config show failing: rc=$rc"; show_; }
setup garbage new; echo 'not json' >"$C/show"
run_ "$work/bin:$SYS"
verdict 2 CANNOT-PROCEED && pass "config show unreadable: exit 2" || { fail "config show unreadable: rc=$rc"; show_; }

echo "--- --checkout: one .osc/ package checkout"
# osc_co <dir> <prj> <pkg>: an osc 1.x package checkout of foo.spec and foo.changes
osc_co() {
  mkdir -p "$1/.osc/sources"
  echo "$2" >"$1/.osc/_project"; echo "$3" >"$1/.osc/_package"
  echo 2.0 >"$1/.osc/_osclib_version"; echo https://api.opensuse.org >"$1/.osc/_apiurl"
  printf '<directory name="%s">\n  <entry name="foo.spec" md5="x" size="1" mtime="1" />\n  <entry name="foo.changes" md5="y" size="1" mtime="1" />\n</directory>\n' "$3" >"$1/.osc/_files"
  printf 'Name: foo\nVersion: 1\n' | tee "$1/foo.spec" >"$1/.osc/sources/foo.spec"
  printf -- '- entry\n' | tee "$1/foo.changes" >"$1/.osc/sources/foo.changes"
}
# co_case <case> <verdict word> <rc> <what> [mutation of $D]
co_case() {
  setup "$1"; D="$C/area/devel:x/foo"; osc_co "$D" devel:x foo
  case $1 in
    co-modified) echo 'Version: 2' >>"$D/foo.spec" ;;
    co-added) echo new >"$D/extra.patch" ;;
    co-added-subdir) mkdir -p "$D/patches" && echo new >"$D/patches/extra.patch" ;;
    co-deleted) rm "$D/foo.changes" ;;
    co-pending) echo extra.patch >"$D/.osc/_to_be_added" ;;
    co-unknown) rm -r "$D/.osc/sources" ;;
  esac
  run_ "$work/bin:$SYS" --checkout "$D" --live
  verdict "$3" "$2" && [ -f "$D/.osc/_package" ] && [ ! -e "$D/.git" ] && ! called adopt && ! called checkout \
    && pass "--checkout $4: $2, nothing converted" || { fail "--checkout $4: rc=$rc"; show_; }
}
co_case co-modified CHANGED 1 "modified file"
grep -qF -- "+Version: 2" <<<"$out" && grep -qF "changed:  foo.spec" <<<"$out" && grep -qF "only on the user's word" <<<"$out" \
  && grep -qF "geectl adopt $D --live would keep these changes as the working copy's diff" <<<"$out" \
  && pass "--checkout modified file: diff against the pristine copy" || { fail "--checkout modified: no diff"; show_; }
co_case co-added CHANGED 1 "added file"
grep -qF "added:    extra.patch" <<<"$out" && pass "--checkout added file: listed" || fail "--checkout added file: not listed"
co_case co-added-subdir CHANGED 1 "file added in a subdirectory"
grep -qF "added:    patches/extra.patch" <<<"$out" && pass "--checkout file in a subdirectory: listed by its path" \
  || { fail "--checkout file in a subdirectory: not listed"; show_; }
co_case co-deleted CHANGED 1 "deleted file"
grep -qF "removed:  foo.changes" <<<"$out" && pass "--checkout deleted file: listed" || fail "--checkout deleted file: not listed"
co_case co-pending CHANGED 1 "pending add marker"
co_case co-unknown CHANGED 1 "no pristine store"
grep -qF "checkout:      UNKNOWN" <<<"$out" && pass "--checkout no pristine store: UNKNOWN" || fail "--checkout no pristine store: not UNKNOWN"

setup co-clean-dry; D="$C/area/devel:x/foo"; osc_co "$D" devel:x foo
run_ "$work/bin:$SYS" --checkout "$D"
verdict 1 ACTION && [ -f "$D/.osc/_package" ] && ! called adopt && ! called checkout \
  && grep -qF "geectl adopt $D --live" <<<"$out" \
  && pass "--checkout clean, no --live: reported, nothing converted" || { fail "--checkout clean dry: rc=$rc"; show_; }

setup co-clean-live; D="$C/area/devel:x/foo"; osc_co "$D" devel:x foo
run_ "$work/bin:$SYS" --checkout "$D" --live
verdict 1 ACTION && called "adopt $D --live" && ! called checkout && [ ! -e "$D/.osc" ] && [ -d "$D/.git" ] \
  && [ "$(cat "$D/foo.spec")" = "$(printf 'Name: foo\nVersion: 1')" ] && [ ! -e "$C/area/.osc-old" ] \
  && pass "--checkout clean, --live: adopted in place, files kept" || { fail "--checkout clean live: rc=$rc"; show_; }
: >"$C/calls"
run_ "$work/bin:$SYS" --checkout "$D" --live
verdict 0 READY && ! called adopt && pass "--checkout re-run: ready" || { fail "--checkout re-run: rc=$rc"; show_; }

setup co-adopt-fail; D="$C/area/devel:x/foo"; osc_co "$D" devel:x foo; touch "$C/adopt-fail"
run_ "$work/bin:$SYS" --checkout "$D" --live
verdict 2 CANNOT-PROCEED && [ -f "$D/.osc/_package" ] && grep -qF "conflicted files" <<<"$out" && ! called checkout \
  && pass "--checkout adopt refused: exit 2, its reason, checkout kept" || { fail "--checkout adopt refused: rc=$rc"; show_; }
setup co-adopt-noop; D="$C/area/devel:x/foo"; osc_co "$D" devel:x foo; touch "$C/adopt-noop"
run_ "$work/bin:$SYS" --checkout "$D" --live
verdict 2 CANNOT-PROCEED && grep -qF "left $D/.osc in place" <<<"$out" \
  && pass "--checkout adopt that leaves .osc/: exit 2" || { fail "--checkout adopt noop: rc=$rc"; show_; }

echo "--- --checkouts: report only"
setup co-scan; show "$C/show" "$ONE" configured configured "$READY_ID"
osc_co "$C/area/devel:x/foo" devel:x foo
osc_co "$C/area/devel:x/bar" devel:x bar && echo x >>"$C/area/devel:x/bar/foo.spec"
osc_co "$C/area/devel:y/baz" devel:y baz && rm -r "$C/area/devel:y/baz/.osc/sources"
run_ "$work/bin:$SYS" --checkouts "$C/area" --live
verdict 0 READY && grep -qF "1 clean, 1 changed, 1 unknown (moved: none)" <<<"$out" \
  && grep -qF "changed or unknown: $C/area/devel:x/bar" <<<"$out" && [ ! -e "$C/area/.osc-old" ] \
  && [ -d "$C/area/devel:x/foo/.osc" ] && ! called checkout \
  && pass "--checkouts: counts and changed list, nothing moved even with --live" || { fail "--checkouts: rc=$rc"; show_; }

echo "--- the oscrc is never read"
if cat "$work"/*/outputs "$work"/*/calls | grep -qF "$MARK"; then
  fail "the oscrc content reached an output or a geectl argv"
else
  pass "no output and no geectl argv carries the oscrc content"
fi

echo "---"; [ "$fails" = 0 ] && echo "all migrate-from-osc checks passed" || echo "$fails FAILED"
exit $((fails > 0))
