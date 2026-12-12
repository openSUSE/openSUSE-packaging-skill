#!/bin/bash
# test-gate-rpmspec.sh — rpmspec -P and %prep in the sandbox, changes-entry and spec-comments.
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
mk_bin
co "$work/t-good" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
co "$work/t-new" 'home:<you>:spark' - "$O/hardware/foo"
mkdir -p "$O/devel:other"
mkdir -p "$work/seed" && printf 'Name: p\n' > "$work/seed/p.spec"
printf '%s\nMon Jan  5 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- initial package\n' "$SEP" > "$work/seed/p.changes"
{ g -C "$work/seed" init -q && g -C "$work/seed" add . && g -C "$work/seed" commit -qm base \
  && g clone -q "$work/seed" "$work/clone" \
  && { printf '%s\nTue Sep 15 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Fix the build\n\n' "$SEP"
       printf '%s\nMon Sep 14 10:00:00 UTC 2026 - Jane Packager <jane@example.com>\n\n- Update to 1.1\n\n' "$SEP"
       cat "$work/seed/p.changes"; } > "$work/clone/p.changes.new" \
  && mv "$work/clone/p.changes.new" "$work/clone/p.changes" && g -C "$work/clone" commit -qam two; } \
  || fail "could not build the git fixture"
hdr() { printf '#\n# spec file for package foo\n#\n# Copyright (c) %s SUSE LLC and contributors\n%s#\n\nName: foo\nVersion: 0.9.8\n' "$1" "$2"; }
REV=$(printf -- '--%s' review)
echo 'PASS — tree e3b0c44298fc — clean' > "$work/rv.txt"

