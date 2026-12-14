#!/bin/bash
# test-changes-guard.sh — changes-guard.sh keeps every committed .changes entry
# intact. `--amend-top` may rework only an unreleased top entry: it once passed
# with another packager's name on that packager's entry (sr#1385744).
# Adding a bug/CVE reference to an older entry passes only with a new entry on
# top. Offline: --released DIR or a fake geectl stands in for openSUSE:Factory.
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
GUARD="$HERE/../skills/opensuse-packaging/scripts/changes-guard.sh"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
SEP=-------------------------------------------------------------------

# entry <date> <author> <body line>...
entry() { local d=$1 a=$2; shift 2; printf '%s\n%s - %s\n\n' "$SEP" "$d" "$a"; printf '%s\n' "$@"; echo; }
JANE='Jane Packager <jane@example.com>'
OTHER='Other Person <other@example.com>'
old1() { entry "Thu Apr 23 06:43:40 UTC 2026" "$OTHER" "- Update to version 2.2" \
  "  * cramfsck: reject dirent names containing path separators or" "    traversal components." \
  "- Drop patch:" "  * foo-obey-cflags.patch (upstreamed)"; }
old2() { entry "Tue Sep  1 20:47:26 UTC 2020" "$OTHER" "- Initial package, version 2.1"; }
new1() { entry "Sun Oct 18 06:00:44 UTC 2026" "$JANE" "- Reference CVE-2026-8274 (boo#1264703) fixed in 2.2"; }

# case_ <name> <expected rc> <expected message> <args>...
case_() {
  local name=$1 want=$2 msg=$3 out got; shift 3
  out="$(bash "$GUARD" "$@" 2>&1)"; got=$?
  [ "$got" = "$want" ] && grep -qF -- "$msg" <<<"$out" && pass "$name (rc=$want)" || {
    fail "$name: expected rc=$want and '$msg', got rc=$got"; printf '%s\n' "$out" | sed 's/^/    /'; }
}

# mk <name>: a package dir with .osc/_package, the baseline at base/foo.changes
mk() { mkdir -p "$work/$1/.osc" "$work/$1/base" && printf 'foo\n' > "$work/$1/.osc/_package"; }

mk ins; { old1; old2; } > "$work/ins/base/foo.changes"; { new1; old1; old2; } > "$work/ins/foo.changes"
case_ insertion-only 0 "insertion-only" --base "$work/ins/base/foo.changes" "$work/ins/foo.changes"

mk mid; { old1; old2; } > "$work/mid/base/foo.changes"
{ new1; old1 | sed 's/(upstreamed)/(upstreamed; drop leftover file)/'; old2; } > "$work/mid/foo.changes"
case_ old-entry-reworded 1 "not an exact suffix" --base "$work/mid/base/foo.changes" "$work/mid/foo.changes"

# --amend-top: the top entry must be the resolved geectl identity's (`geectl
# changelog identity`) and not yet in Factory (the --released dir, else geectl
# remote cat). A fake geectl answers both.
mkdir -p "$work/bin"
cat > "$work/bin/geectl" <<'GEectl'
#!/bin/bash
case "$1 $2" in
  "changelog identity") [ "${IDENTITY_MODE:-ok}" = ok ] || { echo "geectl: identity failed" >&2; exit 1; }
         printf '%s' 'Jane Packager <jane@example.com>' ;;
  "remote cat") [ "$3 $4 $5 $6 $7" = "openSUSE:Factory foo foo.changes --format text" ] || { echo "fake geectl: unexpected $*" >&2; exit 9; }
       case "${CAT_MODE:-}" in
         404) printf 'error: https://api.opensuse.org/public/source/%s/%s/%s returned 404\nremediation: check the project, package, or request name and retry\n' "$3" "$4" "$5" >&2; exit 3 ;;
         err) echo "Server returned an error: HTTP Error 503: Service Unavailable" >&2; exit 1 ;;
         ok) cat "$CAT_FILE" ;;
         *) echo "fake geectl: cat without CAT_MODE" >&2; exit 9 ;;
       esac ;;
  *) echo "fake geectl: unexpected $*" >&2; exit 9 ;;
esac
GEectl
chmod +x "$work/bin/geectl"
export PATH="$work/bin:$PATH"

