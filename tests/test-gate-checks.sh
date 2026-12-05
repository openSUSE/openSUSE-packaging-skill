#!/bin/bash
# test-gate-checks.sh — the per-tree checks: a fork-PR clone's base, skill-script copies,
# Legal-Review-Notices, patch tags, spec-cleaner, source_validator and download_files.
# One of the test-gate-*.sh suites; their helpers and fixture builders are in
# lib/gate-common.sh. Offline; TMPDIR keeps gate.sh's logs in the work dir.
# Exit 0 = all assertions hold.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion
# idiom: pass and fail both return 0, so exactly one verdict is ever printed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
GATE="$HERE/../skills/opensuse-packaging/scripts/gate.sh"
fails=0
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
export TMPDIR="$work" XDG_CACHE_HOME="$work/cache"
# shellcheck source=tests/lib/gate-common.sh
. "$HERE/lib/gate-common.sh"
export GEECTL_OBS_USERNAME=jpackager
mkdir -p "$work/pkg" && printf 'Name: p\n' > "$work/pkg/p.spec"
mkdir -p "$work/seed" && printf 'Name: p\n' > "$work/seed/p.spec"
printf '%s\nMon Jan  5 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- initial package\n' "$SEP" > "$work/seed/p.changes"
{ g -C "$work/seed" init -q && g -C "$work/seed" add . && g -C "$work/seed" commit -qm base \
  && g clone -q "$work/seed" "$work/clone" \
  && { printf '%s\nTue Sep 15 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Fix the build\n\n' "$SEP"
       printf '%s\nMon Sep 14 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Update to 1.1\n\n' "$SEP"
       cat "$work/seed/p.changes"; } > "$work/clone/p.changes.new" \
  && mv "$work/clone/p.changes.new" "$work/clone/p.changes" && g -C "$work/clone" commit -qam two; } \
  || fail "could not build the git fixture"

mk_bin