# rpmspec -P parses every spec: a parse error is red, and so is %prep in a
# comment or a comment rpm expands into commands. opencode sr#1394137 was
# declined for "%prep" in a comment ("Unknown tag: %prep"); codenomad's
# "# %{cargo_test}" comment ran cargo test. Without --build-log, %prep runs too
# (rpmbuild -bp in a sandbox): photocraft's patch no longer applied while the
# gate was GREEN. Several specs share one checkout, so one gate run checks many,
# and the runs go in parallel: the fixtures first, then every run, then the checks.
if command -v rpmspec > /dev/null && command -v rpmbuild > /dev/null; then
  # %prep runs only in a sandbox of the bwrap gate.sh names; without one its cases are skipped
  sbx=0; bw=$(sed -n 's|^BWRAP=||p' "$GATE"); env -i PATH="$PATH" "${bw:-/usr/bin/bwrap}" --ro-bind / / true > /dev/null 2>&1 && sbx=1
  HDR=$'Name:           p\nVersion:        1\nRelease:        0\nSummary:        t\nLicense:        MIT'
  PATH="$work/scbin:$PATH"   # the stand-in spec-cleaner (SC_MODE=same unless set) saves a second a spec
  ms() { mkdir -p "$work/$1"; { echo "$HDR"; cat; } > "$work/$1/$2.spec"; }   # ms <dir> <name> < spec body
  # bg <dir> [VAR=value ...] [-- gate args]: the gate on <dir> in the background, into <dir>.out
  bg() { local d=$1 v=(); shift; while [ $# -gt 0 ] && [ "$1" != -- ]; do v+=("$1"); shift; done; [ $# -eq 0 ] || shift
    env "${v[@]+"${v[@]}"}" bash "$GATE" "$work/$d" "$@" > "$work/$d.out" 2>&1 & }
  got() { out=$(cat "$work/$1.out"); }
  # has/hasnt <dir> <section> <text> <what>: the section's output (does not) hold text
  has() { grep -qF -- "$3" "$work/gate-$1/$2.txt" && pass "$2: $4" \
    || { fail "$2: $4: no '$3'"; sed 's/^/    /' "$work/gate-$1/$2.txt" 2>/dev/null; }; }
  hasnt() { ! grep -qF -- "$3" "$work/gate-$1/$2.txt" && pass "$2: $4" \
    || { fail "$2: $4: '$3' found"; grep -F -- "$3" "$work/gate-$1/$2.txt" | sed 's/^/    /'; }; }
  sec() { grep -qF "## $2: rc=$3" <<<"$out" && pass "$2 rc=$3 in $1" || { fail "$2 in $1: want rc=$3"; grep "^## $2" <<<"$out"; }; }

  # What parses, or what only the build root could judge: the section stays green.
  ms rs-ok clean <<'EOF'
# Unpacked in %%prep; %{name} expands to one line here.
%description
t
%prep
%build
# %{name} stays one line in a script too.
%files
%changelog
EOF
  ms rs-ok sectnote <<'EOF'
# Built from source in %build, and %check runs the tests.
%description
t
%prep
%files
EOF
  # its default build is off (do_not_build under the empty-flavor test): its flavors count
  printf '<multibuild>\n  <package>qt6</package>\n</multibuild>\n' > "$work/rs-ok/_multibuild"
  ms rs-ok noflavor <<'EOF'
%define flavor @BUILD_FLAVOR@%{nil}
%if "%{flavor}" == ""
ExclusiveArch:  do_not_build
%endif
%if "%{flavor}" != ""
%define libname libp-%{flavor}
%endif
%description
t
%package devel
Summary:        t
Requires:       %{libname}
%description devel
t
%files
EOF
  # a macro only a missing BuildRequires defines (Requires: %{apache_mmn} without apache2-devel)
  ms rs-ok hostmacro <<'EOF'
BuildRequires:  gate-test-no-such-devel
Requires:       %{gate_test_no_such_macro}
%description
t
%prep
%files
EOF
  # an %if on an interpreter only the build root has, as python-rpm-macros reports it
  # (python-blake3: %if %{python_version_nodots} < 312 with python314 in %pythons)
  ms rs-ok hostpy <<'EOF'
BuildRequires:  gate-test-no-such-python
%define gate_test_py_nodots %([ -x /usr/bin/gate-test-no-such-python ] && echo 314 || echo "!!_{/usr/bin/gate-test-no-such-python}_not_installed_!!")
%if %{gate_test_py_nodots} < 312
Requires:       gate-test-old
%endif
%description
t
%prep
%files
EOF
  # spec-cleaner's copy of a flavor-only spec is parsed as its flavor, not the default
  mkdir -p "$work/rs-sc"; cp "$work/rs-ok/_multibuild" "$work/rs-ok/noflavor.spec" "$work/rs-sc/"

  # What is wrong in the spec: red, each spec on its own line.
  mkdir -p "$work/rs-red"; printf '<multibuild>\n  <package>doc</package>\n</multibuild>\n' > "$work/rs-red/_multibuild"
  ms rs-red badtag <<<$'Bogus: tag\n%description\nt\n%files'
  # the same %if with nothing BuildRequired that this host lacks: the build root fails it too
  ms rs-red hostpyall <<'EOF'
%define gate_test_py_nodots %([ -x /usr/bin/gate-test-no-such-python ] && echo 314 || echo "!!_{/usr/bin/gate-test-no-such-python}_not_installed_!!")
%if %{gate_test_py_nodots} < 312
Requires:       gate-test-old
%endif
%description
t
%files
EOF
  ms rs-red sectcomment <<<$'# Unpacks into the crate dir in %prep.\n%description\nt\n%prep\n%files'
  ms rs-red multiline <<'EOF'
%define two_lines \
echo one\
echo two
%description
t
%prep
%build
# Note %{two_lines} in a comment.
true
%check
# Note %{name}: one line.
%files
%changelog
EOF
  ms rs-red flavor <<'EOF'
%define flavor @BUILD_FLAVOR@%{nil}
%if "%{flavor}" != ""
%define name_suffix -%{flavor}
%endif
%if "%{flavor}" == "doc"
Bogus: tag
%endif
%description
t
%files
EOF
  # do_not_build for another flavor does not excuse the default build
  ms rs-red offguard <<'EOF'
%define flavor @BUILD_FLAVOR@%{nil}
%if "%{flavor}" == ""
Bogus: tag
%endif
%if "%{flavor}" == "doc"
ExclusiveArch:  do_not_build
%endif
%description
t
%files
EOF
  # structural mistakes and macro typos are no host gap: every BuildRequires is here
  ms rs-red dupprep <<<$'%description\nt\n%prep\ntrue\n%prep\ntrue\n%files'
  ms rs-red filesn <<<$'%description\nt\n%prep\n%files\n%files -n nosuchpkg\n/x'
  ms rs-red descn <<<$'%description\nt\n%description -n nosuch\nx\n%prep\n%files'
  ms rs-red duppkg <<<$'%description\nt\n%package devel\nSummary: x\n%description devel\nx\n%package devel\nSummary: y\n%description devel\ny\n%files'
  ms rs-red nmae <<<$'Requires:       %{nmae}-libs\n%description\nt\n%files'
  ms rs-red pythn <<<$'BuildRequires:  %{pythn_module foo}\n%description\nt\n%files'
  # the hint names the comment rpm's error is on, not the one a warning names
  ms rs-red warnline <<<$'# uses %{name} here\nBogus: tag\n%description\nt\n%files'
  # %patchN is an error from rpm 4.20 on; 4.18 only warns
  rpmv=$(rpm --version | awk '{print $NF}')
  if [ "$(printf '%s\n' 4.20 "$rpmv" | sort -V | head -n 1)" = 4.20 ]; then
    ms rs-red obsolete <<<$'%description\nt\n%prep\n%patch0 -p1\n%files'
  else
    echo "SKIP: rpmspec obsolete %patch0 (rpm $rpmv < 4.20 only warns)"
  fi

  # %prep in the sandbox: a tarball, a patch that applies and one that does not.
  mkdir -p "$work/ppsrc/p-1"; echo hello > "$work/ppsrc/p-1/hello.txt"
  tar -C "$work/ppsrc" -czf "$work/p-1.tar.gz" p-1
  # pspec <dir> <name> <patch context> [%prep lines] [-- preamble lines]: a spec applying <name>.patch
  pspec() {
    local d=$1 n=$2 c=$3; shift 3; local body=() pre=()
    while [ $# -gt 0 ] && [ "$1" != -- ]; do body+=("$1"); shift; done; [ $# -eq 0 ] || { shift; pre=("$@"); }
    mkdir -p "$work/$d"; cp "$work/p-1.tar.gz" "$work/$d/"
    printf -- '--- a/hello.txt\n+++ b/hello.txt\n@@ -1 +1 @@\n-%s\n+hello world\n' "$c" > "$work/$d/$n.patch"
    printf '%s\n' "${pre[@]+"${pre[@]}"}" 'Source0:        p-1.tar.gz' "# PATCH-FIX-OPENSUSE $n.patch -- t" "Patch0:         $n.patch" \
      '%description' t '%prep' '%autosetup -p1' "${body[@]+"${body[@]}"}" '%build' '%files' '%changelog' | ms "$d" "$n"
  }
  mkdir -p "$work/home"; : > "$work/home/.gate-test-secret"
  pspec pp-ok ok hello
  pspec pp-ok host hello 'cp /usr/share/gate-test-no-such-pkg/* .' -- 'BuildRequires:  gate-test-no-such-devel'
  pspec pp-ok arch hello -- 'ExcludeArch:    %{_target_cpu}'
  # shellcheck disable=SC2016  # these %prep lines are expanded by %prep's shell, not here
  pspec pp-ok net hello 'test "$(grep -c : /proc/net/dev)" -eq 1'
  # shellcheck disable=SC2016
  pspec pp-ok home hello 'test ! -e "$HOME/.gate-test-secret"'
  # nothing of the gate's environment, no core dumps or journals: not even bwrap's PID 1 holds it
  pspec pp-ok secret hello 'grep -q GATE_TEST_SECRET /proc/1/environ /proc/self/environ 2>/dev/null && exit 1 || :' \
    'test ! -e /var/lib/systemd/coredump' 'test ! -e /var/log/journal'
  # an escape sequence in upstream output (a build script's message) must not reach the verdict line
  pspec pp-ok esc hello "sh -c 'printf \"gatetest\\033[2Jcmd: command not found\\n\" >&2; exit 127'" \
    -- 'BuildRequires:  gate-test-no-such-devel'
  printf '%s\n' 'Source1:        gate-test-made-by-tar.tar.gz' '%description' t '%prep' '%setup -q -c -T -a 1' '%files' | ms pp-ok svc
  printf '<services>\n  <service name="tar" mode="buildtime"/>\n</services>\n' > "$work/pp-ok/_service"
  pspec pp-cache ok hello
  # a pass recorded before %prep ran in the sandbox (an unsalted key) does not count
  pspec pp-salt salt hello
  mkdir -p "$XDG_CACHE_HOME/opensuse-packaging/prep"
  (cd "$work/pp-salt" && python3 -I - "$XDG_CACHE_HOME/opensuse-packaging/prep" <<'PY'
import hashlib, os, subprocess, sys
h = hashlib.sha256(subprocess.run(["rpm", "--version"], capture_output=True, text=True).stdout.encode() + b"\0salt.spec")
for n in sorted(x for x in os.listdir(".") if os.path.isfile(x)):
    h.update(("%s  %s\n" % (hashlib.md5(open(n, "rb").read()).hexdigest(), n)).encode())
open(os.path.join(sys.argv[1], h.hexdigest()), "w").close()
PY
  )
  pspec pp-red bad goodbye
  pspec pp-red mixed hello 'gate-test-no-such-cmd || :' 'false'   # only the command that failed counts
  pspec pp-red typo hello 'gate-test-no-such-cmd'                 # every BuildRequires is here: a typo
  pspec pp-red rofs hello 'touch %{_sourcedir}/gate-written'      # the checkout is read-only
  printf '%s\n' 'Source1:        gate-test-missing.tar.gz' '%description' t '%prep' '%setup -q -c -T -a 1' '%files' | ms pp-red svc
  printf '<services>\n  <service name="format_spec_file"/>\n</services>\n' > "$work/pp-red/_service"
  pspec pp-red noparse hello -- 'Bogus: tag'
  pspec pp-log bad goodbye; echo build > "$work/build.log"
  # never unsandboxed: a bwrap denied user namespaces is UNKNOWN, one failing otherwise
  # red, and nothing runs either way
  mkdir -p "$work/nobw"
  printf '#!/bin/sh\necho "bwrap: setting up uid map: Permission denied" >&2; exit 1\n' > "$work/nobw/bwrap"
  printf '#!/bin/sh\necho "bwrap: no permission" >&2; exit 1\n' > "$work/nobw/bwrap-bad"
  chmod +x "$work/nobw/bwrap" "$work/nobw/bwrap-bad"; gcopy pnobw "$work/nobw/bwrap"; gcopy pbad "$work/nobw/bwrap-bad"
  # shellcheck disable=SC2016
  pspec pp-nobw ran hello 'touch "$HOME/.gate-test-ran"'
  # shellcheck disable=SC2016
  pspec pp-badbw ran hello 'touch "$HOME/.gate-test-ran"'
  # an env and a timeout first on PATH do not take %prep out of the sandbox
  # shellcheck disable=SC2016
  pspec pp-unbw home hello 'test ! -e "$HOME/.gate-test-secret"'
  # not enough room under /var/tmp to unpack: UNKNOWN, nothing unpacked
  mkdir -p "$work/nodf"; printf '#!/bin/sh\nprintf "Filesystem 1024-blocks Used Available Capacity Mounted on\\n/dev/x 100 99 1 99%% /var/tmp\\n"\n' > "$work/nodf/df"
  chmod +x "$work/nodf/df"; pspec pp-df room hello   # a tree no other run caches
  # a signal or the time limit kills %prep and removes its scratch, read-only parts too
  slow() { pspec "$1" slow hello 'mkdir ro && touch ro/f && chmod -R a-w ro' "sleep $2"; }
  s1="41.$$"; slow pp-sig "$s1"; s2="42.$$"; slow pp-tmo "$s2"
  # spec-cleaner 1.3.2 unbraces %{cargo_build} -p foo, which rpm then parses as
  # the macro's options (goose failed in staging): a spec-cleaner defect, not a
  # missed rule; the -- form is what spec-cleaner leaves alone.
  sdef() { mkdir -p "$work/$1"
    printf '%s\n' "$HDR" '%define opt_macro() echo %*' '%description' t '%prep' '%build' "$2" '%files' '%changelog' > "$work/$1/p.spec"; }
  sdef sp-defect '%{opt_macro} -p foo'; sdef sp-dash '%opt_macro -- -p foo'; sdef sp-group '%{opt_macro} -p foo'

  bg rs-ok; bg rs-sc SC_MODE=group; bg rs-red; bg pp-log -- --build-log "$work/build.log"
  HOME="$work/home" bash "$work/sk-pnobw/gate.sh" "$work/pp-nobw" > "$work/pp-nobw.out" 2>&1 &
  HOME="$work/home" bash "$work/sk-pbad/gate.sh" "$work/pp-badbw" > "$work/pp-badbw.out" 2>&1 &
  bg sp-defect SC_MODE=unbrace; bg sp-dash SC_MODE=unbrace; bg sp-group SC_MODE=group
  if [ "$sbx" = 1 ]; then
    bg pp-ok HOME="$work/home" GATE_TEST_SECRET=leaked; bg pp-cache; bg pp-red; bg pp-salt
    bg pp-df PATH="$work/nodf:$PATH"; bg pp-tmo GATE_PREP_TIMEOUT=2; bg pp-unbw HOME="$work/home" PATH="$work/unbw:$PATH"
  fi
  wait
  [ "$sbx" = 0 ] || bash "$GATE" "$work/pp-cache" > "$work/pp-cache.out" 2>&1   # the second run of the same tree

  got rs-ok
  sec rs-ok rpmspec 0
  hasnt rs-ok rpmspec "clean.spec" "a clean spec has no finding"
  has rs-ok rpmspec "note: sectnote.spec:6: %build in a comment" "a section name other than %prep in a comment is a note"
  has rs-ok rpmspec "note: noflavor.spec: the default build does not parse, and the spec builds only its flavors" "a flavor-only spec is judged by its flavors"
  has rs-ok rpmspec "UNKNOWN: hostmacro.spec: rpmspec -P stopped on what this host lacks: macro %gate_test_no_such_macro" "a macro of a missing BuildRequires is UNKNOWN"
  has rs-ok rpmspec "UNKNOWN: hostpy.spec: rpmspec -P stopped on what this host lacks: /usr/bin/gate-test-no-such-python, which is not installed here" "an interpreter only the build root has is UNKNOWN"
  [ "$sbx" = 0 ] || has rs-ok prep "UNKNOWN: %prep of hostmacro.spec not run: rpmspec -P stopped on this host" "not run after an UNKNOWN parse"
  grep -qE '^VERDICT: .*not proven on this host.*gate_test_no_such_macro' <<<"$out" \
    && pass "rpmspec: an UNKNOWN parse is named on the verdict line" || { fail "rpmspec: UNKNOWN not on the verdict line"; grep VERDICT <<<"$out"; }
  got rs-sc; hasnt rs-sc spec-cleaner "KNOWN DEFECT" "a flavor-only spec's cleaned copy parses as its flavor"

  got rs-red
  sec rs-red rpmspec 1
  has rs-red rpmspec "badtag.spec: rpmspec -P fails: error: line 6: Unknown tag: Bogus: tag" "a parse error is red"
  has rs-red rpmspec "hostpyall.spec: rpmspec -P fails" "a missing interpreter with every BuildRequires installed here is red"
  has rs-red rpmspec "sectcomment.spec:6: %prep in a comment" "%prep in a comment is red"
  has rs-red rpmspec "multiline.spec:13: the comment's macro expands to 3 lines" "a multi-line macro in a comment is red"
  hasnt rs-red rpmspec "multiline.spec:16:" "a one-line expansion in a comment is not"
  has rs-red rpmspec "flavor.spec (flavor doc): rpmspec -P fails: error: line 11: Unknown tag: Bogus: tag" "each flavor is parsed"
  hasnt rs-red rpmspec "flavor.spec: rpmspec -P fails" "the default build of that spec parses"
  has rs-red rpmspec "offguard.spec: rpmspec -P fails" "do_not_build for another flavor excuses nothing"
  has rs-red rpmspec "dupprep.spec: rpmspec -P fails: error: line 10: second" "a second %prep is red"
  has rs-red rpmspec "filesn.spec: rpmspec -P fails: error: line 10: %files -n nosuchpkg" "%files of no package is red"
  has rs-red rpmspec "descn.spec: rpmspec -P fails: error: line 8: %description -n nosuch" "%description of no package is red"
  has rs-red rpmspec "duppkg.spec: rpmspec -P fails: error: line 12: %package devel" "a duplicate %package is red"
  has rs-red rpmspec "nmae.spec: rpmspec -P fails" "a macro typo in Requires is red"
  has rs-red rpmspec "pythn.spec: rpmspec -P fails" "a macro typo in BuildRequires is red"
  has rs-red rpmspec "warnline.spec: rpmspec -P fails" "an error after a warned comment is red"
  hasnt rs-red rpmspec "warnline.spec:6 is a comment" "a warning's line is no error line"
  [ ! -e "$work/rs-red/obsolete.spec" ] \
    || has rs-red rpmspec "obsolete.spec: rpmspec -P fails: error: %patchN is obsolete" "%patchN is red on rpm 4.20"
  hasnt rs-red rpmspec "UNKNOWN" "no wrong spec passes as a host gap"

  got pp-log; sec pp-log prep 0; has pp-log prep "note: not run: the --build-log build ran %prep" "skipped with --build-log"

  got pp-nobw
  sec pp-nobw prep 0
  has pp-nobw prep "UNKNOWN: %prep not run: no sandbox (bwrap: setting up uid map: Permission denied)" "no user namespaces is UNKNOWN"
  grep -qE '^VERDICT: .*not proven on this host.*no sandbox' <<<"$out" && pass "prep: no sandbox is on the verdict line" \
    || { fail "prep: no sandbox not on the verdict line"; grep VERDICT <<<"$out"; }
  got pp-badbw
  sec pp-badbw prep 1; sec pp-badbw rpmspec 1
  has pp-badbw prep "RED: %prep not run: the sandbox does not start (bwrap: no permission)" "another bwrap failure is red"
  [ ! -e "$work/home/.gate-test-ran" ] && pass "prep: nothing ran without the sandbox" || fail "prep: %prep ran unsandboxed"
  if [ "$sbx" = 1 ]; then
    got pp-unbw
    has pp-unbw prep "OK: %prep of home.spec ran in" "an env and a timeout first on PATH leave %prep in the sandbox"
    got pp-ok
    sec pp-ok prep 0
    has pp-ok prep "OK: %prep of ok.spec ran in" "a patch that applies"
    has pp-ok prep "UNKNOWN: %prep of host.spec stopped on what this host lacks: /usr/share/gate-test-no-such-pkg/*" "a /usr file of a missing BuildRequires is UNKNOWN"
    has pp-ok prep "UNKNOWN: %prep of arch.spec stopped on what this host lacks: a build arch (rpm: Architecture is excluded:" "an excluded host arch is UNKNOWN"
    has pp-ok prep "OK: %prep of net.spec ran in" "no network but loopback in the sandbox"
    has pp-ok prep "OK: %prep of home.spec ran in" "\$HOME is empty in the sandbox"
    has pp-ok prep "OK: %prep of secret.spec ran in" "no environment, core dump or journal of the host in the sandbox"
    has pp-ok prep "UNKNOWN: %prep of svc.spec stopped on what this host lacks: gate-test-made-by-tar.tar.gz, which a source service makes" "a source a buildtime service makes is UNKNOWN"
    has pp-ok prep "UNKNOWN: %prep of esc.spec stopped on what this host lacks: gatetest" "a command of a missing BuildRequires is UNKNOWN"
    grep '^VERDICT' <<<"$out" | grep -q $'\x1b' && fail "prep: an escape from upstream text reached the verdict line" \
      || pass "prep: upstream text is sanitized on the verdict line"
    has pp-cache prep "OK: %prep of ok.spec passed on these sources before (cached)" "a pass is cached"
    has pp-salt prep "OK: %prep of salt.spec ran in" "a pass from before the sandbox is no pass"

    got pp-red
    sec pp-red prep 1
    has pp-red prep "bad.spec: %prep fails" "a patch that does not apply is red"
    has pp-red prep "mixed.spec: %prep fails" "an earlier miss the spec tolerates is no excuse"
    has pp-red prep "typo.spec: %prep fails" "a missing command with every BuildRequires here is red"
    has pp-red prep "rofs.spec: %prep fails" "writing into the checkout fails"
    [ ! -e "$work/pp-red/gate-written" ] && pass "prep: the checkout stays untouched" || fail "prep: %prep wrote into the checkout"
    has pp-red prep "svc.spec: %prep fails" "a missing source no source service makes is red"
    has pp-red prep "noparse.spec: not run: the spec does not parse" "an unparsable spec is red"
    grep -qE '^VERDICT: RED — [^(]*\bprep\b' <<<"$out" && pass "prep: red on the verdict line" || fail "prep: not on the verdict line"
    got pp-df; sec pp-df prep 0; has pp-df prep "UNKNOWN: %prep of room.spec not run: not enough free space under /var/tmp" "too little space is UNKNOWN"

    gone() { # gone <pkg> <sleep arg> <what>: no %prep process and no scratch directory left
      local _; for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "sleep $2" > /dev/null || break; sleep 0.3; done
      if ! pgrep -f "sleep $2" > /dev/null && ! compgen -G "/var/tmp/gate-prep-$1.*" > /dev/null; then pass "prep: $3"
      else fail "prep: $3: left $(pgrep -f "sleep $2" | wc -l) process(es), $(compgen -G "/var/tmp/gate-prep-$1.*" | wc -l) dir(s)"
           pkill -f "sleep $2"; for d in /var/tmp/gate-prep-"$1".*; do [ ! -d "$d" ] || { chmod -R u+w "$d"; rm -rf "$d"; }; done; fi
    }
    got pp-tmo; sec pp-tmo prep 1; has pp-tmo prep "UNKNOWN: %prep of slow.spec did not finish in 2 s" "the time limit is red"
    gone pp-tmo "$s2" "the time limit leaves nothing behind"
    bash "$GATE" "$work/pp-sig" > "$work/sig.out" 2>&1 & gp=$!
    for _ in $(seq 1 100); do pgrep -f "sleep $s1" > /dev/null && break; sleep 0.2; done
    kill -TERM "$gp"; wait "$gp"; rc=$?
    [ "$rc" = 130 ] && pass "prep: a TERM exits 130" || fail "prep: TERM: rc=$rc"
    gone pp-sig "$s1" "a TERM leaves nothing behind"
  else
    echo "SKIP: the %prep cases in the sandbox (no bwrap sandbox starts here)"
  fi
  got sp-defect
  grep -qF "## spec-cleaner: rc=1" <<<"$out" \
    && grep -qF "KNOWN DEFECT: p.spec:11: spec-cleaner's \`%opt_macro -p foo\` does not parse" "$work/gate-sp-defect/spec-cleaner.txt" \
    && grep -qF -- "%cargo_build -- <args>" "$work/gate-sp-defect/spec-cleaner.txt" \
    && pass "spec-cleaner: an unbraced macro that no longer parses is a known defect, with the -- form" \
    || { fail "spec-cleaner known defect"; sed 's/^/    /' "$work/gate-sp-defect/spec-cleaner.txt"; }
  got sp-dash
  grep -qF "## spec-cleaner: rc=0" <<<"$out" && pass "spec-cleaner: the -- form is left alone" \
    || { fail "spec-cleaner -- form"; sed 's/^/    /' "$work/gate-sp-dash/spec-cleaner.txt"; }
  got sp-group
  grep -qF "## spec-cleaner: rc=1" <<<"$out" && ! grep -qF "KNOWN DEFECT" "$work/gate-sp-group/spec-cleaner.txt" \
    && pass "spec-cleaner: a hunk that parses is no known defect" || { fail "spec-cleaner group hunk"; sed 's/^/    /' "$work/gate-sp-group/spec-cleaner.txt"; }
else
  echo "SKIP: rpmspec, %prep and spec-cleaner parse checks (no rpmspec, rpmbuild or bwrap)"
fi
# factory-auto declines a request whose .changes files all match the target's
# ("No changelog": sr#1394259 and 16 more, vendor strips filed with the
# .changes as it was). A tree that differs needs a top entry the target lacks,
# and, when the target is Factory's devel project, one Factory lacks.
ce() { # <name> <rc> <expected line> <gate args...>
  local n=$1 r=$2 m=$3; shift 3; og "$@"
  grep -qF "## changes-entry: rc=$r" <<<"$out" && grep -qF -- "$m" <<<"$out" && pass "changes-entry $n (rc=$r)" \
    || { fail "changes-entry $n: expected rc=$r and '$m'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
co "$work/t-ce-branch" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
git -C "$work/t-ce-branch" show HEAD:./foo.changes > "$work/t-ce-branch/foo.changes"
ce branch-no-entry 1 "RED: foo.spec changed vs devel:example/foo, and no .changes has a top entry it lacks" "$work/t-ce-branch"
grep -q "^VERDICT: RED — .*changes-entry" <<<"$out" && pass "changes-entry branch-no-entry: the verdict names it" \
  || fail "changes-entry branch-no-entry: not in the verdict"
grep -qF -- "--amend-top" <<<"$out" && grep -qF -- "--no-entry REASON" <<<"$out" \
  && pass "changes-entry branch-no-entry: names --amend-top and --no-entry" \
  || fail "changes-entry branch-no-entry: no --amend-top or --no-entry in the red line"
# The user's exemption, or a cosmetic change: --no-entry REASON passes it,
# prints the reason and records it in the stamp for the change review.
ce no-entry 0 "NO ENTRY: comment-only cleanup" "$work/t-ce-branch" --no-entry "comment-only cleanup"
# A lookup it cannot make stays red under --no-entry: the reason waives an entry, not a check.
: > "$O/fail-list"
ce no-entry-unreadable 2 "UNKNOWN: cannot list devel:example/foo" "$work/t-ce-branch" --no-entry "comment-only cleanup"
rm "$O/fail-list"
out="$(HOME="$work/home" bash "$GATE" "$work/t-ce-branch" --no-entry "" 2>&1)"; rc=$?
[ "$rc" = 2 ] && pass "--no-entry needs a reason" || fail "--no-entry empty: rc=$rc"
out="$(HOME="$work/home" bash "$GATE" "$work/t-ce-branch" "$REV" "$work/rv.txt" --no-entry x 2>&1)"; rc=$?
[ "$rc" = 2 ] && pass "--review with --no-entry: usage" || fail "--review with --no-entry: rc=$rc"
ce branch-entry 0 "OK: foo.changes: its top entry is new vs devel:example/foo" "$work/t-good"
grep -qF "OK: foo.changes: its top entry is new vs openSUSE:Factory/foo" <<<"$out" \
  && pass "changes-entry branch-entry: Factory's devel project as the target, so Factory too" \
  || { fail "changes-entry branch-entry: Factory not compared"; printf '%s\n' "$out" | sed 's/^/    /'; }
co "$work/t-ce-direct" devel:example - "$O/devel:example/foo"
git -C "$work/t-ce-direct" show HEAD:./foo.changes > "$work/t-ce-direct/foo.changes"
ce direct-no-entry 1 "RED: foo.spec changed vs the committed copy, and no .changes has a top entry it lacks" "$work/t-ce-direct"
# Committed already, the tree is the committed copy: Factory, where it goes
# next, still sees a change with no entry.
printf 'Name: baz\nVersion: 1.0\n' | put openSUSE:Factory/baz baz.spec
e "Mon Jan  5" "Update to 1.0" | put openSUSE:Factory/baz baz.changes
echo full | put openSUSE:Factory/baz vendor.tar
mkdir -p "$O/devel:example/baz"; cp "$O/openSUSE:Factory/baz/baz.spec" "$O/openSUSE:Factory/baz/baz.changes" "$O/devel:example/baz/"
echo stripped > "$O/devel:example/baz/vendor.tar"; echo devel:example/baz > "$O/devel/baz"
rm -rf "$work/t-ce-baz"; mkdir -p "$work/t-ce-baz"
( cd "$work/t-ce-baz" && g init -q -b main && git config geectl.project devel:example && git config geectl.package baz \
  && cp "$O/devel:example/baz/"* . && git add -A && g commit -qm base ) || fail "t-ce-baz git fixture"
ce committed-vs-factory 1 "RED: vendor.tar changed vs openSUSE:Factory/baz, and no .changes has a top entry it lacks" "$work/t-ce-baz"
grep -qF "OK: no file differs from the committed copy" <<<"$out" && pass "changes-entry committed-vs-factory: nothing to commit" \
  || fail "changes-entry committed-vs-factory: the committed copy differs"
# --no-entry waives a missing entry for a devel target, Factory compared beside it or not:
# committed (here), a commit there (A) or a branch of it (C), devel equal to Factory. Never
# for openSUSE:Factory as the target (D): factory-auto declines that whatever the reason.
ce no-entry-vs-factory 0 "NO ENTRY: comment-only cleanup" "$work/t-ce-baz" --no-entry "comment-only cleanup"
printf 'Name: same\nVersion: 1.0\n' | put openSUSE:Factory/same same.spec
e "Mon Jan  5" "Update to 1.0" | put openSUSE:Factory/same same.changes
mkdir -p "$O/devel:example/same"; cp "$O/openSUSE:Factory/same/"* "$O/devel:example/same/"; echo devel:example/same > "$O/devel/same"
same_co() { # <dir> <project> <link project or ->: a checkout of same, a comment added to its spec
  rm -rf "$1"; mkdir -p "$1"
  ( cd "$1" && g init -q -b main && git config geectl.project "$2" && git config geectl.package same \
    && cp "$O/devel:example/same/"* . && git add -A && g commit -qm base ) || fail "same_co $1: git fixture"
  mkdir -p "$O/link-target"
  if [ "$3" = - ]; then printf '{"project": "%s", "package": "same", "target": null}\n' "$2" > "$O/link-target/$(printf '%s_same' "$2" | tr -c 'A-Za-z0-9' '_').json"
  else printf '{"project": "%s", "package": "same", "target": {"project": "%s", "package": "same"}}\n' "$2" "$3" > "$O/link-target/$(printf '%s_same' "$2" | tr -c 'A-Za-z0-9' '_').json"; fi
  echo '# built from source' >> "$1/same.spec"
}
same_co "$work/t-ce-sa" devel:example -
ce no-entry-devel-commit 0 "NO ENTRY: comment-only cleanup" "$work/t-ce-sa" --no-entry "comment-only cleanup"
same_co "$work/t-ce-sc" 'home:<you>:branches:devel:example' devel:example
ce no-entry-devel-branch 0 "NO ENTRY: comment-only cleanup" "$work/t-ce-sc" --no-entry "comment-only cleanup"
same_co "$work/t-ce-sd" 'home:<you>:branches:openSUSE:Factory' openSUSE:Factory
ce factory-target 1 "RED: same.spec changed vs openSUSE:Factory/same" "$work/t-ce-sd" --target openSUSE:Factory
grep -qF -- "--no-entry REASON" <<<"$out" && fail "changes-entry factory-target: the red line offers --no-entry" \
  || pass "changes-entry factory-target: the red line offers no --no-entry"
ce no-entry-factory-target 1 "NO ENTRY refused" "$work/t-ce-sd" --target openSUSE:Factory --no-entry "comment-only cleanup"
# --amend-top: devel's unaccepted top entry, which Factory lacks, still describes the fix.
co "$work/t-ce-amend" devel:example - "$O/devel:example/foo"
git -C "$work/t-ce-amend" show HEAD:./foo.changes > "$work/t-ce-amend/foo.changes"
ce amend-top-draft 0 "OK: foo.changes: its top entry is new vs openSUSE:Factory/foo" "$work/t-ce-amend" --amend-top 'Jane Packager'
# A new package has no entry to compare.
ce new-package 0 "note: devel:other/foo does not exist: a new package there, no entry to compare" "$work/t-new" --target devel:other
# A git checkout: against the base ref.
{ g clone -q "$work/seed" "$work/ce-git" && printf 'Name: p\nVersion: 2\n' > "$work/ce-git/p.spec"; } || fail "could not build the git fixture"
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/ce-git" 2>&1)"
grep -qF "## changes-entry: rc=1" <<<"$out" && grep -qF "RED: p.spec changed vs origin/" <<<"$out" \
  && pass "changes-entry git-no-entry (rc=1)" || { fail "changes-entry git-no-entry"; printf '%s\n' "$out" | sed 's/^/    /'; }
out="$(PATH="$work/bin:$PATH" bash "$GATE" "$work/clone" --entries 2 2>&1)"
grep -qF "## changes-entry: rc=0" <<<"$out" && pass "changes-entry git-entry (rc=0)" \
  || { fail "changes-entry git-entry"; printf '%s\n' "$out" | sed 's/^/    /'; }

# A spec comment is one line, two at most: a comment block the change adds
# that runs past three lines is red (a 9-line %check comment, 10-line
# Legal-Review-Notices), the header excepted, as are commented-out spec lines
# and Source-Binary-Exception lines. A Legal-Review-Notice is its notice line
# and short bullets. Without the target's spec every comment counts as added.
sc_hdr='#
# spec file for package p
#
# Copyright (c) 2026 SUSE LLC and contributors
#
# All modifications and additions to the file contributed by third parties
# remain the property of their copyright owners, unless otherwise agreed
# upon. The license for modifications is in the file named COPYING.
#
# Please submit bugfixes or comments via https://bugs.opensuse.org/
#
'
cm() { # <name> <rc> <expected line> < spec body after the header
  mkdir -p "$work/cm-$1"; { printf '%s\n' "$sc_hdr"; cat; } > "$work/cm-$1/p.spec"
  out="$(bash "$GATE" "$work/cm-$1" 2>&1)"
  grep -qF "## spec-comments: rc=$2" <<<"$out" && grep -qF -- "$3" <<<"$out" && pass "spec-comments $1 (rc=$2)" \
    || { fail "spec-comments $1: expected rc=$2 and '$3'"; printf '%s\n' "$out" | sed 's/^/    /'; }
}
cm short 0 "OK: no comment block the change adds runs past 3 lines" <<'EOF'
Name:           p
# Two lines say why:
# the test needs a network.
%check
EOF
cm long 1 "p.spec:15: a 5-line comment" <<'EOF'
Name:           p
%check
# The default addopts in pyproject.toml deselect the integration tests,
# which need a running server; the remaining tests are all unit tests
# and run offline. Two of them time out on the slow workers, so they are
# skipped below; upstream knows (issue 12) and plans a fix in the next
# release, after which this can go.
pytest -k 'not slow'
EOF
cm code-lines 0 "OK: no comment block" <<'EOF'
Name:           p
#BuildRequires:  foo
#BuildRequires:  bar
#BuildRequires:  baz
#Requires:       qux
# Source-Binary-Exception: a.bin -- firmware: no source exists for it
# Source-Binary-Exception: b.bin -- firmware: no source exists for it
# Source-Binary-Exception: c.bin -- firmware: no source exists for it
# Source-Binary-Exception: d.bin -- firmware: no source exists for it
EOF
cm notice-bullets 0 "OK: no comment block" <<'EOF'
Name:           p
# Legal-Review-Notice: statically linked besides MIT:
# - MPL-2.0: option-ext; vendor.tar.zst carries its source.
# - ISC: ring, untrusted.
# - Unicode-3.0: the icu_* crates, with their
#   tables in regex-syntax.
License:        MIT AND MPL-2.0 AND ISC AND Unicode-3.0
EOF
cm notice-prose 1 "a Legal-Review-Notice line that is no short bullet" <<'EOF'
Name:           p
# Legal-Review-Notice: 155 crates are statically linked into libfoo (cargo
# tree -e normal). Beyond MIT and the dual MIT/Apache-2.0 majority: BSL-1.0
# from xxhash-rust.
License:        MIT AND BSL-1.0
EOF
# Real notices list 15-23 findings: no cap on bullets. The notice line may
# wrap once, and it may carry a bug id: "Legal-Review-Notice (boo#N):".
{ echo 'Name:           p'; echo '# Legal-Review-Notice: linked besides MIT:'
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23; do echo "# - L$i: crate$i"; done
  echo 'License:        MIT'; } | cm notice-many 0 "OK: no comment block"
cm notice-boo 0 "OK: no comment block" <<'EOF'
Name:           p
# Legal-Review-Notice (boo#1273104): linked besides MIT:
# - MPL-2.0: cssparser and seven sibling crates.
# - GPL-3.0-only named in a jbig2.rs doc comment only.
# - ISC: ring.
License:        MIT AND MPL-2.0 AND ISC
EOF
cm notice-header-wrap 0 "OK: no comment block" <<'EOF'
Name:           p
# Legal-Review-Notice: crates statically linked into the shipped binary,
#   besides MIT:
# - MPL-2.0: option-ext.
# - ISC: ring.
License:        MIT AND MPL-2.0 AND ISC
EOF
cm notice-header-wrap-twice 1 "a Legal-Review-Notice line that is no short bullet" <<'EOF'
Name:           p
# Legal-Review-Notice: crates statically linked into the shipped binary,
#   taken from the unit graph, identical on both arches,
#   besides MIT:
# - ISC: ring.
License:        MIT AND ISC
EOF
# Against the target: its own long comments are not the change's, kept or
# moved; a long one the change adds is red.
printf 'Name: foo\nVersion: 0.9.8\n%%check\n# one\n# two\n# three\n# four\n# five\nmake check\n' | put devel:example/foo foo.spec
co "$work/t-cm" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
og "$work/t-cm"
grep -qF "## spec-comments: rc=0" <<<"$out" && pass "spec-comments: the target's own 5-line comment is not the change's" \
  || { fail "spec-comments: target's comment"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'Name: foo\nVersion: 1.0\n# one\n# two\n# three\n# four\n# five\n%%check\nmake check\n' > "$work/t-cm/foo.spec"
og "$work/t-cm"
grep -qF "## spec-comments: rc=0" <<<"$out" && pass "spec-comments: the target's comment moved is not the change's" \
  || { fail "spec-comments: moved comment"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'Name: foo\nVersion: 1.0\n%%check\n# one\n# two\n# three\n# four\n# five\n# The suite needs a network\n# since 1.0, which the\n# build has not, so only\n# the unit tests run.\nmake check\n' > "$work/t-cm/foo.spec"
og "$work/t-cm"
grep -qF "## spec-comments: rc=1" <<<"$out" && grep -qF "foo.spec:4: a 4-line comment" <<<"$out" \
  && pass "spec-comments: a 4-line comment added to the target's is red" \
  || { fail "spec-comments: added comment"; printf '%s\n' "$out" | sed 's/^/    /'; }
# Bare "#" lines neither hide in the target's header nor split a comment.
hdr 2026 '' | put devel:example/foo foo.spec
co "$work/t-cm-hash" 'home:<you>:branches:devel:example' devel:example "$O/devel:example/foo"
{ cat "$O/devel:example/foo/foo.spec"; printf '# one\n# two\n#\n# three\n# four\n#\n# five\n'; } > "$work/t-cm-hash/foo.spec"
og "$work/t-cm-hash"
grep -qF "## spec-comments: rc=1" <<<"$out" && grep -qF "a 5-line comment" <<<"$out" \
  && pass "spec-comments: a comment split by bare # lines is one comment" \
  || { fail "spec-comments: bare # lines"; printf '%s\n' "$out" | sed 's/^/    /'; }
printf 'Name: foo\nVersion: 0.9.8\n' | put devel:example/foo foo.spec

echo "---"; [ "$fails" = 0 ] && echo "all gate checks passed" || echo "$fails FAILED"
exit $((fails > 0))