mk own; mkdir -p "$work/own/factory"; old2 > "$work/own/factory/foo.changes"
{ entry "Sat Oct 17 10:00:00 UTC 2026" "$JANE" "- Update to 2.3"; old2; } > "$work/own/base/foo.changes"
{ entry "Sun Oct 18 10:00:00 UTC 2026" "$JANE" "- Update to 2.3" "- Fix the build"; old2; } > "$work/own/foo.changes"
case_ amend-own-unreleased 0 "the top entry is yours" --amend-top 'Jane Packager' \
  --released "$work/own/factory" --base "$work/own/base/foo.changes" "$work/own/foo.changes"

# sr#1385744: another packager's entry, committed to devel but not in Factory,
# "amended" under that packager's name
mk foreign; mkdir -p "$work/foreign/factory"; old2 > "$work/foreign/factory/foo.changes"
{ old1; old2; } > "$work/foreign/base/foo.changes"
{ old1 | sed 's/^- Drop patch:$/- Spec cleanup: drop the Group tag\n- Drop patch:/'; old2; } > "$work/foreign/foo.changes"
case_ amend-foreign 1 "the top entry is not yours" --amend-top "$OTHER" \
  --released "$work/foreign/factory" --base "$work/foreign/base/foo.changes" "$work/foreign/foo.changes"
IDENTITY_MODE=fail case_ amend-identity-fails 3 "cannot tell whether the top entry is yours" --amend-top "$OTHER" \
  --released "$work/foreign/factory" --base "$work/foreign/base/foo.changes" "$work/foreign/foo.changes"

mk ownrel; mkdir -p "$work/ownrel/factory"
{ entry "Sat Oct 17 10:00:00 UTC 2026" "$JANE" "- Update to 2.3"; old2; } | tee "$work/ownrel/factory/foo.changes" > "$work/ownrel/base/foo.changes"
{ entry "Sun Oct 18 10:00:00 UTC 2026" "$JANE" "- Update to 2.3" "- Fix the build"; old2; } > "$work/ownrel/foo.changes"
case_ amend-own-released 1 "already in openSUSE:Factory" --amend-top 'Jane Packager' \
  --released "$work/ownrel/factory" --base "$work/ownrel/base/foo.changes" "$work/ownrel/foo.changes"

# no --released: Factory is asked through geectl for the package in .osc/_package
CAT_MODE=404 case_ amend-new-package 0 "the top entry is yours" --amend-top 'Jane Packager' \
  --base "$work/own/base/foo.changes" "$work/own/foo.changes"
CAT_MODE=ok CAT_FILE="$work/ownrel/factory/foo.changes" case_ amend-released-via-geectl 1 "already in openSUSE:Factory" \
  --amend-top 'Jane Packager' --base "$work/ownrel/base/foo.changes" "$work/ownrel/foo.changes"
CAT_MODE=err case_ amend-factory-unreadable 3 "cannot tell whether openSUSE:Factory" --amend-top 'Jane Packager' \
  --base "$work/own/base/foo.changes" "$work/own/foo.changes"
mkdir -p "$work/nopkg"; cp "$work/own/foo.changes" "$work/nopkg/"
case_ amend-no-package-name 3 "cannot tell whether openSUSE:Factory" --amend-top 'Jane Packager' \
  --base "$work/own/base/foo.changes" "$work/nopkg/foo.changes"

# a bug/CVE reference added to an older entry: allowed with a new entry on top
withref() { old1 | sed 's/traversal components\.$/traversal components (CVE-2026-8274, boo#1264703)./'; }
mk ref; { old1; old2; } > "$work/ref/base/foo.changes"; { new1; withref; old2; } > "$work/ref/foo.changes"
case_ ref-with-new-entry 0 "only by added bug/CVE references" --base "$work/ref/base/foo.changes" "$work/ref/foo.changes"

mk refonly; { old1; old2; } > "$work/refonly/base/foo.changes"; { withref; old2; } > "$work/refonly/foo.changes"
case_ ref-without-new-entry 1 "also prepend a new entry" --base "$work/refonly/base/foo.changes" "$work/refonly/foo.changes"