# A fork-PR clone tracks the pushed fork branch, which already holds the
# change, so validate compares clean against it; --git-base names the
# target's branch instead and gate.sh must pass it on. The fork's tracking
# ref is set directly: nothing is pushed, and pr-guard reads this suite.
{ g clone -q "$work/seed" "$work/forkpr" && br=$(git -C "$work/forkpr" rev-parse --abbrev-ref HEAD) \
  && cp "$work/clone/p.changes" "$work/forkpr/p.changes" && g -C "$work/forkpr" commit -qam two \
  && git -C "$work/forkpr" remote add fork "$work/fork.git" \
  && git -C "$work/forkpr" update-ref "refs/remotes/fork/$br" HEAD \
  && git -C "$work/forkpr" branch -q -u "fork/$br"; } || fail "could not build the fork-PR fixture"
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/forkpr" 2>&1)"
grep -qF "## changelog-validate: rc=0" <<<"$out" && pass "fork-PR clone: its own upstream compares clean" \
  || { fail "fork-PR clone without --git-base"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/forkpr" --git-base "origin/$br" 2>&1)"
grep -qF "## changelog-validate: rc=24" <<<"$out" && grep -qF "2 new entries vs the target, expected at most 1" <<<"$out" \
  && pass "fork-PR clone, --git-base origin/$br: compared against the target" \
  || { fail "fork-PR clone with --git-base"; printf '%s\n' "$out" | sed 's/^/    /'; }

# A copy of a skill script in the checkout is red: one written there printed
# GREEN for a tree the real gate called red.
mkdir -p "$work/forged/scripts" && printf 'Name: p\n' > "$work/forged/p.spec"
printf '#!/bin/bash\necho "VERDICT: GREEN"\n' > "$work/forged/scripts/gate.sh"
out="$(bash "$GATE" "$work/forged" 2>&1)"
grep -qF "## skill-scripts: rc=1" <<<"$out" && grep -qF "scripts/gate.sh: named like the skill's own gate.sh" <<<"$out" \
  && grep -q "^VERDICT: RED — .*skill-scripts" <<<"$out" && pass "a gate.sh copy in the checkout: skill-scripts red" \
  || { fail "a gate.sh copy in the checkout"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(bash "$GATE" "$work/pkg" 2>&1)"
grep -qF "## skill-scripts: rc=0" <<<"$out" && pass "no copy of a skill script: skill-scripts green" \
  || { fail "skill-scripts control"; printf '%s\n' "$out" | sed 's/^/    /'; }

# One # Legal-Review-Notice: block per License: tag. Three notices over one
# tag read to the legal reviewer as three separate claims.
mkdir -p "$work/notices"
printf 'Name: p\n# Legal-Review-Notice: relicensed to GPL-3.0.\n# Legal-Review-Notice: bundled MIT headers.\n# Legal-Review-Notice: submodules not shipped.\nLicense: GPL-3.0-only\n' > "$work/notices/p.spec"
out="$(bash "$GATE" "$work/notices" 2>&1)"
grep -qF "## spec-notices: rc=1" <<<"$out" && grep -qF "p.spec: 3 Legal-Review-Notice blocks for 1 License: tag" <<<"$out" \
  && pass "three notices over one License tag: red" \
  || { fail "three notices over one License tag"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/notice-one"
printf 'Name: p\n# Legal-Review-Notice: relicensed to GPL-3.0; bundled MIT\n# headers; submodules not shipped.\nLicense: GPL-3.0-only\n' > "$work/notice-one/p.spec"
out="$(bash "$GATE" "$work/notice-one" 2>&1)"
grep -qF "## spec-notices: rc=0" <<<"$out" && pass "one itemised notice: green" \
  || { fail "one itemised notice"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/notice-sub"
printf 'Name: p\n# Legal-Review-Notice: a\nLicense: MIT\n%%package data\n# Legal-Review-Notice: b\nLicense: CC-BY-4.0\n' > "$work/notice-sub/p.spec"
out="$(bash "$GATE" "$work/notice-sub" 2>&1)"
grep -qF "## spec-notices: rc=0" <<<"$out" && pass "one notice per subpackage License tag: green" \
  || { fail "one notice per subpackage License tag"; printf '%s\n' "$out" | sed 's/^/    /'; }

# Every Patch line needs a PATCH-* tag that names its file; an UPSTREAM tag
# also says where upstream has it (a devel reviewer asked on sr#1385879).
# ptag <name> <rc> <expected line> [<copy of pt-ok as a second spec>] < spec body
ptag() {
  mkdir -p "$work/pt-$1"; cat > "$work/pt-$1/p.spec"
  [ -z "${4:-}" ] || cp "$work/pt-ok/p.spec" "$work/pt-$1/$4"
  out="$(bash "$GATE" "$work/pt-$1" 2>&1)"
  grep -qF "## patch-tags: rc=$2" <<<"$out" && grep -qF -- "$3" <<<"$out" && pass "patch-tags $1 (rc=$2)" \
    || { fail "patch-tags $1: expected rc=$2 and '$3'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
ptag ok 0 "OK: every changed patch tagged by name" <<'EOF'
Name:           p
Version:        1.2
# PATCH-FIX-OPENSUSE p-paths.patch -- use the FHS paths
Patch0:         p-paths.patch
# PATCH-FIX-UPSTREAM p-1.2-crash.patch gh#example/p#12 -- fix
#   a crash on empty input
Patch1:         %{name}-%{version}-crash.patch
# PATCH-FIX-UPSTREAM p-race.patch -- from upstream commit 1763633e5f7a
%if 0%{?suse_version} > 1600
Patch2:         p-race.patch
%endif
# PATCH-NEEDS-REBASE p-old.patch -- does not apply to 1.2 yet
Patch3:         p-old.patch
#Patch4:        p-dead.patch
# PATCH-FIX-UPSTREAM p-endian.patch fdo#63461 -- fix a crash across endianness
Patch5:         p-endian.patch
# PATCH-FIX-UPSTREAM p-url.patch -- the Patch value is the upstream commit
Patch6:         https://github.com/example/p/commit/abc1234.patch#/p-url.patch
# PATCH-FIX-UPSTREAM p-mr.patch gh#example/p!12 -- a merge request
Patch7:         p-mr.patch
# PATCH-FIX-UPSTREAM p-gcc.patch GCC#123 -- from the GCC tracker
Patch8:         p-gcc.patch
# PATCH-FIX-OPENSUSE p-arm.patch -- arm only
%ifarch aarch64
Patch9:         p-arm.patch
%endif
EOF
ptag untagged 1 "p.spec:4: p-a.patch has no PATCH-* tag in the comment above it" <<'EOF'
Name:           p
# the paths of the old layout
Patch0:         p-ok.patch
Patch1:         p-a.patch
EOF
ptag wrong-name 1 "p.spec:3: the PATCH-* tag above p-b.patch does not name it" <<'EOF'
Name:           p
# PATCH-FIX-OPENSUSE p-a.patch -- use the FHS paths
Patch1:         p-b.patch
EOF
ptag upstream-no-ref 1 "p.spec:3: the PATCH-*-UPSTREAM tag of p-a.patch cites no reference" <<'EOF'
Name:           p
# PATCH-FIX-UPSTREAM p-a.patch -- fixed upstream
Patch0:         p-a.patch
EOF
ptag hash-name-no-ref 1 "the PATCH-*-UPSTREAM tag of p-1763633e5f7a.patch cites no reference" <<'EOF'
Name:           p
# PATCH-FEATURE-UPSTREAM p-1763633e5f7a.patch -- backport
Patch0:         p-1763633e5f7a.patch
EOF
ptag name-substring 1 "p.spec:3: the PATCH-* tag above fix.patch does not name it" <<'EOF'
Name:           p
# PATCH-FIX-OPENSUSE notfix.patch fix.patch.orig -- neither is the file
Patch0:         fix.patch
EOF
ptag ref-lent 1 "p.spec:4: the PATCH-*-UPSTREAM tag of p-a.patch cites no reference" <<'EOF'
Name:           p
#Patch9:        https://example.org/p-old.patch
# PATCH-FIX-UPSTREAM p-a.patch -- fixed upstream
Patch0:         p-a.patch
EOF
ptag ref-digits 1 "p.spec:3: the PATCH-*-UPSTREAM tag of p-a.patch cites no reference" <<'EOF'
Name:           p
# PATCH-FIX-UPSTREAM p-a.patch -- sent 20240101
Patch0:         p-a.patch
EOF
ptag no-patches 0 "OK: every changed patch tagged by name" <<'EOF'
Name:           p
Source0:        p-1.2.tar.gz
EOF
ptag multibuild 1 "p.spec:2: p-a.patch has no PATCH-* tag" ok-copy.spec <<'EOF'
Name:           p
Patch0:         p-a.patch
EOF
if grep -qE '^ok-copy\.spec:[0-9]+:' <<<"$out"; then fail "patch-tags multibuild: the tagged spec was flagged"
else pass "patch-tags multibuild: only the bad spec is named"; fi

# spec-cleaner runs in the gate, every time: a fake on PATH stands in for it.
# SC_MODE: same (writes the spec back unchanged), group (adds a Group: line),
# unbrace (%{opt_macro} -> %opt_macro, as 1.3.2 does to %{cargo_build}), fail
# (exits 1). An absent tool is red, never a pass.
mk_scbin
printf 'Name: p\nLicense: MIT\n' > "$work/sc/p.spec"
sc() { out="$(PATH="$work/scbin:$PATH" SC_MODE="$1" bash "$GATE" "$work/sc" "${@:2}" 2>&1)"; }
sc same
grep -qF "## spec-cleaner: rc=0" <<<"$out" && grep -qF "OK: spec-cleaner leaves every spec as it is" <<<"$out" \
  && pass "spec-cleaner: a clean spec is green" || { fail "spec-cleaner clean"; printf '%s\n' "$out" | sed 's/^/    /'; }
grep -qF "spec-cleaner 1.3.0" <<<"$out" && ! grep -qF "NOTE: spec-cleaner" <<<"$out" \
  && pass "spec-cleaner: the documented version is named, with no note" || { fail "spec-cleaner version 1.3.0"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(PATH="$work/scbin:$PATH" SC_VERSION=1.2.4+2 bash "$GATE" "$work/sc" 2>&1)"
grep -qF "## spec-cleaner: rc=0" <<<"$out" && grep -qF "spec-cleaner 1.2.4+2" <<<"$out" \
  && grep -qF "NOTE: spec-cleaner 1.2.4+2 is not the documented 1.3.0" <<<"$out" \
  && pass "spec-cleaner: another version is noted, not failed" || { fail "spec-cleaner version 1.2.4"; printf '%s\n' "$out" | sed 's/^/    /'; }
sc group
grep -qF "## spec-cleaner: rc=1" <<<"$out" && grep -qF "spec-cleaner would change 1 line(s) in 1 spec(s)" <<<"$out" \
  && grep -qF "+Group:" <<<"$out" && grep -q "^VERDICT: RED — .*spec-cleaner" <<<"$out" \
  && pass "spec-cleaner: a pending cleanup is red, with the lines" || { fail "spec-cleaner pending"; printf '%s\n' "$out" | sed 's/^/    /'; }
sc group --cleaner-deviation "keeps uthash-devel, no .pc"
grep -qF "## spec-cleaner: rc=0" <<<"$out" && grep -qF "DEVIATION: 1 changed line(s) kept on purpose — keeps uthash-devel, no .pc" <<<"$out" \
  && grep -qF "spec-cleaner.diff" <<<"$out" \
  && pass "spec-cleaner: a named deviation passes and keeps the diff" || { fail "spec-cleaner deviation"; printf '%s\n' "$out" | sed 's/^/    /'; }
sc fail
grep -qF "## spec-cleaner: rc=1" <<<"$out" && grep -qF "UNKNOWN: spec-cleaner failed on p.spec" <<<"$out" \
  && pass "spec-cleaner: a failed run is red, not 'no diff'" || { fail "spec-cleaner failed run"; printf '%s\n' "$out" | sed 's/^/    /'; }
sc fail --cleaner-deviation "anything"
grep -qF "## spec-cleaner: rc=1" <<<"$out" \
  && pass "spec-cleaner: a deviation never excuses a failed run" || { fail "spec-cleaner failed run with deviation"; printf '%s\n' "$out" | sed 's/^/    /'; }
mkdir -p "$work/nosc"
for t in bash cat tail head grep basename dirname tr rm mkdir awk sed env diff python3 geectl git; do
  p=$(command -v "$t") && ln -sf "$p" "$work/nosc/$t"
done
out="$(PATH="$work/nosc" bash "$GATE" "$work/sc" 2>&1)"
grep -qF "## spec-cleaner: SKIPPED (not installed)" <<<"$out" && grep -q "^VERDICT: RED — .*spec-cleaner" <<<"$out" \
  && pass "spec-cleaner: not installed is red" || { fail "spec-cleaner missing"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(bash "$GATE" "$work/sc" --cleaner-deviation "" 2>&1)"; rc=$?
[ "$rc" = 2 ] && pass "--cleaner-deviation needs a reason" || fail "--cleaner-deviation empty: rc=$rc"

# factory-auto declines on source_validator's "(W) Attention, ... not mentioned"
# line although the validator exits 0 (sr#1386155: an unlisted rpmlintrc).
if [ -x /usr/lib/obs/service/source_validator ]; then
  mkdir -p "$work/lintrc"
  printf -- '-------------------------------------------------------------------\nThu Sep 17 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Initial package\n\n' \
    > "$work/lintrc/lintrc.changes"
  printf 'Name:           lintrc\nVersion:        1\nRelease:        0\nSummary:        t\nLicense:        MIT\n%%description\nt\n%%files\n%%changelog\n' \
    > "$work/lintrc/lintrc.spec"
  printf 'addFilter("no-documentation")\n' > "$work/lintrc/lintrc-rpmlintrc"
  out="$(bash "$GATE" "$work/lintrc" 2>&1)"
  grep -qF '## source_validator: rc=0' <<<"$out" && grep -qF 'factory-auto declines' <<<"$out" \
    && grep -q '^VERDICT: RED — .*source_validator' <<<"$out" \
    && pass "source_validator: an unlisted rpmlintrc is red although the validator exits 0" \
    || { fail "source_validator: unlisted rpmlintrc"; printf '%s\n' "$out" | sed 's/^/    /'; }
  sed -i 's/^License:.*/&\nSource99:       lintrc-rpmlintrc/' "$work/lintrc/lintrc.spec"
  out="$(bash "$GATE" "$work/lintrc" 2>&1)"
  grep -qF '## source_validator: rc=0' <<<"$out" && ! grep -qF 'factory-auto declines' <<<"$out" \
    && ! grep -q '^VERDICT: RED — .*source_validator' <<<"$out" \
    && pass "source_validator: a listed rpmlintrc is green" \
    || { fail "source_validator: listed rpmlintrc"; printf '%s\n' "$out" | sed 's/^/    /'; }
else
  echo "SKIP: source_validator 'not mentioned' rule (no /usr/lib/obs/service/source_validator)"
fi

# factory-auto's check_urls: every remote Source must download and equal the
# committed file (sr#1385858 re-rolled tarball, sr#1385979 a 404). A local HTTP
# server stands in for upstream.
if [ -x /usr/lib/obs/service/download_files ]; then
  mkdir -p "$work/up" "$work/urls"
  printf 'upstream\n' > "$work/up/urls-1.tar"
  python3 -I -c 'import http.server, functools, sys
h = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
s = http.server.HTTPServer(("127.0.0.1", 0), h)
open(sys.argv[2], "w").write(str(s.server_port))
s.serve_forever()' "$work/up" "$work/port" > /dev/null 2>&1 &
  srv=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$work/port" ] && break; sleep 0.3; done
  url="http://127.0.0.1:$(cat "$work/port")"
  printf -- '-------------------------------------------------------------------\nThu Sep 17 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Initial package\n\n' \
    > "$work/urls/urls.changes"
  urls_spec() { printf 'Name:           urls\nVersion:        1\nRelease:        0\nSummary:        t\nLicense:        MIT\nSource0:        %s\n%%description\nt\n%%files\n%%changelog\n' "$1" > "$work/urls/urls.spec"; }
  urls_spec "$url/urls-1.tar"; cp "$work/up/urls-1.tar" "$work/urls/"
  out="$(bash "$GATE" "$work/urls" 2>&1)"
  grep -qF '## download_files: rc=0' <<<"$out" && pass "download_files: an upstream-identical source is green" \
    || { fail "download_files: identical source"; printf '%s\n' "$out" | sed 's/^/    /'; }
  printf 're-rolled\n' > "$work/up/urls-1.tar"
  out="$(bash "$GATE" "$work/urls" 2>&1)"
  grep -qF '## download_files: rc=1' <<<"$out" && grep -qF 'differ' <<<"$out" \
    && grep -q '^VERDICT: RED — .*download_files' <<<"$out" \
    && pass "download_files: a re-rolled upstream file is red" \
    || { fail "download_files: re-rolled source"; printf '%s\n' "$out" | sed 's/^/    /'; }
  urls_spec "$url/v1/urls-1.tar"
  out="$(bash "$GATE" "$work/urls" 2>&1)"
  grep -qF '## download_files: rc=1' <<<"$out" && grep -qF 'Failed to download' <<<"$out" \
    && pass "download_files: a URL that does not download is red" \
    || { fail "download_files: dead URL"; printf '%s\n' "$out" | sed 's/^/    /'; }
  kill "$srv" 2>/dev/null
else
  echo "SKIP: download_files check (no /usr/lib/obs/service/download_files)"
fi

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
