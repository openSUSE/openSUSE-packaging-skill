#!/bin/bash
# test-rdeps.sh — rdeps.sh offline: a fake `geectl` on PATH serves the
# project's _builddepinfo from $FIX/dependson (a missing file is geectl's 404).
# Each case expects the exit code and a line. Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RD="$HERE/../skills/opensuse-packaging/scripts/rdeps.sh"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin" "$work/nogeectl"
cat > "$work/bin/geectl" <<'EOF'
#!/bin/bash
# Every read names its format: a configured default must not change what the script parses.
_a=(); _f=""; while [ $# -gt 0 ]; do case $1 in --format) [ -z "$_f" ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }; _f=$2; [ "$2" = json ] || _a+=("$1" "$2"); shift 2 ;; *) _a+=("$1"); shift ;; esac; done
[ -n "$_f" ] || { echo "fake geectl: no --format: ${_a[*]}" >&2; exit 99; }
set -- "${_a[@]}"
[ "$1 $2" = "build dependson" ] || { echo "fake geectl: unexpected $*" >&2; exit 99; }
[ -f "$FIX/dependson" ] || { echo '{"error":{"code":"not_found","message":"the requested resource does not exist","context":"404 Not Found"}}' >&2; exit 3; }
cat "$FIX/dependson"
EOF
chmod +x "$work/bin/geectl"

# case_ <name> <rc> <expected line> <dependson fixture or -> [PATH]
case_() {
  local name=$1 rc=$2 msg=$3 d="$work/$1" out got; mkdir -p "$d"
  [ "$4" = - ] || printf '%s' "$4" > "$d/dependson"
  out="$(FIX=$d PATH="${5:-$work/bin:$PATH}" bash "$RD" libfoo 2>&1)"; got=$?
  [ "$got" = "$rc" ] && grep -qF -- "$msg" <<<"$out" && pass "$name (rc=$rc)" || {
    fail "$name: expected rc=$rc and '$msg', got rc=$got"; printf '%s\n' "$out" | sed 's/^/    /'; }
}

DEPS='{"packages": [{"name": "bar", "dependencies": ["libfoo7", "glibc"]}, {"name": "baz", "dependencies": ["glibc"]}]}'
case_ consumers 0 "bar" "$DEPS"
case_ no-consumers 0 "no consumers of *libfoo* in openSUSE:Factory/standard/x86_64" '{"packages": []}'
case_ unparseable 1 "no _builddepinfo for openSUSE:Factory/standard/x86_64" 'not json'
# A failed or missing geectl is no answer, never "no consumers" or "not built".
case_ geectl-fails 3 "UNKNOWN: geectl build dependson openSUSE:Factory standard x86_64 failed (exit 3): not_found: 404 Not Found" -
case_ no-geectl 3 "UNKNOWN: geectl build dependson openSUSE:Factory standard x86_64 failed (exit 127)" - "$work/nogeectl:/usr/bin:/bin"

echo "---"; [ "$fails" = 0 ] && echo "all rdeps checks passed" || echo "$fails FAILED"
exit $((fails > 0))