mk refword; { old1; old2; } > "$work/refword/base/foo.changes"
{ new1; withref | sed 's/reject dirent/refuse dirent/'; old2; } > "$work/refword/foo.changes"
case_ ref-plus-reword 1 "not an exact suffix" --base "$work/refword/base/foo.changes" "$work/refword/foo.changes"

mk rewrap; { old1; old2; } > "$work/rewrap/base/foo.changes"
{ new1; old1 | awk '/separators or$/ { print "  * cramfsck: reject dirent names containing path separators or traversal"; next }
  /^    traversal components\.$/ { print "    components (bsc#1264703)."; next } { print }'; old2; } > "$work/rewrap/foo.changes"
case_ ref-rewrapped 0 "only by added bug/CVE references" --base "$work/rewrap/base/foo.changes" "$work/rewrap/foo.changes"

mk reflow; mkdir -p "$work/reflow/factory"; { old1; old2; } | tee "$work/reflow/factory/foo.changes" > "$work/reflow/base/foo.changes"
{ new1; old1 | sed 's/^  \* cramfsck/    * cramfsck/'; old2; } > "$work/reflow/foo.changes"
case_ old-entry-reindented 1 "not an exact suffix" --rewrap-mine 'Other Person' --released "$work/reflow/factory" \
  --base "$work/reflow/base/foo.changes" "$work/reflow/foo.changes"

# --rewrap-mine: a format-only rewrap of YOUR OWN entry the SR target lacks
# passes (gpsd): every bullet keeps its place, nesting level and words; only line
# breaks, indentation inside a bullet and the marker character at the same level
# move. Another packager's entry, one the target has, or no opt-in: refused.
RW="rewrapped only"; RM=(--rewrap-mine 'Jane Packager')
draft() { entry "Sat Oct 17 08:00:00 UTC 2026" "$JANE" "- Update to 3.27" \
  "  * gpsd: fix a crash when a receiver reports more satellites than" "    the buffer holds" "  * docs updates"; }
redraft() { entry "Sat Oct 17 08:00:00 UTC 2026" "$JANE" "- Update to 3.27" \
  "  + gpsd: fix a crash when a receiver reports more satellites than the buffer holds" "  + docs" "    updates"; }
mk rw; mkdir -p "$work/rw/factory"; { old1; old2; } > "$work/rw/factory/foo.changes"
{ draft; old1; old2; } > "$work/rw/base/foo.changes"; { new1; redraft; old1; old2; } > "$work/rw/foo.changes"
case_ rewrap-unreleased 0 "$RW" "${RM[@]}" --released "$work/rw/factory" --base "$work/rw/base/foo.changes" "$work/rw/foo.changes"
case_ rewrap-without-opt-in 1 "not an exact suffix" --released "$work/rw/factory" --base "$work/rw/base/foo.changes" "$work/rw/foo.changes"
mkdir -p "$work/rw/top"; { redraft; old1; old2; } > "$work/rw/top/foo.changes"
case_ rewrap-unreleased-no-new-entry 0 "$RW" "${RM[@]}" --released "$work/rw/factory" --base "$work/rw/base/foo.changes" "$work/rw/top/foo.changes"
CAT_MODE=404 case_ rewrap-new-package 0 "$RW" "${RM[@]}" --base "$work/rw/base/foo.changes" "$work/rw/foo.changes"
CAT_MODE=err case_ rewrap-factory-unreadable 3 "cannot tell whether openSUSE:Factory" "${RM[@]}" --base "$work/rw/base/foo.changes" "$work/rw/foo.changes"
case_ rewrap-no-rewrap 1 "no rewrap is allowed here" "${RM[@]}" --no-rewrap \
  --released "$work/rw/factory" --base "$work/rw/base/foo.changes" "$work/rw/foo.changes"
IDENTITY_MODE=fail case_ rewrap-identity-fails 3 "cannot tell whether a rewrapped entry is yours" "${RM[@]}" \
  --released "$work/rw/factory" --base "$work/rw/base/foo.changes" "$work/rw/foo.changes"
mkdir -p "$work/rw/word" "$work/rw/head" "$work/rw/both"
{ new1; redraft | sed 's/the buffer holds/the buffer can hold/'; old1; old2; } > "$work/rw/word/foo.changes"
case_ rewrap-plus-word 1 "not an exact suffix" "${RM[@]}" --released "$work/rw/factory" --base "$work/rw/base/foo.changes" "$work/rw/word/foo.changes"
{ new1; redraft | sed 's/^Sat Oct 17 08:00:00/Sat Oct 17 08:00:01/'; old1; old2; } > "$work/rw/head/foo.changes"
case_ rewrap-plus-header 1 "not an exact suffix" "${RM[@]}" --released "$work/rw/factory" --base "$work/rw/base/foo.changes" "$work/rw/head/foo.changes"
{ new1; redraft; old1 | awk '/separators or$/ { print "  * cramfsck: reject dirent names containing path separators or traversal"; next }
  /^    traversal components\.$/ { print "    components."; next } { print }'; old2; } > "$work/rw/both/foo.changes"
case_ rewrap-plus-foreign-rewrap 1 "is not yours" "${RM[@]}" --released "$work/rw/factory" \
  --base "$work/rw/base/foo.changes" "$work/rw/both/foo.changes"
# Another packager's entry, unreleased: never rewrapped, even under --rewrap-mine.
mk rwo; mkdir -p "$work/rwo/factory"; old2 > "$work/rwo/factory/foo.changes"
{ old1; old2; } > "$work/rwo/base/foo.changes"
{ new1; old1 | awk '/separators or$/ { print "  * cramfsck: reject dirent names containing path separators or traversal"; next }
  /^    traversal components\.$/ { print "    components."; next } { print }'; old2; } > "$work/rwo/foo.changes"
case_ rewrap-foreign-entry 1 "is not yours" "${RM[@]}" --released "$work/rwo/factory" --base "$work/rwo/base/foo.changes" "$work/rwo/foo.changes"
mkdir -p "$work/rwo/as-other"; cp "$work/rwo/foo.changes" "$work/rwo/as-other/"
case_ rewrap-foreign-entry-named 1 "is not yours" --rewrap-mine "$OTHER" --released "$work/rwo/factory" \
  --base "$work/rwo/base/foo.changes" "$work/rwo/as-other/foo.changes"
# The structure is the meaning: a bullet moved into a sub-list, two bullets
# merged, or an entry's blank lines and the file's last newline dropped.
own() { entry "Sat Oct 17 08:00:00 UTC 2026" "$JANE" "$@"; }
rws() {   # rws <name> <base entry lines (\n)> <work entry lines (\n)>
  mk "$1"; mkdir -p "$work/$1/factory"; old2 > "$work/$1/factory/foo.changes"
  { own "$2"; old2; } > "$work/$1/base/foo.changes"; { new1; own "$3"; old2; } > "$work/$1/foo.changes"
}
rws rwdemote $'- Update to 1.2:\n  * Fix crash in parser\n- Drop fix-cve.patch, merged upstream' \
  $'- Update to 1.2:\n  * Fix crash in parser\n  * Drop fix-cve.patch, merged upstream'
case_ rewrap-demotes-a-bullet 1 "not an exact suffix" "${RM[@]}" --released "$work/rwdemote/factory" \
  --base "$work/rwdemote/base/foo.changes" "$work/rwdemote/foo.changes"
rws rwmerge $'- Disable tests on s390x\n- Enable LTO' $'- Disable tests on s390x Enable LTO'
case_ rewrap-merges-bullets 1 "not an exact suffix" "${RM[@]}" --released "$work/rwmerge/factory" \
  --base "$work/rwmerge/base/foo.changes" "$work/rwmerge/foo.changes"
rws rwswap $'- Update to 1.2:\n  * Fix crash in parser\n- Drop fix-cve.patch, merged upstream' \
  $'- Update to 1.2:\n  + Fix crash\n    in parser\n- Drop fix-cve.patch,\n  merged upstream'
case_ rewrap-marker-swap-same-level 0 "$RW" "${RM[@]}" --released "$work/rwswap/factory" \
  --base "$work/rwswap/base/foo.changes" "$work/rwswap/foo.changes"
mk rwnl; mkdir -p "$work/rwnl/factory"; : > "$work/rwnl/factory/foo.changes"
own "- x" > "$work/rwnl/base/foo.changes"; { new1; printf '%s\n%s - %s\n- x' "$SEP" "Sat Oct 17 08:00:00 UTC 2026" "$JANE"; } > "$work/rwnl/foo.changes"
case_ rewrap-drops-blank-lines-and-final-newline 1 "not an exact suffix" "${RM[@]}" --released "$work/rwnl/factory" \
  --base "$work/rwnl/base/foo.changes" "$work/rwnl/foo.changes"
mk rwbl; mkdir -p "$work/rwbl/factory"; old2 > "$work/rwbl/factory/foo.changes"
{ own "- x"; old2; } > "$work/rwbl/base/foo.changes"; { new1; own "- x" | sed '$d'; old2; } > "$work/rwbl/foo.changes"
case_ rewrap-drops-blank-line-between-entries 1 "not an exact suffix" "${RM[@]}" --released "$work/rwbl/factory" \
  --base "$work/rwbl/base/foo.changes" "$work/rwbl/foo.changes"

# --squash-mine: the run of your own unreleased entries on top folds into ONE
# new entry; every entry below it stays byte-identical (swift-lang: the first
# attempt rewrote the whole file, the second stacked a 20th entry).
mine() { entry "$1" "$JANE" "$2"; }
run3() { mine "Sun Oct 18 21:42:19 UTC 2026" "- Fix the aarch64 rpmlint gate"
  mine "Sun Oct 18 17:21:04 UTC 2026" "- Strip the installed tree"
  mine "Sat Oct 17 08:00:00 UTC 2026" "- Update to 2.3"; }
one() { mine "Mon Oct 19 10:12:43 UTC 2026" "- Update to 2.3: build fixes for aarch64 and rpmlint"; }
mk squash; mkdir -p "$work/squash/factory"; { old1; old2; } > "$work/squash/factory/foo.changes"
{ run3; old1; old2; } > "$work/squash/base/foo.changes"; { one; old1; old2; } > "$work/squash/foo.changes"
case_ squash-own-run 0 "3 of your unreleased entries folded into one" --squash-mine 'Jane Packager' \
  --released "$work/squash/factory" --base "$work/squash/base/foo.changes" "$work/squash/foo.changes"
mk squashpart; { run3; old1; old2; } > "$work/squashpart/base/foo.changes"
{ one; mine "Sat Oct 17 08:00:00 UTC 2026" "- Update to 2.3"; old1; old2; } > "$work/squashpart/foo.changes"
case_ squash-part-of-run 0 "2 of your unreleased entries folded into one" --squash-mine 'Jane Packager' \
  --released "$work/squash/factory" --base "$work/squashpart/base/foo.changes" "$work/squashpart/foo.changes"
mk squashforeign; { run3; old1; old2; } > "$work/squashforeign/base/foo.changes"; { one; old2; } > "$work/squashforeign/foo.changes"
case_ squash-eats-foreign 1 "is not yours" --squash-mine 'Jane Packager' \
  --released "$work/squash/factory" --base "$work/squashforeign/base/foo.changes" "$work/squashforeign/foo.changes"
mk squashrel; mkdir -p "$work/squashrel/factory"
{ mine "Sat Oct 17 08:00:00 UTC 2026" "- Update to 2.3"; old1; old2; } > "$work/squashrel/factory/foo.changes"
{ run3; old1; old2; } > "$work/squashrel/base/foo.changes"; { one; old1; old2; } > "$work/squashrel/foo.changes"
case_ squash-eats-released 1 "already in openSUSE:Factory" --squash-mine 'Jane Packager' \
  --released "$work/squashrel/factory" --base "$work/squashrel/base/foo.changes" "$work/squashrel/foo.changes"
mk squashedit; { run3; old1; old2; } > "$work/squashedit/base/foo.changes"
{ one; old1 | sed 's/(upstreamed)/(upstream)/'; old2; } > "$work/squashedit/foo.changes"
case_ squash-touches-older 1 "not an exact suffix" --squash-mine 'Jane Packager' \
  --released "$work/squash/factory" --base "$work/squashedit/base/foo.changes" "$work/squashedit/foo.changes"
mk squashother; { run3; old1; old2; } > "$work/squashother/base/foo.changes"
{ entry "Mon Oct 19 10:12:43 UTC 2026" "$OTHER" "- Update to 2.3"; old1; old2; } > "$work/squashother/foo.changes"
case_ squash-new-entry-not-yours 1 "not an exact suffix" --squash-mine 'Jane Packager' \
  --released "$work/squash/factory" --base "$work/squashother/base/foo.changes" "$work/squashother/foo.changes"

# Blank lines at the very end of the committed file may go (geectl refuses a
# .changes that ends in them); nothing else is loosened by it.
TRIM="blank line(s) at the end of the committed .changes trimmed"
tail3() { { old1; old2; echo; echo; } > "$work/$1/base/foo.changes"; }
mk trim; tail3 trim; { new1; old1; old2 | sed '$d'; } > "$work/trim/foo.changes"
case_ trim-eof-blanks 0 "3 $TRIM" --base "$work/trim/base/foo.changes" "$work/trim/foo.changes"
grep -qF "insertion-only" <<<"$(bash "$GUARD" --base "$work/trim/base/foo.changes" "$work/trim/foo.changes" 2>&1)" \
  && pass "trim-eof-blanks: the rest is insertion-only" || fail "trim-eof-blanks: no insertion-only verdict"
mk trimpart; tail3 trimpart; { new1; old1; old2; } > "$work/trimpart/foo.changes"
case_ trim-some-eof-blanks 0 "2 $TRIM" --base "$work/trimpart/base/foo.changes" "$work/trimpart/foo.changes"
mk trimedit; tail3 trimedit; { new1; old1 | sed 's/(upstreamed)/(upstream)/'; old2 | sed '$d'; } > "$work/trimedit/foo.changes"
case_ trim-plus-old-entry-edit 1 "not an exact suffix" --base "$work/trimedit/base/foo.changes" "$work/trimedit/foo.changes"
mk trimmid; tail3 trimmid; { new1; old1 | sed '$d'; old2 | sed '$d'; } > "$work/trimmid/foo.changes"
case_ trim-plus-blank-between-entries 1 "not an exact suffix" --base "$work/trimmid/base/foo.changes" "$work/trimmid/foo.changes"
mk midonly; { old1; old2; } > "$work/midonly/base/foo.changes"; { new1; old1 | sed '$d'; old2; } > "$work/midonly/foo.changes"
case_ blank-between-entries-removed 1 "not an exact suffix" --base "$work/midonly/base/foo.changes" "$work/midonly/foo.changes"
mk lastline; tail3 lastline; { new1; old1; old2 | sed '$d' | sed '$d'; } > "$work/lastline/foo.changes"
case_ trim-plus-last-line-removed 1 "not an exact suffix" --base "$work/lastline/base/foo.changes" "$work/lastline/foo.changes"
mk nonl; tail3 nonl; { new1; old1; old2 | sed '$d'; } | head -c -1 > "$work/nonl/foo.changes"
case_ trim-plus-final-newline-removed 1 "not an exact suffix" --base "$work/nonl/base/foo.changes" "$work/nonl/foo.changes"
# geectl counts whitespace-only lines at the end among the blank ones it refuses
mk wsline; { old1; old2 | sed '$d'; echo '  '; } > "$work/wsline/base/foo.changes"; { new1; old1; old2 | sed '$d'; } > "$work/wsline/foo.changes"
case_ whitespace-only-last-line-removed 0 "1 $TRIM" --base "$work/wsline/base/foo.changes" "$work/wsline/foo.changes"
mk wsmix; { old1; old2; printf ' \t\n\n  '; } > "$work/wsmix/base/foo.changes"; { new1; old1; old2 | sed '$d'; } > "$work/wsmix/foo.changes"
case_ whitespace-and-blank-lines-removed 0 "4 $TRIM" --base "$work/wsmix/base/foo.changes" "$work/wsmix/foo.changes"
mk wsmid; { old1 | sed '$d'; echo '  '; old2; } > "$work/wsmid/base/foo.changes"; { new1; old1 | sed '$d'; old2; } > "$work/wsmid/foo.changes"
case_ whitespace-only-line-between-entries-removed 1 "not an exact suffix" --base "$work/wsmid/base/foo.changes" "$work/wsmid/foo.changes"
# A malformed header in an older entry is repaired, and reported: geectl commit
# refuses the whole file on it. Only the header line may change, only a
# malformed one, and the entry keeps its author and its date.
REP="header repaired: "
cet() { entry "Mon Jan  2 10:00:00 CET 2006" "$OTHER" "- Initial package, version 1.0"; }
utc() { entry "Mon Jan  2 10:00:00 UTC 2006" "$OTHER" "- Initial package, version 1.0"; }
nosep() { printf '%s\nSat Apr 14 2007 %s\n\n- Add a patch\n\n' "$SEP" "$OTHER"; }
rep() { mk "$1"; { old1; nosep; cet; } > "$work/$1/base/foo.changes"; cat > "$work/$1/foo.changes"; }
rep_() { local n=$1 rc=$2 msg=$3; rep "$n"; case_ "$n" "$rc" "$msg" --base "$work/$n/base/foo.changes" "$work/$n/foo.changes"; }
rep_ header-repair-zone 0 "${REP}Mon Jan  2 10:00:00 CET 2006 - $OTHER -> Mon Jan  2 10:00:00 UTC 2006 - $OTHER" < <({ new1; old1; nosep; utc; })
rep_ header-repair-no-new-entry 0 "older entries changed only by repaired malformed headers" < <({ old1; nosep; utc; })
rep_ header-repair-separator-and-time 0 "${REP}Sat Apr 14 2007 $OTHER -> Sat Apr 14 00:00:00 UTC 2007 - $OTHER" < <({ new1; old1; nosep | sed "s/^Sat Apr 14 2007 /Sat Apr 14 00:00:00 UTC 2007 - /"; utc; })
rep_ header-repair-plus-body-edit 1 "not an exact suffix" < <({ new1; old1; nosep; utc | sed 's/version 1.0/version 1.1/'; })
rep_ header-repair-plus-good-header-changed 1 "not an exact suffix" < <({ new1; old1 | sed 's/^Thu Apr 23 06:43:40/Thu Apr 23 06:43:41/'; nosep; utc; })
rep_ well-formed-header-changed 1 "not an exact suffix" < <({ new1; old1 | sed 's/^Thu Apr 23 06:43:40/Thu Apr 23 06:43:41/'; nosep; cet; })
rep_ header-repair-changes-address 1 "not an exact suffix" < <({ new1; old1; nosep; utc | sed 's/other@example.com/else@example.com/'; })
rep_ header-repair-drops-name 1 "not an exact suffix" < <({ new1; old1; nosep; utc | sed 's/Other Person <other@example.com>/<other@example.com>/'; })
rep_ header-repair-changes-date 1 "not an exact suffix" < <({ new1; old1; nosep; utc | sed 's/^Mon Jan  2 10:00:00/Tue Jan  3 10:00:00/'; })
rep_ header-repair-changes-time 1 "not an exact suffix" < <({ new1; old1; nosep; utc | sed 's/^Mon Jan  2 10:00:00/Mon Jan  2 09:00:00/'; })
rep_ header-still-malformed 1 "not an exact suffix" < <({ new1; old1; nosep; cet | sed 's/CET 2006/CEST 2006/'; })
rep_ header-repair-invents-a-time 1 "not an exact suffix" < <({ new1; old1; nosep | sed "s/^Sat Apr 14 2007 /Sat Apr 14 12:00:00 UTC 2007 - /"; utc; })
mk reptrim; { old1; nosep; cet; echo; echo; } > "$work/reptrim/base/foo.changes"; { new1; old1; nosep; utc | sed '$d'; } > "$work/reptrim/foo.changes"
case_ header-repair-plus-eof-trim 0 "3 $TRIM" --base "$work/reptrim/base/foo.changes" "$work/reptrim/foo.changes"
grep -qF "${REP}Mon Jan  2 10:00:00 CET 2006" <<<"$(bash "$GUARD" --base "$work/reptrim/base/foo.changes" "$work/reptrim/foo.changes" 2>&1)" \
  && pass "header-repair-plus-eof-trim: the repair is reported" || fail "header-repair-plus-eof-trim: no repair line"
# A whitespace-only line between a separator and a well-formed header (OBS
# source_validator: "'' is not a date") may be removed; nothing else may change.
BLK="blank line(s) before the header removed: "
H12="Fri Nov 30 10:45:57 UTC 2012 - $OTHER"
gap() { printf '%s\n%b%s\n\n- Fix the build\n\n- Add a patch\n\n' "$SEP" "$1" "$2"; }   # gap <blank lines> <header>
blk_() { local n=$1 rc=$2 msg=$3 b=$4; mk "$n"; { old1; gap "$b" "$H12"; old2; } > "$work/$n/base/foo.changes"
  cat > "$work/$n/foo.changes"; case_ "$n" "$rc" "$msg" --base "$work/$n/base/foo.changes" "$work/$n/foo.changes"; }
blk_ blank-after-separator-removed 0 "${BLK}$H12" '\n' < <({ new1; old1; gap '' "$H12"; old2; })
blk_ blank-after-separator-removed-no-new-entry 0 "older entries changed only by repaired malformed headers" '\n' < <({ old1; gap '' "$H12"; old2; })
blk_ two-blanks-after-separator-removed 0 "${BLK}$H12" ' \t\n\n' < <({ new1; old1; gap '' "$H12"; old2; })
blk_ one-of-two-blanks-removed 1 "not an exact suffix" '\n\n' < <({ new1; old1; gap '\n' "$H12"; old2; })
blk_ blank-removed-plus-header-changed 1 "not an exact suffix" '\n' < <({ new1; old1; gap '' "${H12/10:45:57/10:45:58}"; old2; })
blk_ blank-removed-plus-body-edit 1 "not an exact suffix" '\n' < <({ new1; old1; gap '' "$H12" | sed 's/Fix the build/Fix it/'; old2; })
blk_ blank-removed-plus-blank-between-bullets 1 "not an exact suffix" '\n' < <({ new1; old1; gap '' "$H12" | sed '5d'; old2; })
blk_ blank-between-bullets-removed 1 "not an exact suffix" '' < <({ new1; old1; gap '' "$H12" | sed '5d'; old2; })
blk_ blank-after-header-removed 1 "not an exact suffix" '' < <({ new1; old1; gap '' "$H12" | sed '3d'; old2; })
mk blkbad; { old1; gap '\n' "Fri 30.11.2012 - $OTHER"; old2; } > "$work/blkbad/base/foo.changes"
{ new1; old1; gap '' "Fri 30.11.2012 - $OTHER"; old2; } > "$work/blkbad/foo.changes"
case_ blank-before-unparsable-header-removed 1 "not an exact suffix" --base "$work/blkbad/base/foo.changes" "$work/blkbad/foo.changes"
mk trimamend; mkdir -p "$work/trimamend/factory"; old2 > "$work/trimamend/factory/foo.changes"
{ mine "Sat Oct 17 08:00:00 UTC 2026" "- Update to 2.3"; old1; old2; echo; } > "$work/trimamend/base/foo.changes"
{ mine "Sun Oct 18 10:00:00 UTC 2026" "- Update to 2.3; fix the build"; old1; old2 | sed '$d'; } > "$work/trimamend/foo.changes"
case_ trim-with-amend-top 0 "the top entry is yours" --amend-top 'Jane Packager' \
  --released "$work/trimamend/factory" --base "$work/trimamend/base/foo.changes" "$work/trimamend/foo.changes"
sed -i 's/(upstreamed)/(upstream)/' "$work/trimamend/foo.changes"
case_ trim-with-amend-top-older-edit 1 "not an exact suffix" --amend-top 'Jane Packager' \
  --released "$work/trimamend/factory" --base "$work/trimamend/base/foo.changes" "$work/trimamend/foo.changes"
mk trimsquash; { run3; old1; old2; echo; } > "$work/trimsquash/base/foo.changes"; { one; old1; old2 | sed '$d'; } > "$work/trimsquash/foo.changes"
case_ trim-with-squash-mine 0 "3 of your unreleased entries folded into one" --squash-mine 'Jane Packager' \
  --released "$work/squash/factory" --base "$work/trimsquash/base/foo.changes" "$work/trimsquash/foo.changes"
{ one; old1 | sed '$d'; old2 | sed '$d'; } > "$work/trimsquash/foo.changes"
case_ trim-with-squash-mine-blank-between-entries 1 "not an exact suffix" --squash-mine 'Jane Packager' \
  --released "$work/squash/factory" --base "$work/trimsquash/base/foo.changes" "$work/trimsquash/foo.changes"

echo "---"; [ "$fails" = 0 ] && echo "all changes-guard checks passed" || echo "$fails FAILED"
exit $((fails > 0))
