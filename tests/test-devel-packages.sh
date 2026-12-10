#!/bin/bash
# test-devel-packages.sh — proves devel-packages.sh lists what Factory's _meta
# says a devel project develops, keeps the project beside each name, and never
# reads a failed or unparsable search as "no packages". Offline: a fake `geectl`
# on PATH answers the package search from fixtures keyed by the devel project.
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/.." && pwd)"
SCRIPT="$REPO/skills/opensuse-packaging/scripts/devel-packages.sh"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
FIX="$work/fix"; export FIX
mkdir -p "$work/bin" "$FIX"
cat > "$work/bin/geectl" <<'EOF'
#!/bin/bash
[ "$*" = --version ] && { echo "geectl ${FAKE_VERSION-0.3.6}"; exit 0; }
# Every read names its format: a configured default must not change what the script parses.
_a=(); _f=""; while [ $# -gt 0 ]; do case $1 in --format) [ -z "$_f" ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }; _f=$2; [ "$2" = json ] || _a+=("$1" "$2"); shift 2 ;; *) _a+=("$1"); shift ;; esac; done
[ -n "$_f" ] || { echo "fake geectl: no --format: ${_a[*]}" >&2; exit 99; }
set -- "${_a[@]}"
[ "$1" = remote ] && [ "$2" = search-packages ] && [ "$3" = --devel-project ] && [ -n "$4" ] \
  || { echo "fake geectl: unexpected $*" >&2; exit 99; }
prj="$4"
f="$FIX/$prj"
[ -f "$f" ] || { echo '{"error":{"code":"not_found","context":"404 Not Found"}}' >&2; exit 3; }
# A fixture starting with "@ERR " is a failed search: the rest goes to stderr.
if [ "$(head -c 5 "$f")" = "@ERR " ]; then tail -c +6 "$f" >&2; exit 1; fi
cat "$f"
EOF
chmod +x "$work/bin/geectl"
export PATH="$work/bin:$PATH"
printf '%s' '{"devel_project":"server:database:postgresql","exact":false,"packages":[{"description":"","name":"libpqxx","project":"openSUSE:Factory","title":""},{"description":"","name":"pgadmin4","project":"openSUSE:Factory","title":""}],"term":null}' > "$FIX/server:database:postgresql"
printf '%s' '{"devel_project":"server:database","exact":false,"packages":[{"description":"","name":"ctemplate","project":"openSUSE:Factory","title":""}],"term":null}' > "$FIX/server:database"
printf '%s' '{"devel_project":"devel:empty","exact":false,"packages":[],"term":null}' > "$FIX/devel:empty"
printf '%s' '@ERR {"error":{"code":"bad_request","context":"400 bad request"}}' > "$FIX/odd"
printf '%s' 'not json' > "$FIX/broken"
# As geectl 0.3.6: a git-backed devel package (no devel project in Factory's
# meta) comes from Factory's git index, with no title or description.
printf '%s' '{"devel_project":"devel:openSUSE:Factory","exact":false,"packages":[{"description":null,"name":"hwdata","project":"openSUSE:Factory","title":null}],"term":null}' > "$FIX/devel:openSUSE:Factory"

out="$(bash "$SCRIPT" server:database:postgresql)"; rc=$?
[ "$rc" = 0 ] && [ "$out" = $'libpqxx server:database:postgresql\npgadmin4 server:database:postgresql' ] \
  && pass "lists each package with its devel project" || fail "listed: rc=$rc out=$out"
out="$(bash "$SCRIPT" server:database server:database:postgresql)"; rc=$?
[ "$rc" = 0 ] && grep -qx 'ctemplate server:database' <<<"$out" && grep -qx 'libpqxx server:database:postgresql' <<<"$out" \
  && ! grep -q 'libpqxx server:database$' <<<"$out" \
  && pass "several projects: each name keeps its own project" || fail "several: rc=$rc out=$out"
out="$(bash "$SCRIPT" devel:empty 2>&1)"; rc=$?
[ "$rc" = 3 ] && grep -q '^NONE' <<<"$out" && pass "no package: exit 3" || fail "none: rc=$rc out=$out"
out="$(bash "$SCRIPT" devel:openSUSE:Factory)"; rc=$?
[ "$rc" = 0 ] && [ "$out" = 'hwdata devel:openSUSE:Factory' ] \
  && pass "a package only Factory's git index names is listed" || fail "index only: rc=$rc out=$out"
for v in 0.3.3 0.3.5 '' junk; do
  out="$(FAKE_VERSION=$v bash "$SCRIPT" devel:openSUSE:Factory 2>&1)"; rc=$?
  [ "$rc" = 5 ] && grep -qF "older than 0.3.6" <<<"$out" && ! grep -q hwdata <<<"$out" \
    && pass "geectl '$v' (before 0.3.6, or unknown): exit 5, no partial list" || fail "geectl '$v': rc=$rc out=$out"
done
out="$(FAKE_VERSION=0.3.10 bash "$SCRIPT" devel:openSUSE:Factory 2>&1)"; rc=$?
[ "$rc" = 0 ] && pass "geectl 0.3.10 is past the floor" || fail "geectl 0.3.10: rc=$rc out=$out"
bash "$SCRIPT" no:fixture >/dev/null 2>&1; rc=$?
[ "$rc" = 5 ] && pass "a failed search: exit 5, not none" || fail "failed search: rc=$rc"
bash "$SCRIPT" odd >/dev/null 2>&1; rc=$?
[ "$rc" = 5 ] && pass "an error document: exit 5" || fail "error document: rc=$rc"
bash "$SCRIPT" broken >/dev/null 2>&1; rc=$?
[ "$rc" = 5 ] && pass "an answer that does not parse: exit 5" || fail "unparsable: rc=$rc"
bash "$SCRIPT" "x' or @name='y" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && pass "a quote in the project: usage error" || fail "quote: rc=$rc"
bash "$SCRIPT" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && pass "no argument: usage error" || fail "no argument: rc=$rc"
bash "$SCRIPT" --help | grep -q 'exit 5' && pass "--help lists the exit codes" || fail "--help"

[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; }
echo "$fails FAILED"; exit 1
