#!/bin/bash
# test-cone-status.sh — cone-status.sh offline: a fake `geectl` on PATH serves
# the project's meta, its build results and each package's last commit from a
# per-case fixture tree (a missing file is a 404). Each case expects the exit
# code and the line that names the verdict. Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CS="$HERE/../skills/opensuse-packaging/scripts/cone-status.sh"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin"
cat > "$work/bin/geectl" <<'EOF'
#!/bin/bash
# Every read names its format: a configured default must not change what the script parses.
_a=(); _f=""; while [ $# -gt 0 ]; do case $1 in --format) [ -z "$_f" ] || { echo "error: the argument '--format <FORMAT>' cannot be used multiple times" >&2; exit 2; }; _f=$2; [ "$2" = json ] || _a+=("$1" "$2"); shift 2 ;; *) _a+=("$1"); shift ;; esac; done
[ -n "$_f" ] || { echo "fake geectl: no --format: ${_a[*]}" >&2; exit 99; }
set -- "${_a[@]}"
case "$1 $2" in
  "remote project-meta") f="$FIX/project-meta" ;;
  "build results") f="$FIX/results" ;;
  "build job-history") f="$FIX/job-history" ;;
  "remote package-log") f="$FIX/package-log-$4" ;;
  *) echo "fake geectl: unexpected $*" >&2; exit 99 ;;
esac
[ -f "$f" ] || { echo '{"error":{"code":"not_found","context":"404 Not Found"}}' >&2; exit 3; }
cat "$f"
EOF
chmod +x "$work/bin/geectl"

