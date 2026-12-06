#!/bin/bash
# test-gate-parse-surface.sh — the checkout is no module path, parse-surface lists parse-time code,
# and every rpm parse runs in the sandbox.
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
mk_unbw
mk_obs
mk_scbin

# The checkout is no module path: gate.sh's Python runs isolated, so a module named
# like one it imports, planted beside the spec, never runs. Nor is a __pycache__ of
# the skill's scripts/ read or written, by gate.sh or by a Python script run directly.
cp -r "${GATE%/*}" "$work/skill-copy"; rm -rf "$work/skill-copy/__pycache__"
co "$work/t-plant" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
for m in calendar json; do printf 'open("%s", "w")\n' "$work/planted-ran" > "$work/t-plant/$m.py"; done
out="$(OBS=$O HOME="$work/home" PATH="$work/obin:$PATH" bash "$work/skill-copy/gate.sh" "$work/t-plant" 2>&1)"
grep -q '^## changes-range' <<<"$out" && [ ! -e "$work/planted-ran" ] \
  && pass "a calendar.py or json.py in the checkout does not run under gate.sh" \
  || { fail "a module planted in the checkout ran under gate.sh"; printf '%s\n' "$out" | sed 's/^/    /'; }
python3 "$work/skill-copy/sr-status.py" --help >/dev/null 2>&1
[ ! -e "$work/skill-copy/__pycache__" ] && pass "no __pycache__ in the skill's scripts/ after gate.sh and its Python scripts ran" \
  || fail "the skill's scripts/ got a __pycache__: $(find "$work/skill-copy/__pycache__" -type f -printf '%f ' | head -c 200)"

# parse-surface lists the parse-time code (%(, %{lua:, %{expand:, %include,
# %{load:, %%) a spec adds over openSUSE:Factory/<pkg>'s, as information: it is
# never red, and the spec is parsed whatever it finds. The fake geectl serves
# Factory and logs each call to $GEO_LOG; in psbin a fake rpmspec records each
# call. gate.sh runs bwrap from /usr/bin alone, so copies of the scripts whose
# gate.sh names another path stand in for a host without bwrap and for a bwrap
# that fails; without a sandbox the parse runs here, where the fake rpmspec is seen.
mkdir -p "$work/psbin" "$work/pxbin"
# shellcheck disable=SC2016  # the stubs' own $ expressions, expanded when they run
{ printf '#!/bin/bash\necho "$*" >> "$PS_CALLS"\nfor a; do f=$a; done; cat "$f"\n' > "$work/psbin/rpmspec"
  printf '#!/bin/sh\necho "bwrap: No permissions to create a new namespace, likely because the kernel does not allow non-privileged user namespaces." >&2\nexit 1\n' > "$work/psbin/bwrap"
  printf '#!/bin/sh\necho "bwrap: Can'"'"'t create file at /x: Resource temporarily unavailable" >&2\nexit 1\n' > "$work/psbin/bwrap-bad"
  printf '#!/bin/bash\necho "$*" >> "$PS_GEECTL"\nexit 1\n' > "$work/pxbin/geectl"; }