P=devel:cone
# result <case dir> <pkg>=<code> ...: the x86_64 result of standard
result() {
  local d=$1 spec first=1; shift
  {
    printf '%s' '{"state":"x","results":[{"project":"devel:cone","repository":"standard","arch":"x86_64","code":"x","state":"x","dirty":false,"details":"","statuses":['
    for spec in "$@"; do
      [ $first = 1 ] || printf ','
      first=0
      printf '{"package":"%s","code":"%s","details":""}' "${spec%%=*}" "${spec#*=}"
    done
    printf ']}]}'
  } > "$d/results"
}
# commit <case dir> <pkg> <seconds ago>: the package's last commit
commit() {
  printf '{"project":"devel:cone","package":"%s","range":"1:3","entries":[{"rev":3,"vrev":"1","srcmd5":"00000000000000000000000000000000","version":"1.0-1","time":%s,"user":"tester","comment":"","request_id":null}]}' \
    "$2" "$(( $(date +%s) - $3 ))" > "$1/package-log-$2"
}
# ended <case dir> <seconds ago>: the repo/arch's newest build job ended then
ended() {
  printf '{"project":"devel:cone","repository":"standard","arch":"x86_64","entries":[{"repository":"standard","arch":"x86_64","package":"dep","rev":"3","srcmd5":"00000000000000000000000000000000","versrel":"1.0-1","bcnt":"1","readytime":%s,"starttime":%s,"endtime":%s,"code":"succeeded","uri":"","workerid":"","hostarch":"x86_64","reason":"","verifymd5":""}]}' \
    "$(( $(date +%s) - $2 ))" "$(( $(date +%s) - $2 ))" "$(( $(date +%s) - $2 ))" > "$1/job-history"
}
# case_ <name> <rc> <expected line> [setup command...]: the setup runs on $d
case_() {
  local name=$1 rc=$2 msg=$3 out got; d="$work/$1"; mkdir -p "$d"; shift 3
  printf '%s' '{"name":"devel:cone","title":"","description":"","url":"","scmsync":null,"devel":null,"persons":[],"groups":[],"repositories":[{"name":"standard","arch":["x86_64"],"paths":[{"project":"devel:cone","repository":"standard"}]}]}' > "$d/project-meta"
  [ $# -eq 0 ] || "$@"
  out="$(FIX=$d PATH="${XPATH:-$work/bin:$PATH}" bash "$CS" "$P" 2>&1)"; got=$?
  [ "$got" = "$rc" ] && grep -qF -- "$msg" <<<"$out" && pass "$name (rc=$rc)" || {
    fail "$name: expected rc=$rc and '$msg', got rc=$got"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
s_result() { result "$d" "$@"; }
s_stuck() { result "$d" a=succeeded b=scheduled c=scheduled x=excluded; commit "$d" b 3600; commit "$d" c 7200; ended "$d" 3600; }
s_after_dep() { result "$d" a=succeeded b=scheduled; commit "$d" b 3600; ended "$d" 120; }
s_flavor() { result "$d" a=succeeded b:test=scheduled; commit "$d" b 3600; ended "$d" 3600; }
s_no_jobs() { result "$d" a=succeeded b=scheduled; commit "$d" b 3600; printf '%s' '{"entries":[]}' > "$d/job-history"; }
s_jobs_unreadable() { result "$d" a=succeeded b=scheduled; commit "$d" b 3600; }
s_fresh() { result "$d" a=succeeded b=scheduled c=scheduled; commit "$d" b 3600; commit "$d" c 600; ended "$d" 3600; }
s_unreadable() { result "$d" a=succeeded b=scheduled; ended "$d" 3600; }
s_none_green() { result "$d" b=scheduled c=scheduled; commit "$d" b 3600; commit "$d" c 3600; ended "$d" 3600; }
s_with_failure() { result "$d" a=succeeded b=scheduled f=failed; commit "$d" b 3600; ended "$d" 3600; }
s_with_building() { result "$d" a=succeeded b=scheduled g=building; commit "$d" b 3600; ended "$d" 3600; }
s_no_meta() { rm -f "$d/project-meta"; }
s_empty_results() { : > "$d/results"; }

case_ green 0 "summary: 2 ok / 0 failed / 0 in-flight" s_result a=succeeded b=succeeded
case_ building 1 "summary: 1 ok / 0 failed / 1 in-flight" s_result a=succeeded b=building
case_ settled-failure 2 "summary: 1 ok / 1 failed / 0 in-flight" s_result a=succeeded b=failed
# Packages that only wait for a worker: polling does not shorten that. Stuck
# once neither a commit nor a finished job in the repo/arch came for 30 min.
case_ queued-stuck 4 "QUEUED-STUCK: 2 scheduled 30+ min with no commit or finished job there, the rest green" s_stuck
# Blocked on a dependency for an hour, scheduled since it built two minutes ago.
case_ queued-after-dep 1 "summary: 1 ok / 0 failed / 1 in-flight" s_after_dep
# A flavor (b:test) has no _history of its own: its package's commit counts.
case_ queued-flavor 4 "QUEUED-STUCK: 1 scheduled" s_flavor
case_ queued-no-jobs 4 "QUEUED-STUCK: 1 scheduled" s_no_jobs
case_ queued-jobs-unreadable 1 "NOTE: a last-commit or job time could not be read — treated as in flight" s_jobs_unreadable
case_ queued-fresh 1 "summary: 1 ok / 0 failed / 2 in-flight" s_fresh
case_ queued-unreadable 1 "NOTE: a last-commit or job time could not be read — treated as in flight" s_unreadable
case_ queued-none-green 1 "summary: 0 ok / 0 failed / 2 in-flight" s_none_green
case_ queued-with-failure 1 "summary: 1 ok / 1 failed / 1 in-flight" s_with_failure
case_ queued-with-building 1 "summary: 1 ok / 0 failed / 2 in-flight" s_with_building
# A failed geectl lookup says so, with geectl's words: never "no repository"
# or "no build result", which read like answers.
case_ no-result 3 "UNKNOWN: geectl build results $P failed (exit 3): not_found: 404 Not Found"
case_ meta-lookup-fails 3 "UNKNOWN: geectl remote project-meta $P failed (exit 3): not_found: 404 Not Found" s_no_meta
case_ empty-results 3 "no build result for $P standard/x86_64" s_empty_results
mkdir -p "$work/nogeectl"
XPATH="$work/nogeectl:/usr/bin:/bin" case_ no-geectl 3 "UNKNOWN: geectl remote project-meta $P failed (exit 127)"

if [ "$fails" -eq 0 ]; then echo "ALL PASSED"; else echo "$fails FAILED"; exit 1; fi