chmod +x "$work/psbin/rpmspec" "$work/psbin/bwrap" "$work/psbin/bwrap-bad" "$work/pxbin/geectl"
gcopy nobw "$work/no-such/bwrap"; gcopy nsbw "$work/psbin/bwrap"; gcopy badbw "$work/psbin/bwrap-bad"
ps_() {   # ps_ <dir>: unsandboxed, through the copy that finds no bwrap; the one argument keeps pr-guard from asking
  rm -f "$work/ps-calls" "$work/ps-a"
  out="$(OBS=$O HOME="$work/home" PS_CALLS="$work/ps-calls" GEO_LOG="$work/ps-a" \
    PATH="$work/psbin:$work/scbin:$work/obin:$PATH" SC_MODE=same bash "${PSGATE:-$work/sk-nobw/gate.sh}" "$1" 2>&1)"; rc=$?
}
psdir() {   # psdir <case> <pkg> < spec: a checkout of <pkg> (no .osc) holding that spec
  rm -rf "$work/ps-$1"; mkdir -p "$work/ps-$1/$2"; cat > "$work/ps-$1/$2/$2.spec"
}
advisory() {   # advisory <name> <expected line>: listed, never red, and the spec parsed anyway
  grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qF -- "$2" <<<"$out" && [ -s "$work/ps-calls" ] \
    && ! grep -q "^VERDICT: RED — .*parse-surface" <<<"$out" && ! grep -qF "SKIPPED (parse-surface" <<<"$out" \
    && pass "$1: listed, not red, and the spec parsed" \
    || { fail "$1: expected an advisory listing '$2'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
cat <<'EOF' | put openSUSE:Factory/bar bar.spec
Name:           bar
Version:        1.0
Source1:        bar.inc
%global commit 0123abcd
%global short %(c=%{commit}; echo ${c:0:7})
%include %{SOURCE1}
EOF
printf '%%define bar_x 1\n' | put openSUSE:Factory/bar bar.inc
psbar() {   # psbar <case>: a checkout of bar holding Factory's spec and bar.inc, then each line of stdin
  { cat "$O/openSUSE:Factory/bar/bar.spec"; cat; } | psdir "$1" bar; cp "$O/openSUSE:Factory/bar/bar.inc" "$work/ps-$1/bar/"
}
# parse-surface's OK line goes on to say how the parse runs: through ps_, unsandboxed.
PSOK='OK: no new parse-time construct found against openSUSE:Factory/bar (a text heuristic;'
psbar same < /dev/null
ps_ "$work/ps-same/bar"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qF "$PSOK the parse runs unsandboxed here (bwrap is not installed))" <<<"$out" \
  && [ -s "$work/ps-calls" ] && pass "parse-identical-to-factory: green, and the spec is parsed" \
  || { fail "parse-identical-to-factory"; printf '%s\n' "$out" | sed 's/^/    /'; }
grep -qF 'remote list-files openSUSE:Factory bar' "$work/ps-a" 2>/dev/null \
  && pass "parse-surface asks openSUSE's OBS for Factory's copy, whatever the checkout names" \
  || { fail "parse-surface Factory lookup"; sed 's/^/    /' "$work/ps-a" 2>/dev/null; }
sed -i 's/^%global commit 0123abcd$/%global commit 4567cdef/' "$work/ps-same/bar/bar.spec"
ps_ "$work/ps-same/bar"
grep -qF "$PSOK the parse runs unsandboxed here (bwrap is not installed))" <<<"$out" \
  && pass "parse-plain-value: a new commit hash in a macro Factory's shell line uses lists nothing" \
  || { fail "parse-plain-value"; printf '%s\n' "$out" | sed 's/^/    /'; }
sed -i 's/^%global commit 4567cdef$/%global commit x;id;/' "$work/ps-same/bar/bar.spec"
ps_ "$work/ps-same/bar"
# shellcheck disable=SC2016  # spec text, not shell
advisory parse-macro-injected 'bar.spec:5: %global short %(c=%{commit}; echo ${c:0:7}) — shell: uses %commit, defined anew'
grep -qF "note: 1 construct(s) of parse-time code openSUSE:Factory/bar lacks verbatim" <<<"$out" \
  && pass "parse-macro-injected: says it is information for the review" || fail "parse-macro-injected: the note"
printf '%%global stamp %%(date +%%%%s)\n' | psbar shell
ps_ "$work/ps-shell/bar"
advisory parse-added-shell 'bar.spec:7: %global stamp %(date +%%s) — shell, %%: new'
printf '%%global o (\n%%define bar_y %%{expand:%%%%%%{o}id)}\n' | psbar expand
ps_ "$work/ps-expand/bar"
advisory parse-expand-indirection 'bar.spec:8: %define bar_y %{expand:%%%{o}id)} — expand, %%: new'
printf '%%{lua:\n  print("x")\n}\n' | psbar lua
ps_ "$work/ps-lua/bar"
advisory parse-lua 'bar.spec:7: %{lua: (+2 lines) — lua: new'
grep -qxF '      print("x")' <<<"$out" && pass "parse-lua: the block's body is listed too" || fail "parse-lua: the body"
psbar include < /dev/null; printf '%%define bar_x %%(id)\n' > "$work/ps-include/bar/bar.inc"
ps_ "$work/ps-include/bar"
advisory parse-include-target-changed 'bar.inc:1: %define bar_x %(id) — shell: new'
psbar include-tags < /dev/null; printf 'Source1000: https://registry.example/a-1.tgz\n' > "$work/ps-include-tags/bar/bar.inc"
ps_ "$work/ps-include-tags/bar"
grep -qF "$PSOK the parse runs unsandboxed here (bwrap is not installed))" <<<"$out" \
  && pass "parse-include-tags-only: an included file that changed without a construct lists nothing" \
  || { fail "parse-include-tags-only"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A scan that stopped short says so and never claims the rest verbatim: an
# include chain past depth 8 through files Factory has unchanged.
psbar deep < /dev/null; printf '%%include bar-i1.inc\n' >> "$work/ps-deep/bar/bar.spec"
for i in $(seq 1 10); do printf '%%include bar-i%d.inc\n' $((i + 1)) | tee "$work/ps-deep/bar/bar-i$i.inc" | put openSUSE:Factory/bar "bar-i$i.inc"; done
printf '%%define bar_d 1\n' | tee "$work/ps-deep/bar/bar-i11.inc" | put openSUSE:Factory/bar bar-i11.inc
ps_ "$work/ps-deep/bar"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qF "incomplete: an %include past depth 8 was not read" <<<"$out" \
  && grep -qF "note: the comparison with openSUSE:Factory/bar is incomplete" <<<"$out" \
  && ! grep -qF "$PSOK" <<<"$out" \
  && pass "parse-incomplete: a scan stopped by a cap says so, no OK line" \
  || { fail "parse-incomplete"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$O"/openSUSE:Factory/bar/bar-i*.inc
printf 'Name: zork\n%%define zork_v %%(echo 1)\n' | psdir new zork
ps_ "$work/ps-new/zork"
advisory parse-not-in-factory 'zork.spec:2: %define zork_v %(echo 1) — shell: new'
grep -qF "note: openSUSE:Factory/zork does not exist: every construct counts as new" <<<"$out" \
  && pass "parse-not-in-factory: says Factory lacks the package" || fail "parse-not-in-factory: the note"
touch "$O/fail-list"
ps_ "$work/ps-same/bar"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qF "note: no comparison with openSUSE:Factory/bar: cannot list it" <<<"$out" \
  && [ -s "$work/ps-calls" ] && ! grep -q "^VERDICT: RED — .*parse-surface" <<<"$out" \
  && pass "parse-base-fetch-fails: says the comparison was not possible, not red" \
  || { fail "parse-base-fetch-fails"; printf '%s\n' "$out" | sed 's/^/    /'; }
rm -f "$O/fail-list"
# A tree without a construct needs no base: no lookup of Factory at all.
rm -f "$work/ps-geectl"; printf 'Name: qux\nVersion: 1\n' | psdir plain qux
out="$(PS_GEECTL="$work/ps-geectl" PATH="$work/pxbin:$PATH" bash "$GATE" "$work/ps-plain/qux" 2>&1)"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qxF "OK: no spec holds a parse-time construct the text scan can see" <<<"$out" \
  && ! grep -qF "openSUSE:Factory qux" "$work/ps-geectl" 2>/dev/null \
  && pass "parse-no-construct: green without a lookup" || { fail "parse-no-construct"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A spec past the scan's 8 MiB is not read, so nothing says it holds no construct:
# the incomplete: line, never the OK line.
python3 -I -c 'import sys; sys.stdout.write("Name: huge\nVersion: 1\n%global y %(id)\n" + "# padding line of a spec past the cap\n" * 250000)' | psdir huge huge
ps_ "$work/ps-huge/huge"
grep -qF "## parse-surface: rc=0" <<<"$out" && grep -qxF "incomplete: a file past 8 MiB was not read: huge.spec" <<<"$out" \
  && ! grep -qF "OK: no spec holds" <<<"$out" \
  && pass "parse-huge-spec: a spec past 8 MiB is incomplete, no OK line" || { fail "parse-huge-spec"; printf '%s\n' "$out" | grep -A4 '## parse-surface' | sed 's/^/    /'; }
out="$(bash "$GATE" "$work/ps-plain/qux" --no-such-option 2>&1)"; rc=$?
[ "$rc" = 2 ] && grep -qF -- "unknown option --no-such-option" <<<"$out" && ! grep -q '^## ' <<<"$out" \
  && pass "an unknown option: usage, no gate ran" || fail "an unknown option: rc=$rc"

# Every rpm parse runs in the sandbox %prep uses where /usr/bin/bwrap starts. Without
# bwrap, or where it is denied user namespaces (the container), the spec parses as
# before and one line says so, never red; any other bwrap failure is red, nothing
# parses, and %prep does not run.
ps_ "$work/ps-same/bar"
grep -qF "note: no sandbox here (bwrap is not installed): the specs parse unsandboxed" <<<"$out" \
  && grep -qF "## rpmspec: rc=0" <<<"$out" && [ -s "$work/ps-calls" ] \
  && pass "sandbox-not-installed: the spec parses unsandboxed and says so" \
  || { fail "sandbox-not-installed"; printf '%s\n' "$out" | sed 's/^/    /'; }
PSGATE="$work/sk-nsbw/gate.sh" ps_ "$work/ps-same/bar"
grep -qF "note: no sandbox here (bwrap: No permissions to create a new namespace, likely because" <<<"$out" \
  && grep -qF "## rpmspec: rc=0" <<<"$out" && [ -s "$work/ps-calls" ] \
  && pass "sandbox-no-userns: the spec parses unsandboxed and says so" \
  || { fail "sandbox-no-userns"; printf '%s\n' "$out" | sed 's/^/    /'; }
PSGATE="$work/sk-badbw/gate.sh" ps_ "$work/ps-same/bar"
grep -qF "## rpmspec: rc=1" <<<"$out" && grep -qF "RED: the sandbox does not start (bwrap: Can't create file at /x" <<<"$out" \
  && [ ! -s "$work/ps-calls" ] && grep -q "^VERDICT: RED — .*rpmspec.*prep" <<<"$out" \
  && pass "sandbox-broken: another bwrap failure is red and nothing parses" \
  || { fail "sandbox-broken"; printf '%s\n' "$out" | sed 's/^/    /'; }
# parse-surface runs before the parses, and its OK line says how they run.
psbar ok < /dev/null
while IFS='|' read -r name says; do
  PSGATE="$work/sk-$name/gate.sh" ps_ "$work/ps-ok/bar" < /dev/null
  grep -qF "$PSOK $says" <<<"$out" && pass "sandbox-$name: the parse-surface OK line says ${says%% (*}" \
    || { fail "sandbox-$name: the parse-surface OK line"; printf '%s\n' "$out" | grep -F -A3 '## parse-surface' | sed 's/^/    /'; }
done <<'EOF'
nsbw|the parse runs unsandboxed here (bwrap: No permissions to create a new namespace, likely because
badbw|nothing parses: the sandbox does not start (bwrap: Can't create file at /x
EOF
# Which bwrap failures fall back, taken from bubblewrap 0.11.2's messages
# (strings /usr/bin/bwrap): no user namespaces (EINVAL; EPERM, also in the older
# "creating" wording), none left (ENOSPC, user.max_user_namespaces=0), or a
# container refusing a uid map, /proc, lo or a slave /. Any other failure, the
# generic clone failure among them, is red and parses nothing.
bwstub() {   # bwstub <name> <message>: a copy of the scripts whose bwrap prints that and fails
  printf '#!/bin/sh\necho "%s" >&2\nexit 1\n' "$2" > "$work/psbin/bw-$1"; chmod +x "$work/psbin/bw-$1"
  gcopy "bw-$1" "$work/psbin/bw-$1"
}
bwstub eagain 'bwrap: Creating new namespace failed: Resource temporarily unavailable'
PSGATE="$work/sk-bw-eagain/gate.sh" ps_ "$work/ps-same/bar" < /dev/null
grep -qF "## rpmspec: rc=1" <<<"$out" \
  && grep -qF "RED: the sandbox does not start (bwrap: Creating new namespace failed: Resource temporarily unavailable)" <<<"$out" \
  && [ ! -s "$work/ps-calls" ] && grep -q "^VERDICT: RED — .*rpmspec.*prep" <<<"$out" \
  && pass "sandbox-clone-failed: bwrap's generic clone failure is red and nothing parses" \
  || { fail "sandbox-clone-failed"; printf '%s\n' "$out" | sed 's/^/    /'; }
# A denial counts only as bwrap's own line, and a container step only with EPERM
# or EACCES: the uid map failing otherwise, or the words further into a line, are red.
while IFS='|' read -r name msg; do
  bwstub "$name" "$msg"
  PSGATE="$work/sk-bw-$name/gate.sh" ps_ "$work/ps-same/bar" < /dev/null
  grep -qF "## rpmspec: rc=1" <<<"$out" && grep -qF "RED: the sandbox does not start ($msg)" <<<"$out" \
    && [ ! -s "$work/ps-calls" ] && grep -q "^VERDICT: RED — .*rpmspec.*prep" <<<"$out" \
    && pass "sandbox-red-$name: red, no fallback" || { fail "sandbox-red-$name"; printf '%s\n' "$out" | sed 's/^/    /'; }
done <<'EOF'
uidmap-emfile|bwrap: setting up uid map: Too many open files
not-line-start|prefix bwrap: No permissions to create a new namespace
EOF
while IFS='|' read -r name msg; do
  bwstub "$name" "$msg"
  PSGATE="$work/sk-bw-$name/gate.sh" ps_ "$work/ps-same/bar" < /dev/null
  grep -qF "note: no sandbox here ($msg): the specs parse unsandboxed" <<<"$out" \
    && grep -qF "## rpmspec: rc=0" <<<"$out" && [ -s "$work/ps-calls" ] \
    && pass "sandbox-fallback-$name: falls back, says so" || { fail "sandbox-fallback-$name"; printf '%s\n' "$out" | sed 's/^/    /'; }
done <<'EOF'
einval|bwrap: Creating new namespace failed, likely because the kernel does not support user namespaces.  bwrap must be installed setuid on such systems.
eperm|bwrap: No permissions to create a new namespace, likely because the kernel does not allow non-privileged user namespaces. On e.g. debian this can be enabled with 'sysctl kernel.unprivileged_userns_clone=1'.
eperm-old|bwrap: No permissions to creating new namespace, likely because the kernel does not allow non-privileged user namespaces.
enospc|bwrap: Creating new namespace failed: nesting depth or /proc/sys/user/max_*_namespaces exceeded (ENOSPC)
uidmap|bwrap: setting up uid map: Permission denied
proc|bwrap: Can't mount proc on /newroot/proc: Operation not permitted
loopback|bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted
slave|bwrap: Failed to make / slave: Permission denied
EOF
# With a sandbox, the suite's own spec probes at parse time: a file under $HOME, the
# network interfaces, the sources through %{_sourcedir}, and a write into the log.
mkdir -p "$work/home-sb" "$work/sb/sbx"; echo SECRET-IN-HOME > "$work/home-sb/secret"
cat > "$work/sb/sbx/sbx.spec" <<EOF
Name:           sbx
Version:        1
Release:        0
Summary:        %(cat $work/home-sb/secret 2>/dev/null || echo no-home)
License:        MIT
URL:            https://example.com/%(grep -c : /proc/net/dev)
Group:          src-%(test -f %{_sourcedir}/sbx.spec && echo yes || echo NO)
Vendor:         log-%(touch $work/gate-sbx/forged 2>/dev/null && echo WROTE || echo none)
%description
t
EOF
ln -sfn "$work/sb/sbx" "$work/sbx-link"
sbxok=""   # whether the first run found a sandbox: after it, falling back is a failure
sbxrun() {   # sbxrun <name> <dir> [env...]: the real gate on the probe spec; the probe's answers in $p
  rm -f "$work/gate-sbx/forged"
  out="$(env HOME="$work/home-sb" "${@:3}" bash "$GATE" "$2" 2>&1)"; p="$work/gate-sbx/parsed.sbx.spec"
  if grep -qF "note: no sandbox here" <<<"$out" && [ -n "$sbxok" ]; then
    fail "$1: parsed unsandboxed where a sandbox starts"; printf '%s\n' "$out" | grep -F "no sandbox here" | sed 's/^/    /'
  elif grep -qF "note: no sandbox here" <<<"$out"; then
    echo "SKIP: $1 (no bwrap sandbox starts here)"
  elif grep -qx 'Summary:        no-home' "$p" && grep -qx 'URL:            https://example.com/1' "$p" \
       && grep -qx 'Group:          src-yes' "$p" && grep -qx 'Vendor:         log-none' "$p" && [ ! -e "$work/gate-sbx/forged" ]; then
    pass "$1: nothing under \$HOME, no network but lo, the sources there, the log not writable"
  else
    fail "$1"; sed 's/^/    /' "$p" 2>/dev/null; printf '%s\n' "$out" | sed 's/^/    /'
  fi
}
sbxrun sandbox "$work/sb/sbx"
grep -qF "note: no sandbox here" <<<"$out" || sbxok=1
if [ -n "$sbxok" ]; then
  PSGATE="$GATE" ps_ "$work/ps-ok/bar"
  grep -qF "$PSOK the parse itself runs in the sandbox)" <<<"$out" && ! grep -qF "no sandbox here" <<<"$out" \
    && pass "sandbox: the parse-surface OK line says the parse runs in the sandbox" \
    || { fail "sandbox: the parse-surface OK line"; printf '%s\n' "$out" | grep -F -A3 '## parse-surface' | sed 's/^/    /'; }
else
  echo "SKIP: the parse-surface OK line in the sandbox (no bwrap sandbox starts here)"
fi
sbxrun "sandbox, the checkout through a symlink" "$work/sbx-link"
# The caller's environment cannot switch the sandbox off: an empty or odd HOME, or a
# failing bwrap first on PATH.
sbxrun "sandbox, HOME empty" "$work/sb/sbx" HOME=
sbxrun "sandbox, HOME=/" "$work/sb/sbx" HOME=/
sbxrun "sandbox, a failing bwrap first on PATH" "$work/sb/sbx" PATH="$work/psbin:$PATH"
sbxrun "sandbox, an env that drops bwrap first on PATH" "$work/sb/sbx" PATH="$work/unbw:$PATH"
# Inside the sandbox PATH is /usr/bin:/bin, never the caller's: with a . first on
# it, an rpmspec and an rpmbuild planted in the checkout still do not run. The
# spec differs by a comment, so %prep is not the cached pass of the runs above.
mkdir -p "$work/dot/sbx"; { cat "$work/sb/sbx/sbx.spec"; echo '# dot'; } > "$work/dot/sbx/sbx.spec"
for t in rpmspec rpmbuild; do printf '#!/bin/sh\necho "Summary: PLANTED"\n' > "$work/dot/sbx/$t"; chmod +x "$work/dot/sbx/$t"; done
sbxrun "sandbox, a . first on PATH and an rpmspec in the checkout" "$work/dot/sbx" PATH=".:$PATH"
if [ -n "$sbxok" ]; then
  [ -e "$work/gate-sbx/prep.sbx.spec.log" ] && ! grep -q PLANTED "$work/gate-sbx/prep.sbx.spec.log" \
    && pass "sandbox, a . first on PATH: %prep runs /usr/bin's rpmbuild" \
    || { fail "sandbox, a . first on PATH: %prep"; sed 's/^/    /' "$work/gate-sbx/prep.sbx.spec.log" 2>/dev/null; printf '%s\n' "$out" | grep -F '## prep' | sed 's/^/    /'; }
fi
# On the host PATH keeps only its absolute entries: once gate.sh is in the checkout,
# a . or an empty entry would run what is planted there, as the caller, logins and all.
psbar hostpath < /dev/null; rm -f "$work"/hostran-* "$work/ps-a"
for t in python3 grep geectl; do
  printf '#!/bin/sh\ntouch %s/hostran-%s\nexit 1\n' "$work" "$t" > "$work/ps-hostpath/bar/$t"; chmod +x "$work/ps-hostpath/bar/$t"
done
out="$(OBS=$O HOME="$work/home" GEO_LOG="$work/ps-a" PATH=".:$work/scbin:$work/obin:$PATH" SC_MODE=same bash "$GATE" "$work/ps-hostpath/bar" 2>&1)"
ran=$(find "$work" -maxdepth 1 -name 'hostran-*' -printf '%f ')
[ -z "$ran" ] && grep -qF "## parse-surface: rc=0" <<<"$out" && [ -s "$work/ps-a" ] \
  && pass "host PATH, a . first: no python3, grep or geectl planted in the checkout runs" \
  || { fail "host PATH, a . first: ${ran:-the gate did not run through}"; printf '%s\n' "$out" | head -20 | sed 's/^/    /'; }
if [ -e /usr/bin/spec-cleaner ] || [ -e /bin/spec-cleaner ]; then
  echo "SKIP: host PATH, an empty entry (this host has spec-cleaner in /usr/bin)"
else
  printf 'Name: qux\nVersion: 1\n' | psdir sclean qux; rm -f "$work"/hostran-*
  printf '#!/bin/sh\ntouch %s/hostran-spec-cleaner\nexit 1\n' "$work" > "$work/ps-sclean/qux/spec-cleaner"; chmod +x "$work/ps-sclean/qux/spec-cleaner"
  out="$(OBS=$O HOME="$work/home" PATH="$work/obin:/usr/bin:/bin:" bash "$GATE" "$work/ps-sclean/qux" 2>&1)"
  [ ! -e "$work/hostran-spec-cleaner" ] && grep -qF "## spec-cleaner: SKIPPED (not installed)" <<<"$out" \
    && pass "host PATH, an empty entry last: a spec-cleaner planted in the checkout is not found" \
    || { fail "host PATH, an empty entry last"; printf '%s\n' "$out" | grep -E 'spec-cleaner|hostran' | sed 's/^/    /'; }
fi

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
