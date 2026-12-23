"""_pr_guard.py -- the rules of pr-guard.py, which compiles this file only once
a call has matched its prefilter. Not a command: see pr-guard.py --help."""

import json
import os
import re
import urllib.parse

GITEA = "https://src.opensuse.org/api/v1"
PIN_REF = "refs/remotes/origin/main"
CLEAN_ENV = {"TMPDIR", "LC_ALL", "LANG", "NO_COLOR", "CHANGES_AUTHOR"}
# distro-survey.sh documents these two and takes whole numbers alone.
CLEAN_ENV |= {"DISTRO_SURVEY_BUDGET", "DISTRO_SURVEY_TIMEOUT"}
MAX_DEPTH = 4
MAX_BYTES = 8 << 20
EXPANDED = 64 << 10  # characters a variable's expansions may reach
NET_BUDGET = 40  # seconds all of a call's open-PR lookups may take: the hook's is 60
CONFIG_TIMEOUT = 10  # seconds geectl config show may take


class Rx:
    """A pattern compiled on first use, so a call the prefilter lets through
    never pays for the rules."""

    def __init__(self, pattern):
        self.pattern, self.rx = pattern, None

    def __getattr__(self, name):
        if self.rx is None:
            self.rx = re.compile(self.pattern)
        return getattr(self.rx, name)


# The stamp directory as a path component, in program text or a path.
STAMP = Rx(r"(?<![\w.-])target-gate(?![\w.-])")
# In one shell word a path component ends at a slash, a glob or the word's end:
# a quoted "[ -d …/target-gate ]" that a command only carries names no path.
STAMP_WORD = Rx(r"(?<![\w.-])target-gate(?=[/*?\[]|$)")
# The path a component hangs from: the text back to a quote, space or operator.
PARENT = Rx(r"(?:\$\{\w+\}|[^\s\"'=<>|;&(),`{}])*$")
# The skill's state directory, ~/.local/state/opensuse-packaging (gate.sh's stamps
# in gate/, the incoming reviews' in incoming/): in a placed path; as a word
# spells it, for one the guard cannot place; in program text, which may join it
# from pieces.
STATE_PATH = Rx(r"/\.local/+state/+opensuse-packaging(?:/|$)")
STATE_WORD = Rx(
    r"(?<![\w.\\-])\.local/+state\}?/+opensuse-packaging(?![\w.-])"
    r"|\$\{?XDG_STATE_HOME\}?/+opensuse-packaging(?![\w.-])"
)
STATE_TEXT = Rx(
    r"(?<![A-Za-z])(?i:state(?:_home)?)\}?[\s\"',/+]*opensuse-packaging(?![\w.-])"
    r"|opensuse-packaging[\s\"',/+]*(?:gate|incoming)(?![\w.-])"
)
# Its pieces in a call's text, however the shell assembles them (quotes, braces,
# substitutions, variables): the leaf, which names it in any directory; and with
# it, $XDG_STATE_HOME before its name and the stamps' own layout, with which a
# write the guard cannot place is refused. geectl's state beside it is none.
LEAF = (
    r"(?<![a-z])state\W{0,6}opensuse\W{0,4}packaging"
    r"|opensuse\W{0,4}packaging\W{0,6}(?:gate|incoming)(?![\w.-])"
)
STATE_LEAF = Rx(rf"(?i){LEAF}")
STATE_PIECE = Rx(
    rf"(?i){LEAF}|XDG_STATE_HOME\W{{0,8}}opensuse\W{{0,4}}packaging"
    r"|(?:gate|incoming)/+(?:obs|gitea)/"
)
# The skill's scripts that write there, run unread while they match the pin.
STATE_WRITERS = ("gate.sh", "incoming-review.sh")
# Where a cd the guard cannot place, but which names the state directory, leaves.
STATE_CWD = "/unresolved/.local/state/opensuse-packaging"
# Commands that write no file: they may look at the stamps.
READ_ONLY = {"ls", "cat", "jq", "grep", "head", "tail", "less", "stat", "find"}
READ_ONLY |= {"echo", "printf", "rg", "wc"}
FIND_ACTS = {"-exec", "-execdir", "-ok", "-okdir", "-delete", "-fls", "-fprint"}
FIND_ACTS |= {"-fprint0", "-fprintf"}
# sed and awk read too, unless sed -i, or their program or options name a stamp
# (sed w, awk print >): their valued options, and the ones that give the program.
SED_OPTS = ("efl", ("--expression", "--file", "--line-length"))
SED_PROGRAM = {"-e", "-f", "--expression", "--file"}
AWK_OPTS = (
    "fFvEile",
    ("--file", "--field-separator", "--assign", "--source", "--exec", "--include"),
)
AWK_PROGRAM = {"-f", "-e", "-E", "--file", "--source", "--exec"}
# Separators and interleaved options, so a subprocess argument list reads like
# the command line it becomes.
SEP = r"[\s\"',]+"
OPTS = rf"(?:{SEP}-[^\s\"',]+(?:{SEP}[^-\s\"',][^\s\"',]*)?)*"
# Owners a URL names: API paths and clone URLs. On a geectl or git-obs command line
# its repository options and git-obs "owner/repo#N" ids name owners too. A
# value may be a Python f/b/r string, and hold {placeholders}: an owner that
# holds one is no literal owner.
URL_OWNER = (
    r"repos/([^/\s\"'`]+)/|src\.opensuse\.org(?::\d+)?[:/]+(?!api/)([^/\s\"'`]+)/"
)
API_OWNER = Rx(URL_OWNER)
PREFIX = r"(?:[bBrRuUfF]{1,2}(?=[\"']))?"
CMD_OWNER = Rx(
    URL_OWNER
    + rf"|(?<![\w-])(?:--repo|--?r|--target)(?:={PREFIX}[\"']?|{SEP}{PREFIX}[\"']?)"
    r"([^/\s\"'`]+)/"
    rf"|(?<![\w-])--target-owner(?:={PREFIX}[\"']?|{SEP}{PREFIX}[\"']?)([^\s\"'`]+)"
    r"|(?<![\w/.~$-])([A-Za-z0-9{][\w.{}-]*)/(?:[\w.+-]|\{[^}\s]*\})+#(?:\d|\{)"
)
# A repository only the shell or the program knows is an unknown one.
VAR_REPOS = Rx(r"repos/(?:[\"'`$({]|\s*\+)")
VAR_OPT = Rx(
    r"(?<![\w-])(?:--repo|--?r|--target|--target-owner|--target-repo)(?:=|\s+)"
    r"[\"']?[^\s\"']*[$`]"
)
VAR_WORD = Rx(r"(?:^|\s)(?!-)\S*[$`]")
VARIABLE = Rx(r"[$`]")
BARE_REPO = Rx(r"(?<![\w/.~$:-])([A-Za-z0-9][\w.-]*)/[\w.+-]+(?![\w/])")
LITERAL = Rx(r"[A-Za-z0-9][\w.-]*")
FORGE = Rx(r"(?i:src\.opensuse\.org)(?::\d+)?[:/]+([^/\s]+)/([^/\s]+?)(?:\.git)?/?$")


# Program text splits an argument list any way (['geectl'] + ['request', 'accept']).
WSEP = r"[\s\"',\[\]()+]+"
WOPTS = rf"(?:{WSEP}-[^\s\"',\[\]()+]+(?:{WSEP}[^-\s\"',\[\]()+][^\s\"',\[\]()+]*)?)*"


# tea's flags parse Go-style: a long option may take a single dash.
TEA_LONG = Rx(r"^-(?=[A-Za-z][\w-]+(?:=|$))")
# A method that is not a literal GET or HEAD: a write, or one the text hides.
METHOD = (
    r"(?:[=\s\"',]+)[\"']?(?!(?i:get|head)\b)[^\s\"',-]"
    r"|-X(?!(?i:get|head)\b)[A-Za-z$]"
)
# git-obs, also spelled "git obs" (git runs it as a subcommand).
GIT_OBS = Rx(
    rf"\bgit(?:-obs|[\"']?{OPTS}{SEP}obs)(?![-\w]).*?(?<![-\w])pr[\"']?{SEP}"
    r"(merge|create|forward)(?![-\w])"
)
GIT_OBS_TARGET = Rx(r"(?<![\w-])--(?:target|target-owner|self)\b")
# geectl's PR and request actions in program text, whose references and
# --live the line parse cannot tell; the bot merges a Gitea PR on approval.
GEETL_PR_ACT = Rx(
    rf"\bgeectl[\"']?{WOPTS}{WSEP}(?:(pull-request)[\"']?{WOPTS}{WSEP}"
    r"(merge|approve|decline|reopen)"
    rf"|(request)[\"']?{WOPTS}{WSEP}"
    r"(accept|approve-new|decline|change-state|change-review-state))(?![-\w])"
)


# geectl's PR create in program text; its OBS arm (--target-project) files a request.
GEETL_SUBMIT = Rx(
    rf"\bgeectl[\"']?{WOPTS}{WSEP}pull-request[\"']?{WOPTS}{WSEP}submit(?![-\w])"
)


def geectl_pool_create(ln, ctx, cwd):
    """A geectl pull-request submit in program text on pool or an unnamed repo."""
    return bool(
        GEETL_SUBMIT.search(ln)
        and "--target-project" not in ln
        and pool_or_unknown(ln, ctx, cwd, cmd=True)
    )


# geectl's writes to an open PR's text or reviewers.
GEETL_PR_WRITE = Rx(
    rf"\bgeectl[\"']?{WOPTS}{WSEP}pull-request[\"']?{WOPTS}{WSEP}"
    r"(edit|cancel-review-request)(?![-\w])"
)
GITEA_REF_OWNER = Rx(r"gitea:([^/\s\"'`]+)/")


def pool_ref(ref):
    """A gitea:<owner>/<repo>#<n> reference on pool, or one not read as a
    Gitea or OBS reference."""
    if re.fullmatch(r"obs:\d+", ref):
        return False
    m = re.fullmatch(r"gitea:([^/]+)/[^#]+#\d+", ref)
    return not m or m.group(1).lower() == "pool" or not LITERAL.fullmatch(m.group(1))


def geectl_pool_write(ln):
    """The verb of a geectl PR edit or review-request cancel in program text
    on pool, or naming no literal Gitea owner; None otherwise."""
    m = GEETL_PR_WRITE.search(ln)
    if not m:
        return None
    owners = GITEA_REF_OWNER.findall(ln)
    if not owners or any(
        o.lower() == "pool" or not LITERAL.fullmatch(o) for o in owners
    ):
        return m.group(1)
    return None


def geectl_act(m):
    """(noun, verb) of a GEETL_PR_ACT match."""
    return (m.group(1), m.group(2)) if m.group(1) else (m.group(3), m.group(4))


MERGE_URL = Rx(r"/pulls/[^/\s\"']+/merge(?![-\w])")
DO_MERGE = Rx(
    r"(?i)[\"']Do[\"']\s*:|\bDo\s*=\s*[\"']"
)  # Go reads JSON keys in any case
# OBS's request creation, which geectl request file and friends wrap with the devel-project
# check and a message.
REQUEST_CREATE = Rx(r"/request/?\?(?:[^\s\"'#]*&)?cmd=create(?![\w-])")
# The API's pulls path, or one built from a variable. A web link to a PR
# (src.opensuse.org/pool/x/pulls/3) quoted in a comment is not an endpoint.
PULLS_REF = Rx(r"(?:repos/[^/\s\"'`]+/[^/\s\"'`]+|[})\"'`]|\$\w+)/pulls(?![-\w])")
# A write anywhere in the text: a write method, list-form short options, and
# the request calls of Python and JavaScript.
WRITE = Rx(
    r"(?:-X|--request|--method)[\s=\"',]*(?i:post|patch|put)\b"
    r"|[\"']-[dFT][\"']"
    r"|[(,]\s*data\s*=(?!=)|\.(?:post|patch|put)\s*\("
    r"|\bmethod\s*[=:]\s*[\"'](?i:post|patch|put)"
    r"|\bmethod\s*[=:]\s*(?!None\b)[A-Za-z_$({\[]"
)
# curl or wget on one line: a method that is not a literal GET, a form or file
# upload, or a body without -G (which turns the body into the query).
CURL = Rx(r"\b(?:curl|wget)\b")
CURL_METHOD = Rx(rf"(?<![\w-])(?:(?:-X|--request|--method){METHOD})")
CURL_FILE = Rx(r"(?<![\w-])-[a-zA-Z]*[FT](?=[\s\"'@{$]|$)")
CURL_BODY = Rx(r"(?<![\w-])-[a-zA-Z]*d(?=[\s\"'@{$]|$)")
CURL_GET = Rx(r"(?<![\w-])(?:-[a-zA-Z]*G[a-zA-Z]*|--get)(?![\w-])")
# Body options count on a curl or wget command only: elsewhere
# ("--json" of an argparse parser) they are a program's own flags.
BODY_LONG = Rx(
    r"(?<![\w-])--(?:data(?:-[a-z]+)?|json|form|upload-file|post-data|post-file)\b"
)
# The tool as one quoted element of an argument list, which may span lines.
ARGV_TOOL = Rx(r"[\"'](curl|wget)[\"']")
# urllib's Request and urlopen take the body as the second argument; the
# request() of requests, httpx, urllib3 and http.client the method as the first.
CALL = Rx(r"(?:(?<!\w)(Request|urlopen)|\.(request))\(")
KWARG = Rx(r"\w+\s*=(?!=)")
QUOTED = Rx(r"[bruf]*([\"'])(.*)\1")
HTTPIE = {"http", "https", "xh", "xhs"}
HTTP_TOOLS = HTTPIE | {"curl", "wget"}
GUARDED = HTTP_TOOLS | {"tea", "git-obs", "git", "osc", "gh", "secret-tool", "geectl"}
HTTPIE_VALUED = {
    "-a", "--auth", "-A", "--auth-type", "-o", "--output", "--session",
    "--session-read-only", "--cert", "--cert-key", "--cert-key-pass", "--proxy",
    "--timeout", "--max-redirects", "-p", "--print", "-P", "--history-print",
    "--pretty", "-s", "--style", "--verify", "--ssl", "--ciphers", "--boundary",
    "--default-scheme", "--format-options", "--response-charset", "--response-mime",
}  # fmt: skip
# A request item that sends data: field=value, field:=json, field@file.
HTTPIE_DATA = Rx(r"[^=:@\s]+(?::=|=(?!=)|@)")
# What a call to curl or git-obs api may carry and still provably
# only read: its short flags, the short options that take a value, its long
# flags and the long options that take a value. Anything else may send a body
# or another method; the method option itself must say GET or HEAD, a header
# must not override it.
READ_OPTS = {
    "curl": (
        "sSfLiIvkqG0O46ngNR#",
        "owmHuAexrYyE",
        "silent show-error fail fail-with-body location include head verbose "
        "insecure compressed get no-progress-meter progress-bar http1.1 http2 "
        "create-dirs remote-name ipv4 ipv6 netrc globoff no-buffer remote-time",
        "output write-out max-time header user user-agent referer proxy "
        "connect-timeout retry retry-delay retry-max-time cacert capath cert key "
        "output-dir url dump-header netrc-file noproxy",
    ),
    "git-obs": ("qh", "G", "quiet help", "gitea-config gitea-login"),
}
METHOD_OPT = {"curl": "--request", "git-obs": "--method"}
# git-obs is argparse: a long option may be any unique prefix of its name.
GIT_OBS_LONG = ("--quiet", "--help", "--gitea-config", "--gitea-login", "--method")
GIT_OBS_LONG += ("--data",)
# wget's options that send a body, set the method, or run wgetrc commands that
# may; getopt takes any unique prefix of them.
WGET_WRITES = ("post-data", "post-file", "body-data", "body-file", "method")
WGET_WRITES += ("execute", "config")
WGET_VALUED = "oaOtTwUPQBDiARlIX"  # its short options that take a value
GET = ("GET", "HEAD")
# In program text, anything that may make a request send a body or another
# method: a merge URL near none of them is a GET.
MAY_WRITE = Rx(
    r"(?i:\b(?:data|json|body|form|files|fields?|method|post|put|patch|delete"
    r"|upload)\b)|(?<![\w-])-[a-zA-Z]*[XdFTf]|--(?:request|method|data|json|form"
    r"|upload|post|body|field)|\b(?:urlopen|open|Request|request|fetch|send)\s*\([^()]*,"
)
PUSH = Rx(r"(?<![-\w])push(?![-\w])")
STASH_PUSH = Rx(r"\bstash\s+push\b")
PUSH_POOL = Rx(r"src\.opensuse\.org(?::\d+)?[:/]+pool/|refs\/for\/")
HTTPS = Rx(r"(?i)https?://")
# git push spelled inside program text: judged only by a literal remote.
CODE_PUSH = Rx(
    r"[\"']git[\"']?[\s,]+(?:[\"']?-[Cc][\"']?[\s,]+[\"']?[^\"',\s]+[\"']?[\s,]+)*[\"']?push\b"
)
CODE_DIR = Rx(r"(?<![\w-])-C(?![\w-])|\bcwd\s*=|\bchdir\b")
CODE_ARG = Rx(r"[\s,]*([\"'])([^\"'\n]*)\1")
# The simple references a path word may carry: $NAME and ${NAME}.
VAR_REF = Rx(r"\$(?:\{(\w+)\}|(\w+))")
GLOB = Rx(r"[*?\[]")
# Short options of curl that take a value.
CURL_VALUED = set("EKCbcdDFPHhmoxUQreXYytzTuAw")
COPY_VALUED = {"cp": "tS", "mv": "tS", "install": "mogSt"}
COPY_LONG = {"--suffix", "--no-preserve", "--sparse", "--mode", "--owner", "--group"}
COPY_LONG |= {"--strip-program", "--target-directory"}
# tea's subcommands and their aliases (tea --help).
TEA_SUBS = (
    "logins?|logout|shellcompletion|autocomplete|whoami|issues?|i|pulls?|pr"
    "|labels?|milestones?|ms|releases?|r|times?|t|organizations?|org|repos?"
    "|branch(?:es)?|b|actions|webhooks?|hooks?|comments?|c|open|o"
    "|notifications?|n|clone|C|admin|a|api|help|h"
)
# A tea or osc invocation in program text, which is refused: the tool with an
# option or a subcommand after spaces (osc's, any word that is no URL), or as
# the first element of an argument list (["osc", "-A", url, ...], ['tea'] +
# [...], execFileSync('tea', [...])) followed by one; or a quoted tea with one
# of its main subcommands later on the line, however the program joins them
# ("tea" + " pulls merge", t = "tea"; run([t, "pulls", ...])). A bare word is prose.
NEXT_ARG = r"""["']\s*(?:,\s*[\[(]?|[\])]\s*\+\s*[\[(])\s*[bBrRuUfF]{0,2}["']"""
TEA_MAIN = r"pulls?|pr|issues?|comments?|api|logins?"
RETIRED = Rx(
    r"\bosc\b[\"']?[ \t]+[\"']?(?:-[-\w]|[A-Za-z][\w.-]*(?![\w.-]*://))"
    rf"|\btea\b[\"']?[ \t]+[\"']?(?:-[-\w]|(?:{TEA_SUBS})(?![\w.-]))"
    rf"""|["'](?:[^"'\s]*/)?osc{NEXT_ARG}(?:-[-\w]|[A-Za-z])"""
    rf"""|["'](?:[^"'\s]*/)?tea{NEXT_ARG}(?:-[-\w]|(?:{TEA_SUBS})["'])"""
    rf"""|["'`](?:[^"'`\s]*/)?tea["'`][^\n]*?(?<![\w.-])(?:{TEA_MAIN})(?![\w.-])"""
)
# The arguments of a command whose name only the shell knows that run as tea's
# would: past global options, a write or login verb of its PR, issue and login
# groups, a comment, or an api write or merge.
OPT_SKIP = r"(?:-\S+(?:\s+[^-\s]\S*)?\s+)*"
TEA_ARGV = Rx(
    rf"^{OPT_SKIP}(?:(?:pulls?|pr)\s+{OPT_SKIP}(?:merge|m|create|c|edit|e|close"
    r"|reopen|open|approve|lgtm|a|reject|review|reply|resolve|unresolve|checkout"
    rf"|clean)|(?:issues?|i)\s+{OPT_SKIP}(?:create|c|edit|e|close|reopen|open)"
    r"|logins?\s+(?:helper|git-credential|edit|e|add|delete|default)"
    r"|comments?(?=\s+\S)"
    r"|api(?=\s.*(?:/merge\b|(?:-X|--method)[\s=]*(?!GET\b|HEAD\b)\w"
    r"|(?<![\w-])-[fFd](?![\w-])|--(?:field|Field|data)\b)))(?![\w.-])"
)
# geectl's filing leaves that take a target project: a request into
# openSUSE:Backports:SLE-16.x is refused (scmsync'd from pool). A request
# naming openSUSE:Factory as its target is not refused here: geectl's own
# Factory devel check refuses it unless the source is the recorded devel.
# The rule anchors on --target-project: the filing leaves take no positional
# project, so a project name elsewhere on the line (a source, a message) is
# not the target.
GEETL_REQUEST = Rx(
    r"\bgeectl\b.*?(?<![-\w])(?:request\s+(?:file|refile|file-maintenance-incident"
    r"|refile-maintenance-incident|file-change-devel))(?![-\w]).*?"
    r"--target-project[= ]openSUSE:Backports:SLE-16"
)
# A maintenance or update project, which takes no direct write; one under
# home: is the user's own branch, whatever its name ends in.
MAINT_PRJ = Rx(r"(?!home:)\S+:(?:Update|Maintenance(?::\S*)?)")
# geectl's long options: the global ones, and those of the leaves whose
# operands the guard reads (with the short ones that take a value) -- the
# ones that take a value, then ";" and the rest. Clap takes no abbreviated
# long option, so a prefix is never expanded.
GEETL_GLOBAL = "format instance; debug debug-body live help version"
GEETL_OPTS = {
    "add": ("", ";"),
    "addremove": ("", ";"),
    "adopt": ("", "format; recursive debug debug-body live help"),
    "branch": ("", "format; debug debug-body live help"),
    "branch branch-package": (
        "",
        "format project package target-project target-package revision link-rev linkrev comment add-repositories-block add-repositories-rebuild; debug debug-body live no-devel-project new-package force no-access noaccess add-repositories extend-package-names maintenance with-rpmcrab bypass-devel-guard help",
    ),
    "branch copy-package": (
        "",
        "format source-project source-package target-project target-package revision comment to-api-url to-apiurl; debug debug-body live keep-link expand no-service noservice dont-update-source with-vrev force help",
    ),
    "branch copy-project": (
        "",
        "format source-project target-project comment; debug debug-body with-binaries live with-history make-older make-origin-older no-service noservice resign no-delay help",
    ),
    "branch create": (
        "",
        "project package new-repo-name organization git-branch target-project target-package first-build-deadline-secs; no-devel-project help",
    ),
    "branch detach-branch": (
        "",
        "format project package; debug debug-body live force help",
    ),
    "branch help": ("", "; "),
    "branch link-package": (
        "",
        "format source-project source-package target-project target-package revision vrev cicount; debug debug-body live force missing-target disable-build disable-publish bypass-devel-guard help",
    ),
    "branch link-to-branch": (
        "",
        "format project package; force debug debug-body live help",
    ),
    "branch repair-link": (
        "",
        "format project package; force debug debug-body live help",
    ),
    "branch set-devel-project": (
        "",
        "format project package devel-project devel-package; force debug debug-body live help",
    ),
    "branch set-link-rev": (
        "",
        "format project package revision; force debug debug-body live help",
    ),
    "branch set-link-rev-project": (
        "",
        "format project revision; force debug debug-body live help",
    ),
    "build": ("", "format; debug debug-body live help"),
    "build abort-build": ("", "format; debug debug-body live help"),
    "build build-history": ("", "format limit; debug debug-body live help"),
    "build build-log": (
        "",
        "format start tail multibuild; debug last debug-body last-succeeded lastsucceeded full strip-time summarize live help",
    ),
    "build build-status": ("", "format; debug debug-body live help"),
    "build buildconfig": ("", "alternative-project;"),
    "build buildinfo": ("", "format alternative-project; debug debug-body live help"),
    "build check-constraints": ("", "constraints format; debug debug-body live help"),
    "build check-sonames": (
        "",
        "build-root format against; debug debug-body live help",
    ),
    "build dependson": ("", "format package; debug debug-body live help"),
    "build download-binary": ("", "format output; debug debug-body live help all"),
    "build fileinfo": ("", "format; ext debug debug-body live help"),
    "build help": ("", "; "),
    "build job-history": ("", "format package limit code; debug debug-body live help"),
    "build job-status": ("", "format; debug debug-body live help"),
    "build list-binaries": ("", "format package; debug debug-body live help"),
    "build list-repositories": ("", "format; debug debug-body live help"),
    "build rebuild-package": ("", "format; debug debug-body live help"),
    "build restart-build": ("", "format; debug debug-body live help"),
    "build results": (
        "",
        "format package repository arch code oldstate; debug debug-body live multibuild local-link locallink last-build lastbuild all-instances help",
    ),
    "build wait-for-results": (
        "",
        "format package repository arch code deadline-secs; debug debug-body live multibuild local-link locallink last-build lastbuild help",
    ),
    "build verdict": (
        "",
        "format repo arch repos arches target deadline-secs; debug debug-body live all require-all event-bus help",
    ),
    "build whatdependson": ("", "format; debug debug-body live help"),
    "build wipe-binaries": (
        "",
        "arch repository; all build-disabled build-failed broken unresolvable help",
    ),
    "changelog generate": ("m", "target-project target-package author message; write"),
    "changelog identity": ("", "; help"),
    "changelog validate": (
        "",
        "target-project target-package target-git-ref target-dir entries git-ref expect-cve expect-bug; submission",
    ),
    "check": ("", "format; debug debug-body live help"),
    "check help": ("", "; "),
    "check install-conflicts": ("", "format; debug debug-body live help"),
    "check source-urls": ("", "format; debug debug-body live help"),
    "check source-files": ("", "format; debug debug-body live help"),
    "checkout": ("", "rev;"),
    "checkout-pr": ("", "; help"),
    "commit": (
        "m",
        "message; no-service noservice no-local-services no-server-services no-meta-sync force require-clean-worktree",
    ),
    "config": ("", "format; debug debug-body live help"),
    "config help": ("", "; "),
    "config import-oscrc": ("", "oscrc apiurl alias; force help"),
    "config init": ("", "format; debug debug-body live help"),
    "config show": ("", "format; resolve-identity debug debug-body live help"),
    "diff": ("", ";"),
    "gitea": ("", "format; debug debug-body live help"),
    "gitea branch-get": ("", "format; debug debug-body live help"),
    "gitea branch-head": ("", "format; debug debug-body live help"),
    "gitea branch-list": ("", "format; debug debug-body live help"),
    "gitea build-comment": ("", "project package web-base; help"),
    "gitea cleanup-forks": ("", "user; help"),
    "gitea commit-statuses": ("", "; help"),
    "gitea help": ("", "; "),
    "gitea maintainers": ("", "; help"),
    "gitea raw-file": ("", "ref; help"),
    "gitea repo-create": (
        "",
        "format description default-branch org; private debug debug-body live help",
    ),
    "gitea repo-delete": (
        "",
        "format; force i-know-this-destroys-shipped-history debug debug-body live help",
    ),
    "gitea repo-fork": ("", "format new-name organization; debug debug-body live help"),
    "gitea repo-get": ("", "format; debug debug-body live help"),
    "gitea repo-list": ("", "format owner org; debug debug-body live help"),
    "gitea repo-search": ("", "; help"),
    "gitea repo-tree": ("", "; recursive help"),
    "gitea team-list": ("", "org; help"),
    "gitea team-list-members": ("", "; help"),
    "gitea team-member-get": ("", "; help"),
    "gitea whoami": ("", "; help"),
    "local-build": ("", "format; debug debug-body live help"),
    "local-build build": (
        "kp",
        "format project repository repo arch flavor release timeout-secs alternative-project keep-rpms prefer-packages root; debug debug-body live clean trust-all-projects refresh-image help no-init noinit preinstall-image privileged",
    ),
    "local-build chroot": ("", "project repository repo arch flavor timeout-secs;"),
    "local-build help": ("", "; "),
    "local-build log": ("", "project repository arch flavor tail; full"),
    "local-build periodic-install": ("", "; help"),
    "local-build periodic-status": ("", "; help"),
    "local-build periodic-uninstall": ("", "; help"),
    "local-build precommit": (
        "",
        "format timeout-secs project; debug debug-body live help",
    ),
    "local-build prune": ("", "; apply help"),
    "local-build service-run": (
        "",
        "format mode service timeout-secs project; debug debug-body live help",
    ),
    "local-build spec-cleaner": ("", "format timeout-secs; debug debug-body live help"),
    "local-build wipe": ("", "root project flavor;"),
    "maintenance": ("", "format; debug debug-body live help"),
    "maintenance help": ("", "; "),
    "maintenance maintained-instances": (
        "",
        "format package attribute update-project-attribute; debug debug-body live help",
    ),
    "maintenance maintenance-branch": (
        "",
        "format package attribute update-project-attribute target-project backend release scmsync-base; debug debug-body live help",
    ),
    "meta set": (
        "",
        "project package repo description url clear from-file; force help",
    ),
    "person search": ("", "backend; help"),
    "prjconf clean": ("", "; include-path-dependent help"),
    "prjconf show": ("", "; help"),
    "prjconf validate": ("", "; help"),
    "pull": ("", ";"),
    "push": ("", "; help"),
    "pull-request": ("", "format; debug debug-body live help"),
    "pull-request approve": (
        "",
        "format comment message user group project package commit; debug debug-body live help",
    ),
    "pull-request cancel-review-request": (
        "",
        "format reviewer exclude; all debug debug-body live help",
    ),
    "pull-request comment": (
        "",
        "comment body format parent; debug debug-body live help",
    ),
    "pull-request cleanup": ("", "; help"),
    "pull-request comments": ("", "format; debug debug-body live help"),
    "pull-request decline": ("", "format comment message; debug debug-body live help"),
    "pull-request diff": ("", "; xml help"),
    "pull-request edit": ("", "title body; help"),
    "pull-request help": ("", "; "),
    "pull-request merge": (
        "m",
        "format comment method forward-message allow-missing-factory-dep scmsync-base; debug debug-body force live no-forward help",
    ),
    "pull-request reopen": ("", "format; debug debug-body live help"),
    "pull-request request-changes": (
        "",
        "format comment message user group project package commit; debug debug-body live help",
    ),
    "pull-request validate": ("", "format; debug debug-body live help"),
    "pull-request search": (
        "",
        "backend format state creator repo reviewer reviewer-group target; debug debug-body live help",
    ),
    "pull-request show": ("", "format; debug debug-body live help"),
    "pull-request submit": (
        "",
        "format target-project target-package description changes-entry cve repo head base title body allow-missing-factory-dep source-rev expected-head-sha; debug debug-body live without-cleanup draft allow-parallel-open help",
    ),
    "pull-request withdraw": ("", "format comment message; debug debug-body live help"),
    "remote": ("", "format; debug debug-body live help"),
    "remote add-channels": ("", "; enable-all skip-disabled help"),
    "remote add-containers": ("", "; extend-package-names help"),
    "remote aggregate-package": (
        "",
        "format repository-map; force debug no-sources debug-body disable-publish live help",
    ),
    "remote cat": ("", "format rev; debug debug-body live help"),
    "remote count-scmsync-projects": ("", "format; debug debug-body live help"),
    "remote create-package": (
        "",
        "format title description scmsync; debug debug-body force live help",
    ),
    "remote create-project": (
        "",
        "format title description; debug debug-body live help",
    ),
    "remote create-token": ("", "operation project package description scm-token;"),
    "remote delete-file": ("", "; force help"),
    "remote delete-link": ("", "format; force debug debug-body live help"),
    "remote delete-package": (
        "",
        "format comment message; force bypass-devel-guard debug debug-body live help",
    ),
    "remote delete-project": (
        "",
        "format comment; recursive debug force debug-body live help",
    ),
    "remote delete-token": ("", "; help"),
    "remote devel-packages": ("", "format; debug debug-body live help"),
    "remote devel-project": ("", "format target-project; debug debug-body live help"),
    "remote group-members": ("", "; help"),
    "remote diff-packages": ("", "format; debug debug-body live help"),
    "remote download": ("", "format rev output; debug debug-body live help"),
    "remote help": ("", "; "),
    "remote link-target": ("", "format; debug debug-body live help"),
    "remote list-files": (
        "",
        "format rev; expand include-deleted debug debug-body live help",
    ),
    "remote list-packages": ("", "format; debug debug-body live help"),
    "remote list-projects": ("", "format; debug debug-body live help"),
    "remote list-scmsync-projects": ("", "limit offset; help"),
    "remote list-staging-projects": (
        "",
        "format; no-requests debug no-status debug-body live help",
    ),
    "remote list-tokens": ("", "; help"),
    "remote lock": ("", "comment; help"),
    "remote maintainers": ("", "format; debug debug-body live help"),
    "remote maintainers-union": ("", "format; debug debug-body live help"),
    "remote owners": ("", "format; verbose debug debug-body live help"),
    "remote owners-for-binary": ("", "format; verbose debug debug-body live help"),
    "remote owners-for-package": ("", "; verbose help"),
    "remote package-log": ("", "format range limit; debug debug-body live help"),
    "remote package-meta": ("", "format; debug debug-body live help"),
    "remote package-scmsync": ("", "format; debug debug-body live help"),
    "remote project-diff": (
        "",
        "format include exclude; debug annotate-requests debug-body live help",
    ),
    "remote project-meta": ("", "format; debug debug-body live help"),
    "remote published-version": ("", "format arch; debug debug-body live help"),
    "remote release-package": (
        "",
        "format repository arch target-project target-repository set-release; debug debug-body live no-delay help",
    ),
    "remote release-project": (
        "",
        "format repository arch target-project target-repository set-release; debug debug-body live no-delay help",
    ),
    "remote repo-add": (
        "",
        "arch format path; debug debug-body disable-publish live help",
    ),
    "remote repo-remove": ("", "format; debug debug-body live help"),
    "remote revision-patch": ("", "format; debug debug-body live help"),
    "remote search-packages": (
        "",
        "format devel-project; exact debug debug-body live help",
    ),
    "remote search-packages-by-person": ("", ";"),
    "remote search-projects": ("", "format; exact debug debug-body live help"),
    "remote search-projects-by-person": ("", "format; debug debug-body live help"),
    "remote set-package-meta": (
        "",
        "format title description url scmsync releasename devel-project devel-package add-person from-file remove-person; force debug debug-body live help",
    ),
    "remote set-project-meta": (
        "",
        "format title description url scmsync devel-project from-file add-person remove-person kind; debug debug-body live help",
    ),
    "remote staging-project": (
        "",
        "format; no-requests debug no-status debug-body live help",
    ),
    "remote undelete-package": ("", "format; force debug debug-body live help"),
    "remote undelete-project": ("", "format; debug debug-body live help"),
    "remote unlock": ("", "comment; help"),
    "remote update-package-meta-from-spec": (
        "",
        "format spec; force debug debug-body live help",
    ),
    "remote upload-file": ("", "format from; binary force debug debug-body live help"),
    "remote versions": ("", "format; debug debug-body live help"),
    "remote whois": ("", "format; debug debug-body live help"),
    "request": ("", "format; debug debug-body live help"),
    "request accept": (
        "m",
        "comment forward-message format allow-missing-factory-dep; debug force debug-body live no-forward help",
    ),
    "request add-comment": (
        "",
        "comment body format parent; debug debug-body live help",
    ),
    "request add-review": (
        "",
        "format user group project package comment; debug debug-body live help",
    ),
    "request change-review-state": (
        "",
        "user group project package comment; help",
    ),
    "request change-state": ("", "comment format; debug force debug-body live help"),
    "request decline": ("", "comment format; debug debug-body live help"),
    "request diff": ("", "format; xml debug debug-body live help"),
    "request file": (
        "",
        "format source-project source-package target-project target-package description changes-entry cve allow-missing-factory-dep also-submit-json source-rev entries; debug debug-body live without-cleanup force help",
    ),
    "request file-add-role": (
        "",
        "target-project target-package person person-role group group-role description; help",
    ),
    "request file-change-devel": (
        "",
        "format source-project source-package target-project target-package description; debug debug-body live help",
    ),
    "request file-delete": (
        "",
        "format target-project package repository description accept-in-hours; debug debug-body live whole-project help",
    ),
    "request file-maintenance-incident": (
        "",
        "format source-project source-package target-project release-project description source-rev; debug debug-body live with-cleanup help",
    ),
    "ptf": ("", "format; debug debug-body live help"),
    "request forward-check": (
        "",
        "format batch since user deadline-secs; mine debug debug-body live help",
    ),
    "request help": ("", "; "),
    "request list": ("", "project package state since limit; help"),
    "request list-comments": ("", "format; debug debug-body live help"),
    "request log": ("", "format; debug debug-body live help"),
    "request refile": (
        "",
        "format source-project source-package target-project target-package description changes-entry cve supersede allow-missing-factory-dep also-submit-json source-rev entries; debug debug-body live without-cleanup force help",
    ),
    "request refile-maintenance-incident": (
        "",
        "format source-project source-package target-project release-project description supersede source-rev; debug debug-body live with-cleanup help",
    ),
    "request revoke": ("", "comment format; debug debug-body live help"),
    "request search": (
        "",
        "format request-id project package source-project source-package target-project target-package creator who state type exclude-target-project limit reviewer reviewer-group since target; debug debug-body live with-history with-full-history help",
    ),
    "request show": ("", "format; debug debug-body live help"),
    "request supersede": ("", "format; debug debug-body live help"),
    "request try-change-state": (
        "",
        "comment format; debug force debug-body live help",
    ),
    "resolve": ("", "; help"),
    "rm": ("", ";"),
    "service": ("", "format; debug debug-body live help"),
    "service help": ("", "; "),
    "service list": ("", "format; debug debug-body live help"),
    "service state": ("", "format; debug debug-body live help"),
    "service trigger": ("", "service; help"),
    "status": ("", ";"),
    "update": ("", "rev; continue abort"),
    "version": ("", "format; debug debug-body live help"),
}
# geectl has no subcommand aliases.
# The filing leaves: request file and its kin, which name a target project.
GEETL_FILING = {
    "request file",
    "request refile",
    "request file-change-devel",
    "request file-delete",
    "request file-maintenance-incident",
    "request refile-maintenance-incident",
}
GEETL_SUBMITS = {"request file", "request refile"}
# The request and pull-request verbs that act on a request.
GEETL_REQUEST_VERBS = {
    "request accept",
    "request decline",
    "request revoke",
    "request change-state",
    "request change-review-state",
    "request try-change-state",
    "request supersede",
    "request add-review",
    "request add-comment",
}
GEETL_PULL_VERBS = {
    "pull-request approve",
    "pull-request request-changes",
    "pull-request merge",
    "pull-request decline",
    "pull-request withdraw",
    "pull-request reopen",
    "pull-request cancel-review-request",
}
# The leaves that build locally or run a build in a contributor's checkout
# (reviewer_runs): local-build build and chroot build it, wipe clears its
# root, and service-run, precommit and spec-cleaner run its services or parse
# its spec.
GEETL_BUILDS = {"local-build build", "local-build chroot", "local-build wipe"}
GEETL_SERVICE_RUNS = {
    "local-build service-run",
    "local-build precommit",
    "local-build spec-cleaner",
}
# The working-copy leaves that update a checkout; checkout and update never
# run the source services.
GEETL_CHECKOUTS = {"checkout", "update"}
# The leaves that only read: a read passes where a write does not.
GEETL_READS = {
    "check install-conflicts",
    "check source-files",
    "config show",
    "version",
    "help",
    "remote project-meta",
    "remote package-meta",
    "remote package-scmsync",
    "remote list-files",
    "remote link-target",
    "remote package-log",
    "remote published-version",
    "remote cat",
    "remote whois",
    "remote maintainers",
    "remote owners",
    "remote devel-project",
    "remote search-packages",
    "remote search-packages-by-person",
    "remote search-projects",
    "remote search-projects-by-person",
    "remote list-projects",
    "remote list-packages",
    "remote list-staging-projects",
    "remote staging-project",
    "remote project-diff",
    "remote diff-packages",
    "remote count-scmsync-projects",
    "remote devel-packages",
    "remote maintainers-union",
    "remote versions",
    "remote download",
    "remote owners-for-binary",
    "remote revision-patch",
    "request show",
    "request search",
    "request diff",
    "request log",
    "request list-comments",
    "pull-request show",
    "pull-request search",
    "pull-request comments",
    "build buildinfo",
    "build results",
    "build job-history",
    "build build-log",
    "build buildconfig",
    "build build-history",
    "build job-status",
    "build list-binaries",
    "build list-repositories",
    "build dependson",
    "build whatdependson",
    "build check-constraints",
    "build fileinfo",
    "build download-binary",
    "service list",
    "service state",
    "changelog validate",
    "maintenance maintained-instances",
    "status",
    "diff",
    "changelog identity",
    "gitea commit-statuses",
    "gitea maintainers",
    "gitea raw-file",
    "gitea repo-search",
    "gitea repo-tree",
    "gitea team-list",
    "gitea team-list-members",
    "gitea team-member-get",
    "remote group-members",
    "gitea whoami",
    "person search",
    "prjconf show",
    "prjconf validate",
    "pull-request diff",
    "remote list-scmsync-projects",
    "remote list-tokens",
    "remote owners-for-package",
    "request list",
}
# The group words: a leaf is the group plus its second word.
GEETL_GROUPS = {
    "branch",
    "build",
    "changelog",
    "check",
    "config",
    "gitea",
    "local-build",
    "maintenance",
    "meta",
    "person",
    "prjconf",
    "ptf",
    "pull-request",
    "remote",
    "request",
    "service",
}
# The options that carry a message, whose value geectl_without_message strips
# before a rule reads the line.
GEETL_MSG_OPTS = (
    "-m",
    "--message",
    "--description",
    "--changes-entry",
    "--comment",
    "--body",
    "--title",
    "--also-submit-json",  # geectl_pairs() judges each pair
)
# Every option that takes a value, across the leaves: a value placed
# before the leaf must not be read as a leaf word.
GEETL_VALUED_NAMES = {
    "--" + n for _, spec in GEETL_OPTS.values() for n in spec.split(";")[0].split()
}
GEETL_VALUED_NAMES |= {"--" + n for n in GEETL_GLOBAL.split(";")[0].split()}
GEETL_VALUED_NAMES |= {"-" + c for short, _ in GEETL_OPTS.values() for c in short}
STDIN = ("-", "/dev/stdin")
# printf's conversions (with any flags, width or precision), and a brace
# expansion echo or printf would print expanded.
PRINTF_CONV = Rx(r"%(?!%)([-+ #0]*)([0-9*]*(?:\.[0-9*]*)?)[a-zA-Z]")
# A command position that runs its arguments, or expands to several words:
# "$@", "$*", ${A[@]}.
ARGS_RUN = Rx(r"\$[@*1]|\$\{[@*1]\}")
ARRAY_ALL = Rx(r"\$[@*]|\$\{[@*]\}|\$\{(\w+)\[[@*]\]\}")
BRACES = Rx(r"\{[^{}\s]*(?:,|\.\.)[^{}\s]*\}")
# The body of a brace sequence: integers, or single letters, with a step.
BRACE_SEQ = Rx(
    r"([-+]?\d+)\.\.([-+]?\d+)(?:\.\.([-+]?\d+))?"
    r"|([A-Za-z])\.\.([A-Za-z])(?:\.\.([-+]?\d+))?"
)
# A $ or backtick the shell takes literally (single quotes, $'...', a
# backslash), as the literal-aware text of substitutions(lit=True) spells it.
LIT_CHARS = {"$": "\x02", "`": "\x03"}
UNLITERAL = str.maketrans({v: k for k, v in LIT_CHARS.items()})
ANSI_C = Rx(
    r"\\(x[0-9a-fA-F]{1,2}|u[0-9a-fA-F]{1,4}|U[0-9a-fA-F]{1,8}|[0-7]{1,3}"
    r"|c(?:\\\\?|[^\\])|.)"
)
ANSI_ESC = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b", "f": "\f"}
ANSI_ESC.update({"v": "\v", "e": "\x1b", "E": "\x1b", "\\": "\\", "'": "'"})
ANSI_ESC.update({'"': '"', "?": "?"})
# The word a command substitution leaves, naming its output in ctx.subs.
SUB_WORD = Rx(r"\$__sub(\d+)")

HEREDOC = Rx(r"(?<!<)<<(-?)[ \t]*(?:\\([A-Za-z_][\w.-]*)|([\"']?)([A-Za-z_][\w.-]*)\3)")
SH_SHEBANG = Rx(r"#!\s*\S*/(?:env\s+)?(?:ba|z|da|k)?sh\b")
OPS = set(";&|()<>\n")
FD_MARK = "\x04"  # before the digits of an fd that a redirection operator follows
STDOUT = {">", ">>", ">|", "1>", "1>>", "1>|", "&>", "&>>"}
SEPS = Rx(r"\|\||\|&?|&&|;;&?|;&|[;&()\n]")
ASSIGN = Rx(r"[A-Za-z_]\w*\+?=")
URLISH = Rx(r"://|^[\w.-]+@[\w.-]+:|^[/.~]")
# Environment a canonical script would inherit from a plain assignment.
SENSITIVE = Rx(
    r"PATH|HOME|ENV|BASH_ENV|CDPATH|SHELLOPTS|BASHOPTS|IFS|LD_\w+|PYTHON\w*|PERL\w*"
    r"|NODE_\w+|GIT_\w+|XDG_\w+|OSC\w*|GEECTL\w*|TEA_\w+|CURL_\w+|SSL_\w+|\w*_(?i:proxy)"
)
SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
PYTHON = Rx(r"python[0-9.]*|pypy3?")
KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "!", "{", "}"}
DECLARE = {"export", "declare", "typeset", "local", "readonly"}
WRAPPERS = {  # each with the options that take a value
    "command": "",
    "exec": "-a",
    "nohup": "",
    "time": "-f -o",
    "builtin": "",
    "setsid": "",
    "stdbuf": "-i -o -e",
    "nice": "-n",
    "ionice": "-c -n -p",
    "sudo": "-u -g -C -D -h -p -r -t -U",
    "doas": "-u -C",
    "xargs": "-I -n -P -d -a -E -L -s",
    "busybox": "",
    "fakeroot": "-l --lib --faked -s -i -b",
    "strace": "-a -b -e -E -I -o -O -p -P -s -S -u -U -X --output --trace --user --env",
    "ltrace": "-a -A -D -e -F -l -n -o -p -s -u -w -x --output --library --indent",
    "unshare": "-S -G -R -w --setuid --setgid --root --wd --propagation --setgroups "
    "--map-user --map-group --map-users --map-groups",
    "prlimit": "-p --pid -o --output",
    "systemd-run": "-u --unit -p --property --description --slice -E --setenv --uid "
    "--gid --nice --working-directory -M --machine -H --host --on-active --on-boot "
    "--on-startup --on-unit-active --on-unit-inactive --on-calendar --timer-property "
    "--path-property --socket-property --service-type",
    "nsenter": "-t --target -S --setuid -G --setgid",
    "setpriv": "--reuid --regid --ruid --euid --rgid --egid --groups --inh-caps "
    "--ambient-caps --bounding-set --securebits --pdeathsig --selinux-label "
    "--apparmor-profile --landlock-access --landlock-rule",
}
# Wrappers that take an operand before the command they run (flock's lock file,
# taskset's mask, chrt's priority), or run shell text (flock -c), each with the
# options that take a value.
OPERAND_WRAPPERS = {
    "flock": "-w --wait --timeout -E --conflict-exit-code -c --command",
    "taskset": "",
    "chrt": "-T --sched-runtime -P --sched-period -D --sched-deadline",
}
# util-linux script's long options, those that take a value, and the short
# letters that do.
SCRIPT_LONG = ("--append", "--command", "--echo", "--return", "--flush", "--force")
SCRIPT_LONG += ("--log-in", "--log-out", "--log-io", "--log-timing", "--quiet")
SCRIPT_LONG += ("--logging-format", "--output-limit", "--timing", "--version", "--help")
SCRIPT_VALUED = {"--echo", "--log-in", "--log-out", "--log-io", "--log-timing"}
SCRIPT_VALUED |= {"--logging-format", "--output-limit"}
SCRIPT_SHORT_VALUED = "EIOBTmo"
# Every word unwrap() may take for a wrapper.
WRAPPER_NAMES = {"rtk", "env", "uv", "timeout", "watch", "parallel", "script"}
WRAPPER_NAMES |= set(WRAPPERS) | set(OPERAND_WRAPPERS)
# Per interpreter, the letters of a short-option cluster: code = inline program
# (attached to the cluster, or the next word), module = runs no file, noexec =
# runs nothing, stdin = program on stdin, valued = takes the rest of the cluster
# or the next word, rest = takes the rest of the cluster, digits = takes the
# digits after it.
LANGS = {
    "shell": {"code": "c", "stdin": "s", "valued": "oO", "noexec": "n"},
    "python": {"code": "c", "attached": True, "module": "m", "valued": "WX"},
    "perl": {"code": "eE", "attached": True, "rest": "iMmIxFdD", "digits": "l0C"},
    "node": {"code": "ep", "valued": "r"},
}
LONG = {
    "shell": {"--rcfile": "value", "--init-file": "value"},
    "node": {
        "--eval": "code",
        "--print": "code",
        "--require": "value",
        "--import": "value",
        "--loader": "value",
        "--experimental-loader": "value",
    },
}
# find's actions that run a command, which ends at ";" or "+" (the -dir ones in
# each match's directory); GNU parallel's options that take a value, and the
# placeholders find and parallel fill in.
FIND_EXEC = {"-exec", "-execdir", "-ok", "-okdir"}
PARALLEL_VALUED = (
    "-j", "-N", "-n", "-I", "-S", "-a", "-L", "-l", "-P", "-E", "-d", "-C", "-s",
    "--jobs", "--colsep", "--arg-file", "--delay", "--timeout", "--joblog",
    "--results", "--tmpdir", "--workdir", "--sshlogin", "--basefile", "--env",
    "--tagstring", "--retries", "--memfree", "--load", "--max-args",
    "--max-replace-args", "--max-lines", "--max-chars",
)  # fmt: skip
PLACEHOLDER = Rx(r"\{[\d./#%]*\}")
UV_RUN_VALUED = (
    "--with", "--with-requirements", "--with-editable", "--python", "-p", "--project",
    "--directory", "--package", "--extra", "--group", "--env-file", "--index",
    "--default-index", "-w",
)  # fmt: skip
# env's long options that take a value, and their short letter.
ENV_LONG = (("chdir", "C"), ("unset", "u"), ("split-string", "S"), ("argv0", "a"))
DOCS = (".md", ".rst", ".txt", ".json", ".jsonc", ".changes")

ROUTE = (
    "pool PRs are opened and updated only by {s}/pool-pr.sh DIR, once "
    "{s}/target-gate.sh DIR is green and reviewed for that tree"
)
MESSAGES = {
    "merge": "{0}. Agents never merge a pool PR or someone else's; their own "
    "devel PR only as their own command, in a clone at its head whose tree "
    "{s}/gate.sh stamped GREEN with the review's PASS, in the organisation "
    "Factory's devel project syncs from, a package autoforward-gate.sh calls "
    "ELIGIBLE, with no review pending and the required approvals given: geectl "
    "pull-request merge gitea:OWNER/REPO#N --no-forward --live. Otherwise watch it: "
    "{s}/sr-status.py --pr <owner>/<pkg>#<n>.",
    "skill-pin": "{0}: the skill checkout's pin is set by its real origin; ask the "
    "user. A trusted skill checkout (~/.claude/skills or ~/.agents/skills) moves "
    "only by a plain git fetch or git pull --ff-only from its origin, and no "
    "command plants, moves or removes one or writes its scripts/.",
    "merge-sequence": "{0}. The guard judges the PR head before the call runs, so a "
    "push or commit in the same call can merge a tree nobody checked: merge in a "
    "call of its own.",
    "act-geectl": "{0}: run it as a geectl call of its own, where the guard reads "
    "which request it takes and whether it is live.",
    "create": "{0}: " + ROUTE + ".",
    "push-pr-head": "{0}; a push moves that PR to a tree nobody built. " + ROUTE + ".",
    "push-pool": "{0} opens or moves a pool PR; " + ROUTE + ".",
    "push-unknown": "cannot tell where this push lands ({0}), so it is refused. "
    "Push from the clone to an explicit fork remote and a literal branch, or: "
    + ROUTE
    + ".",
    "push-https": "{0}: a push over HTTPS needs a token, and an agent never handles "
    "one or hands one to the user. Push over SSH: git remote set-url <remote> "
    "gitea@src.opensuse.org:<owner>/<repo>.git (ssh -T gitea@src.opensuse.org "
    "checks the key).",
    "stamp": "{0}: only target-gate.sh writes its stamps. Run {s}/target-gate.sh "
    "DIR --build (or --remote), then {s}/target-gate.sh DIR --review FILE.",
    "state": "{0}: only the skill's own gate.sh, as merged, writes the stamps in "
    "~/.local/state/opensuse-packaging, and one written any other way is forged. Run "
    "{s}/gate.sh in the checkout (gate.sh --review FILE records the review).",
    "state-unread": "{0}. The skill's scripts write the stamps only run unread: by "
    "their own path in its scripts/, every file there as merged at the pinned ref. "
    "Run {s}/gate.sh by that path; if the skill checkout differs from the pinned ref, "
    "bring it back first (git status there, then git merge --ff-only of the ref).",
    "state-unplaced": "{0}: the guard cannot tell where it writes, and the call names "
    "the skill's state directory (~/.local/state/opensuse-packaging), where only the "
    "skill's own gate.sh writes. Write to a literal path outside it (a directory made "
    "in an earlier call), and look at or copy the stamps in a call of their own.",
    "bot-directive": '{0}: autogits merges a PR on a maintainer\'s "merge ok", and the '
    'group-review bot reviews on an "@group : approve" line, so no comment, review or '
    "request message carries one. Reword it.",
    "bot-directive-unknown": "cannot read {0} now, so it is refused. Pass the text "
    'inline, or write its file in one call and pass "$(cat FILE)" in the next.',
    "cleanup-devel-source": "{0}: cleanup would delete the source package on accept: "
    "pass --without-cleanup when the source is not a home: project.",
    "devel-first": "{0}: a package goes to its devel project first, never straight "
    "to openSUSE:Factory from a home: branch; a new package, or one Factory records "
    "no devel project for, is submitted to a devel project, which forwards it. For "
    "the latter, {s}/devel-of.sh --find PKG names where it is developed: submit "
    "there, then register it with geectl request file-change-devel (an OBS devel "
    "package only: a git-backed one is listed in Factory's devel_packages).",
    "change-devel-git": "{0}: Factory declines a change_devel request for a "
    "git-backed devel package; its devel project is named only in "
    "pkgs/_meta/devel_packages of openSUSE/Factory on src.opensuse.org. Report "
    "the package to the user.",
    "change-devel-unknown": "cannot read whether {0} is git-backed, so it is "
    "refused: Factory declines a change_devel request for a git-backed devel "
    "package. Retry, or name the source project and package literally.",
    "emulated-build": "{0}: that build is emulated, and builds are native only. "
    "Other architectures build on OBS: geectl build rebuild-package, wait-for-results, "
    "build-log.",
    "backports": "{0}: openSUSE:Backports:SLE-16.x is scmsync'd from pool and "
    "takes no requests; " + ROUTE + ".",
    "request-api": "{0}: file requests with geectl (geectl request refile ... "
    "--supersede ID supersedes exactly the one named), which checks the devel "
    "project and the message.",
    "retired-tool": "tea and osc are not skill tools; use geectl (see "
    "references/geectl-usage.md), or hand the step to the user ({0}).",
    "maintenance": "{0}: no direct writes into maintenance/update projects — use "
    "geectl maintenance maintenance-branch + geectl request file-maintenance-incident.",
    "maintenance-unknown": "cannot tell where {0} lands, so it is refused. Run it in "
    "the checkout, or name the checkout or the project literally.",
    "request-message": "{0}: one headline of ≤160 characters of prose saying what it "
    'does; what the reviewer needs may follow as "- " lines of ≤100 characters, 1000 in '
    'all ("- Stage with sr#N"). Build, sweep and session status go to the user, not here.',
    "request-unknown": "cannot tell where {0} goes, so it is refused. Name its "
    "projects literally, or set them in this call.",
    "request-pair": "{0}: the guard cannot read the submit pair this files, so it "
    "is refused. Write the option out literally, and its value too or as "
    '"$(cat FILE)", FILE written in an earlier call: one JSON object '
    "with source_project, source_package and changes_entry (optional: "
    "target_project, target_package, cves, without_cleanup, source_rev), each once.",
    "command-unknown": "cannot tell which command {0} runs, so it is refused. Name "
    "the command literally.",
    "gate-sequence": "{0}. The guard judges the tree before the call runs, so "
    "this one can commit or file a tree the gate never saw: run {s}/gate.sh (and "
    "--review) in one call, geectl commit alone in the next, and geectl request file in the one after.",
    "request-no-message": "{0}: with no message geectl opens an editor, and the call "
    "hangs until it times out. Pass -m MSG for a commit, --description (and "
    "--changes-entry) for a request.",
    "request-message-unknown": "cannot read {0} now, so it is refused. Pass the "
    "message inline, or write its file in one call and file the request in the next.",
    "pr-message": "{0}: a PR's title is one headline of ≤160 characters saying what it "
    "does, and its description takes a request message's brevity: ≤160 characters of "
    'prose, "- " lines of ≤100, 1000 in all. Build, gate and review status go to the '
    'user, not here (references/request-text.md "SR and PR messages").',
    "pr-message-unknown": "cannot read {0} now, so it is refused. Pass the text "
    'inline, or write its file in one call and pass "$(cat FILE)" in the next.',
    "request-target": "{0}: submit to the devel project Factory names for the package "
    "({s}/devel-packages.sh lists it beside each name), or to the project a link "
    "points at, never to the project a sweep went through.",
    "request-target-unknown": "cannot read {0}, so it is refused. A failed or slow "
    "OBS read is transient, not a guard fault: record it as the blocker and retry "
    "once at a later slot, without reading the guard or the environment. Or name "
    "the source and target literally: geectl request file --source-project SRC_PRJ "
    "--source-package PKG --target-project DST_PRJ.",
    "sr-cleanup": "{0} leaves its branch behind once accepted. Drop --without-cleanup "
    "so OBS deletes it (and the subproject, if it was the last package there).",
    "request-link": "{0}: the branch carries that project's package and history, so "
    "the request would rewrite the target's .changes with them. Branch from the "
    "target (geectl branch branch-package --project TARGET --package PKG) and submit from that branch.",
    "request-link-factory": "{0}: Factory takes a package from its devel project, "
    "which reviews it first. Submit the branch to the project it links to, and "
    "forward from there once it is accepted.",
    "interpreter": "{0}: a .sh file is a shell script and a .py file a Python one; "
    "the wrong interpreter fails on its first lines, and a pipe hides that. Run "
    "bash X.sh or python3 X.py, or the script by its path.",
    "sleep": "{0}: a fixed wait holds the session while nothing is checked. Wait on "
    "the event: geectl build verdict PRJ PKG for an OBS build, geectl request "
    "show ID for a request (read it now, again in a later call), "
    "{s}/build-wait.sh PGID LOG for a local build (--no-summary: any other local "
    "job, such as geectl local-build build DIR --live, a vendor or cargo run), or check back in a later call.",
    "rdelete-pending": "{0}: OBS revokes every request that still comes from what "
    "it deletes, new, review and declined alike, and a project takes its packages' "
    "requests with it. Delete one package at a time with plain geectl remote "
    "delete-package PRJ PKG --live, which refuses while a request involves it, then the emptied project "
    "with geectl remote delete-project PRJ --live.",
    "rdelete-unknown": "cannot tell what {0} deletes, so it is refused. Name the "
    "project, package and options literally, or loop over a literal list.",
    "exec-unreadable": "cannot read {0} before it runs, so it is refused. Create "
    "the file in one call and run it in the next.",
    "exec-written": "{0} is written by this same call, so the guard would judge "
    "what it held before. Run it in a separate call so it can be read.",
    "exec-unresolved": "cannot tell which file {0} names, so it is refused. Run "
    "the script by a literal path.",
    "canonical-env": "{0}: the skill's scripts run unread only in the environment "
    "they were given. Drop the change (allowed: TMPDIR, LC_ALL, LANG, NO_COLOR, "
    "CHANGES_AUTHOR, DISTRO_SURVEY_BUDGET, DISTRO_SURVEY_TIMEOUT) and pass values "
    "as arguments.",
    "canonical-read": "{0}: the skill's scripts find their siblings from their own "
    "path, so they are run by path ({s}/NAME ...), never sourced or fed on stdin.",
    "credential": "{0}: a login is read only by the tool that owns it (geectl, "
    "git-obs, gh). Run that tool or a skill script; ls and stat may look.",
    "askpass": "{0}: an askpass program hands git or ssh a password. git-obs's "
    "credential helper and SSH carry the logins.",
    "secret": "{0}: it prints a secret. Check a login without it: geectl config show, "
    "git-obs -G src.opensuse.org api /user.",
    "auth": "{0}: a credential on a command line lands in logs and transcripts. "
    "Let the tool authenticate: geectl, git-obs -G src.opensuse.org api.",
    "api": "{0} goes past the tools that hold the login. OBS: geectl's typed reads "
    "(remote/request/build); Gitea: git-obs -G src.opensuse.org api PATH; or the skill's scripts.",
    "scm-commit": "{0}: a scmsync checkout, whose sources OBS syncs from git. A "
    "change goes by a pull request to that repository, never geectl commit; its "
    "gate.sh stamp still lets the forward (geectl request file) through.",
    "incoming-self": "{0}: only the incoming-review agent records its review of a "
    "contributor's submission ({s}/incoming-review.sh --record), and a verdict "
    "another session wrote is no review. Start that agent, or stop and report.",
    "incoming-reviewer": "{0}: the incoming-review and changes-review agents review "
    "and record; accepting, approving, commenting and declining are their caller's "
    "steps, on the user's go. Report the verdict instead.",
    "incoming-parse": "{0}: the incoming review reads a contributor's submission as "
    "text, and a spec's macros, a build or a source service run the contributor's "
    "code. gate.sh parses it in its sandbox once the user said go; record the "
    "review from the text alone.",
    "incoming-accept": "{0}. A contributor's request is accepted only once "
    "{s}/incoming-review.sh recorded PASS or FIXABLE for exactly what it holds now, "
    "one plain submit into Factory's devel project of a package the user maintains "
    "and may move unattended, and then only on the user's go: run the incoming "
    "review first, or leave the request to the user.",
    "incoming-approve": "{0}. A contributor's devel PR is approved only by git-obs "
    "pr review approve --commit SHA OWNER/REPO#N (geectl's approve of a gitea: "
    "reference is refused, --commit or not), once {s}/incoming-review.sh "
    "recorded PASS or FIXABLE at that head, in the devel organisation of a package "
    "the user maintains and may move unattended, and then only on the user's go. "
    "The bot merges it; agents never merge. An API review POST asks the user "
    "too, without the review's facts.",
    "harness": "{0}: the installed guard, Claude Code's settings and the opencode "
    "plugins are the user's to change, by hand; no agent command writes, moves or "
    "deletes them.",
    "incoming-hold": "{0}: the guard cannot tell whether an accepted FIXABLE review "
    "still waits for its follow-up in devel, so the Factory forward is refused. A "
    "failed lookup may pass on a retry; a review record that does not read is the "
    "user's to repair or remove.",
    "lockstep": "{0}. A lockstep pair (one spec pins the other: Requires: X = V) "
    "reaches Factory in one staging or breaks Tumbleweed: file both in one request, "
    "the partner as geectl request file --also-submit-json. If a half is already "
    'on file, name it in the description: "- Stage with sr#N (<pkg>)". If the '
    "partner cannot be filed now, hold both, and revoke a half already filed.",
    "lockstep-unknown": "{0}: the guard cannot tell whether this filing is half of "
    "a lockstep pair, so it is refused. A failed lookup may pass on a retry.",
    "incoming-path": "{0}: the guard looks command names up on its own PATH, so a "
    "call of this agent that names PATH, BASH_ENV, ENV= or PS4, the hash builtin, "
    "a nameref, allexport, arithmetic or a shell's rc file is refused, whatever it "
    "does with them, and so is one that sets a "
    "variable by a name it does not write out, runs a command word held in a "
    "variable or sources a file. Write every command out literally; a search for "
    "such a word takes its pattern from a file (grep -f FILE).",
}
# Allowed only on the user's go: the harness asks them. opencode cannot ask, so
# its plugin refuses: on the agent's own commit or request that names a step to
# take and retry, never a geectl or git-obs command to hand the user.
ASKS = {
    "lockstep-unknown": "{0}: the guard could not finish checking whether this "
    "filing is half of a lockstep pair (Requires: X = V). If it is, the partner's "
    'open request must be named with "- Stage with sr#N (<pkg>)".',
    "comment": "{0}: a comment is public and speaks for the user. Post only "
    "what they asked for, as they approved it; a note for them goes in your report.",
    "accept-forward": "{0}: only {s}/autoforward-gate.sh's ELIGIBLE moves a package "
    "unattended (no reviewer; your package, or an unowned one in a project you "
    "maintain; Factory's devel project). Otherwise it needs the user's go.",
    "rm-checkouts": "{0}, and other work may be using them. Remove one checkout "
    "per rm (separate rm commands in one call pass), or it needs the user's go.",
    "eval-dynamic": "{0}: the guard cannot read the commands this runs, so it "
    "cannot judge them. Write them out literally, or it needs the user's go.",
    "gate-stamp": "{0}. Run {s}/gate.sh in the checkout, commit in the next "
    "call, and file once gate.sh --review recorded the change review's PASS.",
    "build-evidence": "{0}. Record its build first: {s}/gate.sh with --build-log LOG "
    "(a local build of this tree), or gate.sh DIR --obs-build once OBS built the "
    "commit (for a Leap, Backports, SLFO or Maintenance target: gate.sh DIR "
    "--obs-build --target <that project>; --repos and --arches REGEX add the "
    "target's); then file.",
    "gate-args": "{0}, so the guard cannot see whether --review is among them. "
    "Write {s}/gate.sh's arguments out literally (no --review is involved).",
    "others-item": "{0}: it changes someone else's request or PR, or speaks on it, "
    "under the user's name; that is the user's call.",
    "others-request": "{0}: closing, superseding, reopening or wiping a request or PR "
    "someone else filed acts on their work as a decline does, and --force skips its "
    "open reviews; that is the user's call.",
    "review-self": "{0}: only the changes-review agent that ran the review records "
    "it -- an agent of that type (agent_type changes-review), not a general-purpose "
    "one given the review to do (agents/changes-review.md runs {s}/gate.sh --review "
    "itself), and a PASS the "
    "author wrote is no review. Without such an agent, stop at REVIEW-PENDING and "
    "leave this command to the user.",
    "incoming-accept": "{0}. A contributor's request: accept it only on the user's "
    "go, given with this review and these facts in front of them.",
    "cleanup-accept": "{0}. It accepts itself on its accept_at date; accepting it "
    "now is the user's call, and where the harness cannot ask it waits for the "
    "user in an interactive session.",
    "incoming-approve": "{0}. A contributor's PR: approve it only on the user's go, "
    "given with this review and these facts in front of them; the bot then merges it.",
    "incoming-hold": "{0}: its review was FIXABLE, its follow-up fix is not in devel "
    "yet, and openSUSE:Factory does not show what was accepted. Forward only on the "
    "user's go (they may decide no follow-up is needed); else commit the fix to "
    "devel, gate it, then forward.",
    "accept-forwards": "{0}: an accept never forwards; the forward is a request of "
    "its own, judged after {s}/forward-check.py, and an accepted FIXABLE review holds "
    "it. Accept with geectl request accept ID --no-forward (pull-request merge "
    "refuses --no-forward on an obs: reference) and file the forward separately.",
    "build-arch": "{0}: the guard cannot tell which architecture this builds for, "
    "and builds are native only. Name --arch literally, or it needs the user's go.",
    "cleanup-devel-source": "{0}: cleanup would delete the source package on accept: "
    "pass --without-cleanup when the source is not a home: project.",
    "cleanup-forks": "{0}: it deletes Gitea forks and their OBS test projects, which "
    "other work may still use; that is the user's call. Its dry run (no --live) "
    "lists what it would delete.",
    "geectl-unknown-live": "{0}: the guard has no rule for this geectl leaf, so it "
    "cannot judge what --live changes. Check the name (geectl help); a dry run "
    "without --live passes.",
    "geectl-skip": "{0} switches off a check geectl makes before it writes. Fix what "
    "the check reports (a dry run without the option lists it); overriding it is "
    "the user's call.",
    "incoming-hold-repo": "{0}: its review was FIXABLE, and as devel does not sync "
    "from the repository reviewed, the guard could not check whether its follow-up "
    "fix is in devel, nor compare openSUSE:Factory with what was accepted. Forward "
    "only on the user's go.",
}


# Credentials a message may echo from a remote URL or a command: a URL's
# password (or a token as its user), an Authorization value, a token= value.
SECRETS = (
    (Rx(r"(://[^/\s:@]*:)[^/\s@]+@"), r"\1[REDACTED]@"),
    (Rx(r"(://)[\w-]{20,}@"), r"\1[REDACTED]@"),
    (
        Rx(
            r"(?i)(\b(?:authorization:\s*(?:(?:token|bearer|basic)\s+)?|token\s+"
            r"|bearer\s+))[^\s\"'`]+"
        ),
        r"\1[REDACTED]",
    ),
    (Rx(r"(?i)(token=)[^\s&\"'`]+"), r"\1[REDACTED]"),
)


def redact(text):
    for rx, repl in SECRETS:
        text = rx.sub(repl, text)
    return text


class Blocked(Exception):
    def __init__(self, rule, kind, detail):
        super().__init__(detail)
        self.rule, self.kind, self.detail = rule, kind, detail

    def __str__(self):
        return redact(
            f"pr-guard: BLOCKED [{self.rule}] "
            + MESSAGES[self.kind].format(self.detail, s=scripts_path())
        )


def block(rule, detail, kind=None):
    kind = kind or (rule if rule in MESSAGES else rule.split("-", 1)[0])
    raise Blocked(rule, kind, detail)


def unsure(why):
    block("push-unknown", why, "push-unknown")


class Asked(str):
    """A verdict that asks the user instead of refusing: pr-guard.py turns it
    into the hook's permission prompt."""

    ask = True


def ask(ctx, rule, detail, hint=""):
    """Record that the call needs the user's go; judging goes on, and a
    refusal anywhere in the call still wins. hint: a sentence to append."""
    text = ASKS[rule].format(detail, s=scripts_path())
    msg = redact(f"ASK [{rule}] " + text + (hint and " " + hint))
    if msg not in ctx.asks:
        ctx.asks.append(msg)


class Ctx:
    """Per-event state: the hook's cwd, remotes a command defines before it
    pushes, heredoc bodies, environment changes, variable values, the files the
    call writes, and memoised lookups."""

    def __init__(self, cwd, tool=None, background=False):
        import time

        self.cwd = cwd
        self.tool = tool  # the harness's tool name
        self.background = background  # a call that does not hold the session
        self.slept = 0.0  # the seconds this call's sleeps add up to
        self.remotes = {}
        self.prs = {}
        self.devel = {}  # Factory's devel project per package, "" for none
        self.deadline = time.monotonic() + NET_BUDGET  # of the open-PR lookups
        self.warm = False  # an OBS read has run in this call
        self.owners = {}
        self.scanned = set()
        self.canon = {}
        self.docs = []
        self.exported = []
        self.values = {}
        self.written = set()
        self.lit_values = {}  # the values, as literal-aware text
        self.wrappers = set()  # functions that run their arguments ("$@")
        self.in_function = 0  # inside a function body, where "$@" is its arguments
        self.subs = []  # what each command substitution writes, as literal-aware text
        self.sub_bodies = []  # each command substitution's text, as ctx.subs counts them
        self.asks = []  # what the user must approve: ASKS findings, in order
        self.users = {}  # the OBS account, looked up once
        self.writers = []  # what in the call can write (note_write)
        self.seq = 0  # the commands judged so far, for the writers' order
        self.command = None  # the Bash call's whole text
        self.loops = []  # where the loops around this command start
        self.pipe = 0  # the pipelines judged so far; cur_pipe: this command's
        self.cur_pipe = 0
        self.bg = set()  # the commands sent to the background with &
        self.traps = []  # trap commands, judged when the call has run
        self.any_bg = False  # the call sends something to the background
        self.gate_pending = []  # stamped commits and submits, for gate_writers
        self.agent = None  # the harness's agent type for the call (agent_type)
        self.state_named = False  # the call's text names the state directory
        self.unread = []  # the skill scripts being read that run unread as merged
        self.made = set()  # what the call's writers made, which may lead anywhere
        self.reading = []  # the scripts being read, innermost last
        self.texts = []  # every shell text judged: scripts, eval and trap strings
        self.dynamic = []  # the variables set by a name only the shell knows
        self.pushed = False  # a git push or send-pack was judged
        self.push_word = False  # a command has the word push or send-pack
        self.fd_vars = set()  # descriptors a {name}> redirection allocates
        self.depth = 0  # of the command judged: 0, the agent's own


def git(cwd, gargs, *args):
    """stdout of a local git query, or None when it fails."""
    import subprocess

    if not cwd:
        return None
    # a replace ref would let one commit read as another's tree (pinned())
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_NO_REPLACE_OBJECTS="1")
    try:
        r = subprocess.run(
            ["git", "-C", cwd, *gargs, *args],
            capture_output=True,
            text=True,
            timeout=10,
            env=env,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout.strip() if r.returncode == 0 else None


def remote_owners(ctx, cwd):
    """Owners of the src.opensuse.org remotes of cwd, counting remotes this
    call adds; geectl and git-obs act on those when no repository is named."""
    if cwd not in ctx.owners:
        out = git(cwd, (), "remote", "-v")
        owners = set()
        for line in (out or "").splitlines():
            parts = line.split()
            m = FORGE.search(parts[1]) if len(parts) > 1 else None
            if m:
                owners.add(m.group(1).lower())
        ctx.owners[cwd] = owners
    added = [FORGE.search(u) for (d, _), u in ctx.remotes.items() if d == cwd]
    return ctx.owners[cwd] | {m.group(1).lower() for m in added if m}


def pool_or_unknown(text, ctx, cwd, cmd=False, extra=None):
    """False only when every owner the text names -- or, naming none, every
    remote of cwd -- is a literal owner other than pool. cmd: a geectl or git-obs
    command line, whose repository options name owners too."""
    if VAR_REPOS.search(text) or (cmd and VAR_OPT.search(text)):
        return True
    found = [
        next(g for g in m.groups() if g)
        for m in (CMD_OWNER if cmd else API_OWNER).finditer(text)
    ]
    if extra is not None:
        found += extra.findall(text)
    if not found:
        owners = remote_owners(ctx, cwd)
        return not owners or "pool" in owners
    return any(o.lower() == "pool" or not LITERAL.fullmatch(o) for o in found)


def code_lines(text):
    """A program's lines, a backslash-newline joining two as the shell, Python
    and Perl do -- not after a comment line, which its newline ends."""
    out, cur = [], ""
    for ln in text.split("\n"):
        if not cur and ln.lstrip().startswith("#"):
            continue
        if (len(ln) - len(ln.rstrip("\\"))) % 2:
            cur += ln[:-1]
            continue
        out.append(cur + ln)
        cur = ""
    if cur:
        out.append(cur)
    return out


SWITCHES = "an own merge runs under the default login and instance, the account checked"


def git_obs_merge(args, ctx, cwd):
    """A command line of git-obs's PR merge: own_merge() of the one PR it
    names, with --now (without it git-obs schedules the merge for whatever
    head the PR has once its checks pass); False for any other git-obs
    command."""
    rest = git_obs_rest(args)
    words = [a for a in rest if a[:1] != "-"]
    if words[:1] != ["pr"] or words[1:2] != ["merge"]:
        return False
    what = "a git-obs PR merge"
    if len(rest) != len(args):
        block("merge-git-obs", f"{what} with {args[0]}: {SWITCHES}", "merge")
    if [a for a in rest if a[:1] == "-"] != ["--now"]:
        block("merge-git-obs", f"{what}: give --now and no other option", "merge")
    ids = words[2:]
    item = ids[0] if len(ids) == 1 and not VARIABLE.search(ids[0]) else ""
    own_merge("merge-git-obs", "git-obs", item, ctx, cwd)
    return True


def tool_rules(ln, ctx, cwd, own=False):
    """git-obs, on one command line or one line of a program, and geectl's
    PR acts in program code. own: a merge own_merge() let through."""
    m = GIT_OBS.search(ln)
    # A PR id or repository held in a variable names no owner.
    held = bool(m) and bool(VAR_WORD.search(ln[m.end() :]))
    if m and m.group(1) == "merge" and not own:
        block("merge-git-obs", "a git-obs PR merge")
    if m and m.group(1) == "create":
        if not GIT_OBS_TARGET.search(ln) or pool_or_unknown(ln, ctx, cwd, True):
            block("create-git-obs", "a git-obs PR create towards pool")
    if m and m.group(1) == "forward":
        if held or pool_or_unknown(ln, ctx, cwd, True, BARE_REPO):
            block("create-git-obs", "a git-obs PR forward on pool")
    m = GEETL_PR_ACT.search(ln)
    if m:
        noun, verb = geectl_act(m)
        block(
            "merge-geectl",
            f"a geectl {noun} {verb} in program code",
            "merge" if verb in ("merge", "approve") else "act-geectl",
        )
    if geectl_pool_create(ln, ctx, cwd):
        block("create-geectl", "a geectl PR submit on a pool (or unnamed) repository")
    verb = geectl_pool_write(ln)
    if verb:
        block(
            "create-geectl",
            f"a geectl PR {verb} in program code on a pool (or unnamed) PR",
        )


def expansions(words, ctx, cwd):
    """The spellings of the words that hold variables this call set."""
    return [
        e for w in words if VARIABLE.search(w) for e in substitute(w, ctx, cwd) or ()
    ]


def geectl_sub(run):
    """(leaf, its arguments) of a geectl argv: the leaf is the first word, or
    the group plus its second word, past the global options, which may stand
    before, between or after the leaf and stay in the arguments so --live is
    seen. A valued option before the leaf has its value skipped, so the value
    is not read as a leaf word."""
    leaf, args, i = [], [], 1
    while i < len(run):
        a = run[i]
        if a == "--":
            args.extend(run[i:])
            break
        if a.startswith("-") and a != "-":
            args.append(a)
            base = a.partition("=")[0]
            if "=" not in a and base in GEETL_VALUED_NAMES and len(leaf) < 2:
                i += 1
                if i < len(run):
                    args.append(run[i])
            i += 1
            continue
        if not leaf:
            leaf.append(a)
        elif len(leaf) == 1 and leaf[0] in GEETL_GROUPS:
            leaf.append(a)
        else:
            args.append(a)
        i += 1
    return (" ".join(leaf) if leaf else None, args)


def geectl_args(leaf, args):
    """(options as (flag, value), operands) of the arguments of a geectl leaf,
    which may carry geectl's global options too. An unknown leaf parses with
    the globals only, so it passes the guard as an unknown leaf did."""
    short, spec = GEETL_OPTS.get(leaf, ("", ";"))
    valued, names = long_names(spec)
    gvalued, gnames = long_names(GEETL_GLOBAL)
    return parse_opts(args, short, valued + gvalued)


def geectl_without_message(run):
    """A geectl argv without the value of a message option (-m/--message,
    --description, --changes-entry, --comment, --body, --title, and the pairs
    of --also-submit-json, which geectl_pairs() judges), so a project name
    inside message text cannot trip a rule. Clap takes no abbreviated long
    option, so the names are matched whole."""
    out, i = [], 0
    while i < len(run):
        a = run[i]
        if a in GEETL_MSG_OPTS:
            i += 2
            continue
        if a.partition("=")[0] in GEETL_MSG_OPTS or a.startswith("-m") and len(a) > 2:
            i += 1
            continue
        out.append(a)
        i += 1
    return out


def geectl_keys(leaf, args, ctx, cwd):
    """The options of a geectl call, those a variable of this call holds too;
    a message's text is none."""
    opts, pos = geectl_args(leaf, geectl_without_message(args))
    keys = {k for k, _ in opts}
    for a in filter(VARIABLE.search, pos):
        keys |= {w for t in substitute(a, ctx, cwd) or () for w in t.split()}
    return keys


def geectl_live(run, ctx, cwd):
    """A --live run of gitea cleanup-forks, which deletes forks and test
    projects, or of a leaf the guard does not know: what it changes is unknown."""
    for one in geectl_runs(run, ctx, cwd):
        leaf, args = geectl_sub(one or run)
        if leaf is None or "--live" not in geectl_keys(leaf, args, ctx, cwd):
            continue
        if leaf == "gitea cleanup-forks":
            ask(ctx, "cleanup-forks", f"geectl {leaf} --live")
        elif leaf == "request approve-new":
            reviewer_acts(ctx, f"geectl {leaf}")
            block("incoming-accept", f"geectl {leaf} accepts every new request at once")
        elif one is None or leaf not in GEETL_OPTS:
            hint = (
                "no filing rule was checked for its submit actions: file submits with "
                "geectl request file --also-submit-json, where each pair is judged."
                if leaf == "request file-multi-action"
                else ""
            )
            ask(ctx, "geectl-unknown-live", f"geectl {shown(leaf)} --live", hint)


# The architectures a host builds natively, beyond its own.
NATIVE = {"x86_64": {"x86_64", "i386", "i486", "i586", "i686"}}
# The kernel's names for an architecture that OBS spells otherwise (macOS
# reports arm64, the BSDs amd64).
MACHINE = {"arm64": "aarch64", "amd64": "x86_64"}


def geectl_arch(run, ctx, cwd):
    """A geectl local-build build or chroot for an --arch the host does not
    run natively: an emulated build."""
    import platform

    leaf, args = geectl_sub(run)
    if leaf not in ("local-build build", "local-build chroot"):
        return
    native = os.environ.get("PR_GUARD_ARCH") or platform.machine()
    native = MACHINE.get(native.lower(), native)
    for k, v in geectl_args(leaf, args)[0]:
        if k != "--arch":
            continue
        arches = spellings(v, ctx, cwd, False)
        if not arches:
            ask(ctx, "build-arch", f"geectl {leaf} --arch {shown(v)}")
        for arch in arches or []:
            if arch not in NATIVE.get(native, {native}):
                block("emulated-build", f"a geectl {leaf} for {arch} on {native}")


def geectl_rules(seg, request=None):
    """The geectl rules on a command line: request is the line without its
    message, which only describes the request. A filing into Backports is
    refused. A filing that targets Factory directly is not refused here:
    geectl's own Factory devel check refuses it, so the guard does not repeat
    it."""
    if GEETL_REQUEST.search(seg if request is None else request):
        block("backports", "a geectl request to openSUSE:Backports:SLE-16.x")


def geectl_request_args(run, ctx, cwd):
    """geectl_rules on a geectl command line and on the values its variables
    hold (a loop's words included); a filing whose non-message argument holds
    a value only the shell knows is refused: where it goes is unknown."""
    rest = geectl_without_message(run)
    extra, unknown = [], None
    for k, a in enumerate(rest[1:], 1):
        if not VARIABLE.search(a):
            continue  # a literal
        spellings = substitute(a, ctx, cwd)
        if spellings is None:  # unknown, or past 64 spellings: each value then
            names = [x or y for x, y in VAR_REF.findall(a)]
            if VARIABLE.search(VAR_REF.sub("", a)) or not all(
                ctx.values.get(n) for n in names
            ):
                unknown = unknown or a
            spellings = [v for n in names for v in ctx.values.get(n, ())]
        extra += spellings
    geectl_rules(" ".join([*run, *extra]), " ".join([*rest, *extra]))
    leaf = geectl_sub(rest)[0]
    if leaf in GEETL_FILING and unknown:
        block("request-unknown", f"geectl {leaf} {shown(unknown)}")


def geectl_message(run, lit, ctx, cwd):
    """A geectl commit, or a filing, with no message, one too long for its
    reviewers, or one that cannot be read now. lit: the argv as literal-aware
    text and the stdin of the call. A bare geectl commit opens an editor, as
    does a filing without --description; a filing for file or refile also
    needs --changes-entry, the .changes entry. The other request
    and pull-request verbs take `--comment` (or take no message at
    all), so they never open an editor and need no message here."""
    leaf, args = geectl_sub(run)
    if leaf == "commit":
        opts, _pos = geectl_args(leaf, args)
        if not {k for k, _ in opts} & {"-m", "--message"}:
            block("request-no-message", "geectl commit without -m")
        return
    if leaf not in GEETL_FILING:
        return
    largv, lstdin = lit or (None, None)
    if largv is not None and len(largv) >= len(args):
        args = largv[len(largv) - len(args) :]
    else:  # no literal-aware text: any $ or backtick is unknown
        args = [literal(a) if not VARIABLE.search(a) else a for a in args]
    opts, _pos = geectl_args(leaf, args)
    keys = {k for k, _ in opts}
    need = (
        {"--description", "--changes-entry"}
        if leaf in GEETL_SUBMITS
        else {"--description"}
    )
    if not need <= keys:
        missing = " and ".join(sorted(need - keys))
        block("request-no-message", f"geectl {leaf} without {missing}")
    for flag, word in opts:
        if flag != "--description":
            continue
        texts = message_texts(word, ctx, cwd, False, lstdin)
        if texts is None:
            what = unread(word, ctx, cwd, False)
            block("request-message-unknown", f"the geectl {leaf} message ({what})")
        for fault in filter(None, map(message_fault, texts)):
            block("request-message", f"a geectl {leaf} message {fault}")


def long_prefix(a, names):
    """a with a long option given by an unambiguous prefix, as argparse takes
    it, written out in full."""
    k, eq, v = a.partition("=")
    hits = [n for n in names if n.startswith(k)] if a[:2] == "--" and k[2:] else []
    return hits[0] + eq + v if len(hits) == 1 else a


def message_texts(word, ctx, cwd, is_file=False, stdin=None):
    """Every text a literal-aware message word stands for -- for is_file, what
    the file it names (or stdin) holds -- or None when one cannot be read now."""
    texts = [word]
    if is_file:
        names = lit_texts(word, ctx, cwd) or [None]
        outs = [stdin if f in STDIN else f and ("files", [f]) for f in names]
        texts = [t for o in outs for t in piped(o, ctx, cwd) or [None]]
    texts = [lit_texts(t, ctx, cwd) if t is not None else None for t in texts]
    texts = None if None in texts else [t for ts in texts for t in ts]
    if texts is None and not is_file:  # too many spellings: fine if all short
        top = lit_texts(word, ctx, cwd, longest=True)
        texts = top if top and len(top[0].strip()) <= 100 else None
    return texts


def unread(word, ctx, cwd, is_file=False):
    """A message word message_texts() cannot read, as a refusal names it."""
    what = "a command substitution" if SUB_WORD.search(word) else word
    what = ("stdin" if word in STDIN else f"-F {word}") if is_file else what
    what = what.translate(UNLITERAL)
    fresh = written_by_call(word.translate(UNLITERAL), ctx, cwd)
    if fresh:
        what += f": {fresh} is written by this same call"
    elif ctx.written:  # a substitution hides its file: name what the call writes
        what += "; this call also writes " + ", ".join(sorted(ctx.written)[:2])
    return what


# git-obs pr create's options that carry the PR's text, and its long options,
# which argparse takes by prefix.
PR_TEXT = {"--title": "title", "--description": "description"}
GIT_OBS_FLAGS = ("--self", "--separate-requests", "--dry-run", "--allow-empty")
GIT_OBS_CREATE = GIT_OBS_FLAGS + ("--title", "--description", "--source", "--target")
GIT_OBS_CREATE += ("--source-owner", "--source-repo", "--source-branch")
GIT_OBS_CREATE += ("--target-owner", "--target-repo", "--target-branch")
GIT_OBS_CREATE += ("--allow-maintainer-edit",)


def pr_message(args, largs, ctx, cwd):
    """A git-obs pr create title or description that message_fault() faults,
    or one that cannot be read now, towards any repository. largs: args as
    literal-aware text, or None."""
    rest = git_obs_rest(args)
    if [a for a in rest if a[:1] != "-"][:2] != ["pr", "create"]:
        return
    start, cmd = len(args) - len(rest), "git-obs pr create"
    if largs is None or len(largs) != len(args):  # any $ or backtick is unknown
        largs = [literal(a) if not VARIABLE.search(a) else a for a in args]
    i = start
    while i < len(args):
        a = long_prefix(args[i], GIT_OBS_CREATE)
        k, eq, _ = a.partition("=")
        i += 1
        if a == "--":
            break
        if k in PR_TEXT:
            word = largs[i - 1].partition("=")[2] if eq else "".join(largs[i : i + 1])
            i += 0 if eq else 1
            named = f"the {cmd} {PR_TEXT[k]}"
            texts = message_texts(word, ctx, cwd)
            if texts is None:
                block("pr-message-unknown", f"{named} ({unread(word, ctx, cwd)})")
            for fault in filter(None, map(message_fault, texts)):
                block("pr-message", f"{named} {fault}")
        elif not eq and k in GIT_OBS_CREATE and k not in GIT_OBS_FLAGS:
            i += 1


def written_by_call(word, ctx, cwd):
    """A path named in word that this call writes, as written, or None."""
    base = cwd if isinstance(cwd, str) and not isinstance(cwd, Dirs) else "/"
    for tok in re.findall(r"[\w./~+@-]+", word):
        if "/" not in tok and "." not in tok:
            continue
        path = os.path.realpath(os.path.join(base, os.path.expanduser(tok)))
        if path in ctx.written:
            return tok
    return None


# Status meant for the user that keeps landing in requests and PRs: never a
# reviewer's business. GREEN and PASS are verdict words, so only in capitals.
WORK_NOTE = re.compile(
    r"\b(?:not done|bugwarden|vul[- ](?:sweep|bug cross-check)|(?:builds?|built) green"
    r"|still building|this env(?:ironment)?|sub-?agents?|no (?:bugzilla )?access"
    r"|gate\.sh|adversarial review|review (?-i:PASS)|(?-i:GREEN))\b",
    re.I,
)
BARE_FORWARD = re.compile(
    r"forward\s+\S+(?:\s+update)?\s+to (?:openSUSE:)?Factory\.?", re.I
)


def message_fault(text):
    """Why a request message is wrong for its reviewers, or None: over 160
    characters of prose (every line that is not a "- " list item, wherever it
    sits), a list item over 100, over 1000 characters in all, a work note for
    the user (build or sweep status, the session's tools), or a forward that
    says only that it forwards."""
    lines = text.strip().split("\n")
    prose = "\n".join(ln for ln in lines if not ln.startswith("- ")).strip()
    if len(prose) > 160:
        return f"with {len(prose)} characters of prose"
    item = max((len(ln) for ln in lines if ln.startswith("- ")), default=0)
    if item > 100:
        return f"with a {item}-character list line"
    if len(text.strip()) > 1000:
        return f"of {len(text.strip())} characters"
    note = WORK_NOTE.search(text)
    if note:
        return f'with a work note ("{note.group(0)}")'
    if BARE_FORWARD.fullmatch(prose):
        return "that only says it forwards"
    return None


def literal(text):
    """text with every $ and backtick literal."""
    return text.translate(str.maketrans(LIT_CHARS))


def lit_texts(text, ctx, cwd, seen=frozenset(), longest=False, memo=None):
    """Every text a literal-aware word or text stands for, its $NAME, ${NAME}
    and command substitutions expanded from what this call set; None when
    anything it expands is not known, past 64 spellings or EXPANDED
    characters. longest: only the longest spelling."""
    memo = {} if memo is None else memo
    if (text, seen, longest) not in memo:
        got = _lit_texts(text, ctx, cwd, seen, longest, memo)
        memo[text, seen, longest] = capped(got)
    return memo[text, seen, longest]


def _lit_texts(text, ctx, cwd, seen, longest, memo):
    m = VAR_REF.search(text)
    if not m or VARIABLE.search(text[: m.start()]):
        return None if VARIABLE.search(text) else [text.translate(UNLITERAL)]
    name = m.group(1) or m.group(2)
    sub = re.fullmatch(r"__sub(\d+)", name)
    if name in seen:
        return None
    if sub and int(sub.group(1)) < len(ctx.subs):
        vals = sub_texts(ctx.subs[int(sub.group(1))], ctx, cwd)
    elif name in ctx.lit_values:
        vals = ctx.lit_values[name]
    elif name in ("PWD", "TMPDIR", "HOME"):
        vals = substitute("$" + name, ctx, cwd)
        vals = vals and [literal(v) for v in vals]
    else:
        vals = None
    tails = lit_texts(text[m.end() :], ctx, cwd, seen, longest, memo)
    if not vals or None in vals or tails is None:
        return None
    out = []
    for v in vals:
        heads = lit_texts(v, ctx, cwd, seen | {name}, longest, memo)
        if heads is None:
            return None
        out += [
            text[: m.start()].translate(UNLITERAL) + h + t for h in heads for t in tails
        ]
    if longest:
        return [max(out, key=len)]
    return out if len(out) <= 64 else None


def sub_texts(writers, ctx, cwd):
    """The literal-aware texts a command substitution's writers put out,
    joined in order; None when one of them cannot be read now."""
    texts = [""]
    for out in writers or ():
        got = piped(out, ctx, cwd)
        if got is None or len(texts) * len(got) > 64:
            return None
        texts = [t + g for t in texts for g in got]
    return [t.rstrip("\n") for t in texts] if writers else None


def reader_path(path):
    """An absolute path (placed in the event's directory) with its links
    followed hop by hop; None when it, or a hop on the way, passes through
    /proc or /dev, whose entries (/proc/self/cwd) name the reading process's
    own files, not the shell's, or the links do not resolve within 40 hops."""
    todo, cur, hops = [p for p in path.split("/") if p], "/", 0
    while todo:
        part = todo.pop(0)
        if part in (".", ".."):
            cur = os.path.dirname(cur) if part == ".." else cur
            continue
        cur = os.path.join(cur, part)
        if cur.split("/")[1] in ("proc", "dev"):
            return None
        if os.path.islink(cur):
            hops += 1
            try:
                link = os.readlink(cur)
            except OSError:
                return None
            if hops > 40:
                return None
            todo[:0] = [p for p in link.split("/") if p]
            cur = "/" if link[:1] == "/" else os.path.dirname(cur)
    return cur


def reader_files(raw, ctx, cwd):
    """The files a reader in the event's directory (cwd) opens for a word:
    each spelling joined to that directory as reader_path() resolves it, not
    normalised, so a .. after a link climbs from where the link leads, as the
    kernel does, then followed by reader_path(); globs as the shell expands
    them. None when the guard cannot tell."""
    import glob

    words = substitute(raw, ctx, cwd)
    base = reader_path(cwd) if isinstance(cwd, str) and cwd[:1] == "/" else None
    out = []
    for w in words or [None]:
        p = w and os.path.expanduser(w)
        if not p or p[:1] != "/" and not base:
            return None
        p = p if p[:1] == "/" else base.rstrip("/") + "/" + p
        for f in (sorted(glob.glob(p)) if GLOB.search(p) else []) or [p]:
            out.append(reader_path(f))
    return None if None in out else out


def piped(out, ctx, cwd):
    """The literal-aware texts a command writes to a pipe (what output() says
    it writes), read now from the files reader_files() names; None when they
    cannot be."""
    how, what = out or (None, None)
    if how == "text":
        return [what]
    if how != "files":
        return None
    text = ""
    for raw in what:
        for real in reader_files(raw, ctx, cwd) or [None]:
            if not real or written(real, ctx) or not regular(real):
                return None
            try:
                with open(real, "rb") as fh:
                    text += literal(fh.read(MAX_BYTES).decode("utf-8", "replace"))
            except OSError:
                return None
    return [text]


def geectl_projects(raw, what, ctx, cwd):
    """The projects a geectl checkout path (a checkout, or a file in one)
    names in its git config geectl.project -- in each directory a loop's cd
    may leave. Refused when a path cannot be placed, or holds no geectl
    project (one the call checks out itself, or no checkout): unless its own
    components name a maintenance project, it is unknown."""
    dirs = cwd.dirs if isinstance(cwd, Dirs) else [cwd]
    got = [locate(raw, ctx, d) for d in dirs]
    why = next((w for p, w in got if p is None), False)
    if why is not False:
        block(
            "maintenance-unknown", f"{what} {shown(raw)}" + (f" ({why})" if why else "")
        )
    prjs = []
    for path in (p for paths, _ in got for p in paths):
        d = path if os.path.isdir(path) else os.path.dirname(path)
        prj = git(d, ("config", "--get"), "geectl.project")
        if prj:
            prjs.append(prj)
        else:
            prjs += list(filter(MAINT_PRJ.fullmatch, path.split(os.sep)))[:1] or [None]
    if None in prjs and not any(p and MAINT_PRJ.fullmatch(p) for p in prjs):
        block(
            "maintenance-unknown",
            f"{what} {shown(raw)} (no geectl.project there: check out in one call, "
            "commit in the next)",
        )
    return prjs


def checkout_package(ctx, cwd, what="package"):
    """The package (what="project": the project) of the checkout geectl runs
    in, or None."""
    if not isinstance(cwd, str) or isinstance(cwd, Dirs):
        return None
    return git(cwd, ("config", "--get"), f"geectl.{what}") or None


def geectl_config_text(d):
    """The git config text of directory d itself (not its parents), or None:
    a .git directory, or a .git file pointing at the git directory."""
    dotgit = os.path.join(d, ".git")
    cfg = None
    if os.path.isdir(dotgit):
        cfg = os.path.join(dotgit, "config")
    elif os.path.isfile(dotgit):
        try:
            with open(dotgit, encoding="utf-8") as fh:
                for line in fh:
                    if line.startswith("gitdir:"):
                        cfg = os.path.join(line[7:].strip(), "config")
                        break
        except OSError:
            pass
    if not cfg:
        return None
    try:
        with open(cfg, encoding="utf-8") as fh:
            return fh.read()
    except OSError:
        return None


def is_geectl_checkout(d):
    """Whether directory d is itself a geectl checkout root: its git config
    carries a [geectl] section."""
    text = geectl_config_text(d)
    return text is not None and bool(re.search(r"(?m)^\[geectl\]", text))


def long_names(spec):
    """(long options that take a value, all long options) of an option spec."""
    valued, _, flags = spec.partition(";")
    valued = ["--" + o for o in valued.split()]
    return valued, valued + ["--" + o for o in flags.split()]


def shown(word):
    return SUB_WORD.sub("$(...)", word)


def geectl_targets(leaf, pos, opts):
    """The projects a geectl write names: the project of the remote leaves
    that take one as a positional (create-project, create-package,
    set-project-meta, set-package-meta, repo-add, repo-remove, delete-package,
    delete-project, undelete-package, undelete-project, upload-file,
    update-package-meta-from-spec, delete-link, delete-file, lock, unlock) and
    of build wipe-binaries, prjconf clean and service trigger, the
    --project of meta set, the destination of
    aggregate-package, the project and --target-project of release-package and
    release-project, the --target-project of maintenance-branch and of the
    branch leaves, the --project of set-devel-project, set-link-rev,
    set-link-rev-project, repair-link, link-to-branch and detach-branch ("."
    for the checkout's when it is not named), and the --target-project of the
    filing leaves. Empty when the call writes into nothing it names. A
    rebuild, restart or abort names a build, not a write, and is not judged
    here."""

    def vals(k):
        return [v for kk, v in opts if kk == k]

    if leaf in (
        "remote create-project",
        "remote create-package",
        "remote set-project-meta",
        "remote set-package-meta",
        "remote repo-add",
        "remote repo-remove",
        "remote delete-package",
        "remote delete-project",
        "remote undelete-package",
        "remote undelete-project",
        "remote upload-file",
        "remote update-package-meta-from-spec",
        "remote delete-link",
        "remote delete-file",
        "remote lock",
        "remote unlock",
        "build wipe-binaries",
        "prjconf clean",
        "service trigger",
    ):
        return [pos[0]] if pos else []
    if leaf == "meta set":
        return vals("--project")
    if leaf in ("remote release-package", "remote release-project"):
        return ([pos[0]] if pos else []) + vals("--target-project")
    if leaf == "remote aggregate-package":
        return [pos[2]] if len(pos) > 2 else []
    if leaf in (
        "maintenance maintenance-branch",
        "branch branch-package",
        "branch copy-package",
        "branch copy-project",
        "branch link-package",
        "branch create",
    ):
        return vals("--target-project")
    if leaf in (
        "branch set-devel-project",
        "branch set-link-rev",
        "branch set-link-rev-project",
        "branch repair-link",
        "branch link-to-branch",
        "branch detach-branch",
    ):
        return vals("--project") or ["."]
    if leaf in GEETL_FILING:
        return vals("--target-project")
    return []


def geectl_writes(run, ctx, cwd):
    """geectl writes into a maintenance or update project, or into one the
    guard cannot place: commit, and the project arguments of geectl_targets()."""
    leaf, args = geectl_sub(run)
    if leaf is None:
        return
    opts, pos = geectl_args(leaf, args)
    if leaf == "commit":  # a checkout, by its path
        for raw in pos or ["."]:
            for prj in geectl_projects(raw, f"geectl {leaf}", ctx, cwd):
                if prj and MAINT_PRJ.fullmatch(prj):
                    block("maintenance-commit", f"a geectl {leaf} into {prj}")
        return
    for target in filter(None, geectl_targets(leaf, pos, opts)):
        if target == ".":
            prjs = [p for p in geectl_projects(".", f"geectl {leaf} to", ctx, cwd) if p]
        else:
            prjs = substitute(target, ctx, cwd)
            if prjs is None:
                block("maintenance-unknown", f"geectl {leaf} to {shown(target)}")
        for prj in filter(MAINT_PRJ.fullmatch, prjs):
            block("maintenance-write", f"a geectl {leaf} into {prj}")


def geectl_deletes(run, ctx, cwd):
    """geectl remote delete-package with --force, or delete-project with
    --force or --recursive. OBS revokes every request (new, review, declined)
    whose source it deletes; geectl refuses a delete while a request involves
    the package, and a project delete takes all its packages with it."""
    leaf, args = geectl_sub(run)
    if leaf not in ("remote delete-package", "remote delete-project"):
        return

    def spell(w, what):
        if not VARIABLE.search(w):
            return [w]
        spellings = substitute(w, ctx, cwd)
        if not spellings:
            block("rdelete-unknown", f"{what} with {shown(w)}")
        return [x for one in spellings for x in one.split()]

    opts, pos = geectl_args(leaf, args)
    held = [x for w in pos if VARIABLE.search(w) for x in spell(w, f"geectl {leaf}")]
    keys = {k for k, _ in opts + geectl_args(leaf, held)[0]}
    if keys & {"--force"}:
        block("rdelete-pending", f"geectl {leaf} --force")
    if leaf == "remote delete-project" and keys & {"--recursive"}:
        block("rdelete-pending", f"geectl {leaf} --recursive")


def geectl_cleanup(run, ctx, cwd):
    """A submit request from a home subproject (scratch, topic, branches)
    that keeps its branch once accepted: geectl request file deletes it by
    default (cleanup); --without-cleanup keeps it."""
    leaf, args = geectl_sub(run)
    if leaf not in GEETL_SUBMITS:
        return
    opts, _pos = geectl_args(leaf, args)
    if "--without-cleanup" not in {k for k, _ in opts}:
        return
    srcs = [v for k, v in opts if k == "--source-project"]
    if not srcs:
        srcs = [checkout_package(ctx, cwd, "project")]
    for w in srcs:
        values = (substitute(w, ctx, cwd) or []) if VARIABLE.search(w or "") else [w]
        for src in values:
            if src and HOME_SUB.fullmatch(src):
                block("sr-cleanup", f"geectl {leaf} from {src}")


def geectl_push(run, ctx, cwd):
    """geectl push --live: the working copy's branch to its origin, forced
    with a lease, judged as that git push."""
    leaf, args = geectl_sub(run)
    if leaf != "push" or "--live" not in {k for k, _ in geectl_args(leaf, args)[0]}:
        return
    git_command(["git", "push", "--force-with-lease", "origin", "HEAD"], ctx, cwd)


def geectl_pool_submit(run, ctx, cwd):
    """pull-request submit on its Gitea arm, live or not, on pool or a repo the
    guard cannot read: --repo, else the clone's remotes."""
    leaf, args = geectl_sub(run)
    if leaf != "pull-request submit":
        return
    keys = {k for k, _ in geectl_args(leaf, args)[0]}
    if "--target-project" in keys and "--repo" not in keys:
        return
    if pool_or_unknown(" ".join(geectl_without_message(run)), ctx, cwd, cmd=True):
        block("create-geectl", "a geectl PR submit on a pool (or unnamed) repository")


def geectl_pool_pr_write(run, ctx, cwd):
    """pull-request edit or cancel-review-request, live or not, on a pool PR or
    a reference the guard cannot read; an edit of someone else's PR or
    request asks."""
    leaf, args = geectl_sub(run)
    if leaf not in ("pull-request edit", "pull-request cancel-review-request"):
        return
    pos = geectl_args(leaf, args)[1]
    refs = [r for w in pos for r in spellings(w, ctx, cwd, False) or [""]]
    if any(pool_ref(r) for r in refs or [""]):
        block("create-geectl", f"a geectl {leaf} on a pool (or unreadable) PR")
    if leaf != "pull-request edit":
        return
    what = f"geectl {leaf}"
    for ref in refs or [""]:
        m = re.fullmatch(r"obs:(\d+)", ref)
        g = re.fullmatch(r"gitea:([^/]+)/([^#]+)#(\d+)", ref)
        if m:
            others_request(m.group(1), what, ctx, "others-item")
        elif g:
            why = others_pr(*g.groups(), ctx)
            if why:
                ask(ctx, "others-item", f"{what} {ref}: {why}")
        else:
            ask(ctx, "others-item", f"{what}: cannot tell which PR it edits")


def geectl_submit_as_file(run, ctx, cwd):
    """pull-request submit on its OBS arm (--target-project) as the request
    file it makes, the source named from the working copy, --title and --body
    as its description; None on the Gitea arm."""
    leaf, args = geectl_sub(run)
    if leaf != "pull-request submit":
        return None
    opts, _pos = geectl_args(leaf, args)
    if "--target-project" not in {k for k, _ in opts}:
        return None
    out = ["geectl", "request", "file"]
    for what in ("project", "package"):
        name = checkout_package(ctx, cwd, what)
        if name:
            out += [f"--source-{what}", name]
    valued = long_names(GEETL_OPTS[leaf][1])[0] + long_names(GEETL_GLOBAL)[0]
    title = [v for k, v in opts if k == "--title"]
    body = [v for k, v in opts if k == "--body"]
    for k, v in opts:
        if k in ("--title", "--body"):
            continue
        out += [k, v] if k in valued else [k]
    if title and "--description" not in {k for k, _ in opts}:
        out += ["--description", "\n\n".join(title[:1] + body[:1])]
    return out


PAIR_NEEDS = ("source_project", "source_package", "changes_entry")
PAIR_TEXTS = (*PAIR_NEEDS, "target_project", "target_package", "source_rev")
# What a submit names per pair; every other option holds for the whole request.
PAIR_OWN = {
    "--source-project",
    "--source-package",
    "--target-project",
    "--target-package",
    "--changes-entry",
    "--cve",
    "--without-cleanup",
    "--source-rev",
    "--also-submit-json",
}


def pair_fields(text):
    """The fields of one --also-submit-json object, a null dropped; None for
    text geectl would refuse, or that names a field twice (geectl takes the last)."""

    def once(items):
        if len({k for k, _ in items}) != len(items):
            raise ValueError("a field twice")
        return dict(items)

    try:
        got = json.loads(text, object_pairs_hook=once)
    except (ValueError, RecursionError):
        return None
    if not isinstance(got, dict) or set(got) - {*PAIR_TEXTS, "cves", "without_cleanup"}:
        return None
    got = {k: v for k, v in got.items() if v is not None}
    if not all(got.get(k) for k in PAIR_NEEDS):
        return None
    if not all(isinstance(got.get(k, ""), str) for k in PAIR_TEXTS):
        return None
    if not isinstance(got.get("without_cleanup", False), bool):
        return None
    cves = got.get("cves", [])
    if not isinstance(cves, list) or not all(isinstance(c, str) for c in cves):
        return None
    return got


def geectl_pairs(run, lrun, ctx, cwd):
    """The (argv, literal-aware argv) of the single submit each
    --also-submit-json pair of a filing makes, so every rule judges it as one;
    a pair that cannot be read now, or may be several (a loop's), is refused."""
    leaf, args = geectl_sub(run)
    if leaf not in GEETL_SUBMITS:
        return []
    for a in filter(VARIABLE.search, geectl_args(leaf, args)[1]):
        if any("--also-submit-json" in t for t in substitute(a, ctx, cwd) or ()):
            block("request-pair", f"geectl {leaf} {shown(a)}")
    if lrun is not None and len(lrun) == len(run):
        largs = geectl_sub(lrun)[1]
    else:
        largs = [literal(a) if not VARIABLE.search(a) else a for a in args]
    opts, _pos = geectl_args(leaf, largs)
    valued = long_names(GEETL_OPTS[leaf][1])[0] + long_names(GEETL_GLOBAL)[0]
    whole = []
    for k, v in opts:
        if k not in PAIR_OWN:
            whole += [k, v] if k in valued else [k]
    out = []
    for k, word in opts:
        if k != "--also-submit-json":
            continue
        texts = lit_texts(word, ctx, cwd) or ()
        got = pair_fields(texts[0]) if len(texts) == 1 else None
        if got is None:
            block("request-pair", f"geectl {leaf} --also-submit-json")
        one = ["geectl", *leaf.split(), *whole]
        for name in filter(got.get, PAIR_TEXTS):
            one += ["--" + name.replace("_", "-"), literal(got[name])]
        for cve in got.get("cves", ()):
            one += ["--cve", literal(cve)]
        if got.get("without_cleanup"):
            one.append("--without-cleanup")
        out.append(([w.translate(UNLITERAL) for w in one], one))
    return out


# What makes geectl skip a check of its own that this skill counts on.
GEETL_SKIPS = {
    "request file": "--force",
    "request refile": "--force",
    "gitea repo-delete": "--i-know-this-destroys-shipped-history",
}


def geectl_skips(run, ctx, cwd):
    """A live call that switches one of geectl's own checks off."""
    leaf, args = geectl_sub(run)
    keys = geectl_keys(leaf, args, ctx, cwd)
    if "--live" not in keys:
        return
    for opt in sorted(keys & {GEETL_SKIPS.get(leaf), "--bypass-devel-guard"}):
        ask(ctx, "geectl-skip", f"geectl {leaf} {opt}")


# geectl 0.3.1 and later refuse cleanup from a non-home: source
# itself; a host may still run 0.3.0, which files it.
CLEANUP_SUBMITS = GEETL_SUBMITS | {"pull-request submit"}


def geectl_devel_cleanup(run, ctx, cwd):
    """A live submit with cleanup (the default) from a source outside home:,
    which OBS deletes on accept; pull-request submit files one only on its
    OBS arm, which --target-project selects. A source the guard cannot read
    asks."""
    leaf, args = geectl_sub(run)
    if leaf not in CLEANUP_SUBMITS:
        return
    opts, _pos = geectl_args(leaf, args)
    keys = {k for k, _ in opts}
    if "--live" not in keys or "--without-cleanup" in keys:
        return
    if leaf == "pull-request submit" and "--target-project" not in keys:
        return
    srcs = [v for k, v in opts if k == "--source-project"]
    srcs = srcs or [checkout_package(ctx, cwd, "project")]
    for w in srcs:
        values = substitute(w, ctx, cwd) if VARIABLE.search(w or "") else [w]
        if not values or not all(values):
            ask(ctx, "cleanup-devel-source", f"geectl {leaf}: its source is unknown")
            continue
        for src in values:
            if not src.startswith("home:"):
                block("cleanup-devel-source", f"geectl {leaf} from {src}")


def geectl_submit_operands(run, ctx, cwd):
    """The operands of each submit a command files, as [source project,
    source package, target project, target package]: geectl request file and
    refile take them as --source-project, --source-package, --target-project
    and --target-package, a source not named from the working copy as
    pull-request submit does; the target None where none is named (geectl
    then resolves the source's devel project, or openSUSE:Factory). Empty
    when it files none, or the source cannot be told."""
    leaf, args = geectl_sub(run)
    if leaf not in GEETL_SUBMITS:
        return []
    opts, _pos = geectl_args(leaf, args)

    def val(k, what=None):
        named = [v for kk, v in opts if kk == k]
        held = what and checkout_package(ctx, cwd, what)
        return named or ([held] if held else [])

    src, pkg, dst = (
        val("--source-project", "project"),
        val("--source-package", "package"),
        val("--target-project"),
    )
    if not src or not pkg:
        return []
    out = [src[0], pkg[0], dst[0] if dst else None]
    if val("--target-package"):
        out.append(val("--target-package")[0])
    return [out]


def geectl_sources(words, ctx, cwd):
    """(source project, package) pairs of a submit's operands: the pair it
    names, or the checkout's when it names none."""
    if len(words) >= 2:
        return [(words[0], words[1])]
    return [(checkout_package(ctx, cwd, "project"), checkout_package(ctx, cwd))]


def geectl_target(run, ctx, cwd):
    """A submit request to a project other than the one Factory's _meta names
    as the package's devel project: a sweep through a project lists its
    aggregates, links and siblings' packages, and an SR filed to it for one of
    those goes to the wrong project."""
    for words in geectl_submit_operands(run, ctx, cwd):
        if words[2:3] == [None]:
            continue  # geectl resolves the devel project itself
        if len(words) >= 3:
            dsts, pkgs = [words[2]], [words[3] if len(words) > 3 else words[1]]
        elif words:
            dsts = [words[0]]
            pkgs = [words[1]] if len(words) == 2 else [checkout_package(ctx, cwd)]
        else:
            continue  # geectl picks the link's or devel project's target itself
        target_rules(
            geectl_sub(run)[0], dsts, pkgs, ctx, cwd, geectl_sources(words, ctx, cwd)
        )


def geectl_link(run, ctx, cwd):
    """A submit request from a home branch whose package links to a third
    project: the branch holds that project's sources and .changes, so the
    request rewrites the target's history with them (a branch of a stale
    copy in another project, filed to the devel project). A link within the
    branch's own project is its own source."""
    leaf = geectl_sub(run)[0]
    for words in geectl_submit_operands(run, ctx, cwd):
        if words[2:3] == [None]:
            continue  # geectl submits to the project the link points at
        if len(words) >= 3:
            srcs, pkgs, dsts = [words[0]], [words[1]], [words[2]]
        elif words:
            srcs = [checkout_package(ctx, cwd, "project")]
            pkgs, dsts = [checkout_package(ctx, cwd)], [words[0]]
        else:
            continue  # geectl submits to the project the link points at
        link_rules(leaf, srcs, pkgs, dsts, ctx, cwd)


# Targets the devel-project rule leaves to the others: Factory and the products,
# SUSE's, and home: branches.
OWN_RULES = re.compile(r"(?:openSUSE|SUSE|home)(?::|$)")
PKG_NAME = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.+-]*")


def spellings(w, ctx, cwd, project=True):
    """A request operand's values, as the call sets them; a project "." is the
    checkout's, as geectl reads it."""
    vals = (substitute(w, ctx, cwd) or []) if VARIABLE.search(w or "") else [w]
    if not project:
        return vals
    if "." in vals and not isinstance(cwd, str):
        block(
            "request-target-unknown",
            "the project '.' names (the working directory is unknown)",
        )
    here = cwd.dirs if isinstance(cwd, Dirs) else [cwd]
    return [
        p
        for v in vals
        for p in (
            [checkout_package(ctx, d, "project") for d in here] if v == "." else [v]
        )
    ]


def listed(root, pkg):
    """The names a package listing holds pkg under, spelled any way."""
    return sorted(
        n
        for n in (e.get("name") or "" for e in root.findall("entry"))
        if ":" not in n and spelling_key(n) == spelling_key(pkg)
    )


def new_package(dst, pkg, ctx, srcs=()):
    """Whether pkg is a new package for the project dst: in neither dst nor
    openSUSE:Factory by their authenticated listings (a package-meta read keeps
    answering 404 for minutes after a create) and in no open submit request
    that targets either, but this account's own for the same hop (a source in
    srcs to dst/pkg), which geectl request file supersedes. A listing or search
    that cannot be read says no."""
    if OWN_RULES.match(dst):
        return False
    prjs = (dst, "openSUSE:Factory")
    obs_batch([f"/source/{p}" for p in prjs] + [f"/search/request?target={pkg}"], ctx)
    for prj in prjs:
        ok, text = obs_get(f"/source/{prj}", ctx)
        root = xml_root(text) if ok and text else None
        if root is None or listed(root, pkg):
            return False
    ok, text = obs_get(f"/search/request?target={pkg}", ctx)
    root = xml_root(text) if ok and text else None
    if root is None:
        return False
    for req in root.findall("request"):
        for a in req.findall("action[@type='submit']"):
            t, src = a.find("target"), a.find("source")
            if t is None or t.get("package") != pkg or t.get("project") not in prjs:
                continue
            same_hop = (
                t.get("project") == dst
                and src is not None
                and (src.get("project"), src.get("package")) in srcs
            )
            if (
                not same_hop
                or not req.get("creator")
                or req.get("creator") != obs_user(ctx)
            ):
                return False
    return True


def target_rules(sub, dsts, pkgs, ctx, cwd, srcs=()):
    """request_target's rules on one submit's targets, filed from srcs."""
    for dst in (d for w in dsts for d in spellings(w, ctx, cwd)):
        if not dst or OWN_RULES.match(dst):
            continue
        for pkg in (p for w in pkgs for p in spellings(w, ctx, cwd, False)):
            if not pkg or not PKG_NAME.fullmatch(pkg):
                block(
                    "request-target-unknown",
                    f"which package geectl {sub} to {dst} submits",
                )
            try:
                devel = factory_devel(pkg, ctx)
            except Blocked as e:
                # only an unreadable _meta may be a new package, never a listed one
                if (
                    e.rule != "request-target-unknown"
                    or ctx.devel.get(("listed", pkg))
                    or not new_package(dst, pkg, ctx, srcs)
                ):
                    raise
                devel = ""
            if not devel:  # a package dst does not hold yet must be a new one
                # dst's own _meta settles it without the whole (slow) listing;
                # one a project link answers from elsewhere does not
                ok, meta = obs_get(f"/source/{dst}/{pkg}/_meta", ctx)
                m = xml_root(meta) if ok and meta else None
                held = (
                    m is not None and m.get("project") == dst and m.get("name") == pkg
                )
                if not held:
                    ok, text = obs_get(f"/source/{dst}", ctx)
                    root = xml_root(text) if ok and text else None
                    if root is None:
                        block("request-target-unknown", f"{dst}'s package list")
                    held = pkg in {e.get("name") for e in root.findall("entry")}
                if not held and not new_package(dst, pkg, ctx, srcs):
                    if ctx.devel.get(("infactory", pkg)):
                        block(
                            "request-target",
                            f"openSUSE:Factory has {pkg} with no devel project, "
                            f"and {dst} does not hold it",
                        )
                    block(
                        "request-target-unknown",
                        f"whether {pkg} is new to {dst} ({dst} does not hold it, "
                        "and a listing has it under another spelling, an open "
                        "request creates it, or a list did not read)",
                    )
            if devel and devel != dst:
                block(
                    "request-target",
                    f"{pkg}'s devel project is {devel} (Factory _meta), not {dst}",
                )
            if not devel:  # not developed for Factory: the target package says where
                kind, origin = target_kind(dst, pkg, ctx)
                if kind == "aggregate":
                    block(
                        "request-target",
                        f"{dst}/{pkg} is an _aggregate of another project's binaries",
                    )
                if kind == "link":
                    block("request-target", f"{dst}/{pkg} is a _link to {origin}")


HOME_SUB = re.compile(r"home:[^:]+:.+")


HOME_PRJ = re.compile(r"home:[^:]+(?::.+)?")


def link_rules(sub, srcs, pkgs, dsts, ctx, cwd):
    """request_link's rules on one submit's operands."""
    for src in (s for w in srcs for s in spellings(w, ctx, cwd)):
        if not src or not HOME_PRJ.fullmatch(src):
            continue
        for pkg in (p for w in pkgs for p in spellings(w, ctx, cwd, False)):
            if not pkg or not PKG_NAME.fullmatch(pkg):
                block(
                    "request-target-unknown",
                    f"which package geectl {sub} from {src} sends",
                )
            root = source_listing(src, pkg, ctx)
            link = root.find("linkinfo") if root is not None else None
            lp = link.get("project") if link is not None else None
            if not lp or lp == src:
                continue
            for dst in (d for w in dsts for d in spellings(w, ctx, cwd)):
                if dst and dst != lp:
                    origin = f"{lp}/{link.get('package') or pkg}"
                    block(
                        "request-link",
                        f"{src}/{pkg} is a _link to {origin}, not to {dst}",
                        "request-link-factory" if dst == "openSUSE:Factory" else None,
                    )


# One process fetches the GETs a call needs, through geectl's typed reads
# (it holds the login), one process per read.


def geectl_read(args, ctx):
    """(True, data) for a typed geectl read, (True, None) for a not-found, and
    (False, why) for a failed, slow or over-budget one. One geectl process per
    read, stdin closed, run from /, within the call's budget. A read is always
    --format json: a 404 answers {"error": {"code": "not_found", ...}} on
    stderr with exit code 3, and remote cat answers {"content": "..."}."""
    import json
    import subprocess
    import time

    left = ctx.deadline - time.monotonic()
    if left <= 0:
        return False, f"the lookups of this call ran past {NET_BUDGET} s"
    try:
        r = subprocess.run(
            ["geectl", "--format", "json", *args],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            cwd="/",
            timeout=left,
        )
    except subprocess.TimeoutExpired:  # its timeout is what the budget had left
        what = f"geectl {' '.join(args)}"
        return False, f"{what}: the lookups of this call ran past {NET_BUDGET} s"
    except OSError as e:
        why = (
            "geectl is not installed"
            if isinstance(e, FileNotFoundError)
            else type(e).__name__
        )
        return False, f"geectl {' '.join(args)} could not run ({why})"
    if r.returncode == 3 and not r.stdout.strip():
        try:
            err = json.loads(r.stderr)
        except ValueError:
            err = None
        err = err.get("error") if isinstance(err, dict) else None
        if isinstance(err, dict) and err.get("code") == "not_found":
            return True, None
    try:
        data = json.loads(r.stdout)
    except ValueError:
        return False, f"geectl {' '.join(args)} printed no JSON"
    if isinstance(data, dict) and "error" in data:
        err = data["error"] or {}
        if err.get("code") == "not_found":
            return True, None
        return False, f"geectl {' '.join(args)}: {err.get('message') or err}"
    if r.returncode != 0:
        return False, f"geectl {' '.join(args)} exited {r.returncode}"
    return True, data


def geectl_meta_xml(kind, data):
    """A _meta document from a geectl remote project-meta or package-meta
    answer: the <title>, <description>, <person>/<group> holders, <devel>
    and <scmsync> the guard reads, as the OBS API spells them. The project
    devel may be a string, an object or null."""
    import xml.etree.ElementTree as ET

    tag = "project" if kind == "project" else "package"
    root = ET.Element(tag)
    root.set("name", data.get("name") or "")
    if kind == "package":
        root.set("project", data.get("project") or "")
    title = ET.SubElement(root, "title")
    title.text = data.get("title") or ""
    desc = ET.SubElement(root, "description")
    desc.text = data.get("description") or ""
    for p in data.get("persons") or []:
        e = ET.SubElement(root, "person")
        e.set("userid", p.get("name") or "")
        e.set("role", p.get("role") or "")
    for g in data.get("groups") or []:
        e = ET.SubElement(root, "group")
        e.set("groupid", g.get("name") or "")
        e.set("role", g.get("role") or "")
    devel = data.get("devel")
    if isinstance(devel, dict) and (devel.get("project") or devel.get("package")):
        e = ET.SubElement(root, "devel")
        if devel.get("project"):
            e.set("project", devel["project"])
        if devel.get("package"):
            e.set("package", devel["package"])
    elif isinstance(devel, str) and devel:
        e = ET.SubElement(root, "devel")
        e.set("project", devel)
    scm = data.get("scmsync")
    if isinstance(scm, str) and scm:
        e = ET.SubElement(root, "scmsync")
        e.text = scm
    if kind == "project":
        for repo in data.get("repositories") or []:
            e = ET.SubElement(root, "repository")
            e.set("name", repo.get("name") or "")
            for arch in repo.get("arch") or []:
                a = ET.SubElement(e, "arch")
                a.text = arch
            for p in repo.get("paths") or []:
                pe = ET.SubElement(e, "path")
                if p.get("project"):
                    pe.set("project", p["project"])
                if p.get("repository"):
                    pe.set("repository", p["repository"])
    return ET.tostring(root, encoding="unicode")


def geectl_branch_merge(prj, pkg, target, entries, tfiles, ctx, rev=None):
    """(True, entries) for the expanded files of link prj/pkg, as OBS
    expands it against the target's files (at the link's rev when it pins
    one, else tfiles): for a branch link (a <branch/> patch and a baserev),
    merged three ways, a file the branch changed, added or removed against
    the target at baserev the branch's and any other the target's; for a
    link with no patches, the link's own files replacing or adding to the
    target's. (False, why) for a link that applies other patches, or when
    the _link, the base or the target cannot be read."""
    pinned = ["--rev", rev] if rev else []
    ok, cat = geectl_read(["remote", "cat", *pinned, prj, pkg, "_link"], ctx)
    if not ok or cat is None:
        return False, cat or f"cannot read the _link of {prj}/{pkg}"
    import xml.etree.ElementTree as ET

    text = cat.get("content") or ""
    try:
        root = None if "<!" in text else ET.fromstring(text)
    except ET.ParseError:
        root = None
    if root is None or root.tag != "link":
        return False, f"cannot read the _link of {prj}/{pkg}"
    base = root.get("baserev")
    patches = [e.tag for e in root.findall("patches/*")]
    # a branch link: a <branch/> patch alone, which merges; any other patch only OBS applies
    branch = base and patches == ["branch"]
    if patches and not branch:
        return False, f"the _link of {prj}/{pkg} applies patches"
    tprj, tpkg = target.get("project") or "", target.get("package") or ""
    what = f"cannot read {tprj}/{tpkg}, the target of the link {prj}/{pkg}"
    pin = root.get("rev")
    if pin:
        args = ["remote", "list-files", tprj, tpkg, "--rev", pin]
        ok, tfiles = geectl_read(args, ctx)
        if not ok:
            return False, tfiles
    if not branch:
        if tfiles is None:
            return False, what
        merged = {f.get("name"): f for f in tfiles.get("files") or []}
        merged.update((f.get("name"), f) for f in entries)
        merged.pop("_link", None)
        return True, [merged[n] for n in sorted(merged, key=str)]
    args = ["remote", "list-files", tprj, tpkg, "--rev", base]
    ok, bfiles = geectl_read(args, ctx)
    if not ok:
        return False, bfiles
    if tfiles is None or bfiles is None:
        return False, what
    was = {f.get("name"): f.get("md5") for f in bfiles.get("files") or []}
    own = {f.get("name"): f for f in entries}
    merged = {f.get("name"): f for f in tfiles.get("files") or []}
    for n in set(was) | set(own):
        if (own.get(n) or {}).get("md5") != was.get(n):
            merged.pop(n, None)
            if n in own:
                merged[n] = own[n]
    merged.pop("_link", None)
    return True, [merged[n] for n in sorted(merged, key=str)]


def geectl_rev_link(prj, pkg, rev, ctx):
    """(True, {"project", "package"}) the _link of prj/pkg at rev names, a
    name it leaves out the link's own as OBS reads it; (False, why) when it
    cannot be read, is no <link> document or links to itself."""
    import xml.etree.ElementTree as ET

    ok, cat = geectl_read(["remote", "cat", "--rev", rev, prj, pkg, "_link"], ctx)
    if not ok or cat is None:
        return False, cat or f"cannot read the _link of {prj}/{pkg} at rev {rev}"
    text = cat.get("content") or "" if isinstance(cat, dict) else ""
    try:
        root = None if "<!" in text else ET.fromstring(text)
    except ET.ParseError:
        root = None
    if root is None or root.tag != "link":
        return False, f"cannot read the _link of {prj}/{pkg} at rev {rev}"
    target = {
        "project": root.get("project") or prj,
        "package": root.get("package") or pkg,
    }
    if (target["project"], target["package"]) == (prj, pkg):
        return False, f"the _link of {prj}/{pkg} at rev {rev} links to itself"
    return True, target


def geectl_listing_xml(prj, pkg, ctx, expand=False, rev=None):
    """(True, text) for the source listing document of prj/pkg, (True, None)
    for a 404, (False, why) for a failed lookup: remote list-files, with the
    link target merged as <linkinfo> and, when expand, the link's expanded
    files as the entries (geectl_branch_merge()). The
    directory's srcmd5 is the first entry of the package log of the project
    whose files are listed, best-effort: when the log cannot be read the
    listing carries no srcmd5, and a rule that needs one refuses. At rev,
    the package's own files and _link as of that revision, and its srcmd5
    that revision's (a link's own, not its expansion's), never best-effort."""
    import xml.etree.ElementTree as ET

    pinned = ["--rev", rev] if rev else []
    ok, files = geectl_read(["remote", "list-files", prj, pkg, *pinned], ctx)
    if not ok:
        return False, files
    if files is None:
        return True, None
    entries = files.get("files") or []
    if rev:
        target = None
        if any(f.get("name") == "_link" for f in entries):
            ok, target = geectl_rev_link(prj, pkg, rev, ctx)
            if not ok:
                return False, target
    else:
        ok, link = geectl_read(["remote", "link-target", prj, pkg], ctx)
        if not ok:
            return False, link
        target = (link or {}).get("target") if isinstance(link, dict) else None
    log_prj, log_pkg = prj, pkg
    if expand and target:
        ok, tfiles = geectl_read(
            [
                "remote",
                "list-files",
                target.get("project") or "",
                target.get("package") or "",
            ],
            ctx,
        )
        if not ok:
            return False, tfiles
        ok, merged = geectl_branch_merge(prj, pkg, target, entries, tfiles, ctx, rev)
        if not ok:
            return False, merged
        entries = merged
        if tfiles is not None and not rev:
            log_prj, log_pkg = (
                target.get("project") or prj,
                target.get("package") or pkg,
            )
    srcmd5 = ""
    if rev and HEX32.fullmatch(rev):
        srcmd5 = rev
    else:
        span = ["--range", f"{rev}:{rev}"] if rev else []
        ok, log = geectl_read(["remote", "package-log", log_prj, log_pkg, *span], ctx)
        if ok and isinstance(log, dict):
            first = (log.get("entries") or [None])[0] or {}
            srcmd5 = first.get("srcmd5") or ""
        elif rev:
            return False, log or f"no package log of {prj}/{pkg} at rev {rev}"
    root = ET.Element("directory")
    if srcmd5:
        root.set("srcmd5", srcmd5)
    for f in entries:
        e = ET.SubElement(root, "entry")
        e.set("name", f.get("name") or "")
        if f.get("size") is not None:
            e.set("size", str(f["size"]))
        if f.get("mtime") is not None:
            e.set("mtime", str(f["mtime"]))
        if f.get("md5"):
            e.set("md5", f["md5"])
    if target:
        e = ET.SubElement(root, "linkinfo")
        e.set("project", target.get("project") or "")
        if target.get("package"):
            e.set("package", target["package"])
    return True, ET.tostring(root, encoding="unicode")


def geectl_request_xml(data):
    """A request document from a geectl request show answer: the <request>
    with its <action>s (source, target, options, acceptinfo) and <state> the
    guard reads, as the OBS API spells them."""
    import xml.etree.ElementTree as ET

    root = ET.Element("request")
    root.set("id", str(data.get("id") or ""))
    if data.get("creator"):
        root.set("creator", data["creator"])
    for a in data.get("actions") or []:
        ae = ET.SubElement(root, "action")
        ae.set("type", a.get("type") or "")
        if a.get("source_project") or a.get("source_package"):
            se = ET.SubElement(ae, "source")
            if a.get("source_project"):
                se.set("project", a["source_project"])
            if a.get("source_package"):
                se.set("package", a["source_package"])
            if a.get("source_rev"):
                se.set("rev", a["source_rev"])
        if a.get("target_project") or a.get("target_package"):
            te = ET.SubElement(ae, "target")
            if a.get("target_project"):
                te.set("project", a["target_project"])
            if a.get("target_package"):
                te.set("package", a["target_package"])
            if a.get("target_repository"):
                te.set("repository", a["target_repository"])
        if a.get("type") == "add_role":
            for key, tag in (("person", "person"), ("group", "group")):
                who = a.get(key) or {}
                if who.get("name"):
                    we = ET.SubElement(ae, tag)
                    we.set("name", who["name"])
                    if who.get("role"):
                        we.set("role", who["role"])
        if a.get("type") == "set_bugowner":
            if a.get("person_name"):
                we = ET.SubElement(ae, "person")
                we.set("name", a["person_name"])
            if a.get("group_name"):
                we = ET.SubElement(ae, "group")
                we.set("name", a["group_name"])
        if a.get("type") == "submit":
            opts = []
            if a.get("sourceupdate"):
                opts.append(("sourceupdate", a["sourceupdate"]))
            if a.get("updatelink"):
                opts.append(("updatelink", None))
            if a.get("makeoriginolder"):
                opts.append(("makeoriginolder", None))
            if opts:
                oe = ET.SubElement(ae, "options")
                for tag, text in opts:
                    ce = ET.SubElement(oe, tag)
                    if text:
                        ce.text = text
            info = a.get("acceptinfo") or {}
            if info:
                ie = ET.SubElement(ae, "acceptinfo")
                for k in (
                    "rev",
                    "srcmd5",
                    "oproject",
                    "opackage",
                    "osrcmd5",
                    "xsrcmd5",
                    "oxsrcmd5",
                ):
                    if info.get(k):
                        ie.set(k, info[k])
    state = data.get("state") or {}
    if state.get("name"):
        se = ET.SubElement(root, "state")
        se.set("name", state["name"])
    return ET.tostring(root, encoding="unicode")


def obs_get(path, ctx):
    """(True, text) for a typed geectl read of path, (True, None) for a
    404, and (False, what failed) for a failed, slow or over-budget lookup.
    The path keys stay the OBS API's: _meta, _link, a listing (plain or
    ?expand=1, optionally &rev=), _scmsync.obsinfo, /request/{id}."""
    if ("get", path) not in ctx.devel:
        obs_batch([path], ctx)
    return ctx.devel["get", path]


def obs_batch(paths, ctx):
    """Fetch every path not looked up yet, each through its typed geectl
    read. Offline, PR_GUARD_META_DIR/api/<path, with /?&= as _> answers
    ("@ERR" fails it); a missing file reads as a 404. A path no typed read
    covers fails closed."""
    import re

    todo = [p for p in dict.fromkeys(paths) if ("get", p) not in ctx.devel]
    if not todo:
        return
    stub = os.environ.get("PR_GUARD_META_DIR")

    def fetch(p):
        if stub:
            f = os.path.join(stub, "api", p.translate(str.maketrans("/?&=", "____")))
            text = open(f, encoding="utf-8").read() if os.path.exists(f) else ""
            ctx.devel["get", p] = (
                (False, f"{p} (failed)")
                if text.strip() == "@ERR"
                else (True, text)
                if text
                else (True, None)
            )
            return
        m = re.fullmatch(r"/devel/openSUSE:Factory/([^/?]+)", p)
        if m:  # Factory's devel project of a package, its git index included
            ok, data = geectl_read(
                ["remote", "devel-project", m.group(1)]
                + ["--target-project", "openSUSE:Factory"],
                ctx,
            )
            ctx.devel["get", p] = (
                (True, json.dumps(data))
                if ok and data is not None
                else (True, None)
                if ok
                else (False, data)
            )
            return
        m = re.fullmatch(r"/source/([^/]+)/([^/?]+)/_meta", p)
        if m:
            ok, data = geectl_read(
                ["remote", "package-meta", m.group(1), m.group(2)], ctx
            )
            ctx.devel["get", p] = (
                (True, geectl_meta_xml("package", data))
                if ok and data is not None
                else (True, None)
                if ok
                else (False, data)
            )
            return
        m = re.fullmatch(r"/source/([^/]+)/_meta", p)
        if m:
            ok, data = geectl_read(["remote", "project-meta", m.group(1)], ctx)
            ctx.devel["get", p] = (
                (True, geectl_meta_xml("project", data))
                if ok and data is not None
                else (True, None)
                if ok
                else (False, data)
            )
            return
        m = re.fullmatch(r"/source/([^/]+)/([^/?]+)/_link", p)
        if m:
            ok, data = geectl_read(
                ["remote", "link-target", m.group(1), m.group(2)], ctx
            )
            target = (data or {}).get("target") if ok and data is not None else None
            if ok and data is None:
                ctx.devel["get", p] = (True, None)
            elif ok and not target:
                ctx.devel["get", p] = (True, None)
            elif ok:
                import xml.etree.ElementTree as ET

                e = ET.Element("link")
                e.set("project", target.get("project") or "")
                if target.get("package"):
                    e.set("package", target["package"])
                ctx.devel["get", p] = (True, ET.tostring(e, encoding="unicode"))
            else:
                ctx.devel["get", p] = (False, data)
            return
        m = re.fullmatch(r"/source/([^/]+)/([^/?]+)(\?expand=1(?:&rev=([^&]+))?)?", p)
        if m:
            ok, text = geectl_listing_xml(
                m.group(1), m.group(2), ctx, m.group(3) is not None, m.group(4)
            )
            ctx.devel["get", p] = (ok, text)
            return
        m = re.fullmatch(r"/source/([^/]+)/([^/?]+)/_scmsync\.obsinfo", p)
        if m:
            ok, data = geectl_read(
                ["remote", "cat", m.group(1), m.group(2), "_scmsync.obsinfo"], ctx
            )
            ctx.devel["get", p] = (
                (True, (data or {}).get("content", ""))
                if ok and data is not None
                else (True, None)
                if ok
                else (False, data)
            )
            return
        m = re.fullmatch(r"/source/([^/]+)/([^/?]+)/_scmsync", p)
        if m:  # whether the package is git-backed, as package-scmsync's JSON
            ok, data = geectl_read(
                ["remote", "package-scmsync", m.group(1), m.group(2)], ctx
            )
            ctx.devel["get", p] = (
                (True, json.dumps(data))
                if ok and data is not None
                else (True, None)
                if ok
                else (False, data)
            )
            return
        m = re.fullmatch(r"/source/([^/?]+)", p)
        if m:  # the packages of a project, as an OBS directory listing
            from xml.sax.saxutils import quoteattr

            ok, data = geectl_read(["remote", "list-packages", m.group(1)], ctx)
            names = data.get("packages") if ok and isinstance(data, dict) else None
            ctx.devel["get", p] = (
                (
                    True,
                    "<directory>"
                    + "".join(f"<entry name={quoteattr(str(n))}/>" for n in names)
                    + "</directory>",
                )
                if isinstance(names, list)
                else (True, None)
                if ok and data is None
                else (False, data if not ok else f"{p} (no package list)")
            )
            return
        m = re.fullmatch(r"/search/request\?(source|target)=([^/?&=]+)", p)
        if m:  # the open submit requests from or to a package or project
            if m.group(1) == "source":
                args = ["request", "search", "--source-project", m.group(2)]
            else:
                args = ["request", "search", "--target-package", m.group(2)]
            args += ["--type", "submit", "--state", "new", "--state", "review"]
            ok, data = geectl_read(args, ctx)
            reqs = data.get("requests") if ok and isinstance(data, dict) else None
            ctx.devel["get", p] = (
                (
                    True,
                    "<collection>"
                    + "".join(geectl_request_xml(r) for r in reqs)
                    + "</collection>",
                )
                if isinstance(reqs, list)
                else (False, data if not ok else f"{p} (no request list)")
            )
            return
        m = re.fullmatch(r"/search/request\?creator=([^/?&=]+)&target=([^/?&=]+)", p)
        if m:  # a user's open submit requests to one project
            args = ["request", "search", "--creator", m.group(1)]
            args += ["--target-project", m.group(2), "--type", "submit"]
            args += ["--state", "new", "--state", "review"]
            ok, data = geectl_read(args, ctx)
            reqs = data.get("requests") if ok and isinstance(data, dict) else None
            ctx.devel["get", p] = (
                (
                    True,
                    "<collection>"
                    + "".join(geectl_request_xml(r) for r in reqs)
                    + "</collection>",
                )
                if isinstance(reqs, list)
                else (False, data if not ok else f"{p} (no request list)")
            )
            return
        m = re.fullmatch(r"/source/([^/]+)/([^/?]+)/([^/?]+\.spec)", p)
        if m:
            ok, data = geectl_read(["remote", "cat", *m.groups()], ctx)
            ctx.devel["get", p] = (
                (True, (data or {}).get("content", ""))
                if ok and data is not None
                else (True, None)
                if ok
                else (False, data)
            )
            return
        m = re.fullmatch(r"/request/(\d+)", p)
        if m:
            ok, data = geectl_read(["request", "show", m.group(1)], ctx)
            ctx.devel["get", p] = (
                (True, geectl_request_xml(data))
                if ok and data is not None
                else (True, None)
                if ok
                else (False, data)
            )
            return
        ctx.devel["get", p] = (False, f"{p} (no typed geectl read covers it)")

    # with geectl's session cookie on, the call's first read runs alone: it logs
    # in, and the others find its cookie
    if not ctx.warm and os.environ.get("GEECTL_OBS_SESSION_COOKIE") == "1":
        fetch(todo.pop(0))
    ctx.warm = True
    if len(todo) < 2:
        for p in todo:
            fetch(p)
        return
    from concurrent.futures import ThreadPoolExecutor

    # in parallel: the reads share one budget, and OBS may take seconds each
    with ThreadPoolExecutor(max_workers=min(8, len(todo))) as pool:
        list(pool.map(fetch, todo))


def obs_user(ctx):
    """The OBS account this session acts as: PR_GUARD_OBS_USER, else geectl
    config show, asked once per call and kept in memory only (a file a call
    can write could name someone else); "" when neither says. A Bearer login
    carries no username, so it reads as unknown. config show reads no
    network, so it has its own timeout, not the call's NET_BUDGET."""
    import json
    import subprocess

    if "user" in ctx.users:
        return ctx.users["user"]
    user = os.environ.get("PR_GUARD_OBS_USER", "")
    if not user:
        try:
            r = subprocess.run(
                ["geectl", "--format", "json", "config", "show"],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=CONFIG_TIMEOUT,
            )
            if r.returncode == 0:
                auth = json.loads(r.stdout).get("obs_auth") or {}
                user = auth.get("username") or ""
        except (OSError, subprocess.TimeoutExpired, ValueError):
            pass
    ctx.users["user"] = user
    return user


def xml_root(text):
    import xml.etree.ElementTree as ET

    try:
        return ET.fromstring(text)
    except ET.ParseError:
        return None


def holders(root, role):
    """The persons (a maintainer) or persons and groups (a reviewer) that hold
    role in a _meta."""
    tags = ("person",) if role == "maintainer" else ("person", "group")
    return {
        e.get("userid") or e.get("groupid")
        for e in root
        if e.tag in tags and e.get("role") == role
    } - {None}


def maintains(prj, pkg, ctx):
    """(True, "") when this account maintains prj/pkg, or the package names no
    maintainer and the account maintains prj; else (False, why). A project
    whose _meta has <scmsync> is judged by its project git (git_maintained())."""
    user = obs_user(ctx)
    if not user:
        return False, "the account is unknown (geectl config show failed)"
    obs_batch([f"/source/{prj}/{pkg}/_meta", f"/source/{prj}/_meta"], ctx)
    metas = []
    for path in (f"/source/{prj}/{pkg}/_meta", f"/source/{prj}/_meta"):
        ok, text = obs_get(path, ctx)
        root = xml_root(text) if ok and text else None
        if root is None:
            return False, f"cannot read {text if not ok else path}"
        metas.append(root)
    git = project_git(metas[1], text)
    if git:
        return git_maintained(prj, pkg, git, ctx)
    maints = holders(metas[0], "maintainer")
    groups = {
        e.get("groupid")
        for e in metas[0]
        if e.tag == "group" and e.get("role") == "maintainer"
    } - {None}
    if user in maints:
        return True, ""
    if groups:
        return (
            False,
            f"{prj}/{pkg} is maintained by {', '.join(sorted(maints | groups))}",
        )
    if not maints and user in holders(metas[1], "maintainer"):
        return True, ""
    if not maints:
        return (
            False,
            f"{prj}/{pkg} has no maintainer and {user} does not maintain {prj}",
        )
    return False, f"{prj}/{pkg} is maintained by {', '.join(sorted(maints))}"


def eligible(prj, pkg, ctx):
    """(True, "") when this account may move prj/pkg unattended, decided as
    autoforward-gate.sh decides ELIGIBLE; else (False, why). A project whose _meta has <scmsync> takes
    its maintainers from its project git's _maintainership.json and adds the
    Reviewers of its workflow.config."""
    user = obs_user(ctx)
    if not user:
        return False, "the account is unknown (geectl config show failed)"
    obs_batch(
        [
            f"/source/{prj}/{pkg}/_meta",
            f"/source/{prj}/_meta",
            f"/source/openSUSE:Factory/{pkg}/_meta",
        ],
        ctx,
    )
    ok, text = obs_get(f"/source/{prj}/{pkg}/_meta", ctx)
    if not ok or not text:
        return False, f"cannot read {text if not ok else f'/source/{prj}/{pkg}/_meta'}"
    meta = xml_root(text)
    if prj != "openSUSE:Factory":
        try:
            devel = factory_devel(pkg, ctx)
        except Blocked:
            return False, f"cannot read openSUSE:Factory/{pkg}/_meta"
        dpkg = ctx.devel.get(("develpkg", pkg)) or pkg
        if devel and devel != prj:  # the devel package may be a _link to this one
            ok, link = obs_get(f"/source/{devel}/{dpkg}/_link", ctx)
            if not ok:
                return False, f"cannot read {link}"
            el = xml_root(link) if link else None
            here = el is not None and el.get("project") == prj
            if not here or (el.get("package") or dpkg) != pkg:
                return False, f"openSUSE:Factory develops {pkg} in {devel}"
    ok, text = obs_get(f"/source/{prj}/_meta", ctx)
    if not ok or not text:
        return False, f"cannot read {text if not ok else f'/source/{prj}/_meta'}"
    pmeta = xml_root(text)
    if meta is None or pmeta is None:
        return False, f"{prj}/{pkg}'s or {prj}'s _meta did not parse"
    revs = holders(meta, "reviewer") | holders(pmeta, "reviewer")
    # A project kept in git: its OBS _meta are stubs, its roles are in the project git.
    git = project_git(pmeta, text)
    if git and not git[0]:
        return False, f"{prj} is kept in {git[1]}, whose {git[2]} this cannot read"
    if git:
        ok, more = git_reviewers(git[0], git[1], ctx, git[2])
        if not ok:
            return False, more
        revs |= more
    if revs:
        return False, f"a reviewer role is set ({', '.join(sorted(revs))})"
    if git:
        return git_maintained(prj, pkg, git, ctx)
    maints = holders(meta, "maintainer")
    if user in maints or not maints and user in holders(pmeta, "maintainer"):
        return True, ""
    if not maints:
        return (
            False,
            f"{prj}/{pkg} has no maintainer and {user} does not maintain {prj}",
        )
    return False, f"{prj}/{pkg} is maintained by {', '.join(sorted(maints))}"


def geectl_runs(run, ctx, cwd):
    """The geectl argv once per spelling of its leaf, as the call holds it in
    a variable; [None] when only the shell knows it."""
    idx, leaf, i = [], [], 1
    while i < len(run):
        a = run[i]
        if a == "--":
            break
        if a.startswith("-") and a != "-":
            base = a.partition("=")[0]
            if "=" not in a and base in GEETL_VALUED_NAMES and len(leaf) < 2:
                i += 2
            else:
                i += 1
            continue
        idx.append(i)
        leaf.append(a)
        i += 1
        if len(leaf) == 1 and leaf[0] not in GEETL_GROUPS:
            break
        if len(leaf) == 2:
            break
    if not leaf or not any(VARIABLE.search(w) for w in leaf):
        return [run]
    runs = [run]
    for pos, word in zip(idx, leaf):
        if not VARIABLE.search(word):
            continue
        vals = substitute(word, ctx, cwd)
        if not vals:
            return [None]
        runs = [[*r[:pos], v, *r[pos + 1 :]] for r in runs for v in vals]
    return runs


def geectl_accept_forward(run, ctx, cwd):
    """An accept, approve or decline of a request (geectl request, or the
    pull-request surface), or a forward of a devel package to Factory, that
    autoforward-gate.sh would not call ELIGIBLE: a reviewer set, a package
    someone else (or a group) maintains. A request someone else filed is
    accepted only through its incoming review and the user's go
    (foreign_accept()). A decline is always the user's call, and so is
    closing, reopening or forcing a request someone else filed
    (others_request())."""
    for one in geectl_runs(run, ctx, cwd):
        if one is None:
            ask(
                ctx,
                "accept-forward",
                f"cannot tell which geectl command {shown(geectl_sub(run)[0])} is",
            )
            continue
        leaf, args = geectl_sub(one)
        if leaf in GEETL_REQUEST_VERBS:
            geectl_request_verbs(leaf, args, ctx, cwd)
        elif leaf in GEETL_PULL_VERBS:
            geectl_pull_verbs(leaf, args, ctx, cwd)
        elif leaf in GEETL_FILING:
            geectl_forwards(one, ctx, cwd)
            geectl_supersedes(one, ctx, cwd)


def geectl_supersedes(run, ctx, cwd):
    """A refile (request refile, or refile-maintenance-incident) that
    supersedes, with --supersede ID, a request someone else filed."""
    leaf, args = geectl_sub(run)
    if leaf not in ("request refile", "request refile-maintenance-incident"):
        return
    opts, _pos = geectl_args(leaf, args)
    ids = [
        r
        for k, v in opts
        if k == "--supersede"
        for r in spellings(v, ctx, cwd, False) or [""]
    ]
    if ids:
        reviewer_acts(ctx, f"geectl {leaf} --supersede")
    obs_batch([f"/request/{r}" for r in ids if r.isdigit()], ctx)
    for rid in ids:
        others_request(rid, f"geectl {leaf} --supersede", ctx)


def geectl_request_verbs(leaf, args, ctx, cwd):
    """accept_forward's rules on a geectl request verb: accept per request,
    decline always; a revoke, supersede or change-state to revoked, new or
    review, and an accept with --force, of a request someone else filed; a
    change-review-state as the accept, decline or reopen it makes. A
    change-state or change-review-state without --live changes nothing and is
    not judged, and
    try-change-state is a dry-run probe by definition. add-review on a
    request someone else filed asks. add-comment carries no action to judge
    here; the comment's text is judged for bot directives."""
    opts, pos = geectl_args(leaf, args)
    keys = {k for k, _ in opts}
    if (
        leaf
        in (
            "request change-state",
            "request try-change-state",
            "request change-review-state",
        )
        and "--live" not in keys
    ):
        return
    if leaf == "request change-review-state":
        ids = [r for w in pos[:1] for r in spellings(w, ctx, cwd, False) or [""]]
        state = (spellings(pos[1], ctx, cwd, False) or [""])[0] if len(pos) > 1 else ""
        what = f"geectl {leaf} {state}".rstrip()
        if state == "accepted":
            obs_batch([f"/request/{r}" for r in ids if r.isdigit()], ctx)
            for rid in ids or [""]:
                accept_one(rid, ctx)
        elif state == "declined":
            reviewer_acts(ctx, what)
            ask(ctx, "accept-forward", f"{what}: a decline is the user's call")
        elif state == "new":
            reviewer_acts(ctx, what)
            obs_batch([f"/request/{r}" for r in ids if r.isdigit()], ctx)
            for rid in ids or [""]:
                others_request(rid, what, ctx)
        else:
            ask(ctx, "accept-forward", f"cannot tell what {what} does")
        return
    if leaf == "request accept":
        forced = "--force" if "--force" in keys else ""
        ids = [r for w in pos for r in spellings(w, ctx, cwd, False) or [""]]
        if "--live" in keys and "--no-forward" not in keys:
            what = " ".join(["geectl request accept", *ids]).rstrip()
            ask(ctx, "accept-forwards", f"{what} --live forwards to the link parent")
        if pos and not any(spellings(w, ctx, cwd, False) for w in pos):
            ask(
                ctx,
                "accept-forward",
                f"cannot tell what geectl {leaf} {shown(pos[0])} does",
            )
        obs_batch([f"/request/{r}" for r in ids if r.isdigit()], ctx)
        for rid in ids or [""]:
            accept_one(rid, ctx, forced)
        return
    if leaf == "request decline":
        reviewer_acts(ctx, "geectl request decline")
        ask(
            ctx,
            "accept-forward",
            "geectl request decline: a decline is the user's call",
        )
        return
    if leaf == "request revoke":
        reviewer_acts(ctx, "geectl request revoke")
        ids = [r for w in pos for r in spellings(w, ctx, cwd, False) or [""]]
        obs_batch([f"/request/{r}" for r in ids if r.isdigit()], ctx)
        for rid in ids or [""]:
            others_request(rid, "geectl request revoke", ctx)
        return
    if leaf in ("request change-state", "request try-change-state"):
        ids = [r for w in pos[:1] for r in spellings(w, ctx, cwd, False) or [""]]
        state = (spellings(pos[1], ctx, cwd, False) or [""])[0] if len(pos) > 1 else ""
        forced = "--force" if "--force" in keys else ""
        if state == "accepted":
            obs_batch([f"/request/{r}" for r in ids if r.isdigit()], ctx)
            for rid in ids or [""]:
                accept_one(rid, ctx, forced)
        elif state == "declined":
            reviewer_acts(ctx, "geectl request change-state declined")
            ask(
                ctx,
                "accept-forward",
                "geectl request change-state declined: a decline is the user's call",
            )
        elif state in ("revoked", "new", "review"):
            reviewer_acts(ctx, f"geectl request change-state {state}")
            obs_batch([f"/request/{r}" for r in ids if r.isdigit()], ctx)
            for rid in ids or [""]:
                others_request(rid, f"geectl request change-state {state}", ctx)
        else:
            ask(
                ctx,
                "accept-forward",
                f"cannot tell what geectl {leaf} {shown(pos[1]) if len(pos) > 1 else ''} does",
            )
        return
    if leaf == "request add-review":
        ids = [r for w in pos[:1] for r in spellings(w, ctx, cwd, False) or [""]]
        for rid in ids or [""]:
            others_request(rid, "geectl request add-review", ctx, "others-item")
        return
    if leaf == "request supersede":
        reviewer_acts(ctx, "geectl request supersede")
        ids = [r for w in pos[:1] for r in spellings(w, ctx, cwd, False) or [""]]
        obs_batch([f"/request/{r}" for r in ids if r.isdigit()], ctx)
        for rid in ids or [""]:
            others_request(rid, "geectl request supersede", ctx)
        return


def geectl_pull_verbs(leaf, args, ctx, cwd):
    """accept_forward's rules on a geectl pull-request verb, by the reference
    it names: obs:<id> is an OBS request, judged as one; gitea:<owner>/<repo>#<n>
    is a Gitea PR. Approving a Gitea PR this way is refused, --commit or not
    (git-obs pr review approve --commit SHA is the reviewed route); a Gitea PR
    is merged only as own_merge() allows, live only with --no-forward, and a
    live merge of an OBS request also forwards it (accept-forwards).
    cancel-review-request
    cancels review requests only, changes no state, and is not judged."""
    if leaf == "pull-request cancel-review-request":
        return
    opts, pos = geectl_args(leaf, args)
    keys = {k for k, _ in opts}
    refs = [r for w in pos for r in spellings(w, ctx, cwd, False) or [""]]
    for ref in refs or [""]:
        if leaf == "pull-request approve":
            by = next(
                (
                    k
                    for k in ("--user", "--group", "--project", "--package")
                    if k in keys
                ),
                None,
            )
            if by:
                block(
                    "incoming-approve",
                    f"approving {ref}: {by} approves for someone else",
                )
        m = re.fullmatch(r"obs:(\d+)", ref or "")
        if m:
            rid = m.group(1)
            if leaf == "pull-request approve":
                accept_one(rid, ctx)
            elif leaf == "pull-request merge":
                accept_one(rid, ctx, "--force" if "--force" in keys else "")
                if "--live" in keys:  # it always forwards; --no-forward is refused
                    ask(
                        ctx,
                        "accept-forwards",
                        f"geectl {leaf} {ref} --live forwards to the link parent",
                    )
            elif leaf == "pull-request request-changes":
                reviewer_acts(ctx, "geectl pull-request request-changes")
                ask(
                    ctx,
                    "accept-forward",
                    "geectl pull-request request-changes: a decline is the user's call",
                )
            elif leaf in (
                "pull-request decline",
                "pull-request withdraw",
                "pull-request reopen",
            ):
                reviewer_acts(ctx, f"geectl {leaf}")
                others_request(rid, f"geectl {leaf}", ctx)
            continue
        m = re.fullmatch(r"gitea:([^/]+)/([^#]+)#(\d+)", ref or "")
        if m:
            if leaf == "pull-request approve":
                block(
                    "incoming-approve",
                    f"approving {ref} with geectl: approve it with git-obs at the head reviewed",
                )
            if leaf == "pull-request merge":
                if "--live" in keys and "--no-forward" not in keys:
                    block(
                        "merge",
                        f"geectl {leaf} {ref} --live forwards the merged PR itself: "
                        "pass --no-forward, and file the forward as a request of its own",
                    )
                if "--instance" in keys:
                    block("merge", f"geectl {leaf} {ref} --instance: {SWITCHES}")
                own_merge(
                    "merge",
                    "geectl",
                    "/".join(m.groups()[:2]) + "#" + m.group(3),
                    ctx,
                    cwd,
                )
            if leaf == "pull-request request-changes":
                reviewer_acts(ctx, "geectl pull-request request-changes")
                ask(
                    ctx,
                    "accept-forward",
                    "geectl pull-request request-changes: a decline is the user's call",
                )
            if leaf in (
                "pull-request decline",
                "pull-request withdraw",
                "pull-request reopen",
            ):
                reviewer_acts(ctx, f"geectl {leaf}")
                ask(
                    ctx,
                    "others-request",
                    f"geectl {leaf} {ref}: closing a PR someone else opened is the user's call",
                )
            continue
        ask(
            ctx,
            "accept-forward",
            f"cannot tell which request geectl {leaf} {shown(ref)} takes",
        )


def geectl_home_factory(run, ctx, cwd):
    """A live submit from a home: project straight to openSUSE:Factory (or a
    project below it): geectl lets one through for a new package or one with
    no devel project, and a package goes to its devel project first."""
    leaf, args = geectl_sub(run)
    if leaf not in GEETL_SUBMITS:
        return
    opts, _pos = geectl_args(leaf, args)
    if "--live" not in {k for k, _ in opts}:
        return
    srcs = [v for k, v in opts if k == "--source-project"] or [
        checkout_package(ctx, cwd, "project")
    ]
    dsts = [v for k, v in opts if k == "--target-project"]
    for dst in (d for w in dsts for d in spellings(w, ctx, cwd) or [w]):
        if not (dst == "openSUSE:Factory" or dst.startswith("openSUSE:Factory:")):
            continue
        for src in (
            s for w in filter(None, srcs) for s in spellings(w, ctx, cwd) or [w]
        ):
            if src.startswith("home:"):
                block("devel-first", f"geectl {leaf} from {src} to {dst}")


def geectl_change_devel(run, ctx, cwd):
    """A live change_devel request into openSUSE:Factory whose source package
    is git-backed: Factory's devel_packages index is the only record of its
    devel project, and Factory declines the request."""
    leaf, args = geectl_sub(run)
    if leaf != "request file-change-devel":
        return
    opts, _pos = geectl_args(leaf, args)
    if "--live" not in {k for k, _ in opts}:
        return

    def vals(k, project=True):
        return [
            v
            for kk, w in opts
            if kk == k
            for v in spellings(w, ctx, cwd, project) or [w]
        ]

    if "openSUSE:Factory" not in vals("--target-project"):
        return
    prjs, pkgs = vals("--source-project"), vals("--source-package", False)
    if not prjs or not pkgs:
        block("change-devel-unknown", f"geectl {leaf}'s source package")
    for prj in prjs:
        for pkg in pkgs:
            ok, text = obs_get(f"/source/{prj}/{pkg}/_scmsync", ctx)
            try:
                data = json.loads(text) if ok and text else None
            except ValueError:
                data = None
            if not isinstance(data, dict) or not isinstance(
                data.get("git_backed"), bool
            ):
                block("change-devel-unknown", f"{prj}/{pkg}")
            if data["git_backed"]:
                block("change-devel-git", f"geectl {leaf} from {prj}/{pkg}")


def geectl_forwards(run, ctx, cwd):
    """accept_forward's rules on a submit to Factory from outside home:."""
    leaf = geectl_sub(run)[0]
    for words in geectl_submit_operands(run, ctx, cwd):
        to = [None]  # no target named: geectl may pick openSUSE:Factory
        if len(words) >= 3 and words[2] is not None:
            to = spellings(words[2], ctx, cwd)
        if 0 < len(words) < 3:
            to = spellings(words[0], ctx, cwd)
        if to and all(d not in (None, "openSUSE:Factory") for d in to):
            continue
        for src, pkg in geectl_sources(words, ctx, cwd):
            if src and src.startswith("home:"):
                continue
            if not src or not pkg or not PKG_NAME.fullmatch(pkg):
                ask(ctx, "accept-forward", f"cannot tell what geectl {leaf} forwards")
                continue
            fixable_pending(src, pkg, ctx)
            ok, why = eligible(src, pkg, ctx)
            if not ok:
                ask(
                    ctx,
                    "accept-forward",
                    f"geectl {leaf} {src}/{pkg} to Factory: {why}",
                )


def geectl_prefetch(runs, ctx, cwd):
    """Fetch, in one batch, the GETs the submit rules below make for these
    submits: the source's listings and _meta, its project's, Factory's _meta
    and the target's listing. geectl refuses a --source-rev the source has
    moved past, so the query is always ?expand=1."""
    query = "?expand=1"
    paths = []
    for words in (w for run in runs for w in geectl_submit_operands(run, ctx, cwd)):
        dsts = spellings(words[2], ctx, cwd) if words[2:3] != [None] else []
        for src, pkg in geectl_sources(words, ctx, cwd):
            if not src or not pkg or not PKG_NAME.fullmatch(pkg):
                continue
            paths += [f"/source/{src}/{pkg}", f"/source/{src}/{pkg}{query}"]
            paths += [f"/source/{src}/{pkg}/_meta", f"/source/{src}/_meta"]
            paths += [f"/source/openSUSE:Factory/{pkg}/_meta"]
            paths += [
                f"/source/{d}/{words[3] if len(words) > 3 else pkg}" for d in dsts if d
            ]
    for run in runs:
        paths += lockstep_prefetch(run, ctx, cwd)
    obs_batch(paths[:256], ctx)


def others_request(rid, what, ctx, rule="others-request"):
    """Ask when what closes, reopens, forces or edits request rid and someone
    else filed it, or when that cannot be told."""
    if not rid.isdigit():
        ask(ctx, rule, f"{what}: cannot tell which request it takes")
        return
    ok, text = obs_get(f"/request/{rid}", ctx)
    req = xml_root(text) if ok and text else None
    if req is None or req.tag != "request":
        ask(ctx, rule, f"{what} {rid}: cannot read the request")
        return
    user, creator = obs_user(ctx), req.get("creator") or "no one named"
    if not user:
        why = "the account is unknown (geectl config show failed)"
    elif creator != user:
        why = f"filed by {creator}"
    else:
        return
    ask(ctx, rule, f"{what} {rid}: {why}")


def sources(words, ctx, cwd):
    """The (project, package) pairs one submit's operands send, each spelling
    the call sets; the checkout's when it names none (None when unknown)."""
    if len(words) < 3:
        return [(checkout_package(ctx, cwd, "_project"), checkout_package(ctx, cwd))]
    srcs = spellings(words[0], ctx, cwd) or [None]
    pkgs = spellings(words[1], ctx, cwd, False) or [None]
    return [(s, p) for s in srcs for p in pkgs]


def accept_one(rid, ctx, forced=""):
    """accept_forward's rules on one request id (forced: the option or
    parameter that forces it). An accept or approve of one someone else filed
    goes to foreign_accept(), and one whose creator cannot be told is refused,
    since it may be someone else's; the user's own is asked unless
    autoforward-gate.sh's ELIGIBLE holds (accept_eligible())."""
    reviewer_acts(ctx, f"accepting request {rid}")
    if not rid.isdigit():
        block(
            "incoming-accept",
            "cannot tell which request geectl request accept takes, nor who filed it",
        )
    ok, text = obs_get(f"/request/{rid}", ctx)
    req = xml_root(text) if ok and text else None
    if req is None or req.tag != "request":
        block("incoming-accept", f"cannot read request {rid}, nor who filed it")
    user = obs_user(ctx)
    if not user:
        block(
            "incoming-accept",
            f"request {rid}: the account is unknown (geectl config show)",
        )
    if req.get("creator") != user:
        if forced or not cleanup_accept(rid, req, user, ctx):
            foreign_accept(rid, req, forced, ctx)
        return
    accept_eligible(rid, ctx)


def cleanup_accept(rid, req, user, ctx):
    """Whether req is OBS's own cleanup of the user's branches, whose accept
    asks the user with no incoming review: filed by Admin, delete actions
    only, each on a project below home:<user>:branches:, none of which an
    open submit request comes from (unread: no)."""
    actions = req.findall("action")
    if req.get("creator") != "Admin" or not actions:
        return False
    if any(a.get("type") != "delete" for a in actions):
        return False
    targets = [a.find("target") for a in actions]
    prjs = {(t.get("project") or "") if t is not None else "" for t in targets}
    if not all(p.startswith(f"home:{user}:branches:") for p in prjs):
        return False
    for prj in sorted(prjs):
        ok, text = obs_get(f"/search/request?source={prj}", ctx)
        found = xml_root(text) if ok and text else None
        if found is None or found.tag != "collection" or len(found):
            return False
    ask(
        ctx,
        "cleanup-accept",
        f"accepting request {rid} by Admin: OBS's cleanup of "
        f"{', '.join(sorted(prjs))}, delete actions only, no open submit from there",
    )
    return True


def accept_eligible(rid, ctx):
    """An accept asked unless each action is a plain submit to a package
    this account maintains and autoforward-gate.sh would call ELIGIBLE."""
    if not rid.isdigit():
        ask(
            ctx,
            "accept-forward",
            "cannot tell which request geectl request accept takes",
        )
        return
    ok, text = obs_get(f"/request/{rid}", ctx)
    req = xml_root(text) if ok and text else None
    if req is None:
        ask(ctx, "accept-forward", f"cannot read request {rid}")
        return
    if req.tag != "request" or not req.findall("action"):
        ask(ctx, "accept-forward", f"request {rid} has no action")
        return
    for a in req.findall("action"):
        src, dst = a.find("source"), a.find("target")
        if a.get("type") != "submit" or dst is None or not dst.get("project"):
            ask(ctx, "accept-forward", f"request {rid} is no plain submit")
            continue
        pkg = dst.get("package") or (src.get("package") if src is not None else None)
        ok, why = (
            maintains(dst.get("project"), pkg, ctx) if pkg else (False, "no package")
        )
        if ok:
            ok, why = eligible(dst.get("project"), pkg, ctx)
        if not ok:
            ask(ctx, "accept-forward", f"accepting request {rid}: {why}")


# Contributors' submissions. incoming-review.sh records its review of someone
# else's request or devel PR as a stamp; accepting, approving or commenting on
# one goes through that stamp, and the incoming-review agent only reads.
INCOMING_STAMPS = os.path.join("~", ".local", "state", "opensuse-packaging", "incoming")
STAMP_KEYS = ("v", "kind", "id", "creator", "verdict", "key", "recorded", "scan")
STAMP_KEYS += ("build", "findings", "comment_sha256")
HEX32 = Rx(r"[0-9a-f]{32}")
# A git object id: SHA-1, or SHA-256 as src.opensuse.org's newer repositories use.
GIT_SHA = Rx(r"[0-9a-f]{40}(?:[0-9a-f]{24})?")
HEX64 = Rx(r"[0-9a-f]{64}")
OBS_REV = Rx(r"\d+|[0-9a-f]{32}")
OBS_ID = Rx(r"\d{1,10}")
# A recorded time as the recorder writes it, printed in an ask.
RECORDED = Rx(r"[0-9T:.+Z-]{10,40}")
# A repo/arch (and multibuild flavor) the recorder names in a stamp's build.
BUILD_LABEL = Rx(r"[\w.+-]+/[\w.+-]+(?::[\w.+-]+)?")
# What parses or runs a submission's code: the rpm family by name or through a
# link (rpmlint runs rpm -q --specfile), a build, a checkout or update that runs
# the source services, a source service, quilt setup, and the skill's scripts
# that do one of these.
RPM_FAMILY = Rx(r"rpm[\w.+-]*")
PARSER_SCRIPTS = ("gate.sh", "target-gate.sh", "scm-snapshot.sh", "pool-pr.sh")
PARSER_SCRIPTS += ("leap-sync.sh",)
QUILT_SCRIPT = Rx(r"(?<![\w.-])quilt-[\w.-]*\.sh\b")


def reviewer_acts(ctx, what):
    """Refuse an accept, approval, comment or decline from an agent that
    reviews and records: incoming-review or changes-review."""
    if ctx.agent in (INCOMING_AGENT, REVIEWER):
        block("incoming-self", f"{what} from agent {ctx.agent}", "incoming-reviewer")


def reviewer_runs(name, run, ctx, cwd):
    """Refuse, in the incoming-review agent, what parses or runs a submission:
    the rpm family, quilt setup, geectl local-build (build, chroot, wipe),
    a local-build service run, precommit or spec-cleaner, and the skill's
    scripts that parse a spec, run a service or build (gate.sh,
    target-gate.sh, scm-snapshot.sh, pool-pr.sh, leap-sync.sh, quilt-*.sh); a
    command, geectl leaf or checkout argument only the shell knows too. A
    geectl checkout or update never runs the source services, so it is not
    refused here. Its review reads the submission as text; gate.sh parses it
    in its sandbox once the user said go."""
    if ctx.agent != INCOMING_AGENT:
        return
    names = resolved(run[0], ctx, cwd)
    what = None if names else "a command only the shell knows"
    names = names or set()
    family = sorted(n for n in names or () if RPM_FAMILY.fullmatch(n))
    if family:
        what = os.path.basename(run[0])
        what += "" if RPM_FAMILY.fullmatch(what) else f" ({family[0]})"
    elif "quilt" in names and "setup" in [a for a in run[1:] if a[:1] != "-"]:
        what = "quilt setup"
    elif "geectl" in names:
        for one in geectl_runs(run, ctx, cwd):
            leaf, args = geectl_sub(one) if one else (None, [])
            if one is None:
                what = "a geectl leaf only the shell knows"
            elif (
                leaf in GEETL_BUILDS
                or leaf in GEETL_SERVICE_RUNS
                or leaf == "changelog generate"
            ):
                what = f"geectl {leaf}"
    if names & SHELLS:
        word = shell_script(run)
    elif names & {"source", "."}:
        word = run[1] if len(run) > 1 else None
    else:
        word = run[0]
    for script in PARSER_SCRIPTS if word and not what else ():
        rx = Rx(rf"(?<![\w.-]){re.escape(script)}\b")
        if runs_script(word, ctx, cwd, script, rx):
            what = script
    texts = [word, *held(word, ctx), *(resolved(word, ctx, cwd) or ())] if word else []
    if not what and any(QUILT_SCRIPT.search(t) for t in texts):
        what = QUILT_SCRIPT.search(" ".join(texts)).group()
    if what:
        block("incoming-self", f"{what} from agent {INCOMING_AGENT}", "incoming-parse")


# What can change the program a command name runs, named anywhere in a call:
# PATH as a word or a variable, BASH_ENV, ENV=, the hash builtin, a nameref;
# PS4, whose substitutions bash -x runs; a shell's rc file (--rcfile,
# --init-file, -i), which it runs unread.
LOOKUP_TEXT = Rx(
    r"(?<!\w)(?:PATH|BASH_ENV|PS4)(?!\w)|(?<![\w$])ENV\+?=|(?<![\w./-])hash(?![\w./-])"
    r"|(?<![\w-])(?:declare|local|typeset)[ \t](?:[^;&|\n]*[ \t])?-[A-Za-z]*n"
    r"|--rcfile|--init-file|(?<![\w.-])(?:ba|da|k|z)?sh\s(?:[^;&|\n]*\s)?-[A-Za-z]*i"
)


def reviewer_text(text, ctx):
    """Refuse shell text of the incoming-review agent that names LOOKUP_TEXT
    in any form, as written, with its quotes dropped or brace-expanded, or
    holds allexport or an arithmetic context (HIDDEN_SETS), which can set a
    variable by a name it builds: resolved() looks names up on the hook's own
    PATH, and that agent only reads."""
    if ctx.agent != INCOMING_AGENT:
        return
    for t in (text, flat(text), braced_text(flat(text))):
        m = LOOKUP_TEXT.search(t)
        what = m and " ".join(m.group().split())
        for label, rx in HIDDEN_SETS if not what else ():
            if label in ("allexport", "an arithmetic context") and rx.search(t):
                what = label
                break
        if what:
            block(
                "incoming-self", f"{what} from agent {INCOMING_AGENT}", "incoming-path"
            )


def dynamic_target(name, argv, run, lit):
    """The first variable a command sets by a name not written out (holding
    $, a backtick or a brace) -- an assignment env or xargs' env takes, one
    of export, declare and kin, let, read, mapfile, printf -v, getopts, unset
    or a nameref -- as text for a message; None. lit: argv as literal-aware
    text, whose $ and backtick are expansions, or None."""
    words = lit if lit and len(lit) == len(argv) else argv
    lrun = words[len(argv) - len(run) :]
    names = [
        w.split("=", 1)[0]
        for w in words[: len(argv) - len(run)]
        if "=" in w and w[:1] != "-"
    ]
    args = lrun[1:]
    if name in DECLARE:
        names += [a.split("=", 1)[0] for a in parse_opts(args, "")[1]]
    elif name == "let":
        names += [a.split("=", 1)[0] for a in args]
    names += shell_assigned(name, args)
    for n in names:
        if re.search(r"[$`{]", n):
            return f"{name or 'an assignment'} {shown(n)}"
    return None


def reviewer_dynamic(name, argv, run, lit, ctx):
    """Refuse, in the incoming-review agent, a command that sets a variable by
    a name not written out (dynamic_target()), runs a command word that is
    not, or sources a file: any of them could change what a name runs."""
    if ctx.agent != INCOMING_AGENT:
        return
    what = dynamic_target(name, argv, run, lit)
    words = lit if lit and len(lit) == len(argv) else argv
    if not what and run and re.search(r"[$`]", words[len(argv) - len(run)]):
        what = f"the command word {shown(run[0])}"
    if not what and run:
        # A wrapper held in a variable (flock, env, sudo, ...) is a command
        # word held in a variable too, even though unwrap stripped it to
        # reach the command it runs: the first word of the call that is not
        # an assignment, among the words unwrap stripped.
        for w in words[: len(argv) - len(run)]:
            if ASSIGN.match(w):
                continue
            if re.search(r"[$`]", w):
                what = f"the command word {shown(w)}"
            break
    if not what and name in ("source", "."):
        what = name
    if what:
        block("incoming-self", f"{what} from agent {INCOMING_AGENT}", "incoming-path")


def resolved(word, ctx, cwd):
    """The names a command word stands for: each spelling the call gives it,
    and what that resolves to through links, by its path or on PATH; None when
    only the shell knows it."""
    import shutil

    spelled = substitute(word, ctx, cwd) if VARIABLE.search(word) else [word]
    if spelled is None:
        return None
    out = set()
    for w in spelled:
        out.add(os.path.basename(w))
        found = (locate(w, ctx, cwd)[0] or []) if "/" in w else [shutil.which(w)]
        out.update(os.path.basename(os.path.realpath(p)) for p in found if p)
    return out


def shell_script(run):
    """The script a shell's argv runs, past its options (-o and -O take a
    value, so do --rcfile and --init-file); None for -c code or stdin, which
    are judged as text."""
    i = 1
    while i < len(run) and run[i][:1] in "-+" and run[i] not in ("-", "+", "--"):
        a, i = run[i], i + 1
        if a in ("--rcfile", "--init-file"):
            i += 1
        elif a[:2] != "--" and set(a[1:]) & set("cs"):
            return None
        elif a[:2] != "--" and a[-1] in "oO":
            i += 1
    i += run[i : i + 1] == ["--"]
    return run[i] if i < len(run) else None


def load_stamp(path, kind):
    """(stamp, "") for a review record incoming-review.sh wrote, (None, why)
    when the file is missing, unreadable, over 1 MiB, or not schema v1 with
    each field the guard reads: v, kind, id, creator, verdict, key, recorded,
    scan, build, findings, comment_sha256, and the kind's own part."""
    import stat

    try:
        info = os.lstat(path)
    except FileNotFoundError:
        return None, "no incoming review is recorded"
    except OSError as e:
        return None, f"its review record cannot be read ({e.strerror})"
    if not stat.S_ISREG(info.st_mode) or info.st_size > 1 << 20:
        return None, "its review record is no regular file of at most 1 MiB"
    try:
        with open(path, encoding="utf-8") as fh:
            st = json.load(fh)
    except (OSError, ValueError, RecursionError) as e:
        return None, f"its review record does not parse ({type(e).__name__})"
    if not isinstance(st, dict) or type(st.get("v")) is not int or st["v"] != 1:
        return None, "its review record is not schema v1"
    missing = [k for k in (*STAMP_KEYS, kind) if k not in st]
    if missing:
        return None, f"its review record lacks {', '.join(missing)}"
    sid, creator, sha = st["id"], st["creator"], st["comment_sha256"]
    faults = [
        st["kind"] != kind,
        not isinstance(sid, str)
        or not (OBS_ID if kind == "obs" else GIT_OBS_ID).fullmatch(sid),
        not isinstance(creator, str) or not GIT_NAME.fullmatch(creator),
        st["verdict"] not in ("PASS", "FIXABLE", "BLOCK"),
        not isinstance(st["key"], str) or not HEX64.fullmatch(st["key"]),
        not isinstance(st["recorded"], str) or not RECORDED.fullmatch(st["recorded"]),
        not isinstance(sha, str) or sha and not HEX64.fullmatch(sha),
        not isinstance(st["findings"], list),
        not isinstance(st["build"], dict) or not isinstance(st[kind], dict),
    ]
    if any(faults):
        return None, "its review record holds a malformed field"
    return st, ""


def incoming_stamp(kind, item):
    """load_stamp() of the review of item (obs: a request id, its file
    <id>.json; gitea: owner/repo#N, its file <owner>_<repo>_<N>.json, owner
    and repo lowercased with % written %25 and _ written %5F), matched by the
    stamp's id (a Gitea owner and repository in any case)."""
    stem = item
    if kind == "gitea":
        o, r, n = GIT_OBS_ID.fullmatch(item).groups()
        stem = "_".join(
            x.lower().replace("%", "%25").replace("_", "%5F") for x in (o, r)
        )
        stem += f"_{n}"
    path = os.path.join(os.path.expanduser(INCOMING_STAMPS), kind, stem + ".json")
    st, why = load_stamp(path, kind)
    if st is None:
        return st, why
    same = st["id"].lower() == item.lower() if kind == "gitea" else st["id"] == item
    return (st, "") if same else (None, "its review record is of another item")


def field(value, *keys):
    """value[keys[0]][keys[1]]..., or None where one is missing."""
    for k in keys:
        value = value.get(k) if isinstance(value, dict) else None
    return value


def review_facts(st, nobuild):
    """What an ask shows of a stamp: its verdict, key, time and findings, and
    its build, which the review shows and never requires."""
    found = len(st["findings"])
    built = field(st, "build", "green") is True
    where = field(st, "build", "project")
    named = isinstance(where, str) and re.fullmatch(r"[A-Za-z0-9][\w.:+-]*", where)
    results = field(st, "build", "results")
    ons = sorted(
        k
        for k, v in (results.items() if isinstance(results, dict) else ())
        if v == "succeeded" and BUILD_LABEL.fullmatch(k)
    )
    more = f" and {len(ons) - 4} more" if len(ons) > 4 else ""
    on = f" on {', '.join(ons[:4])}{more}" if ons else ""
    build = f"green{on} in {where}" if built and named else nobuild
    build = f"build at review: {build}"
    hold = (
        "; FIXABLE: the Factory forward then asks until your follow-up is in devel"
        if st["verdict"] == "FIXABLE"
        else ""
    )
    return (
        f"review {st['verdict']} (key {st['key'][:12]}, recorded {st['recorded']}, "
        f"{found} finding{'' if found == 1 else 's'}); {build}{hold}"
    )


def listing_srcmd5(path, ctx):
    """(True, root, srcmd5) for an OBS directory listing, (True, None, "") for a
    404, (False, None, why) for a failed lookup or one with no srcmd5."""
    ok, text = obs_get(path, ctx)
    if not ok:
        return False, None, text
    if text is None:
        return True, None, ""
    root = xml_root(text)
    srcmd5 = root.get("srcmd5") if root is not None and root.tag == "directory" else ""
    if not srcmd5 or not HEX32.fullmatch(srcmd5):
        return False, None, f"{path} (no srcmd5)"
    return True, root, srcmd5


def foreign_accept(rid, req, forced, ctx):
    """Someone else's request: its accept asks the user, with the review and
    the facts checked again, only when all hold; anything else refuses. One
    submit action, no option but sourceupdate, no force, a source revision
    whose files, a _link's expanded against its target as it is now, are the
    ones reviewed, a target outside home: that this account maintains and
    may move unattended and that is Factory's devel project of the package,
    and incoming-review.sh's PASS or FIXABLE stamp of this request, by its
    creator, whose source and target srcmd5 are still OBS's."""
    creator = req.get("creator") or "no one named"
    what = f"accepting request {rid} by {creator}"

    def refuse(why):
        block("incoming-accept", f"{what}: {why}")

    if forced:
        refuse(f"{forced} would skip its open reviews")
    actions = req.findall("action")
    if len(actions) != 1 or actions[0].get("type") != "submit":
        refuse(f"it holds {len(actions)} actions, not one submit")
    src, dst, opts = (actions[0].find(t) for t in ("source", "target", "options"))
    sp, spkg = (src.get("project"), src.get("package")) if src is not None else ("", "")
    rev = src.get("rev") if src is not None else None
    tp = dst.get("project") if dst is not None else None
    tpkg = (dst.get("package") if dst is not None else None) or spkg
    if not sp or not tp or not all(p and PKG_NAME.fullmatch(p) for p in (spkg, tpkg)):
        refuse("it names no source and target package")
    extra = sorted({o.tag for o in opts} - {"sourceupdate"}) if opts is not None else []
    if extra:
        refuse(f"it sets {', '.join(extra)}")
    if not rev or not OBS_REV.fullmatch(rev):
        refuse("its source names no revision, so what it carries can still change")
    if tp.startswith("home:"):
        refuse(f"it targets {tp}, a home project")
    spath, tpath = (
        f"/source/{sp}/{spkg}?expand=1&rev={rev}",
        f"/source/{tp}/{tpkg}?expand=1",
    )
    obs_batch(
        [spath, tpath, f"/source/{tp}/{tpkg}/_meta", f"/source/{tp}/_meta"]
        + [f"/source/openSUSE:Factory/{tpkg}/_meta"],
        ctx,
    )
    for check in (maintains, eligible):
        ok, why = check(tp, tpkg, ctx)
        if not ok:
            refuse(why)
    devel = factory_devel(tpkg, ctx)
    if devel != tp or (ctx.devel.get(("develpkg", tpkg)) or tpkg) != tpkg:
        refuse(f"openSUSE:Factory develops {tpkg} in {devel or 'no project'}, not {tp}")
    st, why = incoming_stamp("obs", rid)
    if st is None:
        refuse(f"{why}: review it first")
    if st["verdict"] not in ("PASS", "FIXABLE"):
        refuse(f"its review says {st['verdict']}")
    act = field(st, "obs", "action")
    seen = [field(act, *k) for k in (("type",), ("source", "project"))]
    seen += [field(act, *k) for k in (("source", "package"), ("source", "rev"))]
    seen += [field(act, "target", k) for k in ("project", "package")]
    filed = [creator, 1, "submit", sp, spkg, rev, tp, tpkg]
    if [st["creator"], field(st, "obs", "actions"), *seen] != filed:
        refuse("its review is of another request than the one filed now")
    ok, root, ssrc = listing_srcmd5(spath, ctx)
    if not ok or root is None:
        refuse(f"cannot read the source ({ssrc or spath})")
    tok, _, tsrc = listing_srcmd5(tpath, ctx)
    # a _link's srcmd5 is its own: what it expands to is the files, here and reviewed
    files = {e.get("name"): e.get("md5") for e in root.findall("entry")}
    if files != field(act, "source", "files"):
        refuse(
            "its source does not expand to the files reviewed (its link target moved)"
        )
    if ssrc != field(act, "source", "srcmd5"):
        refuse("its source is not the one reviewed (srcmd5 moved)")
    want = field(act, "target", "srcmd5")
    if not tok or not isinstance(want, str) or tsrc != want:
        refuse("the target is not as reviewed (srcmd5 moved or unread)")
    facts = review_facts(st, "no green build from the request's sources")
    ask(
        ctx,
        "incoming-accept",
        f"{what} into {tp}/{tpkg}: {facts}; checked again now: one submit of "
        f"{sp}/{spkg} rev {rev}, source and target srcmd5 as reviewed, {tp} is "
        "Factory's devel project, yours, no reviewer role",
    )


def git_obs_approve(rest, ctx, cwd):
    """git-obs pr review approve: asks the user, with the review and the facts
    checked again, only when all hold; anything else refuses. One literal
    owner/repo#N, no --reviewer, --commit SHA of its head; an open PR someone
    else opened, outside pool, in the organisation whose project git Factory's
    devel project of the package syncs from; maintains() and eligible() pass;
    incoming-review.sh's PASS or FIXABLE stamp of this PR at that head."""
    reviewer_acts(ctx, "git-obs pr review approve")
    opts, pos = split_args(rest, None, "m", GIT_OBS_PR_LONG[:3], GIT_OBS_PR_LONG)
    pos = unlit(pos)[3:]

    def one(w):
        vals = spellings(w, ctx, cwd, False)
        return vals[0] if len(vals) == 1 else ""

    ids = [one(w) for w in pos]
    shas = [one(v) for k, v in opts if k == "--commit"]
    item = ids[0] if len(ids) == 1 else ""
    what = f"approving {item or 'a PR'}"

    def refuse(why):
        block("incoming-approve", f"{what}: {why}")

    m = GIT_OBS_ID.fullmatch(item)
    if not m:
        refuse("it names no one literal OWNER/REPO#N")
    if any(k == "--reviewer" for k, _ in opts):
        refuse("--reviewer approves for someone else")
    if len(shas) != 1 or not GIT_SHA.fullmatch(shas[0]):
        refuse("it names no --commit SHA of the head reviewed")
    owner, repo, n = m.groups()
    if owner.lower() == "pool":
        refuse("a pool PR is never an agent's to approve")
    user = obs_user(ctx)
    if not user:
        refuse("the account is unknown (geectl config show failed)")
    ok, pr = gitea_get(f"repos/{owner}/{repo}/pulls/{n}", ctx)
    full = field(pr, "base", "repo", "full_name")
    if not ok or not isinstance(full, str) or full.lower() != f"{owner}/{repo}".lower():
        refuse(f"cannot read the PR ({pr if not ok else 'no such PR'})")
    author = field(pr, "user", "login")
    if pr.get("state") != "open":
        refuse("it is not open")
    if author == user:
        refuse("it is your own PR")
    if field(pr, "head", "sha") != shas[0]:
        refuse(f"its head is not {shas[0][:12]} any more")
    devel = factory_devel(repo, ctx)
    if not devel and ctx.devel.get(("infactory", repo)):
        devel, why = factory_git_devel(repo, ctx)
        if devel is None:
            refuse(why)
    ok, text = obs_get(f"/source/{devel}/_meta", ctx) if devel else (True, None)
    pmeta = xml_root(text) if ok and text else None
    git = project_git(pmeta, text) if pmeta is not None else None
    if not git or not git[0] or git[0].lower() != owner.lower():
        refuse(f"{owner} is not the organisation {devel or 'no project'} syncs from")
    for check in (maintains, eligible):
        ok, why = check(devel, repo, ctx)
        if not ok:
            refuse(why)
    st, why = incoming_stamp("gitea", f"{owner}/{repo}#{n}")
    if st is None:
        refuse(f"{why}: review it first")
    if st["verdict"] not in ("PASS", "FIXABLE"):
        refuse(f"its review says {st['verdict']}")
    g = st["gitea"]
    seen = [st["creator"], field(g, "head"), field(g, "number")]
    if seen != [author, shas[0], int(n)]:
        refuse("its review is of another head or author")
    facts = review_facts(st, "no green build of this head")
    ask(
        ctx,
        "incoming-approve",
        f"{what} by {author} at {shas[0][:12]}: {facts}; checked again now: the "
        f"head as reviewed, {devel} syncs from {owner}, yours, no reviewer role",
    )


def head_files(d, head):
    """({name: md5} of the files git tracks in the clone around d, as gate.sh
    keys them (no _link or _service:*), with the working copy's md5, "") when
    its HEAD is head and git sees no change to a tracked file and no index flag
    hides one; else (None, why)."""
    import hashlib

    top = git(d, (), "rev-parse", "--show-toplevel") if isinstance(d, str) else None
    if not top:
        return None, "the call runs in no git clone"
    at = git(top, (), "rev-parse", "--verify", "-q", "HEAD")
    if not at or at.lower() != head.lower():
        return (
            None,
            f"the clone {top} is at {(at or 'no commit')[:12]}, not the PR head",
        )
    flags = git(top, (), "ls-files", "-v")
    changed = git(top, (), "status", "--porcelain", "--untracked-files=no")
    names = git(top, ("-c", "core.quotepath=off"), "ls-files")
    if flags is None or changed is None or names is None:
        return None, f"git cannot read the clone {top}"
    if changed or any(not ln.startswith("H ") for ln in flags.splitlines()):
        return None, f"the clone {top} differs from its HEAD"
    files = {}
    for n in names.splitlines():
        if not n or n == "_link" or n.startswith("_service:"):
            continue
        h = hashlib.md5()
        try:
            with open(os.path.join(top, n), "rb") as fh:
                for chunk in iter(lambda: fh.read(1 << 20), b""):
                    h.update(chunk)
        except OSError:
            return None, f"cannot read {n} in the clone {top}"
        files[n] = h.hexdigest()
    return files, ""


def latest_reviews(reviews):
    """{login: their last review that decides} of a PR's review list: an
    approval, a change request or a review request."""
    out = {}
    for r in reviews:
        login = field(r, "user", "login")
        if (
            r.get("state") in ("APPROVED", "REQUEST_CHANGES", "REQUEST_REVIEW")
            and login
        ):
            out[login] = r
    return out


REVIEW_PAGES = 10  # of a PR's reviews; more refuse


def own_merge(rule, tool, item, ctx, cwd):
    """A merge of src.opensuse.org PR item (owner/repo#N) by tool, refused
    under rule unless every check holds: the agent's own command; a PR this
    account opened, open, onto its repository's default branch; the
    repository of the organisation Factory's devel project of the package
    syncs from (never pool), the project its _meta names or, for a git-backed
    one, its git index (factory_git_devel()); a package maintains() and eligible() pass (no
    reviewer role); no review requested or changes asked, and the approvals
    the base branch's protection requires given; run in a clone at the PR
    head whose tree gate.sh stamped GREEN with the change review's PASS and
    a GREEN build. Let through only by judge(), when the call holds no other writer."""
    import glob

    what = f"a {tool} PR merge of {item or 'a PR'}"

    def refuse(why):
        block(rule, f"{what}: {why}", "merge")

    if ctx.depth:
        refuse("only the agent's own command merges, never a script")
    m = GIT_OBS_ID.fullmatch(item or "")
    if not m:
        refuse("it names no one literal OWNER/REPO#N")
    owner, repo, n = m.groups()
    if not re.fullmatch(r"[1-9][0-9]*", n):
        refuse("it names no one literal OWNER/REPO#N")
    if owner.lower() == "pool":
        refuse("a pool PR is never an agent's to merge")
    user = obs_user(ctx)
    if not user:
        refuse("the account is unknown (geectl config show failed)")
    ok, pr = gitea_get(f"repos/{owner}/{repo}/pulls/{n}", ctx)
    full = field(pr, "base", "repo", "full_name")
    if not ok or not isinstance(full, str) or full.lower() != f"{owner}/{repo}".lower():
        refuse(f"cannot read the PR ({pr if not ok else 'no such PR'})")
    if not OWNER_REPO.fullmatch(full):
        refuse(f"cannot tell which repository {item} is in")
    owner, repo = full.split("/")
    if owner.lower() == "pool":
        refuse("a pool PR is never an agent's to merge")
    author = field(pr, "user", "login")
    if author != user:
        refuse(f"opened by {author or 'no one named'}, not by {user}")
    if pr.get("state") != "open" or pr.get("merged"):
        refuse("it is not open")
    base = field(pr, "base", "ref")
    if not isinstance(base, str) or not GIT_REF.fullmatch(base):
        refuse("its base branch is unknown")
    if base != field(pr, "base", "repo", "default_branch"):
        refuse(f"it targets {base}, not the default branch of {full}")
    obs_batch(  # together: each read may take seconds
        [f"/source/openSUSE:Factory/{repo}/_meta", f"/devel/openSUSE:Factory/{repo}"],
        ctx,
    )
    try:
        devel = factory_devel(repo, ctx)
    except Blocked:
        refuse(f"cannot read openSUSE:Factory/{repo}/_meta")
    if not devel and ctx.devel.get(("infactory", repo)):
        devel, why = factory_git_devel(repo, ctx)
        if devel is None:
            refuse(why)
    if not devel or PRODUCT.search(devel):
        refuse(f"openSUSE:Factory names no devel project for {repo}")
    obs_batch([f"/source/{devel}/_meta", f"/source/{devel}/{repo}/_meta"], ctx)
    ok, text = obs_get(f"/source/{devel}/_meta", ctx)
    pmeta = xml_root(text) if ok and text else None
    org = project_git(pmeta, text) if pmeta is not None else None
    if not org or not org[0] or org[0].lower() != owner.lower():
        refuse(f"{owner} is not the organisation {devel} syncs from")
    for check in (maintains, eligible):
        ok, why = check(devel, repo, ctx)
        if not ok:
            refuse(why)
    asked = [
        field(r, "login") or field(r, "name")
        for r in (pr.get("requested_reviewers") or [])
        + (pr.get("requested_reviewers_teams") or [])
    ]
    if asked:
        refuse(f"a review is requested from {', '.join(map(str, asked))}")
    reviews = []
    for page in range(1, REVIEW_PAGES + 1):  # to an empty page: the server caps one
        ok, got = gitea_get(
            f"repos/{owner}/{repo}/pulls/{n}/reviews?limit=50&page={page}", ctx
        )
        if not ok or not isinstance(got, list):
            refuse(f"cannot read its reviews ({got if not ok else 'none listed'})")
        if not got:
            break
        reviews += got
    else:
        refuse("cannot read all of its reviews")
    if not all(isinstance(r, dict) for r in reviews):
        refuse("cannot read all of its reviews")
    approvals = 0
    for login, r in latest_reviews(reviews).items():
        if r.get("dismissed"):
            continue
        if r["state"] == "REQUEST_CHANGES":
            refuse(f"{login} requested changes")
        if r["state"] == "REQUEST_REVIEW":
            refuse(f"a review is requested from {login}")
        if login != user and r.get("official") is True and not r.get("stale"):
            approvals += 1
    ok, branch = gitea_get(f"repos/{owner}/{repo}/branches/{base}", ctx)
    need = field(branch, "required_approvals")
    if not ok or field(branch, "name") != base or type(need) is not int:
        why = branch if not ok else "no such branch"
        refuse(f"cannot read the protection of {base} ({why})")
    if branch.get("protected") is not False and approvals < need:
        refuse(f"{base} requires {need} approval(s), it has {approvals}")
    head = field(pr, "head", "sha")
    if not isinstance(head, str) or not GIT_SHA.fullmatch(head):
        refuse("its head is unknown")
    files, why = head_files(cwd, head)
    if files is None:
        refuse(f"{why}: run the merge in a clone at the PR head")
    stamps = os.path.join(os.path.expanduser(GATE_STAMPS), glob.escape(repo), "*.json")
    if not any(reviewed(p, files) for p in glob.glob(stamps)):
        refuse(f"no GREEN gate.sh run with a review PASS has the tree of {head[:12]}")
    if not any(reviewed(p, files, True) for p in glob.glob(stamps)):
        refuse(f"the reviewed tree of {head[:12]} has no GREEN build recorded")
    ctx.gate_pending.append(
        ("merge", what, None, ctx.seq, tuple(ctx.loops), ctx.cur_pipe)
    )


def stamped_comment(kind, item, creator, text):
    """Why a comment on someone else's item needs the user's go, never "":
    text, the one text it posts, is not the comment its incoming review
    recorded (sha256), or it is, and the user sees that review first."""
    import hashlib

    st, why = incoming_stamp(kind, item)
    if st is None:
        return f"{item} by {creator}: {why}"
    if st["creator"] != creator:
        return f"{item}: its review is of a submission by {st['creator']}"
    got = hashlib.sha256(text.encode("utf-8")).hexdigest() if text is not None else ""
    if not st["comment_sha256"] or got != st["comment_sha256"]:
        return f"{item} by {creator}: not the comment its review recorded"
    nobuild = "no green build " + (
        "of this head" if kind == "gitea" else "from the request's sources"
    )
    return (
        f"{item} by {creator}: {review_facts(st, nobuild)}; the recorded review is "
        f"shown to the maintainer first; post it on their go\nIts comment:\n{text}"
    )


def fixable_pending(prj, pkg, ctx):
    """Ask before a forward of prj/pkg to Factory while an accepted FIXABLE
    review may still wait for its follow-up: devel's expanded files (but
    _link) still equal the stamp's source files, or, for a devel PR, the tree
    of the commit OBS synced (_scmsync.obsinfo) still equals the stamp's head
    files -- unless openSUSE:Factory already holds them (factory_holds()). A
    stamps directory that cannot be listed, a stamp file that is not a valid
    record, or a lookup that fails, refuses; a directory that does not exist
    holds none."""
    key = ("hold", prj, pkg)
    if key in ctx.devel:
        return
    ctx.devel[key] = True
    what = f"forwarding {prj}/{pkg} to Factory"
    held = {"obs": [], "gitea": []}
    for kind in held:
        top = os.path.join(os.path.expanduser(INCOMING_STAMPS), kind)
        try:
            names = sorted(os.listdir(top))
        except FileNotFoundError:
            names = []
        except OSError as e:
            block("incoming-hold", f"{what}: cannot list {tilde(top)} ({e.strerror})")
        for name in (n for n in names if n.endswith(".json") and n[:1] != "."):
            path = os.path.join(top, name)
            st, why = load_stamp(path, kind)
            if st is None:
                block("incoming-hold", f"{what}: {tilde(path)}: {why}")
            if st["verdict"] == "FIXABLE":
                held[kind].append((tilde(path), st))
    obs = [
        (path, st)
        for path, st in held["obs"]
        if [field(st, "obs", "action", "target", k) for k in ("project", "package")]
        == [prj, pkg]
    ]
    if obs:
        now = expanded(prj, pkg, what, ctx)
        if now is None:
            block("incoming-hold", f"{what}: {prj}/{pkg} does not exist")
        now.pop("_link", None)
        for path, st in obs:
            want = field(st, "obs", "action", "source", "files")
            if not isinstance(want, dict):
                block("incoming-hold", f"{what}: {path}: it names no source files")
            same = now == {k: v for k, v in want.items() if k != "_link"}
            if same and not factory_holds(pkg, want, what, ctx):
                ask(
                    ctx,
                    "incoming-hold",
                    f"{what}: request {st['id']} by {st['creator']}",
                )
    if held["gitea"]:
        gitea_hold(prj, pkg, held["gitea"], what, ctx)


# What a comparison with openSUSE:Factory's files leaves aside: a _link, and
# what OBS adds to a package it syncs from git, which a forward does not carry.
FACTORY_ASIDE = {"_link", "_scmsync.obsinfo", "build.specials.obscpio"}


def expanded(prj, pkg, what, ctx):
    """{name: md5} of prj/pkg's expanded source listing, None for a package
    OBS does not have; a read that fails refuses the forward (what)."""
    ok, text = obs_get(f"/source/{prj}/{pkg}?expand=1", ctx)
    root = xml_root(text) if ok and text else None
    if not ok or text and root is None:
        block("incoming-hold", f"{what}: cannot read the files of {prj}/{pkg}")
    return (
        {e.get("name"): e.get("md5") for e in root.findall("entry")} if text else None
    )


def factory_holds(pkg, files, what, ctx):
    """Whether openSUSE:Factory's pkg already holds files ({name: md5}), what
    FACTORY_ASIDE names aside: the accepted submission went on as it was."""
    have = expanded("openSUSE:Factory", pkg, what, ctx)
    if have is None or files is None:
        return False
    return {k: v for k, v in have.items() if k not in FACTORY_ASIDE} == {
        k: v for k, v in files.items() if k not in FACTORY_ASIDE
    }


def gitea_hold(prj, pkg, stamps, what, ctx):
    """fixable_pending()'s check of FIXABLE devel PR reviews, (path, stamp)
    each: those of the repository the package's <scmsync> names hold while
    the tree of the commit OBS synced holds their head's changed files, and Factory
    does not hold devel's files, which are then the head's. git_obs_approve()
    approves only a repository named as the package; one such review whose
    repository the package does not sync from, or names none, asks too. A
    failed read refuses."""
    stamps = [
        (path, st)
        for path, st in stamps
        if str(field(st, "gitea", "repo")).lower() == pkg.lower()
    ]
    if not stamps:
        return
    ok, text = obs_get(f"/source/{prj}/{pkg}/_meta", ctx)
    meta = xml_root(text) if ok and text else None
    if meta is None:
        block("incoming-hold", f"{what}: cannot read its _meta")
    m = PROJECT_GIT.fullmatch((meta.findtext("scmsync") or "").strip())
    here = f"{m.group(1)}/{m.group(2)}".lower() if m else None
    mine = []
    for path, st in stamps:
        if (
            f"{field(st, 'gitea', 'owner')}/{field(st, 'gitea', 'repo')}".lower()
            == here
        ):
            mine.append((path, st))
            continue
        ask(
            ctx,
            "incoming-hold-repo",
            f"{what}: PR {st['id']} may hold it, and {prj}/{pkg} syncs from "
            f"{here or 'no repository'}",
        )
    if not mine:
        return
    ok, info = obs_get(f"/source/{prj}/{pkg}/_scmsync.obsinfo", ctx)
    commit = re.search(rf"^commit: ({GIT_SHA.pattern})$", info or "", re.M)
    if not ok or not commit:
        block("incoming-hold", f"{what}: cannot read the commit OBS synced")
    path = f"repos/{m.group(1)}/{m.group(2)}/git/trees/{commit.group(1)}"
    ok, tree = gitea_get(path + "?recursive=true&per_page=1000", ctx)
    entries = field(tree, "tree")
    if not ok or not isinstance(entries, list) or tree.get("truncated") is not False:
        block("incoming-hold", f"{what}: cannot read the tree OBS synced")
    files = {
        e.get("path"): e.get("sha")
        for e in entries
        if isinstance(e, dict) and e.get("type") in ("blob", "commit")
    }
    for path, st in mine:
        want = field(st, "gitea", "files")
        if not isinstance(want, dict):
            block("incoming-hold", f"{what}: {path}: it names no head files")
        if (
            want
            and all(
                isinstance(sha, str) and files.get(name) == sha
                for name, sha in want.items()
            )
            and not factory_holds(pkg, expanded(prj, pkg, what, ctx), what, ctx)
        ):
            ask(ctx, "incoming-hold", f"{what}: PR {st['id']} by {st['creator']}")


# Where comments and reviews are posted: OBS's /comments/..., Gitea's
# .../comments and .../reviews.
COMMENT_API = Rx(r"/(?:comments?|reviews)(?=[/?#\s\"']|$)")


# The OBS comments endpoint of one request.
REQUEST_COMMENT = Rx(r"^/*comments/request/(\d+)/*(?:[?#]|$)")


def maintained_requests(ids, ctx, comment=None):
    """Why a comment on these requests needs the user's go; empty when each id
    names a request this account filed (a reply to its reviewers). Someone
    else's asks: stamped_comment() once every action targets a package it
    maintains (maintains())."""
    if not ids or not all(r.isdigit() for r in ids):
        return "cannot tell which request it comments on"
    obs_batch([f"/request/{r}" for r in ids], ctx)
    for rid in ids:
        ok, text = obs_get(f"/request/{rid}", ctx)
        req = xml_root(text) if ok and text else None
        if req is None or req.tag != "request":
            return f"cannot read request {rid}"
        actions = req.findall("action")
        if not actions:
            return f"request {rid} has no action"
        user = obs_user(ctx)
        if user and req.get("creator") == user:
            continue
        for a in actions:
            src, dst = a.find("source"), a.find("target")
            prj = dst.get("project") if dst is not None else None
            pkg = (dst.get("package") if dst is not None else None) or (
                src.get("package") if src is not None else None
            )
            if not prj or not pkg:
                return f"request {rid} names no target package"
            ok, why = maintains(prj, pkg, ctx)
            if not ok:
                return f"request {rid}: {why}"
        why = stamped_comment("obs", rid, req.get("creator") or "no one named", comment)
        if why:
            return f"request {why}"
    return ""


# A src.opensuse.org repository named literally, owner/name.
OWNER_REPO = Rx(r"([A-Za-z0-9][\w.-]*)/([A-Za-z0-9_][\w.+-]*)")


def gitea_item(owner, repo, n, ctx, text=None):
    """Why a comment on src.opensuse.org issue or PR owner/repo#n needs the
    user's go; empty when this account opened it. Someone else's asks:
    stamped_comment() with text once the account maintains the repository
    (its project's _maintainership.json); on pool after the maintainer check
    of Factory's devel project."""
    user = obs_user(ctx)
    if not user:
        return "the account is unknown (geectl config show failed)"
    ok, item = gitea_get(f"repos/{owner}/{repo}/issues/{n}", ctx)
    if not ok:
        return f"cannot read {item}"
    if not isinstance(item, dict):
        return f"{owner}/{repo}#{n} does not exist"
    # Gitea matches owner and name in any case: judge the canonical ones.
    full = (item.get("repository") or {}).get("full_name") or ""
    if full.lower() != f"{owner}/{repo}".lower() or not OWNER_REPO.fullmatch(full):
        return f"cannot tell which repository {owner}/{repo}#{n} is in"
    owner, repo = full.split("/")
    poster = item.get("user")
    login = poster.get("login") if isinstance(poster, dict) else None
    if login == user:
        return ""
    if owner == "pool":
        ok, meta = obs_get(f"/source/openSUSE:Factory/{repo}/_meta", ctx)
        root = xml_root(meta) if ok and meta else None
        dev = root.find("devel") if root is not None else None
        if dev is None or not dev.get("project"):
            return f"pool/{repo} has no Factory devel project to read"
        ok, why = maintains(dev.get("project"), dev.get("package") or repo, ctx)
        if not ok:
            return f"pool/{repo}: {why}"
        return f"pool/{repo}#{n} was opened by {login or 'no one named'}"
    ok, maints = git_maintainers(owner, "_ObsPrj", repo, ctx)
    if not ok:
        return maints
    if user not in maints:
        return (
            f"{owner}/{repo} is maintained by {', '.join(sorted(maints)) or 'nobody'}"
        )
    return stamped_comment(
        "gitea", f"{owner}/{repo}#{n}", login or "no one named", text
    )


def geectl_comment(leaf, opts, refs, text, ctx):
    """Why a geectl request add-comment or pull-request comment needs the
    user's go; empty when it names one request or PR, under the default
    instance, the geectl command alone in the call, and maintained_requests()
    or gitea_item() passes it with text, the one text it posts. refs: the
    spellings of its operands."""
    if len(refs) != 1:
        return "it names no one request or PR"
    if any(k == "--instance" for k, _ in opts):
        return "it names an --instance, and the account checked is the default one"
    if ctx.depth or not lone_command(ctx):
        return "it is not one geectl command alone"
    ref = refs[0] or ""
    if leaf == "request add-comment":
        return maintained_requests([ref], ctx, text)
    m = re.fullmatch(r"obs:(\d+)", ref)
    if m:
        return maintained_requests([m.group(1)], ctx, text)
    m = re.fullmatch(r"gitea:([^/]+)/([^#]+)#(\d+)", ref)
    if m:
        return gitea_item(*m.groups(), ctx, text)
    return "cannot tell which request or PR it comments on"


def lone_command(ctx):
    """Whether the call is one geectl command and nothing else: no other
    command, wrapper, pipe or redirection."""
    items = list(commands(arrays(tokenize(ctx.command or ""))))
    return (
        len(items) == 1
        and isinstance(items[0][0], list)
        and items[0][0][:1] == ["geectl"]
        and not items[0][1]
    )


def gitea_get(path, ctx, raw=False):
    """(True, data) for an anonymous src.opensuse.org API GET of path (raw: its
    text, not parsed as JSON), (True, None) for a 404, (False, what failed)
    otherwise. Offline, PR_GUARD_GITEA_DIR/<path, with / as _> answers ("@ERR"
    fails)."""
    import json
    import time
    import urllib.error
    import urllib.request

    key = ("gitea", path, raw)
    if key in ctx.devel:
        return ctx.devel[key]
    stub = os.environ.get("PR_GUARD_GITEA_DIR")
    try:
        if stub:
            f = os.path.join(stub, path.replace("/", "_"))
            if not os.path.exists(f):
                # Gitea matches owner and repo names in any case; the stub
                # answers the spelling the fixture was written under.
                want = os.path.basename(f).lower()
                for name in os.listdir(stub):
                    if name.lower() == want:
                        f = os.path.join(stub, name)
                        break
            text = open(f, encoding="utf-8").read() if os.path.exists(f) else None
            if text is not None and text.strip() == "@ERR":
                raise OSError("failed")
        else:
            left = ctx.deadline - time.monotonic()
            if left <= 0:
                raise OSError(f"the lookups of this call ran past {NET_BUDGET} s")
            try:
                with urllib.request.urlopen(
                    f"{GITEA}/{path}", timeout=min(15, left)
                ) as r:
                    text = r.read().decode("utf-8")
            except urllib.error.HTTPError as e:
                if e.code != 404:
                    raise
                text = None
        got = (True, text if raw or text is None else json.loads(text))
    except Exception as e:  # any failure asks
        got = (False, f"{path} ({type(e).__name__}: {e})")
    ctx.devel[key] = got
    return got


# A login or reviewer as the project git may name one ("@" a group): nothing
# that could split a list or a line.
GIT_LOGIN = Rx(r"@?[A-Za-z0-9][A-Za-z0-9_.-]*")
GIT_NAME = Rx(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
# The branch or commit a <scmsync> #fragment names.
GIT_REF = Rx(r"(?!.*\.\.)[A-Za-z0-9][A-Za-z0-9_.-]*")


def git_maintainers(owner, prjgit, pkg, ctx, ref=""):
    """(True, maintainers) of pkg in src.opensuse.org's owner/prjgit
    _maintainership.json at ref (its default branch when ""), the project git
    autogits reads: the package's list, else the project's (""); (False, why)
    when it cannot be read, or an entry is no list of plain logins. Only the
    legacy form ({name: [login, ...]}) is read."""
    q = f"?ref={ref}" if ref else ""
    ok, m = gitea_get(f"repos/{owner}/{prjgit}/raw/_maintainership.json{q}", ctx)
    if not ok:
        return False, f"cannot read {m}"
    if not isinstance(m, dict):
        return False, f"{owner} has no _maintainership.json"
    lists = [m.get(k, []) for k in (pkg, "")]
    if not all(
        isinstance(v, list)
        and all(isinstance(x, str) and GIT_LOGIN.fullmatch(x) for x in v)
        for v in lists
    ):
        return False, f"{owner}'s _maintainership.json did not parse"
    return True, set(lists[0] or lists[1])


def git_maintained(prj, pkg, git, ctx):
    """maintains() of prj/pkg for a project kept in the project git git
    (project_git()): (True, "") when its _maintainership.json lists this
    account (git_maintainers()); else (False, why)."""
    if not git[0]:
        return False, f"{prj} is kept in {git[1]}, whose {git[2]} this cannot read"
    ok, maints = git_maintainers(git[0], git[1], pkg, ctx, git[2])
    if not ok:
        return False, maints
    if obs_user(ctx) in maints:
        return True, ""
    who = ", ".join(sorted(maints)) or "nobody"
    at = f"#{git[2]}" if git[2] else ""
    return False, f"{prj}/{pkg} is maintained by {who} ({git[0]}/{git[1]}{at})"


def jwcc(text):
    """JSON with comments and trailing commas, parsed as autogits parses
    workflow.config (hujson.Standardize); ValueError when it does not parse."""

    def strip(code):
        return re.sub(r",(\s*[\]}])", r"\1", "".join(code))

    out, code, i = [], [], 0
    while i < len(text):
        if text[i] == '"':
            j = i + 1
            while j < len(text) and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            out += [strip(code), text[i : j + 1]]
            code, i = [], j + 1
        elif text.startswith("//", i):
            j = text.find("\n", i)
            i = len(text) if j < 0 else j
        elif text.startswith("/*", i):
            i = text.index("*/", i + 2) + 2
        else:
            code.append(text[i])
            i += 1
    return json.loads("".join(out) + strip(code))


def git_reviewers(owner, prjgit, ctx, ref=""):
    """(True, reviewers) that owner/prjgit's workflow.config at ref makes
    autogits request on every pull request: its Reviewers, a list or an object
    of names, each without its +-*~ prefix (none without the file or the key);
    (False, why) when it cannot be read, or Reviewers is anything else."""
    q = f"?ref={ref}" if ref else ""
    ok, text = gitea_get(
        f"repos/{owner}/{prjgit}/raw/workflow.config{q}", ctx, raw=True
    )
    if not ok:
        return False, f"cannot read {text}"
    try:
        conf = jwcc(text) if text is not None else {}
    except ValueError:
        return False, f"{owner}/{prjgit}'s workflow.config did not parse"
    revs = conf.get("Reviewers", []) if isinstance(conf, dict) else None
    if not isinstance(revs, (list, dict)) or not all(
        isinstance(r, str) and GIT_NAME.fullmatch(r.lstrip("+-*~")) for r in revs
    ):
        return False, f"{owner}/{prjgit}'s workflow.config did not parse"
    return True, {r.lstrip("+-*~") for r in revs}


# A project kept in git: its _meta's <scmsync> names the project git, and the
# branch or commit autogits syncs (#fragment).
PROJECT_GIT = Rx(
    r"https://src\.opensuse\.org/([A-Za-z0-9][A-Za-z0-9_.-]*)/([A-Za-z0-9_][A-Za-z0-9_.+-]*?)"
    r"(?:\.git)?(?:\?[^#\s]*)?(?:#([^#\s]*))?"
)


def project_git(pmeta, text):
    """(owner, repo, ref) of the src.opensuse.org project git a project
    _meta's <scmsync> names (ref "" without a fragment), None for a project
    OBS keeps, ("", url, what) for one this cannot read: kept elsewhere, a
    ref that is no plain branch or commit, or a <scmsync> autoforward-gate.sh
    cannot read for certain in the _meta's text: not plain text (a CDATA
    section, a comment), or not alone (a second one, a comment that could
    hold one)."""
    import html

    el = pmeta.find("scmsync")
    url = (el.text or "").strip() if el is not None else ""
    plain = re.findall(r"<scmsync>([^<]*)</scmsync>", text)
    if "<scmsync" in text and (
        not url
        or text.count("<scmsync") != 1
        or "<!--" in text
        or "<![CDATA[" in text
        or not plain
        or html.unescape(plain[-1]).strip() != url
    ):
        return "", "a <scmsync> that is not plain text or not alone", "maintainers"
    if not url:
        return None
    m = PROJECT_GIT.fullmatch(url)
    if not m:
        return "", url, "maintainers"
    owner, repo, ref = m.group(1), m.group(2), m.group(3) or ""
    if ref and not GIT_REF.fullmatch(ref):
        return "", url, "ref"
    return owner, repo, ref


def comment_rules(name, run, ctx, cwd, lit=None):
    """A command that posts a comment or a review on OBS or src.opensuse.org:
    geectl request add-comment / pull-request comment, git-obs pr comment|review, a close with a
    comment (git-obs -m), and an API write to comments or reviews. gh is not
    judged: GitHub is outside the packaging forges, as for merges. lit: the
    argv as literal-aware text, which comment_text() reads."""
    args = run[1:]
    if name == "geectl":
        for one in geectl_runs(run, ctx, cwd):
            if one is None:
                ask(
                    ctx,
                    "comment",
                    f"cannot tell which geectl command {shown(geectl_sub(run)[0])} is",
                )
                continue
            leaf, args = geectl_sub(one)
            if leaf == "gitea build-comment":
                reviewer_acts(ctx, f"geectl {leaf}")
                ask(ctx, "comment", f"geectl {leaf}")
                continue
            if leaf not in ("request add-comment", "pull-request comment"):
                continue
            reviewer_acts(ctx, f"geectl {leaf}")
            opts, pos = geectl_args(leaf, args)
            text = comment_text("geectl", run, lit, ctx, cwd)
            refs = [r for w in pos for r in spellings(w, ctx, cwd, False) or [""]]
            why = geectl_comment(leaf, opts, refs, text, ctx)
            if why:
                # A recorded comment goes after the rule's text, where it reads whole.
                why, cut, body = why.partition("\nIts comment:\n")
                ask(ctx, "comment", f"geectl {leaf}: {why}", cut[1:] + body)
        return
    if name != "git-obs":
        return
    rest = git_obs_rest(args)
    words = [a for a in rest if a[:1] != "-"]
    if words[:3] == ["pr", "review", "approve"]:
        git_obs_approve(rest, ctx, cwd)
    elif (
        words[:2] == ["pr", "comment"]
        or words[:2] == ["pr", "review"]
        and words[2:3] in (["decline"], ["interactive"])
    ):
        reviewer_acts(ctx, "git-obs " + " ".join(words[:3]))
        ask(ctx, "comment", "git-obs " + " ".join(words[:3]))
    if words[:2] in (["pr", "close"], ["pr", "reopen"]) and any(
        long_prefix(a, ("--message",)).split("=")[0] in ("-m", "--message")
        or a[:2] == "-m"
        for a in rest
    ):
        reviewer_acts(ctx, f"git-obs pr {words[1]} with a comment")
        ask(ctx, "comment", f"git-obs pr {words[1]} with a comment")
    if words[:1] == ["api"] and not git_obs_reads(args):
        text = " ".join([*args, *expansions(args, ctx, cwd)])
        if COMMENT_API.search(text):
            reviewer_acts(ctx, "a git-obs api write to comments or reviews")
            ask(ctx, "comment", "git-obs api: a write to comments or reviews")


def comment_text(name, run, lit, ctx, cwd):
    """The one text a geectl request add-comment --comment posts, as
    the shell passes it; None when it carries none, several, a file's, or one
    the guard cannot read now."""
    largs = lit[1:] if lit and len(lit) == len(run) else None
    bodies = comment_bodies(name, run[1:], largs, ctx, cwd)
    if len(bodies) != 1 or bodies[0][2]:
        return None
    texts = lit_texts(bodies[0][1], ctx, cwd)
    return texts[0] if texts and len(texts) == 1 else None


# An API path to one issue or PR itself, and a git-obs "owner/repo#N" id.
PR_ITEM = Rx(
    r"(?:^|/)repos/([A-Za-z0-9][\w.-]*)/([A-Za-z0-9_][\w.+-]*)/(?:pulls|issues)/(\d+)"
    r"/*(?:[?#]|$)"
)
GIT_OBS_ID = Rx(r"([A-Za-z0-9][\w.-]*)/([A-Za-z0-9_][\w.+-]*)#(\d+)")


def others_pr(owner, repo, n, ctx):
    """Why acting on src.opensuse.org PR owner/repo#n needs the user's go:
    someone else opened it, or that cannot be told; "" for the user's own. A
    PR is an issue too, which the issues endpoint returns with its author."""
    user = obs_user(ctx)
    if not user:
        return "the account is unknown (geectl config show failed)"
    ok, item = gitea_get(f"repos/{owner}/{repo}/issues/{n}", ctx)
    if not ok:
        return f"cannot read {item}"
    if not isinstance(item, dict):
        return "it does not exist"
    poster = item.get("user")
    login = poster.get("login") if isinstance(poster, dict) else None
    return "" if login == user else f"opened by {login or 'no one named'}"


GIT_OBS_STATE = {"close", "reopen"}


def close_rules(args, ctx, cwd):
    """Closing or reopening, or any API write to, a src.opensuse.org PR (or
    issue) someone else opened: git-obs pr close or reopen, a git-obs api
    write to one issue or PR item (PR_ITEM). Asked, like the closing of a
    request."""

    def one(w):
        vals = spellings(w, ctx, cwd, False)
        return vals[0] if len(vals) == 1 else ""

    def judge_item(what, o, r, n):
        reviewer_acts(ctx, what)
        known = o and r and n.isdigit()
        why = others_pr(o, r, n, ctx) if known else "cannot tell which PR"
        if why:
            ask(ctx, "others-request", f"{what} {o}/{r}#{n}: {why}")

    rest = git_obs_rest(args)
    words = [a for a in rest if a[:1] != "-"]
    if words[:1] == ["pr"] and words[1:2] and words[1] in GIT_OBS_STATE:
        for w in [a for a in words[2:] if "#" in a] or [""]:
            m = GIT_OBS_ID.fullmatch(one(w))
            what = f"git-obs pr {words[1]}"
            judge_item(what, *(m.groups() if m else ("", "", "")))
        return
    if words[:1] != ["api"]:
        return
    opts, pos = split_args(rest, None, "X", ("--method", "--data"), GIT_OBS_LONG)
    verb = ([v for k, v in opts if k in ("-X", "--method")] or [""])[-1]
    verb = (verb or ("POST" if "--data" in {k for k, _ in opts} else "GET")).upper()
    if verb in GET:
        return
    for e in unlit(pos)[1:2]:
        for url in substitute(e, ctx, cwd) or [e]:
            m = PR_ITEM.search(norm_urls(url))
            if m:
                judge_item(f"git-obs api {verb}", *m.groups())


# What a forge bot acts on, at the start of a line or of a list item (past
# punctuation and markup): autogits merges a PR on a maintainer's "merge ok", the
# group-review bot reviews on "@group : approve" (or decline).
LINE_START = r"(?i)(?:[^\w@]|_)*(?:\d+[.)]\s+)?"
MERGE_OK = Rx(rf"{LINE_START}(merge[\W_]*ok(?:ay)?)(?!\w)")
GROUP_REVIEW = Rx(rf"{LINE_START}(@[\w.+-]+\s*:\s*(?:approve|decline))(?!\w)")
GIT_OBS_PR_LONG = ("--message", "--commit", "--reviewer", "--help")


def json_strings(value):
    """The strings a parsed JSON body holds, at any depth."""
    if isinstance(value, str):
        return [value]
    if isinstance(value, dict):
        value = list(value.values())
    if not isinstance(value, list):
        return []
    return [s for v in value for s in json_strings(v)]


def comment_fault(text):
    """Why a comment, review or request message would command a forge bot, or
    None: a line, or a list item, that starts with "merge ok" or "@group :
    approve". A JSON body is judged by its strings too."""
    texts = [text]
    try:
        texts += json_strings(json.loads(text))
    except (ValueError, RecursionError):
        pass
    for t in texts:
        for ln in t.splitlines():
            m = GROUP_REVIEW.match(ln) or MERGE_OK.match(ln)
            if m:
                return f'with a bot directive ("{m.group(1)}")'
    return None


def split_args(args, largs, short, valued, names=()):
    """(options as (flag, value), operands) of an argument list read
    getopt-style, as parse_opts() reads it, each value and operand as
    literal-aware text: largs is args as such (None: any $ or backtick is
    unknown). names: the long options a unique prefix stands for."""
    if not largs or len(largs) != len(args):
        largs = [literal(a) if not VARIABLE.search(a) else a for a in args]
    opts, pos, i = [], [], 0
    while i < len(args):
        a, la = args[i], largs[i]
        i += 1
        if a == "--":
            pos += largs[i:]
            break
        if a.startswith("--"):
            k, eq, _ = a.partition("=")
            k = long_prefix(k, names) if names else k
            if eq:
                opts.append((k, la.partition("=")[2]))
            elif k in valued and i < len(args):
                opts.append((k, largs[i]))
                i += 1
            else:
                opts.append((k, ""))
        elif a.startswith("-") and len(a) > 1:
            for j in range(1, len(a)):
                if a[j] in short:
                    v = la[j + 1 :]
                    if not v and i < len(args):
                        v, i = largs[i], i + 1
                    opts.append(("-" + a[j], v))
                    break
                opts.append(("-" + a[j], ""))
        else:
            pos.append(la)
    return opts, pos


def comment_bodies(name, args, largs, ctx, cwd):
    """(what, literal-aware word, whether it names a file) for each comment,
    review or request message a geectl or git-obs command line carries.
    largs: args as literal-aware text, or None."""
    bodies = {"git-obs": git_obs_bodies, "geectl": geectl_bodies}
    return bodies[name](args, largs, ctx, cwd) if name in bodies else []


def unlit(words):
    """Literal-aware words as the shell passes them."""
    return [w.translate(UNLITERAL) for w in words]


def to_comments(words, ctx, cwd):
    """Whether an API call's operands, as the call sets them, name a comments
    or reviews endpoint."""
    urls = unlit(words)
    return any(COMMENT_API.search(u) for u in [*urls, *expansions(urls, ctx, cwd)])


def git_obs_bodies(args, largs, ctx, cwd):
    """comment_bodies() of git-obs: pr comment, review, close and reopen -m,
    and an api write's --data."""
    rest = git_obs_rest(args)
    lrest = largs[len(args) - len(rest) :] if largs else None
    words = [a for a in rest if a[:1] != "-"]
    if words[:1] == ["pr"] and words[1:2] in (
        [w] for w in ("comment", "review", "close", "reopen")
    ):
        opts = split_args(rest, lrest, "m", GIT_OBS_PR_LONG[:3], GIT_OBS_PR_LONG)[0]
        what = f"the git-obs pr {words[1]} body"
        return [(what, v, False) for k, v in opts if k in ("-m", "--message")]
    if words[:1] != ["api"]:
        return []
    opts, pos = split_args(rest, lrest, "X", ("--method", "--data"), GIT_OBS_LONG)
    if not to_comments(pos[1:], ctx, cwd):
        return []
    return [("the git-obs api body", v, False) for k, v in opts if k == "--data"]


def geectl_bodies(args, largs, ctx, cwd):
    """comment_bodies() of geectl: a filing's --description and
    --changes-entry, a commit's -m, a comment's --comment or --body,
    a review's --comment or --message. Clap takes no abbreviated long option, so split_args gets
    no names to expand a prefix against."""
    leaf, rest = geectl_sub(["geectl", *args])
    if leaf is None:
        return []
    lrest = largs[len(args) - len(rest) :] if largs else None
    short, spec = GEETL_OPTS.get(leaf, ("", ";"))
    valued, _names = long_names(spec)
    gvalued, _gnames = long_names(GEETL_GLOBAL)
    opts, pos = split_args(rest, lrest, short, valued + gvalued)
    flags = {
        "request file": ("--description", "--changes-entry"),
        "request refile": ("--description", "--changes-entry"),
        "request file-change-devel": ("--description",),
        "request file-delete": ("--description",),
        "request file-maintenance-incident": ("--description",),
        "request refile-maintenance-incident": ("--description",),
        "commit": ("-m", "--message"),
        "request add-comment": ("--comment", "--body"),
        "request add-review": ("--comment",),
        "request change-review-state": ("--comment",),
        "pull-request comment": ("--comment", "--body"),
        "pull-request approve": ("--comment", "--message"),
        "pull-request request-changes": ("--comment", "--message"),
        "pull-request merge": ("--comment", "--message"),
        "pull-request decline": ("--comment", "--message"),
        "pull-request withdraw": ("--comment", "--message"),
        "pull-request submit": (
            "--body",
            "--title",
            "--description",
            "--changes-entry",
        ),
    }.get(leaf)
    if not flags:
        return []
    kind = "message" if leaf in GEETL_FILING or leaf == "commit" else "body"
    what = f"the geectl {leaf} {kind}"
    return [(what, v, False) for k, v in opts if k in flags]


def geectl_secret(run, ctx, cwd):
    """geectl printing a secret: remote create-token prints the token's
    secret, so an agent never runs it. config show never prints a secret,
    config import-oscrc reads osc's file itself and keeps only the instance
    mapping, and --debug/--debug-body print redacted bodies, never headers."""
    leaf, _args = geectl_sub(run)
    if leaf == "remote create-token":
        block("secret-geectl", "geectl remote create-token")


def bot_directives(name, run, lit, ctx, cwd):
    """A comment, review or request message that carries a forge bot's
    directive (comment_fault()), or one that cannot be read now. lit: the argv
    and stdin as literal-aware text."""
    largv, lstdin = lit
    largs = largv[1:] if largv and len(largv) == len(run) else None
    for what, word, is_file in comment_bodies(name, run[1:], largs, ctx, cwd):
        if is_file:
            texts = message_texts(word, ctx, cwd, True, lstdin)
        else:
            texts = lit_texts(word, ctx, cwd)
        if texts is None:
            what += f" ({unread(word, ctx, cwd, is_file)})"
            block("bot-directive-unknown", what)
        for fault in filter(None, map(comment_fault, texts)):
            block("bot-directive", f"{what} {fault}")


# What a call may run beside a geectl commit or a submit the gate stamp lets
# through: commands that only read, geectl and git subcommands that only read.
READERS = {
    "cd",
    "pushd",
    "popd",
    "echo",
    "printf",
    "true",
    "false",
    ":",
    "test",
    "[",
    "[[",
}
READERS |= {"ls", "pwd", "cat", "grep", "egrep", "fgrep", "head", "tail", "wc", "stat"}
READERS |= {
    "date",
    "cut",
    "tr",
    "jq",
    "basename",
    "dirname",
    "realpath",
}
READERS |= {"readlink", "command", "type", "which", "set", "export", "local"}
READERS |= {"trap", "wait"}
READERS |= {"for", "in", "do", "done", "if", "then", "else", "elif", "fi", "while"}
READERS |= {"until", "case", "esac", "select", "function", "time", "{", "}", "!"}
GIT_READS = {
    "status",
    "log",
    "diff",
    "show",
    "rev-parse",
    "ls-files",
    "describe",
    "blame",
}


def note_writer(name, run, ctx, cwd):
    """Remember a command of this call that can write (judge() turns a
    stamped commit or submit in such a call into an ask). geectl commit is its
    own kind: other commits do not change a checkout, but do change a source."""
    what = name
    if name == "geectl":
        leaf, args = geectl_sub(run)
        if leaf in GEETL_READS:
            return
        what = "geectl commit" if leaf == "commit" else f"geectl {leaf}"
    elif name == "git":
        i = 1
        while i < len(run) and run[i][:1] == "-":
            i += 2 if run[i] in ("-C", "-c", "--git-dir", "--work-tree") else 1
        sub = run[i] if i < len(run) else ""
        if sub in GIT_READS:
            return
        what = f"git {sub}".strip()
    elif name == "sort":  # writes only with -o
        if not any(
            a == "-o" or a.startswith("--o") or a[:1] == "-" != a[1:2] and "o" in a
            for a in run[1:]
        ):
            return
    elif name == "uniq":  # writes only to a second operand
        valued = ("--skip-fields", "--skip-chars", "--check-chars")
        if len(parse_opts(run[1:], "fsw", valued)[1]) < 2:
            return
    elif name in ("mkdir", "cp", "mv", "install", "rm", "tar"):
        raws = write_targets(name, run[1:])
        targets = None if raws is None else [target_path(a, cwd) for a in raws]
        note_write(
            ctx, what, None if targets is None or None in targets else tuple(targets)
        )
        return
    elif name == "tee":  # writes the files it names
        files = [a for a in run[1:] if a[:1] != "-"]
        if not files:
            return
        targets = [target_path(a, cwd) for a in files]
        note_write(ctx, what, None if None in targets else tuple(targets))
        return
    elif name in READERS:
        return
    note_write(ctx, what)


def write_targets(name, args):
    """The paths mkdir, cp, mv, install, rm or tar writes, as written; None when
    only the shell can tell (no operand to read, a tar mode it does not know)."""
    if name == "mkdir":
        return parse_opts(args, "m", ("--mode",))[1]
    if name == "rm":
        return parse_opts(args, "")[1]
    if name in COPY_VALUED:
        opts, pos = parse_opts(args, COPY_VALUED[name], COPY_LONG)
        flags = dict(opts)
        into = flags.get("-t", flags.get("--target-directory"))
        if name == "install" and ("-d" in flags or "--directory" in flags):
            return pos
        if into is not None:
            return [into] + (pos if name == "mv" else [])
        if len(pos) < 2:
            return None
        return pos if name == "mv" else pos[-1:]  # mv also takes its sources away
    # tar: an archive it creates or appends to, or the directory it unpacks into
    modes = {"--extract": "x", "--get": "x", "--create": "c", "--append": "r"}
    modes.update({"--update": "u", "--list": "t"})
    mode, archive, into, i = None, None, None, 0
    while i < len(args):
        a, i = args[i], i + 1
        if a.startswith("--"):
            k, eq, v = a.partition("=")
            mode = modes.get(k, mode)
            if k in ("--file", "--directory"):
                if not eq:
                    v, i = (args[i] if i < len(args) else None), i + 1
                archive, into = (v, into) if k == "--file" else (archive, v)
        elif a.startswith("-") or i == 1:  # -xzf FILE, or tar's old xzf FILE
            letters = a.lstrip("-")
            for j, c in enumerate(letters):
                if c in "xcrut":
                    mode = c
                elif c in "fC":  # the rest of a dashed cluster, else the next word
                    if a.startswith("-") and letters[j + 1 :]:
                        v = letters[j + 1 :]
                    else:
                        v, i = (args[i] if i < len(args) else None), i + 1
                    archive, into = (v, into) if c == "f" else (archive, v)
                    break
    if mode == "t":
        return []
    if mode == "x":
        return [into or "."]
    if mode in ("c", "r", "u"):
        return [] if archive in ("-", None) else [archive]
    return None


def note_write(ctx, what, targets=None):
    """One writer of the call: where it stands, what it is, the absolute
    paths it writes (None: unknown), the loops around it, its pipeline."""
    ctx.writers.append((ctx.seq, what, targets, tuple(ctx.loops), ctx.cur_pipe))


def target_path(raw, cwd):
    """The file a write to raw lands in, through symlinks, as the kernel
    resolves it (a link's .. leaves its target, which normpath would not
    see); None when only the shell can tell."""
    p = os.path.expanduser(raw)
    if (
        re.search(r"[$`*?\[]", p)
        or not os.path.isabs(p)
        and (not cwd or isinstance(cwd, Dirs))
    ):
        return None
    return os.path.realpath(os.path.join(cwd or "/", p))


def within(path, d):
    """Whether path lies in directory d, both resolved."""
    a, b = os.path.realpath(path), os.path.realpath(d)
    return a == b or a.startswith(b.rstrip("/") + "/")


GATE_STAMPS = os.path.join("~", ".local", "state", "opensuse-packaging", "gate", "obs")


def stamp_of(prj, pkg):
    """gate.sh's stamp for prj/pkg, or None."""
    import json

    path = os.path.join(os.path.expanduser(GATE_STAMPS), pkg, prj + ".json")
    try:
        with open(path, encoding="utf-8") as fh:
            st = json.load(fh)
    except (OSError, ValueError):
        return None
    return st if isinstance(st, dict) else None


def checkout_files(d, want):
    """Whether the files geectl commits from checkout d are want ({name:
    md5}), as gate.sh keys them: the tracked files (git ls-files: the index,
    what commit would commit), no _link or _service:*, each file's md5 (the
    names first, then the md5s, stopping at the first that differs). geectl
    commits what is staged, so a working copy whose index differs from its
    files, or hides one with an index flag, is not that tree."""
    import hashlib

    out = git(d, ("ls-files",))
    if out is None:
        return False
    flags = git(d, (), "ls-files", "-v")
    if git(d, (), "diff", "--name-only") != "" or flags is None:
        return False
    if any(not ln.startswith("H ") for ln in flags.splitlines()):
        return False
    names = {
        n
        for n in out.splitlines()
        if n and n != "_link" and not n.startswith("_service:")
    }
    if not isinstance(want, dict) or names != set(want):
        return False
    for n in sorted(names):
        h = hashlib.md5()
        try:
            with open(os.path.join(d, n), "rb") as fh:
                for chunk in iter(lambda: fh.read(1 << 20), b""):
                    h.update(chunk)
        except OSError:
            return False
        if h.hexdigest() != want[n]:
            return False
    return True


def gate_commit(run, ctx, cwd):
    """A geectl commit of a tree gate.sh did not judge GREEN: no stamp, files
    changed since, or a whole project checkout. A stamped tree is let through
    only by judge(), once the whole call holds no other writer."""
    leaf, args = geectl_sub(run)
    if leaf != "commit":
        return
    pos = geectl_args(leaf, args)[1]
    for raw in pos or ["."]:
        for d in cwd.dirs if isinstance(cwd, Dirs) else [cwd]:
            paths = locate(raw, ctx, d)[0]
            if not paths:
                ask(
                    ctx,
                    "gate-stamp",
                    f"geectl commit {shown(raw)}: which checkout is unknown",
                )
            for p in paths or ():
                co = p if os.path.isdir(p) else os.path.dirname(p)
                prj = checkout_package(ctx, co, "project")
                pkg = checkout_package(ctx, co)
                if not prj or not pkg or "/" in prj + pkg or pkg[:1] == ".":
                    what = f"the project checkout {prj}" if prj else co
                    ask(
                        ctx,
                        "gate-stamp",
                        f"geectl commit of {what}: no package checkout",
                    )
                    continue
                what = f"geectl commit of {prj}/{pkg}"
                if git(co, ("config", "--get"), "geectl.backend") == "git":
                    block("scm-commit", what)
                st = stamp_of(prj, pkg)
                if (
                    not st
                    or st.get("verdict") != "GREEN"
                    or not checkout_files(co, st.get("files"))
                ):
                    # geectl commits the index: edits never staged are the usual cause
                    out = git(
                        co,
                        ("-c", "core.quotepath=off"),
                        "diff",
                        "--name-status",
                        "-z",
                        "--relative",
                    )
                    f = (out or "").split("\0")
                    loose = [(s, n) for s, n in zip(f[0::2], f[1::2]) if n]
                    edited = " ".join(n for s, n in loose if s != "D")
                    gone = " ".join(n for s, n in loose if s == "D")
                    fix = [f"geectl add {edited} --live"] if edited else []
                    fix += [f"geectl rm {gone} --live"] if gone else []
                    why = (
                        f"{' '.join(n for _, n in loose)} changed but not staged (geectl "
                        f"commit sends the staged files): {' and '.join(fix)}, rerun "
                        "gate.sh, then commit"
                        if loose
                        else "no GREEN gate.sh run of this tree"
                    )
                    ask(ctx, "gate-stamp", f"{what}: {why}")
                # either way, a write before it in this call is refused (gate_writers)
                ctx.gate_pending.append(
                    ("commit", what, co, ctx.seq, tuple(ctx.loops), ctx.cur_pipe)
                )


def gate_submit(run, ctx, cwd):
    """A submit request whose source files match no tree gate.sh judged GREEN
    with the change review's PASS recorded: one GET of the expanded listing.
    A match is let through only by judge(), once the call holds no writer."""
    import glob

    leaf, args = geectl_sub(run)
    if leaf not in GEETL_SUBMITS:
        return
    query = "?expand=1"  # geectl refuses a --source-rev the source moved past
    operands = geectl_submit_operands(run, ctx, cwd)
    if not operands:
        ask(ctx, "gate-stamp", f"cannot tell what geectl {leaf} sends")
    for words in operands:
        # Factory takes no --no-entry stamp; a target geectl picks itself may be Factory
        dst = words[2]
        dsts = spellings(dst, ctx, cwd) if dst else []
        factory = not dsts or any(d in (None, "openSUSE:Factory") for d in dsts)
        for src, pkg in geectl_sources(words, ctx, cwd):
            if not src or not pkg or not PKG_NAME.fullmatch(pkg):
                ask(ctx, "gate-stamp", f"cannot tell what geectl {leaf} sends")
                continue
            if factory and not src.startswith("home:"):
                fixable_pending(src, pkg, ctx)
            ok, text = obs_get(f"/source/{src}/{pkg}{query}", ctx)
            root = xml_root(text) if ok and text else None
            if root is None:
                ask(
                    ctx,
                    "gate-stamp",
                    f"geectl {leaf}: cannot read the files of {src}/{pkg}",
                )
                continue
            files = {
                e.get("name"): e.get("md5")
                for e in root.findall("entry")
                if e.get("name") != "_link"
                and not (e.get("name") or "").startswith("_service:")
            }
            stamps = os.path.join(
                os.path.expanduser(GATE_STAMPS), glob.escape(pkg), "*.json"
            )
            paths = glob.glob(stamps)
            if not any(reviewed(path, files, False, factory) for path in paths):
                why = (
                    "its gate.sh run waived the .changes entry (--no-entry), and "
                    "openSUSE:Factory declines a request without a new one"
                    if any(reviewed(path, files) for path in paths)
                    else "no GREEN gate.sh run with a recorded review PASS has these files"
                )
                ask(ctx, "gate-stamp", f"geectl {leaf} of {src}/{pkg}: {why}")
            elif not any(reviewed(path, files, True, factory) for path in paths):
                ask(
                    ctx,
                    "build-evidence",
                    f"geectl {leaf} of {src}/{pkg}: the reviewed tree has no GREEN build "
                    "recorded",
                )
            elif not any(
                reviewed(path, files, True, factory, dsts or [None]) for path in paths
            ):
                ask(
                    ctx,
                    "build-evidence",
                    f"geectl {leaf} of {src}/{pkg}: its OBS build judged no repo of "
                    f"{dst or 'the target'}",
                )
            else:
                what = f"geectl {leaf} of {src}/{pkg}"
                ctx.gate_pending.append(
                    ("submit", what, None, ctx.seq, tuple(ctx.loops), ctx.cur_pipe)
                )


FACTORY = "openSUSE:Factory"
STAGE_WITH = Rx(r"(?mi)^\s*-\s*stage with sr#(\d+)\b")
# A claim of a pair ("lockstep with opencode"), not any mention of the word.
LOCKSTEP_WORD = Rx(r"(?i)(?<!not )(?<!longer )\block[- ]?step(?:ped)?\s+with\s+\S")
SPEC_DEFINE = Rx(r"(?m)^\s*%(?:global|define)\s+(\w+)\s+(.*?)\s*$")
SPEC_TAG = Rx(r"(?mi)^\s*(name|version)\s*:\s*(\S+)\s*$")
SPEC_PACKAGE = Rx(r"(?m)^\s*%package\s+(-n\s+)?(\S+)")
SPEC_REQUIRES = Rx(r"(?mi)^\s*requires(?:\([^)]*\))?\s*:(.*)$")
SPEC_DEP = Rx(r"([\w.+-]+(?:\([^)\s]*\))?)\s*(>=|<=|==|=|>|<)\s*([^\s,]+)")
SPEC_MACRO = Rx(r"%\{\??(\w+)\}|%(\w+)")
LOCKSTEP_OPEN_MAX = 60  # open requests of the user whose specs one call reads


class LockstepAsk(Exception):
    """The call's lookup budget ran out: the user decides, nothing is known."""


def spec_expand(text, macros):
    """text with the simple %global/%define macros (and name, version)
    expanded; any other macro stays as written."""
    for _ in range(8):
        new = SPEC_MACRO.sub(
            lambda m: macros.get(m.group(1) or m.group(2), m.group(0)), text
        )
        if new == text:
            break
        text = new
    return text


def spec_facts(text):
    """(name, version, pins) of a spec: pins are the exact Requires: X = V on
    a package the spec does not build itself."""
    macros = dict(SPEC_DEFINE.findall(text))
    tags = {}
    for k, v in SPEC_TAG.findall(text):
        tags.setdefault(k.lower(), v)
    for k in ("name", "version"):
        if k in tags:
            macros[k] = spec_expand(tags[k], macros)
    name = macros.get("name")
    own = {name}
    for m in SPEC_PACKAGE.finditer(text):
        sub = spec_expand(m.group(2), macros)
        own.add(sub if m.group(1) else f"{name}-{sub}")
    pins = set()
    for line in SPEC_REQUIRES.findall(text):
        for cap, op, ver in SPEC_DEP.findall(spec_expand(line, macros)):
            if op in ("=", "==") and cap not in own and "%" not in cap:
                pins.add((cap, ver))
    return name, macros.get("version"), pins


def core(ver):
    """A version without its epoch and release."""
    return re.sub(r"^\d+:", "", ver or "").split("-")[0]


def lockstep_unknown(ctx, detail, why=""):
    """Refuse a lockstep check that cannot be made; when only the call's
    lookup budget ran out, ask instead (LockstepAsk ends the checks)."""
    if f"ran past {NET_BUDGET} s" in (why or ""):
        ask(ctx, "lockstep-unknown", detail)
        raise LockstepAsk()
    block("lockstep-unknown", detail + (f" ({why})" if why else ""))


def spec_path(prj, pkg):
    return f"/source/{prj}/{pkg}/{pkg}.spec"


def spec_of(prj, pkg, what, ctx, odd_ok=False):
    """spec_facts() of prj/pkg's spec (pkg.spec, else its only one); None
    when the package does not exist or holds no spec, and for odd_ok when it
    holds several and none named pkg.spec. A read that fails refuses."""
    ok, text = obs_get(spec_path(prj, pkg), ctx)
    if ok and text is None:
        ok, listing = obs_get(f"/source/{prj}/{pkg}", ctx)
        if not ok:
            lockstep_unknown(ctx, f"{what}: cannot list {prj}/{pkg}", listing)
        if listing is None:
            return None
        root = xml_root(listing)
        names = [
            e.get("name")
            for e in (root.findall("entry") if root is not None else ())
            if (e.get("name") or "").endswith(".spec")
        ]
        if root is None or len(names) > 1:
            if odd_ok and root is not None:
                return None
            block("lockstep-unknown", f"{what}: cannot tell the spec of {prj}/{pkg}")
        if not names:
            return None
        ok, text = obs_get(f"/source/{prj}/{pkg}/{names[0]}", ctx)
    if not ok or text is None:
        why = text if not ok else "not found"
        lockstep_unknown(ctx, f"{what}: cannot read the spec of {prj}/{pkg}", why)
    return spec_facts(text)


def open_requests(path, what, ctx):
    """(id, source project, source package, target package) of each submit
    action to openSUSE:Factory in the request list at path; a list that
    cannot be read refuses."""
    ok, text = obs_get(path, ctx)
    root = xml_root(text) if ok and text else None
    if root is None:
        why = text if not ok else "no list"
        lockstep_unknown(ctx, f"{what}: cannot read the open requests", why)
    out = []
    for req in root.findall("request"):
        for a in req.findall("action"):
            s, t = a.find("source"), a.find("target")
            if a.get("type") != "submit" or s is None or t is None:
                continue
            if t.get("project") == FACTORY and req.get("id", "").isdigit():
                spkg = s.get("package")
                out.append(
                    (
                        int(req.get("id")),
                        s.get("project"),
                        spkg,
                        t.get("package") or spkg,
                    )
                )
    return out


def lockstep_filings(run, ctx, cwd):
    """(source project, package, target package) of each live submit of run to
    openSUSE:Factory: named as its target, or no target and a source outside
    home: (geectl then files to Factory). A dry run files nothing."""
    leaf, args = geectl_sub(run)
    if leaf not in GEETL_SUBMITS:
        return []
    if "--live" not in {k for k, _ in geectl_args(leaf, args)[0]}:
        return []
    out = []
    for words in geectl_submit_operands(run, ctx, cwd):
        dst = words[2]
        for src, pkg in geectl_sources(words, ctx, cwd):
            if not src or not pkg or not PKG_NAME.fullmatch(pkg):
                continue  # gate_submit() asks
            if dst is None:
                factory = not src.startswith("home:")
            else:
                factory = any(
                    d in (None, FACTORY) for d in spellings(dst, ctx, cwd) or [None]
                )
            if factory:
                to = spellings(words[3], ctx, cwd, False) if len(words) > 3 else [pkg]
                out += [(src, pkg, t) for t in to or [words[3]]]
    return out


def lockstep_prefetch(run, ctx, cwd):
    """The first round of lockstep_rules()'s reads, for geectl_prefetch()."""
    paths = []
    for src, pkg, _ in lockstep_filings(run, ctx, cwd):
        paths += [spec_path(src, pkg), spec_path(FACTORY, pkg)]
        user = obs_user(ctx)
        if user:
            paths.append(f"/search/request?creator={user}&target={FACTORY}")
    return paths


def lockstep_rules(run, lit, ctx, cwd, together=()):
    """A filing to openSUSE:Factory that is half of a lockstep pair (one spec
    pins the other: Requires: X = V, X's Factory version not V) must carry the
    partner in the same request (together: every submit to Factory it holds,
    which staging never splits), at the version pinned, or name the partner's
    open Factory request as "- Stage with sr#N": staging groups the
    pair only then. Alone, the half that pins may be filed: it cannot install, so
    staging never accepts it. The other half must name it -- found by the
    open requests the user filed, or by a description that claims a lockstep
    pair. Every cited request must be open and to Factory. A lookup that fails
    refuses; one the call's budget cut short asks. A dry run is not judged."""
    filings = lockstep_filings(run, ctx, cwd)
    if not filings:
        return
    leaf, args = geectl_sub(run)
    largv, lstdin = lit or (None, None)
    if largv is not None and len(largv) >= len(args):
        args = largv[len(largv) - len(args) :]
    else:
        args = [literal(a) if not VARIABLE.search(a) else a for a in args]
    texts = [
        t
        for k, w in geectl_args(leaf, args)[0]
        if k == "--description"
        for t in message_texts(w, ctx, cwd, False, lstdin) or ()
    ]
    cites = {int(n) for t in texts for n in STAGE_WITH.findall(t)}
    said = any(LOCKSTEP_WORD.search(t) for t in texts)
    for src, pkg, _ in filings:
        try:
            what = f"geectl {leaf} of {src}/{pkg}"
            lockstep_pair(src, pkg, cites, said, what, ctx, together)
        except LockstepAsk:
            pass


def lockstep_pair(src, pkg, cites, said, what, ctx, together=()):
    """lockstep_rules() for one submit of src/pkg to Factory."""
    user = obs_user(ctx)
    mine_path = f"/search/request?creator={user}&target={FACTORY}"
    obs_batch([spec_path(src, pkg), spec_path(FACTORY, pkg), mine_path], ctx)
    mine = spec_of(src, pkg, what, ctx)
    if mine is None:
        return
    name, version, pins = mine
    if not user:
        block("lockstep-unknown", f"{what}: the OBS account is unknown")
    # by target package: what Factory gets under the name a spec pins
    held = {t: spec_of(p, k, what, ctx) for p, k, t in together}
    held = {t: facts for t, facts in held.items() if facts}
    # a package filed under its own name also brings its spec's Name
    brings = {held[t][0]: held[t][1] for _, k, t in together if k == t and t in held}
    brings |= {t: f[1] for t, f in held.items()}
    paired = any(cap in brings for f in held.values() for cap, _ in f[2])
    # a partner this request carries needs no line for its older open request
    reqs = [
        r
        for r in open_requests(mine_path, what, ctx)
        if r[3] != pkg and r[3] not in held
    ]
    if len(reqs) > LOCKSTEP_OPEN_MAX:
        ask(
            ctx,
            "lockstep-unknown",
            f"{what}: {len(reqs)} open Factory requests of yours, more than "
            f"{LOCKSTEP_OPEN_MAX} the guard reads",
        )
        reqs = reqs[:LOCKSTEP_OPEN_MAX]
    # one parallel round: the cited requests, every pin's Factory spec and
    # open requests, and the specs of the user's open requests
    obs_batch(
        [f"/request/{n}" for n in cites]
        + [spec_path(FACTORY, cap) for cap, _ in pins]
        + [f"/search/request?target={cap}" for cap, _ in pins]
        + [spec_path(p, k) for _, p, k, _ in reqs],
        ctx,
    )
    for n in sorted(cites):
        ok, text = obs_get(f"/request/{n}", ctx)
        if not ok:
            lockstep_unknown(ctx, f"{what}: cannot read sr#{n}", text)
        root = xml_root(text) if text else None
        state = root.find("state") if root is not None else None
        targets = [
            t.get("project") for t in (root.iter("target") if root is not None else ())
        ]
        if state is None or state.get("name") not in ("new", "review"):
            block("lockstep", f"{what}: sr#{n} is not an open request")
        if FACTORY not in targets:
            block("lockstep", f"{what}: sr#{n} is not a request to {FACTORY}")
    first = False
    for cap, ver in sorted(pins):
        if cap in brings:
            if "%" in core(ver) or not brings[cap] or "%" in core(brings[cap]):
                block("lockstep-unknown", f"{what}: cannot read the version of {cap}")
            if core(brings[cap]) != core(ver):
                block(
                    "lockstep",
                    f"{what}: it pins {cap} = {ver}, and this request brings {cap} "
                    f"{brings[cap]}",
                )
            continue
        have = spec_of(FACTORY, cap, what, ctx)
        if have is None:
            continue  # not a Factory source package
        if "%" in core(ver) or not have[1] or "%" in core(have[1]):
            block("lockstep-unknown", f"{what}: cannot read the version of {cap}")
        if core(have[1]) == core(ver):
            continue
        first = True
        theirs = [
            r
            for r in open_requests(f"/search/request?target={cap}", what, ctx)
            if r[3] == cap
        ]
        obs_batch([spec_path(p, k) for _, p, k, _ in theirs], ctx)
        ids = {
            i
            for i, p, k, _ in theirs
            if core((spec_of(p, k, what, ctx, True) or (0, ""))[1]) == core(ver)
        }
        if ids and not ids & cites:
            n = min(ids)
            block(
                "lockstep",
                f"{what}: it pins {cap} = {ver}, which sr#{n} brings, and names no "
                f'"- Stage with sr#{n} ({cap})"',
            )
    factory = None
    for i, p, k, t in reqs:
        facts = spec_of(p, k, what, ctx, True)
        for cap, ver in sorted(facts[2] if facts else ()):
            if cap not in (pkg, name):
                continue
            if not version or "%" in core(version):
                block("lockstep-unknown", f"{what}: cannot read its version")
            if core(ver) != core(version) or i in cites:
                continue
            if factory is None:
                factory = spec_of(FACTORY, pkg, what, ctx) or (None, "", set())
            if core(factory[1]) == core(ver):
                continue  # Factory already holds the pinned version
            block(
                "lockstep",
                f"{what}: sr#{i} ({t}) pins {cap} = {ver} and this names no "
                f'"- Stage with sr#{i} ({t})"',
            )
    if said and not cites and not first and not paired:
        block(
            "lockstep",
            f"{what}: its description claims a lockstep pair but names no partner "
            "request; carry it in this one with --also-submit-json",
        )


def in_checkout(path):
    """Whether path lies in a geectl checkout (a directory above it is a
    geectl checkout root)."""
    d = path if os.path.isdir(path) else os.path.dirname(path)
    while d:
        if is_geectl_checkout(d):
            return True
        if os.path.dirname(d) == d:
            return False
        d = os.path.dirname(d)
    return False


def holds_checkout(path):
    """Whether directory path holds a geectl checkout one level down (a
    project directory, or the parent of a package checkout)."""
    try:
        return any(
            os.path.isdir(os.path.join(path, n))
            and is_geectl_checkout(os.path.join(path, n))
            for n in os.listdir(path)
        )
    except OSError:
        return False


def gate_writers(ctx):
    """judge()'s last step: a stamped commit after a write into its checkout or
    to a directory holding it (before it, in a loop around both, beside it in
    its pipeline or the background), and a submit after a write that can change
    what OBS holds (a commit, a script, a write into or above any checkout; not
    its own log), are refused:
    a fault the agent fixes by splitting the call, not one for the user to
    approve."""
    for kind, what, co, seq, loops, pipe in ctx.gate_pending:

        def counts(ws, wh, targets, wl, wp):
            if kind == "merge":  # a push or commit anywhere may move the PR head
                return ws != seq
            if kind == "commit":
                return (
                    wh != "geectl commit"
                    and (
                        ws < seq
                        or set(wl) & set(loops)
                        or wp == pipe  # its pipeline runs beside it
                        or seq in ctx.bg  # it runs in the background
                        or ctx.any_bg  # something does: it may be the commit
                    )
                    and (
                        targets is None
                        or any(within(t, co) or within(co, t) for t in targets)
                    )
                )
            return (
                ws < seq or set(wl) & set(loops) or seq in ctx.bg or ctx.any_bg
            ) and (
                targets is None
                or any(in_checkout(t) or holds_checkout(t) for t in targets)
            )

        w = sorted({w[1] for w in ctx.writers if counts(*w)})
        if w:
            more = ", ".join(w[:3]) + (", …" if len(w) > 3 else "")
            block(
                "merge-sequence" if kind == "merge" else "gate-sequence",
                f"{what}: this call also runs {more}, which can change the files first",
            )


PRODUCT = Rx(r"^(openSUSE:(Leap|Backports|Step)|SUSE:)")
LEAP16 = Rx(r"^openSUSE:(Leap:16\.|Backports:SLE-16\.)")
LEAP16_REPO = Rx(r"^(openSUSE_Leap_)?16\.\d+$")
VERSION = Rx(r"\d+(\.\d+)+")
SLE_SP = Rx(r"SLE-(\d+)-SP(\d+)")


def covers(build, dst, target):
    """Whether a GREEN build covers a request to dst: a local log, or an OBS
    stamp from before gate.sh judged repos, covers any; an OBS build covers
    Factory and the gate's target (its devel project) when a Factory/Tumbleweed
    build of it succeeded, or a Leap 16 build did, a Leap 16 target through a
    green repo naming its version, any other target only through a green
    repo --repos added (before gate.sh recorded those: any green non-Factory
    repo) naming dst's version (SLE-15-SP7: 15_SP7, 15-SP7 or 15.7); a
    product whose version it cannot read, never. A build gate.sh judged in
    Factory's scope (Tumbleweed only, Leap a note) holds no Leap 16 repo
    unless --repos added it, so the version check above decides."""
    if build.get("kind") != "obs" or not isinstance(build.get("repos"), list):
        return True
    target = (target or "").split("/")[0]
    others = build.get("others") if isinstance(build.get("others"), list) else []
    if (
        dst is None
        or dst == "openSUSE:Factory"
        or dst.startswith("openSUSE:Factory:")
        or (dst == target and not PRODUCT.search(dst))
    ):
        # A Factory/Tumbleweed green, or a Leap 16 green: the gate's judged
        # products. A green only --repos added for another product is not
        # Factory evidence.
        return build.get("factory") is True or any(
            LEAP16_REPO.fullmatch(r) for r in others
        )
    added = build.get("added") if isinstance(build.get("added"), list) else others
    sp, ver = SLE_SP.search(dst), VERSION.search(dst)
    if sp:
        a, b = sp.groups()
        names = [f"{a}_SP{b}", f"{a}-SP{b}", f"{a}.{b}"]
    else:
        names = [ver.group(0)] if ver else []
    if not names:
        return not PRODUCT.search(dst) and bool(added)
    pool = others if LEAP16.search(dst) else added
    return any(n in r for n in names for r in pool)


def reviewed(path, files, built=False, factory=False, dsts=None):
    """Whether gate.sh's stamp at path is GREEN, holds a review PASS (built:
    and a GREEN build, a local log's or OBS's; factory: and no --no-entry
    waiver; dsts: a build that covers each of them), and judged exactly files
    ({name: md5})."""
    import json

    try:
        with open(path, encoding="utf-8") as fh:
            st = json.load(fh)
    except (OSError, ValueError):
        return False
    review = st.get("review") if isinstance(st, dict) else None
    build = st.get("build") if isinstance(st, dict) else None
    return (
        isinstance(review, dict)
        and st.get("verdict") == "GREEN"
        and review.get("verdict") == "PASS"
        and st.get("files") == files
        and (not built or isinstance(build, dict) and build.get("verdict") == "GREEN")
        and not (factory and st.get("no_entry"))
        and (dsts is None or all(covers(build, d, st.get("target")) for d in dsts))
    )


REVIEWER = "changes-review"
GATE_NAME = Rx(r"(?<![\w.-])gate\.sh\b")
# gate.sh's options that take the next word: what follows one is no option
GATE_VALUED = {
    "--entries",
    "--amend-top",
    "--squash-mine",
    "--target",
    "--git-base",
    "--build-log",
    "--cleaner-deviation",
    "--no-entry",
}
# expansions that make several words, quoted or not
SPLITS = Rx(r"\$[@*]|\$\{[@*!#]|\[[@*]\]")


def runs_script(word, ctx, cwd, script="gate.sh", rx=GATE_NAME):
    """Whether word runs the skill's script (gate.sh; rx spells its name): by
    name in any spelling, by the text this call assigned it, through a link, or
    as a byte copy of the skill's own; None when only the shell knows (a stdin
    program, a value it cannot read)."""
    if word is None:
        return None
    names = substitute(word, ctx, cwd) if VARIABLE.search(word) else [word]
    if names and script in {os.path.basename(w) for w in names}:
        return True
    texts = [word, *held(word, ctx)]
    for t in list(texts):  # what a substitution in them runs, as written
        texts += [
            ctx.sub_bodies[int(n)]
            for n in SUB_WORD.findall(t)
            if int(n) < len(ctx.sub_bodies)
        ]
    if any(rx.search(t) for t in texts):
        return True
    skill = skill_dir()
    mine = os.path.join(skill, "scripts", script) if skill else ""
    for p in (locate(word, ctx, cwd)[0] or ()) if names else ():
        real = os.path.realpath(p)
        if os.path.basename(real) == script:
            return True
        try:
            if mine and os.path.getsize(real) == os.path.getsize(mine) < MAX_BYTES:
                with open(real, "rb") as a, open(mine, "rb") as b:
                    if a.read() == b.read():
                        return True
        except OSError:
            pass
    return False if names is not None else None


def review_record(word, args, ctx, cwd, via="", label=""):
    """gate.sh run outside a changes-review agent with --review in any spelling
    of an argument (brace expansion and the values this call set included), or
    with one the guard cannot read where an option can stand: one that makes
    several words ("$@", an array, any expansion once the call sets IFS), one
    with a word after it (--review takes a file), what xargs adds (via). A
    lone last word, or a valued option's value, cannot be --review. word: the
    script as the command or the shell names it, None for a program on stdin
    (label names the shell). The harness names the agent (Claude Code's
    agent_type, the opencode 2.x plugin's agent), which the model cannot set."""
    if ctx.agent == REVIEWER:
        return
    review, unread = option_given(args, ctx, cwd, "--review", GATE_VALUED, via)
    if not review and not unread:
        return
    gate = runs_script(word, ctx, cwd)
    who = f"agent {ctx.agent}" if ctx.agent else "the main session"
    if review and gate is not False:
        what = "gate.sh" if gate else label or shown(word)
        ask(ctx, "review-self", f"{what} --review from {who}")
    elif unread and gate:
        ask(ctx, "gate-args", f"gate.sh from {who} with {unread}")


def option_given(args, ctx, cwd, opt, valued, via=""):
    """(whether an argument spells option opt, why one the guard cannot read
    could): review_record()'s reading of a script's arguments, valued the
    options whose next word is their value."""
    rx = re.compile(rf"(?<![\w-]){re.escape(opt)}(?![\w-])")
    ifs = "IFS" in ctx.values or "IFS" in ctx.exported
    given, unread, value = False, via, False
    for k, a in enumerate(args):
        for w in braces(a) or [None]:
            vals = (
                None
                if w is None
                else substitute(w, ctx, cwd)
                if VARIABLE.search(w)
                else [w]
            )
            bodies = [
                ctx.sub_bodies[int(n)]
                for n in SUB_WORD.findall(w or "")
                if int(n) < len(ctx.sub_bodies)
            ]
            if any(rx.search(b) for b in bodies):  # $(echo --review F)
                given = True
            elif vals is None or ifs and VARIABLE.search(w):
                several = w is None or ifs or SPLITS.search(w)
                if not value and (several or k + 1 < len(args)):
                    unread = unread or "an argument only the shell knows"
            elif any(t.split("=", 1)[0] == opt for v in vals for t in v.split()):
                given = True
        value = a in valued
    return given, unread


# The contributor review's recorder, and the agent that alone runs it to record.
INCOMING_AGENT = "incoming-review"
INCOMING_NAME = Rx(r"(?<![\w.-])incoming-review\.sh\b")
INCOMING_VALUED = {"--show"}


def incoming_record(word, args, ctx, cwd, via="", label=""):
    """incoming-review.sh run with --record outside the incoming-review agent,
    read as review_record() reads gate.sh --review: refused, never asked, so no
    prompt waits on it. An argument the guard cannot read where --record could
    stand counts on the agent's own command line, not in a script it reads: a
    test suite hands the recorder its option from a fixture file."""
    if ctx.agent == INCOMING_AGENT:
        return
    record, unread = option_given(args, ctx, cwd, "--record", INCOMING_VALUED, via)
    if not record and (not unread or ctx.reading):
        return
    runs = runs_script(word, ctx, cwd, "incoming-review.sh", INCOMING_NAME)
    if runs is False if record else not runs:
        return
    who = f"agent {ctx.agent}" if ctx.agent else "the main session"
    what = "incoming-review.sh" if runs else label or shown(word)
    how = " --record" if record else f" with {unread}"
    block("incoming-self", f"{what}{how} from {who}")


def spelling_key(name):
    """name as devel-of.sh compares package names: case, -/_/. and a
    python3-/python3XX- flavour prefix folded."""
    n = re.sub(r"^python3(?:\.?\d+)?(?=[-_.])", "python", name.lower())
    return re.sub(r"[-_.]+", "-", n)


def factory_devel(pkg, ctx):
    """The devel project openSUSE:Factory's _meta names for pkg; "" when it
    names none or Factory has no such package. A failed, slow or unreadable
    lookup refuses: it must not read as "no devel project"."""
    import xml.etree.ElementTree as ET

    if pkg in ctx.devel:
        return ctx.devel[pkg]
    what = f"openSUSE:Factory/{pkg}/_meta"
    stub = os.environ.get("PR_GUARD_META_DIR")
    if stub:
        path = os.path.join(stub, pkg + ".xml")
        text = open(path, encoding="utf-8").read() if os.path.exists(path) else None
    else:
        ok, text = obs_get(f"/source/openSUSE:Factory/{pkg}/_meta", ctx)
        if not ok:
            block("request-target-unknown", text)
        if text is None:  # package-meta can 404 for a package Factory has
            ok, listing = obs_get("/source/openSUSE:Factory", ctx)
            root = xml_root(listing) if ok and listing else None
            if root is None:
                block("request-target-unknown", "openSUSE:Factory's package list")
            same = listed(root, pkg)
            if same:
                ctx.devel["listed", pkg] = same
                block(
                    "request-target-unknown",
                    f"{what} (a 404, yet Factory lists {', '.join(same)})",
                )
    devel = ""
    ctx.devel["infactory", pkg] = text is not None
    if text is not None:
        try:
            el = ET.fromstring(text).find("devel")
        except ET.ParseError:
            block("request-target-unknown", f"{what} (the answer did not parse)")
        devel = (el.get("project") or "") if el is not None else ""
        if el is not None:
            ctx.devel["develpkg", pkg] = el.get("package") or pkg
    ctx.devel[pkg] = devel
    return devel


OBS_PROJECT = re.compile(
    r"[A-Za-z0-9][A-Za-z0-9_.+-]*(?::[A-Za-z0-9][A-Za-z0-9_.+-]*)*"
)


def factory_git_devel(pkg, ctx):
    """(devel project, "") by Factory's git index for a package Factory has
    whose _meta names none: a git-backed devel package leaves that field
    empty, and pkgs/_meta/devel_packages of openSUSE/Factory on
    src.opensuse.org is its only record (geectl remote devel-project reads
    it, as devel-of.sh does). ("", "") when the index names none either;
    (None, why) for a failed or slow read, an answer of another shape, one
    that is not the index's, or a devel package of another name."""
    what = f"Factory's devel_packages index for {pkg}"
    ok, text = obs_get(f"/devel/openSUSE:Factory/{pkg}", ctx)
    if not ok or not text:
        return None, f"cannot read {what}" + (f" ({text})" if text else "")
    try:
        rec = json.loads(text)
    except ValueError:
        rec = None
    if (
        not isinstance(rec, dict)
        or "source" not in rec
        or rec.get("package") != pkg
        or rec.get("project") != "openSUSE:Factory"
    ):
        return None, f"cannot read {what} (the answer is not of this package)"
    devel, dpkg, source = (
        rec.get(k) for k in ("devel_project", "devel_package", "source")
    )
    if source is None and devel is None:
        return "", ""
    if source != "devel-packages":  # the _meta named none, so only the index may
        return None, f"cannot read {what} (it answers from {source}, not the index)"
    if not isinstance(devel, str) or not OBS_PROJECT.fullmatch(devel):
        return None, f"cannot read {what} (it names no project)"
    if dpkg != pkg:
        return None, f"{what} develops it as {devel}/{dpkg}, not as {pkg}"
    return devel, ""


def source_listing(prj, pkg, ctx):
    """The parsed source listing of prj/pkg, None for a 404. A failed, slow or
    unreadable lookup refuses."""
    import xml.etree.ElementTree as ET

    key = ("listing", prj, pkg)
    if key in ctx.devel:
        return ctx.devel[key]
    what = f"{prj}/{pkg}"
    stub = os.environ.get("PR_GUARD_META_DIR")
    if stub:
        path = os.path.join(stub, "src", prj, pkg + ".xml")
        text = open(path, encoding="utf-8").read() if os.path.exists(path) else None
    else:
        ok, text = obs_get(f"/source/{prj}/{pkg}", ctx)
        if not ok:
            block("request-target-unknown", text)
    root = None
    if text is not None:
        try:
            root = ET.fromstring(text)
        except ET.ParseError:
            block("request-target-unknown", f"{what} (the answer did not parse)")
    ctx.devel[key] = root
    return root


def target_kind(dst, pkg, ctx):
    """("aggregate", None) or ("link", "PRJ/PKG") when dst/pkg only mirrors
    another project's package (a _link within dst, or to Factory or SUSE, is
    its own source), else (None, None). A 404 is a package dst does not carry
    yet. A failed or unreadable lookup refuses."""
    key = (dst, pkg)
    if key in ctx.devel:
        return ctx.devel[key]
    root = source_listing(dst, pkg, ctx)
    got = (None, None)
    if root is not None:
        names = {e.get("name") for e in root.findall("entry")}
        link = root.find("linkinfo")
        if "_aggregate" in names:
            got = ("aggregate", None)
        elif link is not None and link.get("project") not in (None, dst):
            lp = link.get("project")
            if not OWN_RULES.match(lp):
                got = ("link", f"{lp}/{link.get('package') or pkg}")
    ctx.devel[key] = got
    return got


def call_args(text, i):
    """The top-level arguments of the call whose "(" ends at i."""
    args, cur, depth, q, end = [], [], 0, None, min(len(text), i + 2000)
    while i < end:
        c = text[i]
        if q:
            if c == "\\":
                cur.append(text[i : i + 2])
                i += 2
                continue
            if c == q:
                q = None
        elif c in "\"'":
            q = c
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            if depth == 0:
                break
            depth -= 1
        elif c == "," and depth == 0:
            args.append("".join(cur).strip())
            cur = []
            i += 1
            continue
        cur.append(c)
        i += 1
    last = "".join(cur).strip()
    return args + [last] if last else args


def writes(text):
    """Evidence of a request that is not a literal GET or HEAD."""
    if WRITE.search(text):
        return True
    for ln in text.split("\n"):
        m = CURL.search(ln)
        seg = re.split(r"[;&|]", ln[m.end() :])[0] if m else ""
        if m and (
            BODY_LONG.search(seg)
            or CURL_METHOD.search(seg)
            or CURL_FILE.search(seg)
            or (CURL_BODY.search(seg) and not CURL_GET.search(seg))
        ):
            return True
    for m in ARGV_TOOL.finditer(text):
        if BODY_LONG.search(" ".join(call_args(text, m.end()))):
            return True
    for m in CALL.finditer(text):
        pos = [a for a in call_args(text, m.end()) if not KWARG.match(a)]
        if m.group(1):
            if len(pos) >= 2:
                return True
            continue
        lit = QUOTED.fullmatch(pos[0]) if pos else None
        if pos and not lit:
            return True  # the method is a variable
        if (
            lit
            and lit.group(2).isalpha()
            and lit.group(2).upper() not in ("GET", "HEAD")
        ):
            return True
    return False


def httpie_reads(run, stdin):
    """Whether an HTTPie or xh call provably only reads: no request item that
    sends data, and an explicit GET or HEAD -- or no stdin it would send as a
    body (--ignore-stdin, nothing piped in)."""
    if httpie_writes(run):
        return False
    words = [a for a in run[1:] if a[:1] != "-"]
    ignore = "--ignore-stdin" in run or "-I" in run
    return words[:1] in (["GET"], ["HEAD"]) or ignore and stdin is None


def curl_reads(args):
    """Whether a curl call provably only reads: -q (--disable) first, so no
    curlrc adds a method or body, and only_reads()."""
    first = args[0] if args else ""
    no_rc = first == "--disable" or re.fullmatch(r"-q[a-zA-Z]*", first)
    return bool(no_rc) and only_reads("curl", args)


def httpie_writes(run):
    """HTTPie and xh: an explicit method, or request items that make a POST."""
    words, i = [], 1
    while i < len(run):
        a = run[i]
        if a == "--raw" or a.startswith("--raw="):
            return True
        if a in HTTPIE_VALUED:
            i += 2
            continue
        if not a.startswith("-"):
            words.append(a)
        i += 1
    if len(words) > 1 and re.fullmatch(r"[A-Z]+", words[0]):
        return words[0] not in ("GET", "HEAD", "OPTIONS")
    return any(HTTPIE_DATA.match(w) for w in words[1:])


def only_reads(tool, args, names=()):
    """Whether a curl or git-obs api call provably only reads: each
    option one of READ_OPTS, its method GET or HEAD. names: the long options a
    prefix may stand for."""
    flags, valued, lflags, lvalued = READ_OPTS[tool]
    method = METHOD_OPT[tool]
    i = 0
    while i < len(args):
        a = args[i]
        i += 1
        if a == "--":
            break
        if a[:1] != "-" or a == "-":
            continue
        if a[:2] == "--":
            k, eq, v = long_prefix(a, names).partition("=")
            if k[2:] in lflags.split() and not eq:
                continue
            if k != method and k[2:] not in lvalued.split():
                return False
            if not eq:
                v, i = (args[i] if i < len(args) else ""), i + 1
        else:
            j = 1
            while j < len(a) and a[j] in flags:
                j += 1
            if j == len(a):
                continue
            if a[j] != "X" and a[j] not in valued:
                return False
            k, v = ("--method" if a[j] == "X" else a[j]), a[j + 1 :].lstrip("=")
            if not v:
                v, i = (args[i] if i < len(args) else ""), i + 1
        if k in (method, "--method") and v.upper() not in ("GET", "HEAD"):
            return False
        if k in ("H", "--header") and "method" in v.lower():
            return False
    return True


def wget_reads(args):
    """Whether a wget call provably only reads: its wgetrc off (--no-config),
    and no option that sends a body, sets a method other than GET or HEAD, or
    runs wgetrc commands (-e)."""
    if "--no-config" not in args:
        return False
    for a in args:
        k, _, v = a.partition("=")
        if a[:2] == "--" and len(k) > 2:
            for w in WGET_WRITES:
                if w.startswith(k[2:]) and not (w == "method" and v.upper() in GET):
                    return False
        elif a[:1] == "-":
            for c in a[1:]:
                if c == "e":
                    return False
                if c in WGET_VALUED:
                    break
    return True


def code_reads(text):
    """Whether program text provably only reads: a curl or wget on a merge
    URL's line only reads by its options, and the text shows no other sign of
    a write at all."""
    if writes(text):
        return False
    other = False
    for ln in text.split("\n"):
        m = CURL.search(ln) if MERGE_URL.search(ln) else None
        if m:
            args = re.findall(r"[^\s\"',\[\]()]+", re.split(r"[;&|]", ln[m.end() :])[0])
            if not (curl_reads(args) if m.group() == "curl" else wget_reads(args)):
                return False
        else:
            other = True
    return not (other and MAY_WRITE.search(text))


def norm_urls(text):
    """text for the URL rules: percent-encoding decoded, runs of / collapsed
    (a scheme's // kept), dot segments removed."""
    text = re.sub(r"(?<!:)//+", "/", urllib.parse.unquote(text))
    end = r"(?=/|[?#\s\"'`]|$)"
    prev = None
    while prev != text:
        prev = text
        text = re.sub(rf"/\.{end}", "", text)
        text = re.sub(rf"/[^/\s\"'`?#]+/\.\.{end}", "", text)
    return text


def api_rules(text, ctx, cwd, write=False, reads=None):
    """The pulls API: a merge -- a merge payload; a merge URL on a pool (or
    unknown) repository, however it is sent; elsewhere one in a call that
    does not provably only read (reads: that proof for a command line;
    program text must show no sign of a write) -- or any write to pool (or
    unknown) pulls. URLs are judged normalised (norm_urls)."""
    text = norm_urls(text)
    if REQUEST_CREATE.search(text):
        block("request-api", "a request created through the API")
    if (
        DO_MERGE.search(text)
        or MERGE_URL.search(text)
        and (
            pool_or_unknown(text, ctx, cwd)
            or not (code_reads(text) if reads is None else reads)
        )
    ):
        block("merge-api", "an API merge of a PR")
    if PULLS_REF.search(text) and (write or writes(text)):
        if pool_or_unknown(text, ctx, cwd):
            block("create-api", "a write to pool pulls")


def line_rules(ln, ctx, cwd):
    """Rules one line of a program holds all the evidence for."""
    tool_rules(ln, ctx, cwd)
    for seg in re.split(r"[;&|]", ln):
        if PUSH.search(seg) and not STASH_PUSH.search(seg) and PUSH_POOL.search(seg):
            block("push-pool", "a push naming pool/ or AGit refs")
        geectl_rules(seg)


# What runs the text it is given in this shell, by name or held in a variable.
RUNNERS = SHELLS | {"eval", "trap"}


# The tools the asks judge, and what runs a command from its arguments.
TOOL_WORDS = {"osc", "tea", "git-obs", "gh", "git", "eval", "trap", "coproc", "geectl"}


def starts_tool(args):
    """Whether arguments hand a command word only the shell knows a judged
    tool or a runner to start: their first word, or one of them read as a
    command line ('geectl request accept N', bash -c)."""
    words = [w for a in args for w in a.split()]
    if any(os.path.basename(w) in TOOL_WORDS for w in words[:1]):
        return True
    if any(w in SHELLS and words[k + 1 : k + 2] == ["-c"] for k, w in enumerate(words)):
        return True
    return any(
        a.split()[:1] and os.path.basename(a.split()[0]) in TOOL_WORDS for a in args
    )


def literal_commands(text):
    """Whether every command word of shell text is literal: what only the
    shell knows stands in argument positions alone."""
    for item in commands(arrays(tokenize(text))):
        if len(item) == 2 and item[0]:
            run = unwrap(item[0])[0]
            if run and VARIABLE.search(run[0]):
                return False
    return True


def body_texts(words, lwords, what, ctx, cwd):
    """The texts an eval or trap string stands for: itself when literal (the
    literal-aware words show no expansion), each spelling of what the call
    set; none, and an ask, when only the shell knows it."""
    text = " ".join(words)
    lit = " ".join(lwords) if lwords and len(lwords) == len(words) else text
    if not VARIABLE.search(lit):
        return [text]
    vals = substitute(text, ctx, cwd)
    if vals:
        return vals
    if literal_commands(text):  # unknown arguments only: judged as unknown
        return [text]
    ask(ctx, "eval-dynamic", f"{what} {shown(text)[:80]}")
    return []


def run_text(text, kind, ctx, cwd, depth):
    """A program read whole: inline code, or text fed to a shell or interpreter."""
    if kind == "shell":
        api_rules("\n".join(code_lines(text)), ctx, cwd)
        shell_pass(text, ctx, cwd, depth)
        return
    lines = code_lines(text)
    for ln in lines:
        line_rules(ln, ctx, cwd)
    whole = "\n".join(lines)
    m = RETIRED.search(whole)  # whole: an argument list may span lines
    if m:
        what = "an osc" if re.search(r"\bosc\b", m.group()) else "a tea"
        block("retired-tool", f"{what} command in program text")
    api_rules(whole, ctx, cwd)
    if STAMP.search(whole):
        block("stamp", "program text touching the stamp directory")
    if STATE_TEXT.search(whole) or names_state(whole):
        state_block(ctx, "program text touching the state directory")
    for m in CODE_PUSH.finditer(whole):
        if not other_forge(whole, m, ctx, cwd):
            unsure("a git push inside program text")


def other_forge(text, m, ctx, cwd):
    """Whether the git push matched at m names, as a literal, a remote that
    another forge hosts -- judged in cwd, so any directory change refuses."""
    if CODE_DIR.search(text):
        return False
    after, q = text[m.end() :], text[m.start()]
    if after[:1] in "\"'":  # an argument list: each argument its own literal
        args, at = [], 1
        a = CODE_ARG.match(after, at)
        while a:
            args.append(a.group(2))
            at = a.end()
            a = CODE_ARG.match(after, at)
    else:  # one command string: its words up to the closing quote
        end = after.find(q)
        args = after[:end].split() if end >= 0 else []
        if any(re.search(r"[${}%]", w) for w in args):
            return False
    remote = next((a for a in args if not a.startswith("-")), None)
    if not remote or not LITERAL.fullmatch(remote) and not URLISH.search(remote):
        return False
    url = (
        remote
        if URLISH.search(remote)
        else git(cwd, (), "remote", "get-url", "--push", remote)
    )
    return bool(url) and not FORGE.search(url)


def quoted(line, end):
    """Whether line[end] sits inside quotes, ${...} or a comment opened
    earlier on the line -- not in a $(...) or (...), where a << is one."""
    head = line[:end]
    if (len(head) - len(head.rstrip("\\"))) % 2:  # \<< is a < and a <
        return True
    _, frames, open_span = shell_read(head)
    return bool(open_span) or bool(frames) and frames[-1] in ('"', "${")


def split_heredocs(text, ctx):
    """Text with each heredoc's delimiter replaced by a word "\\x01<n>" that
    names its body, kept as (body, expands) in ctx.docs."""
    lines, out, i = text.split("\n"), [], 0
    while i < len(lines):
        line = lines[i]
        i += 1
        # A << inside quotes is text: taking it for a heredoc would hide the
        # lines after it.
        ops = [m for m in HEREDOC.finditer(line) if not quoted(line, m.start())]
        parts, at = [], 0
        for m in ops:
            end, body = m.group(2) or m.group(4), []
            while i < len(lines):
                cur = lines[i].rstrip("\r")
                i += 1
                if (cur.lstrip("\t") if m.group(1) else cur) == end:
                    break
                body.append(cur)
            parts += [line[at : m.start()], f"<<\x01{len(ctx.docs)}"]
            at = m.end()
            ctx.docs.append(("\n".join(body), not (m.group(2) or m.group(3))))
        out.append("".join(parts) + line[at:])
    return "\n".join(out)


# What a # must follow to start a comment: an unescaped blank or operator, not
# the space of "a\\ #", nor the ) that closes a $(...) inside the word.
WORD_BREAK = frozenset(" \t\n;&|()")
SUB_OPEN = (["$"], ["<"], [">"])
CODE = (None, "(", "$(")  # where quotes, comments and parens are the shell's
CASE = re.compile(r"case[ \t\n]")


def shell_read(text):
    """(text as bash reads it, the frames still open at its end, the quote,
    backtick or # whose span the text ends in). Each backslash-newline is
    removed, not in single quotes; each $'...' spelled in plain single quotes,
    decoded; each comment dropped. Nesting is followed as bash does -- "...",
    $(...), (...), ${...}, and `...`, which ends at the next backtick whatever
    it holds -- so a quote or # inside one is not the outer one's. A case
    inside (...) is refused: its pattern's ) would end the parenthesis."""
    return lex(text, 0, [])[:3]


def sub_end(text, i):
    """The index of the ) that ends the $(...), <(...) or >(...) whose ( is at
    text[i], nested as shell_read() does; len(text) when none does."""
    return lex(text, i + 1, ["$("], stop=0)[3]


def lex(text, i, st, stop=None):
    """shell_read() from text[i] inside the frames st, and the index it ended
    at: the ) that leaves stop frames open, or len(text). A command's first
    word after its keywords that is case or esac only once its quotes or
    backslashes are gone is refused: the shell runs it as a command, the
    rules would read the lines after it as case patterns."""
    out, n = [], len(text)
    dollar = glued = False
    inner = sum(f != "(" for f in st)  # open frames but (: no words tracked in them
    word, wq, cmd, target, in_dq = None, False, True, False, False

    def end_word():
        nonlocal word, wq, cmd, target
        if word is None:
            return
        w = "".join(word)
        if target:
            target = False
        elif cmd:
            if wq and w in ("case", "esac"):
                raise ValueError(f"a quoted {w} runs as a command, not the keyword")
            cmd = w in KEYWORDS
        word, wq = None, False

    def add(chars, quoting=False):
        nonlocal word, wq
        if inner == 0 or in_dq and inner == 1 and st[-1] == '"':
            word = word if word is not None else []
            word.extend(chars)
            wq = wq or quoting
        elif word is not None:
            word.append("\0")  # a substitution or ${...}: no keyword

    while i < n:
        c, top = text[i], (st[-1] if st else None)
        if c == "\\" and i + 1 < n:
            if text[i + 1] != "\n":  # a removed one keeps $ next to its ', ) to its #
                out.append(text[i : i + 2])
                add(text[i + 1], True)
                dollar = glued = False
            i += 2
            continue
        if c == "`" or c == "'" and top != '"':
            j = i + 1
            while j < n and text[j] != c:
                j += 2 if text[j] == "\\" and (c == "`" or dollar) else 1
            if j >= n:
                end_word()
                return "".join(out) + text[i:], st, c, n
            if c == "'" and dollar:
                body = ansi_c(text[i + 1 : j])
                out[-1] = "'" + body.replace("'", "'\\''") + "'"
                if word:
                    word.pop()  # its $
                add(body, True)
            else:
                out.append(text[i : j + 1])
                add(text[i + 1 : j] if c == "'" else "\0", True)
            i, dollar, glued = j + 1, False, False
            continue
        closes = False
        if top in CODE:
            if c == "#" and not glued and (not out or out[-1] in WORD_BREAK):
                j = text.find("\n", i)
                if j < 0:
                    end_word()
                    return "".join(out), st, "#", n
                i, dollar = j, False
                continue
            if inner == 0 and c in " \t\r;&|<>\n":
                if c in "<>" and word and not wq and "".join(word).isdigit():
                    word = None  # the fd of 2>: no argument
                end_word()
                if c in "<>":
                    target = True
                elif c in "&|" and out[-1:] in (["<"], [">"]):
                    pass  # >&, <&, >|: still the redirection
                elif c not in " \t\r":
                    cmd, target = True, False
            if c == '"':
                in_dq = inner == 0
                add("", True)
                st.append(c)
                inner += 1
            elif c == "(":
                sub = out[-1:] in SUB_OPEN
                if not sub and inner == 0:
                    end_word()
                    cmd, target = True, False
                elif inner == 0 and word is None:
                    add("\0")  # <(...) is a word, as $(...) is
                st.append("$(" if sub else "(")
                inner += sub
            elif c == ")":
                if top:  # with none open, a case pattern's
                    st.pop()
                    inner -= top == "$("
                    closes = top == "$("
                    if len(st) == stop:
                        return "".join(out), st, None, i
                if not closes and inner == 0:
                    end_word()
                    cmd, target = True, False
            elif top and CASE.match(text, i) and (not out or out[-1] in WORD_BREAK):
                raise ValueError(
                    "a case inside (...) or $(...) is not read, its pattern's ) "
                    "would end it: run the case outside"
                )
            elif c not in " \t\r;&|<>\n":
                add(c)
        elif c == "(" and out[-1:] == ["$"]:
            add(c)
            st.append("$(")
            inner += 1
        elif top == '"' and c == '"' or top == "${" and c == "}":
            st.pop()
            inner -= 1
        else:
            if top == "${" and c == '"':
                st.append(c)
                inner += 1
            add(c)
        if c == "{" and out[-1:] == ["$"]:
            st.append("${")
            inner += 1
        out.append(c)
        dollar = c == "$" and not dollar  # $$ is the PID: $$'...' is plain
        glued = closes
        i += 1
    end_word()
    return "".join(out), st, None, n


def substitutions(text, quotes=True, base=0, lit=False):
    """(text with each $(...), `...`, <(...) and >(...) replaced by a word only
    the shell can expand, their bodies). They run even inside double quotes,
    where the tokenizer sees one word; quotes=False reads an expanding heredoc
    body, where quote characters are literal. The word of a $(...) or `...`
    is $__subN, N its body's index counted from base. lit: the literal-aware
    text, where a $ or backtick the shell takes literally -- single-quoted,
    backslashed, or in a decoded $'...' -- is spelled as in LIT_CHARS."""
    out, bodies, q, i, n = [], [], None, 0, len(text)
    while i < n:
        c = text[i]
        if c == "\\" and q != "'":
            esc = text[i + 1 : i + 2]
            out.append(LIT_CHARS[esc] if lit and esc in LIT_CHARS else text[i : i + 2])
            i += 2
            continue
        if not q and c.isdigit() and (i == 0 or text[i - 1] in " \t\n;&|()"):
            j = i
            while j < n and text[j].isdigit():
                j += 1
            if j < n and text[j] in "<>":  # 2>file: an fd, not an argument
                out.append(FD_MARK + text[i:j])
                i = j
                continue
        if lit and not q and text.startswith("$'", i):
            j = i + 2
            while j < n and text[j] != "'":
                j += 2 if text[j] == "\\" else 1
            word = literal(ansi_c(text[i + 2 : j]))
            out.append("'" + word.replace("'", "'\\''") + "'")
            i = j + 1
            continue
        if q == "'":
            q = None if c == "'" else q
            c = LIT_CHARS.get(c, c) if lit else c
        elif quotes and c == "'" and q is None:
            q = c
        elif quotes and c == '"':
            q = None if q else c
        elif c == "`":
            j = i + 1
            while j < n and text[j] != "`":
                j += 2 if text[j] == "\\" else 1
            out.append(f"$__sub{base + len(bodies)}")
            bodies.append(text[i + 1 : j])
            i = j + 1
            continue
        elif text.startswith("$(", i) or (not q and text.startswith(("<(", ">("), i)):
            j = sub_end(text, i + 1)
            if text.startswith("$((", i):  # $((...)) is arithmetic
                out.append("$__sub")
            else:
                out.append(
                    f"$__sub{base + len(bodies)}" if c == "$" else " /dev/fd/63 "
                )
                bodies.append(text[i + 2 : j])
            i = j + 1
            continue
        out.append(c)
        i += 1
    return "".join(out), bodies


def ansi_c(text):
    """The text of a $'...' word, its backslash escapes decoded as bash does;
    a character a str cannot hold raises ValueError."""

    def one(m):
        e = m.group(1)
        if e[0] in "xuU" and len(e) > 1:
            n = int(e[1:], 16)
        elif e[0] in "01234567":
            n = int(e, 8) & 0xFF
        elif e[0] == "c" and len(e) > 1:  # a control character
            if not e[1].isascii():
                raise ValueError(
                    f"$'...' escape {m.group(0)} is a byte, not a character"
                )
            n = {"\\": 0x1C, "?": 0x7F}.get(e[1], ord(e[1].upper()) & 0x1F)
        else:
            return ANSI_ESC.get(e, m.group(0))  # an unknown escape keeps its backslash
        if n > 0x10FFFF or 0xD800 <= n <= 0xDFFF:
            raise ValueError(f"$'...' escape {m.group(0)} names no character")
        return chr(n)

    return ANSI_C.sub(one, text).split("\0", 1)[0]  # a NUL ends the word


def tokenize(text):
    import shlex

    lex = shlex.shlex(text, posix=True, punctuation_chars=";&|()<>\n")
    lex.whitespace, lex.whitespace_split, lex.commenters = " \t\r", True, ""
    try:
        return list(lex)
    except ValueError:  # unbalanced quotes: a rougher split still finds the words
        return re.findall(r"[;&|()<>\n]+|[^\s;&|()<>]+", text)


def arrays(tokens):
    """Tokens with each array literal, name=( ... ), joined into its assignment
    word: its parentheses open no subshell and its words run nothing."""
    out, i, n = [], 0, len(tokens)
    while i < n:
        tok = tokens[i]
        i += 1
        if not (
            tok[:1] == "(" and set(tok) <= OPS and out and ASSIGN.fullmatch(out[-1])
        ):
            out.append(tok)
            continue
        words, rest = [], tok[1:]
        while ")" not in rest and i < n:
            t = tokens[i]
            i += 1
            if t and set(t) <= OPS:
                rest = t
            else:
                words.append(t)
        out[-1] += "(" + " ".join(words) + ")"
        rest = rest[rest.find(")") + 1 :] if ")" in rest else ""
        if rest:
            out.append(rest)
    return out


def commands(tokens):
    """Yield "(", ")", "|", ";;", "&" and (argv, redirections) per simple command;
    a redirection is (operator, word)."""
    argv, redirs, op = [], [], None
    for tok in tokens:
        if tok and set(tok) <= OPS:
            if "<" in tok or ">" in tok:
                # the fd of 2>&1 goes with its operator (substitutions() marked it)
                fd = argv and argv[-1][:1] == FD_MARK
                op = (argv.pop()[1:] if fd else "") + tok
                continue
            if argv or redirs:
                yield argv, redirs
            argv, redirs, op = [], [], None
            for sep in SEPS.findall(tok):
                if sep in ("(", ")", "|", "|&"):
                    yield sep[0]
                elif sep.startswith(";;") or sep == ";&":
                    yield ";;"
                elif sep == "&":
                    yield "&"
            continue
        if op is not None:
            redirs.append((op, tok))
            op = None
        else:
            argv.append(tok)
    if argv or redirs:
        yield argv, redirs


def resolve(raw, cwd):
    """(path, None); (None, None) for a path only the shell can expand; or
    (None, why) for a literal path that cannot be placed."""
    p = os.path.expanduser(re.sub(r"^\$\{?HOME\}?(?=/|$)", "~", raw))
    if re.search(r"[$`*?\[]", p):
        return None, None
    if not os.path.isabs(p):
        if not cwd:
            return None, "the working directory is unknown"
        p = os.path.join(cwd, p)
    return os.path.normpath(p), None


def substitute(word, ctx, cwd, seen=frozenset(), memo=None):
    """Every spelling of word once its $NAME and ${NAME} are replaced by what
    this call assigned them (a for loop assigns each of its words), $PWD by
    the tracked directory, $TMPDIR and $HOME by the environment; None when
    anything else only the shell knows is left, past 64 spellings, or past
    EXPANDED characters (a value that doubles itself)."""
    memo = {} if memo is None else memo
    if (word, seen) not in memo:
        memo[word, seen] = capped(_substitute(word, ctx, cwd, seen, memo))
    return memo[word, seen]


def capped(spellings):
    too_long = spellings and sum(map(len, spellings)) > EXPANDED
    return None if too_long else spellings


def braces(word):
    """The words bash's brace expansion makes of word, in its order: comma
    lists and {x..y[..step]} sequences, nested, ${...} left alone, none of
    them empty; None past 64 words, EXPANDED characters or a 1 KB word
    (bash's scan is quadratic in nested braces)."""
    if "{" not in word:
        return [word]
    if len(word) > 1024:
        return None
    try:
        return capped([w for w in _braces(word) if w])  # empty words drop out
    except OverflowError:
        return None


def _brace_scan(word, i, stop):
    """bash's brace_gobbler from i: the index of the first stop character at
    the top level (braces and ${...} nest), or len(word); and whether a "," or
    a ".." not closing the braces sat at the top level before it."""
    level, sep = 0, False
    while i < len(word):
        c = word[i]
        if c == "$" and word[i + 1 : i + 2] == "{":
            level, i = level + 1, i + 2
            continue
        if c in stop and level == 0:
            return i, sep
        if c == "{":
            level += 1
        elif c == "}" and level:
            level -= 1
        elif level == 0 and c == ",":
            sep = True
        elif level == 0 and word[i : i + 2] == ".." and word[i + 2 : i + 3] != "}":
            sep = True
        i += 1
    return i, sep


def _braces(word):
    i = 0
    while True:  # the first "{" that opens an expression: a close, and a separator
        i = _brace_scan(word, i, "{")[0]
        if i == len(word):
            return [word]
        close, sep = _brace_scan(word, i + 1, "}")
        if close < len(word) and sep:
            break
        i += 1
    amble, rest = word[i + 1 : close], word[close + 1 :]
    if "," in amble:
        tack, j = [], 0
        while j <= len(amble):  # its top-level alternatives
            k = _brace_scan(amble, j, ",")[0]
            tack += _braces(amble[j:k])
            j = k + 1
            if len(tack) > 64:
                raise OverflowError
    else:
        tack = brace_seq(amble)
        if tack is None:
            if not rest:
                return [word]
            tack = [word[i : close + 1]]
    tails = _braces(rest) if rest else [""]
    if len(tack) * len(tails) > 64:
        raise OverflowError
    return [word[:i] + t + r for t in tack for r in tails]


def brace_seq(amble):
    """The words of a {x..y[..step]} body, or None when it is no sequence."""
    m = BRACE_SEQ.fullmatch(amble)
    if not m:
        return None
    step = abs(int(m.group(3) or m.group(6) or 1)) or 1
    if m.group(1) is not None:
        a, b = int(m.group(1)), int(m.group(2))
        zero = any(re.match(r"[-+]?0\d", x) for x in m.group(1, 2))
        width = max(len(m.group(1)), len(m.group(2))) if zero else 0
        show = lambda n: f"{n:0{width}d}"  # noqa: E731
    else:
        a, b, show = ord(m.group(4)), ord(m.group(5)), chr
    if abs(b - a) // step >= 64:
        raise OverflowError
    way = 1 if b >= a else -1
    return [show(n) for n in range(a, b + way, step * way)]


def _substitute(word, ctx, cwd, seen, memo):
    m = VAR_REF.search(word)
    if not m:
        return None if VARIABLE.search(word) else [word]
    name = m.group(1) or m.group(2)
    if name in ctx.values:
        vals = ctx.values[name]
    elif name == "PWD":
        vals = [cwd] if cwd else None
    elif name in ("TMPDIR", "HOME"):
        vals = [os.environ[name]] if os.environ.get(name) else None
    else:
        vals = None
    if not vals or name in seen:
        return None
    tails = substitute(word[m.end() :], ctx, cwd, seen, memo)
    out = []
    for v in vals:
        heads = substitute(v, ctx, cwd, seen | {name}, memo)
        if heads is None or tails is None:
            return None
        out += [word[: m.start()] + h + t for h in heads for t in tails]
    return out if len(out) <= 64 else None


def locate(raw, ctx, cwd, normalise=True):
    """(paths, None) for the files a word names, globs expanded in cwd as the
    shell would; (None, why) when a literal path cannot be placed; (None, None)
    when the word keeps something only the shell knows. normalise: drop . and
    .. as text; without it only . goes, and a .. after a link stays for the
    kernel's reading."""
    words = substitute(raw, ctx, cwd)
    if words is None:
        return None, None
    import glob

    paths = []
    for w in words:
        p = os.path.expanduser(w)
        if not os.path.isabs(p):
            if not cwd:
                return None, "the working directory is unknown"
            p = os.path.join(cwd, p)
        try:
            found = sorted(glob.glob(p)) if GLOB.search(p) else []
        except re.error:  # not a valid glob (a descending [z-a]): a literal
            found = []
        paths += [
            os.path.normpath(f) if normalise else re.sub(r"/(?:\.(?:/|$))+", "/", f)
            for f in found or [p]
        ]
    return paths, None


def regular(path):
    """Whether path is a regular file, which the guard may open and read."""
    import stat

    try:
        return stat.S_ISREG(os.stat(path).st_mode)
    except OSError:
        return False


def written(real, ctx):
    return any(real == w or real.startswith(w + os.sep) for w in ctx.written)


def note_written(raw, ctx, cwd):
    """Remember a file (or a tree) the call writes; one only the shell can
    place is not remembered."""
    paths, _ = locate(raw, ctx, cwd)
    ctx.written.update(os.path.realpath(p) for p in paths or ())


def skill_dir():
    env = os.environ.get("PR_GUARD_SKILL_DIR")
    if env:
        return os.path.realpath(env)
    for cand in (
        "~/.claude/skills/opensuse-packaging",
        "~/.agents/skills/opensuse-packaging",
    ):
        if os.path.isdir(os.path.expanduser(cand)):
            return os.path.realpath(os.path.expanduser(cand))
    return None


def scripts_path():
    """The skill's scripts/ for a message, absolute: a relative scripts/gate.sh
    had agents write their own gate into the package checkout."""
    skill = skill_dir()
    return os.path.join(skill, "scripts") if skill else "<skill>/scripts"


QE_SKILL_DIRS = (
    "~/.claude/skills/suse-qe-update-validation",
    "~/.agents/skills/suse-qe-update-validation",
)


def skill_dirs():
    """The skills whose scripts/ may be trusted: the packaging skill and the
    QE update-validation skill, each only while its scripts/ match the pin."""
    dirs = [skill_dir()]
    for cand in QE_SKILL_DIRS:
        if os.path.isdir(os.path.expanduser(cand)):
            dirs.append(os.path.realpath(os.path.expanduser(cand)))
            break
    return [d for i, d in enumerate(dirs) if d and d not in dirs[:i]]


def in_skill(real):
    """The skill checkout, when real is one of its scripts/; else None."""
    for skill in skill_dirs():
        scripts = os.path.realpath(os.path.join(skill, "scripts"))
        if real.startswith(scripts + os.sep):
            return skill
    return None


def pinned(skill):
    """The files of the skill's scripts/ at the pinned ref, when every file
    that the index or the ref lists there matches its pinned blob on disk; else
    an empty set. The scripts run their siblings, so one edited file untrusts
    them all, and so does any file there git does not track, ignored or not (a
    module named like one they import, a sourceless .pyc, runs beside them) but
    a __pycache__, which their Python never reads (PYTHONPYCACHEPREFIX). Compared
    by blob hash of the bytes on disk (--no-filters: a clean filter would hash an
    edit to the pinned blob); `git diff` would trust an assume-unchanged index
    entry, and HEAD any local commit."""
    ref = os.environ.get("PR_GUARD_PIN_REF") or PIN_REF
    tree = git(skill, (), "ls-tree", "-r", "-z", ref, "--", "scripts")
    index = git(skill, (), "ls-files", "-s", "-z", "--", "scripts")
    others = git(skill, (), "ls-files", "--others", "-z", "--", "scripts")
    if not tree or index is None or others is None:
        return set()
    if any("__pycache__" not in p.split("/") for p in filter(None, others.split("\0"))):
        return set()
    blobs = {}
    for ent in filter(None, tree.split("\0")):
        meta, _, path = ent.partition("\t")
        blobs[path] = meta.split()[-1]
    tracked = {ent.partition("\t")[2] for ent in filter(None, index.split("\0"))}
    if tracked - set(blobs):
        return set()
    order = sorted(blobs)
    got = git(skill, (), "hash-object", "--no-filters", "--", *order)
    if got is None or got.split() != [blobs[p] for p in order]:
        return set()
    return set(order)


def canonical(real, skill, ctx, path):
    """A skill script run by a path whose directory is the skill's scripts/
    (the scripts find their siblings beside the path they were run by: a link
    elsewhere would run what lies there), while scripts/ matches the pinned ref
    and this call writes nothing there."""
    return not unread_why(real, skill, ctx, path)


def unread_why(real, skill, ctx, path):
    """Why a skill script is read like any other rather than run unread; ""
    when canonical(). path: the script as run, before its links."""
    if skill not in ctx.canon:
        ctx.canon[skill] = pinned(skill)
    scripts = os.path.realpath(os.path.join(skill, "scripts"))
    if os.path.realpath(os.path.dirname(path)) != scripts:
        return "run through a link from outside its scripts/"
    if written(scripts, ctx) or any(
        w.startswith(scripts + os.sep) for w in ctx.written
    ):
        return "this call writes into its scripts/"
    if os.path.relpath(real, skill) not in ctx.canon[skill]:
        return "its scripts/ differ from the pinned ref (an edited, added or untracked file)"
    return ""


def scan_file(raw, kind, ctx, cwd, depth, env=(), run=False):
    """Read the scripts a word names when the command runs them; the command's
    own (depth 0) scripts must be readable now, or the call is refused. run:
    executed by its path, which it then sees as $0. A path is placed, not
    normalised, and followed as the kernel does (reader_path())."""
    paths, why = locate(raw, ctx, cwd, normalise=False)
    if paths is None:
        if depth == 0:
            if why:
                block("exec-unreadable", f"{raw} ({why})")
            block("exec-unresolved", raw)
        return
    for path in paths:
        scan_path(path, raw, kind, ctx, cwd, depth, env, run)


def scan_path(path, raw, kind, ctx, cwd, depth, env, run):
    real = reader_path(path)
    if real is None:  # through /proc or /dev, or a link loop
        if depth == 0:
            block("exec-unreadable", f"{raw} (through /proc, /dev or a link loop)")
        return
    if written(real, ctx):
        block("exec-written", raw)
    if os.path.isdir(real):
        return
    skill = in_skill(real)
    why = ""
    if skill:
        if not run:
            block("canonical-read", f"{raw} read as a program")
        why = unread_why(real, skill, ctx, path)
        if not why:
            changed = [e for e in env if e not in CLEAN_ENV] + ctx.exported
            if changed:
                block("canonical-env", f"{raw} run with {', '.join(changed)}")
            return
    if real in ctx.scanned:
        return
    ctx.scanned.add(real)
    if why:  # a state refusal while it is read says why it was
        ctx.unread.append(f"{os.path.basename(real)} of {skill}: {why}")
        try:
            return read_script(path, real, raw, kind, ctx, cwd, depth)
        finally:
            ctx.unread.pop()
    read_script(path, real, raw, kind, ctx, cwd, depth)


def read_script(path, real, raw, kind, ctx, cwd, depth):
    """scan_path()'s read of a script it does not trust: its program judged."""
    try:
        if os.path.exists(path) and not regular(path):  # a FIFO: open() may hang
            raise OSError(0, "not a regular file")
        with open(real, "rb") as fh:
            data = fh.read(MAX_BYTES)
    except OSError as e:
        if depth == 0:
            where = "" if path == raw else f"{path}: "
            block("exec-unreadable", f"{raw} ({where}{e.strerror or e})")
        return
    if data[:4] in BINARY_MAGIC:
        return
    text = data.decode("utf-8", "replace")
    if kind == "auto":
        kind = "shell" if real.endswith(".sh") or SH_SHEBANG.match(text) else "code"
    if kind == "code":
        run_text(text, kind, ctx, cwd, depth)
        return
    # A script's quoted strings are data (test fixtures quote the very commands
    # guarded here): its tool rules apply per parsed command, not per line.
    api_rules("\n".join(code_lines(text)), ctx, cwd)
    if depth < MAX_DEPTH:
        ctx.reading.append(real)
        try:
            shell_pass(text, ctx, cwd, depth + 1)
        finally:
            ctx.reading.pop()


def shell_assigned(name, args):
    """The variables a command gives values only the shell knows: read,
    mapfile/readarray, printf -v, getopts, unset, and declare -n (a name that
    refers to another)."""
    if name == "read":
        opts, pos = parse_opts(args, "adinNptu")
        return [v for k, v in opts if k == "-a"] + (pos or ["REPLY"])
    if name in ("mapfile", "readarray"):
        return (parse_opts(args, "dnOsuCc")[1] or ["MAPFILE"])[:1]
    if name == "printf" and args[:1] == ["-v"]:
        return args[1:2]
    if name == "getopts":
        return args[1:2]
    if name == "unset":
        return [a for a in args if a[:1] != "-"]
    if name in DECLARE:
        opts, pos = parse_opts(args, "")
        if any(k == "-n" for k, _ in opts):
            return [a.split("=", 1)[0] for a in pos]
    return []


def assign(word, lword, ctx):
    """Remember what NAME=VALUE (or NAME+=VALUE, which appends to every value
    the name holds) gives NAME, as written and as literal-aware text; its name."""
    k, v = word.split("=", 1)
    lv = lword.split("=", 1)[1] if lword and "=" in lword else None
    k, append = k.rstrip("+"), k.endswith("+")
    for store, val in ((ctx.values, v), (ctx.lit_values, lv)):
        if append:
            old = store.get(k) or ["${%s}" % k]  # the value from outside the call
            store[k] = [None if o is None or val is None else o + val for o in old]
        else:
            store.setdefault(k, []).append(val)
    return k


def unwrap(argv, cwd=None, ctx=None):
    """Strip keywords, assignments and command wrappers: (argv, shell string or
    None, environment changes, the directory env -C moves to). A word named
    like a wrapper is one only as a bare name or a path to an ELF or Mach-O
    binary, its
    variables the values this call (ctx) gave them and cwd placing a relative
    one: any other is a script, read as such, and one only the shell can place
    is refused (wrapper_binary())."""
    changes, chdir, i, n = [], None, 0, len(argv)

    def skip(j, valued):
        while j < n and argv[j].startswith("-") and argv[j] != "-":
            if argv[j] == "--":
                return j + 1
            j += 2 if argv[j] in valued else 1
        return j

    while i < n:
        w, base = argv[i], os.path.basename(argv[i])
        if w in KEYWORDS or w == "coproc":
            i += 1
            if w == "coproc" and argv[i + 1 : i + 2] == ["{"]:
                i += 1  # coproc NAME { ...; }
        elif w == "function":
            i += 2
        elif ASSIGN.match(w):
            changes.append(w.split("=", 1)[0].rstrip("+"))
            i += 1
        elif "/" in w and base in WRAPPER_NAMES and not wrapper_binary(w, ctx, cwd):
            break
        elif base == "script":  # util-linux permutes its options: -c anywhere
            return [], script_command(argv[i + 1 :]), changes, chdir
        elif base == "rtk":
            i = skip(i + 1, ())
            if i < n and argv[i] == "run":
                return [], " ".join(argv[i + 1 :]), changes, chdir
            if i < n and argv[i] in ("err", "test", "summary", "proxy"):
                i += 1
        elif base == "env":
            j = i + 1
            # env takes every NAME=VALUE before the command, identifier or not.
            while j < n and (argv[j].startswith("-") or "=" in argv[j]):
                a = argv[j]
                if a == "--":
                    j += 1
                    break
                if a.startswith("-"):
                    changes.append("env " + a)
                    # Short options cluster (-iC DIR, -CDIR); long ones take
                    # =VALUE and any unique prefix (--ch=DIR), as getopt does.
                    opt, val = None, None
                    if a.startswith("--"):
                        k, eq, v = a[2:].partition("=")
                        for name, short in ENV_LONG:
                            if len(k) >= 1 and name.startswith(k):
                                opt, val = short, (v if eq else None)
                                break
                    else:
                        for c_i, c in enumerate(a[1:], 1):
                            if c in "uCSa":
                                opt, val = c, a[c_i + 1 :] or None
                                break
                    j += 1
                    if opt in ("u", "C", "S", "a") and val is None:
                        val = argv[j] if j < n else ""
                        j += 1
                    if opt == "S":
                        return [], " ".join([val, *argv[j:]]), changes, chdir
                    if opt == "C":
                        chdir = val
                else:
                    changes.append(a.split("=", 1)[0])
                    j += 1
            i = j
        elif base == "uv" and argv[i + 1 : i + 2] == ["run"]:
            i = skip(i + 2, UV_RUN_VALUED)
            if i < n and argv[i].endswith(".py"):
                return ["python3"] + argv[i:], None, changes, chdir
        elif base == "timeout":
            i = skip(i + 1, ("-s", "-k", "--signal", "--kill-after")) + 1
        elif base == "watch":  # its command runs through sh -c, or as is with -x
            j = skip(i + 1, ("-n", "--interval", "-q", "--equexit"))
            if {"-x", "--exec"} & set(argv[i + 1 : j]):
                i = j
                continue
            return [], " ".join(argv[j:]), changes, chdir
        elif base == "parallel":  # the command before ::: runs through a shell
            j = skip(i + 1, PARALLEL_VALUED)
            rest = argv[j:]
            end = next(
                (k for k, a in enumerate(rest) if a.startswith(":::")), len(rest)
            )
            text = PLACEHOLDER.sub("$__arg", " ".join(rest[:end]))
            return [], text, changes, chdir
        elif base in OPERAND_WRAPPERS:
            valued, opts, j = OPERAND_WRAPPERS[base].split(), [], i + 1
            while j < n and argv[j].startswith("-") and argv[j] != "-":
                if argv[j] == "--":
                    j += 1
                    break
                take = argv[j] in valued and j + 1 < n
                opts.append(
                    (argv[j], argv[j + 1] if take else argv[j].partition("=")[2])
                )
                j += 2 if take else 1
            code = [v for k, v in opts if k.split("=")[0] in ("-c", "--command")]
            if code and base == "flock":
                return [], code[-1], changes, chdir
            if {k.split("=")[0] for k, _ in opts} & {"-p", "--pid"}:
                return [], None, changes, chdir  # no command of its own runs
            # past the lock file or mask, and chrt's priority unless a policy
            # option stands without one
            numeric = re.fullmatch(r"\d+", argv[j] if j < n else "")
            i = j + (base != "chrt" or bool(numeric))
            if base == "flock" and argv[i : i + 1] in (["-c"], ["--command"]):
                return [], " ".join(argv[i + 1 : i + 2]), changes, chdir
        elif base in WRAPPERS:
            if base in ("sudo", "doas"):
                changes.append(base)
            i = skip(i + 1, WRAPPERS[base].split())
        else:
            break
    return argv[i:], None, changes, chdir


def wrapper_binary(word, ctx, cwd):
    """Whether a path named like a wrapper runs the real one: every spelling
    this call's values give it is an ELF or Mach-O binary (binary()). One whose value
    only the shell knows is refused as unresolved, so it is neither unwrapped
    nor read; without a call (ctx None) it is no wrapper."""
    if not VARIABLE.search(word):
        return binary(word, cwd)
    spelled = substitute(word, ctx, cwd) if ctx is not None else []
    if ctx is not None and not spelled:
        block("exec-unresolved", word)
    return bool(spelled) and all(binary(w, cwd) for w in spelled)


# The first four bytes of a program file: ELF, and Mach-O in its six
# forms (32/64-bit, both byte orders, fat and fat64).
BINARY_MAGIC = (
    b"\x7fELF",
    b"\xfe\xed\xfa\xce",
    b"\xfe\xed\xfa\xcf",
    b"\xce\xfa\xed\xfe",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"\xca\xfe\xba\xbf",
)


def binary(word, cwd=None):
    """Whether a command word is a program rather than a script: a bare name,
    or a path (placed in cwd when relative) whose target is an ELF or Mach-O
    file."""
    if "/" not in word:
        return True
    p = os.path.expanduser(word)
    if re.search(r"[$`*?\[]", p) or not os.path.isabs(p) and not isinstance(cwd, str):
        return False
    real = os.path.realpath(os.path.join(cwd or "/", p))
    try:
        if not regular(real):
            return False
        with open(real, "rb") as fh:
            return fh.read(4) in BINARY_MAGIC
    except OSError:
        return False


def script_command(args):
    """The shell text util-linux script runs, wherever its -c stands: a
    cluster ending in c (-qc CMD), -cCMD, --command and any prefix of it; None
    when it runs no command of its own (an interactive shell)."""
    cmd, i = None, 0
    while i < len(args):
        a, i = args[i], i + 1
        if a == "--":
            break
        if a[:2] == "--":
            k, eq, v = long_prefix(a, SCRIPT_LONG).partition("=")
            if k == "--command":
                cmd, i = (v, i) if eq else ((args[i : i + 1] or [""])[0], i + 1)
            elif k in SCRIPT_VALUED and not eq:
                i += 1
        elif a[:1] == "-" and len(a) > 1:
            for j, ch in enumerate(a[1:], 2):
                if ch == "c":
                    cmd, i = (
                        (a[j:], i) if a[j:] else ((args[i : i + 1] or [""])[0], i + 1)
                    )
                    break
                if ch in SCRIPT_SHORT_VALUED:
                    i += 0 if a[j:] else 1
                    break
                if ch == "t":  # -t[FILE]: its value attached, if any
                    break
    return cmd


def note_env(run, ctx):
    """Remember an environment change a later canonical call would inherit."""
    name, args = os.path.basename(run[0]), run[1:]
    if name == "set":
        if "allexport" in args or any(re.fullmatch(r"-\w*a\w*", a) for a in args):
            ctx.exported.append("set -a")
        return
    opts = "".join(a[1:] for a in args if a.startswith("-"))
    if name != "export" and "x" not in opts or name == "export" and "n" in opts:
        return
    if "f" in opts:
        ctx.exported.append(f"{name} -f")
    names = [a.split("=", 1)[0].rstrip("+") for a in args if not a.startswith("-")]
    ctx.exported += [x for x in names if x not in CLEAN_ENV]


def interpreter(run, lang, stdin, env, ctx, cwd, depth, via=""):
    """Read what a shell or interpreter runs: inline code, its script file, or
    the program it takes on stdin. via: what a wrapper adds to its arguments."""
    spec, kind = LANGS[lang], "shell" if lang == "shell" else "code"
    codes, flag_c, from_stdin, inplace, i = [], False, False, False, 1
    while i < len(run):
        a = run[i]
        if a == "--":
            i += 1
            break
        if a == "-":
            from_stdin = True
            break
        if a.startswith("--"):
            opt, eq, val = a.partition("=")
            role = LONG.get(lang, {}).get(opt)
            if role == "code":
                codes.append(val if eq else " ".join(run[i + 1 : i + 2]))
            i += 1 if eq or not role else 2
            continue
        if len(a) < 2 or not (a[0] == "-" or a[0] == "+" and lang == "shell"):
            break
        i, j, code_next = i + 1, 1, False
        while j < len(a):
            ch, rest = a[j], a[j + 1 :]
            if ch in spec.get("code", ""):
                if lang == "shell":
                    flag_c = True
                elif spec.get("attached") and rest:
                    codes.append(rest)
                    break
                elif spec.get("attached"):
                    code_next = True
                    break
                else:
                    code_next = True
            elif ch in spec.get("module", ""):
                module = rest or " ".join(run[i : i + 1])
                if module.split(".")[0] == "osc":
                    block("retired-tool", f"{os.path.basename(run[0])} -m {module}")
                return
            elif ch in spec.get("noexec", ""):
                return
            elif ch in spec.get("stdin", ""):
                from_stdin = True
            elif ch in spec.get("valued", ""):
                i += 0 if rest else 1
                break
            elif ch in spec.get("rest", ""):
                inplace = inplace or lang == "perl" and ch == "i"
                break
            elif ch in spec.get("digits", ""):
                j += 1 + len(re.match(r"x[0-9a-fA-F]+|[0-7]*", rest).group())
                continue
            j += 1
        if code_next:
            codes.append(" ".join(run[i : i + 1]))
            i += 1
        if codes and lang == "python":  # -c ends python's own options
            break
    operands = run[i:]
    if inplace:  # perl -i rewrites the files after its program
        for f in operands[0 if codes else 1 :]:
            note_written(f, ctx, cwd)
    if flag_c:
        codes.append(" ".join(operands[:1]))
    for code in codes:
        run_text(code, kind, ctx, cwd, depth)
    if codes:
        return
    if operands and not from_stdin:
        word = operands[0]
        held = substitute(word, ctx, cwd) if VARIABLE.search(word) else None
        for path in [word, *(held or ())]:
            if (lang, os.path.splitext(path)[1]) in (
                ("python", ".sh"),
                ("shell", ".py"),
            ):
                held_as = "" if path == word else f" ({path})"
                block("interpreter", f"{os.path.basename(run[0])} {word}{held_as}")
        if lang == "shell":
            review_record(word, operands[1:], ctx, cwd, via)
            incoming_record(word, operands[1:], ctx, cwd, via)
        scan_file(word, kind, ctx, cwd, depth, env, run=True)
    else:
        if lang == "shell":  # the program on stdin may be gate.sh
            label = f"{os.path.basename(run[0])} reading stdin"
            rest = operands[from_stdin and operands[:1] == ["-"] :]
            review_record(None, rest, ctx, cwd, via, label)
            incoming_record(None, rest, ctx, cwd, via, label)
        feed(stdin, kind, os.path.basename(run[0]), ctx, cwd, depth)


# A sleep operand as GNU sleep reads it (strtod, then a unit): leading blanks,
# a +, a decimal or hex number, or infinity.
SLEEP_ARG = re.compile(
    r"\s*\+?(?:(0x(?:[0-9a-f]+(?:\.[0-9a-f]*)?|\.[0-9a-f]+)(?:p[-+]?\d+)?)"
    r"|((?:\d+(?:\.\d*)?|\.\d+)(?:e[-+]?\d+)?)|(inf(?:inity)?))([smhd]?)",
    re.I,
)
SLEEP_UNIT = {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}


def seconds(a):
    """The seconds a sleep operand stands for, or None for no number."""
    m = SLEEP_ARG.fullmatch(a)
    if not m:
        return None
    hexa, dec, inf, unit = m.groups()
    try:
        n = float("inf") if inf else float.fromhex(hexa) if hexa else float(dec)
    except OverflowError:  # 0x1p99999: past any float, so for good
        n = float("inf")
    return n * SLEEP_UNIT[unit.lower()]


def long_sleep(run, ctx, cwd):
    """A fixed wait of a minute or more in one call: GNU sleep adds its
    operands, and the call adds its sleeps. A variable this call set counts at
    its longest value; an operand only the shell knows, or an option, as 0. A
    loop's body counts once."""
    this = 0.0
    for a in run[1:]:
        if a == "--":
            continue
        values = substitute(a, ctx, cwd) if VARIABLE.search(a) else [a]
        this += max(seconds(v) or 0.0 for v in values or [""])
    ctx.slept += this
    if ctx.slept >= 60:
        more = "" if ctx.slept == this else f" ({ctx.slept:g} s in this call)"
        block("sleep", " ".join(["sleep", *run[1:]]) + more)


def feed(stdin, kind, name, ctx, cwd, depth):
    """The program a shell or interpreter reads from stdin."""
    if stdin is None:
        return
    how, what = stdin
    if how == "text":
        run_text(what, kind, ctx, cwd, depth)
    elif how == "files":
        for raw in what:
            scan_file(raw, kind, ctx, cwd, depth)
    elif depth == 0:
        block("exec-unreadable", f"the program {name} reads from {what}")


def output(name, args, stdin):
    """What echo, printf or cat write to a pipe: (kind, what) or None."""
    if name == "echo":
        while args and re.fullmatch(r"-[neE]+", args[0]):
            args = args[1:]
        return "text", " ".join(args).replace("\\n", "\n")
    if name == "printf":
        if not args or args[0] == "-v":
            return None
        rest = list(args[1:])
        text = re.sub(
            r"%%|%[-+ #0-9.]*[a-zA-Z]",
            lambda m: "%" if m.group() == "%%" else (rest.pop(0) if rest else ""),
            args[0],
        )
        text += "".join(" " + r for r in rest)
        return "text", text.replace("\\n", "\n").replace("\\t", "\t")
    files = [a for a in args if a == "-" or not a.startswith("-")]
    if not files or files == ["-"]:
        return stdin
    return "files", [f for f in files if f != "-"]


def check_push(args, ctx, cwd, gargs, send=False):
    """git push, or git send-pack (send), judged by the branches it updates on
    the remote it names."""
    pos, every, remote, i = [], False, None, 0
    while i < len(args):
        a = args[i]
        if a == "--":
            pos += args[i + 1 :]
            break
        if a in ("-o", "--push-option", "--receive-pack", "--exec", "--repo"):
            if a == "--repo" and i + 1 < len(args):
                remote = args[i + 1]
            i += 2
            continue
        if a.startswith("--repo="):
            remote = a[len("--repo=") :]
        elif a in ("--all", "--mirror", "--branches") or send and a == "--stdin":
            every = True
        elif not a.startswith("-"):
            pos.append(a)
        i += 1
    if pos:
        remote, specs = pos[0], pos[1:]
    else:
        specs = []
    if any(PUSH_POOL.search(a) for a in args):
        block("push-pool", "a push naming pool/ or AGit refs")
    if remote and URLISH.search(remote):
        url = remote
    else:
        if not cwd:
            unsure("the working directory is unknown")
        remote = remote or push_remote(cwd, gargs)
        url = ctx.remotes.get((cwd, remote)) or git(
            cwd, gargs, "remote", "get-url", "--push", remote
        )
        if not url:
            unsure(f"no remote {remote!r} in {cwd}")
    m = FORGE.search(url)
    if not m:
        return  # another forge
    owner, repo = m.group(1).lower(), m.group(2)
    if owner == "pool":
        block("push-pool", f"a push to {url}")
    if not (LITERAL.fullmatch(owner) and LITERAL.fullmatch(repo)):
        unsure(f"{url} is named by a variable")
    if any(VARIABLE.search(s) for s in specs):
        unsure("the pushed branch is held in a variable")
    # A pattern or a matching push (":", send-pack without refs, push.default
    # matching) is judged like --all, by every local branch.
    every = every or any("*" in s or s.lstrip("+") == ":" for s in specs)
    dst = None
    if not every and not specs:
        dst = None if send else push_branch(cwd, gargs, remote)
        every = send or dst == "*"
    if every:
        out = git(cwd, gargs, "for-each-ref", "--format=%(refname:short)", "refs/heads")
        if out is None:
            unsure("cannot list the local branches")
        dsts = set(out.split())
    elif specs:
        dsts = {destination(s, cwd, gargs) for s in specs}
    else:
        dsts = {dst}
    if None in dsts:
        unsure("cannot tell which branch it updates")
    for pr in open_pool_prs(ctx, repo):
        head = pr.get("head") or {}
        login = ((head.get("repo") or {}).get("owner") or {}).get("login") or ""
        if login.lower() == owner and head.get("ref") in dsts:
            block(
                "push-pr-head",
                f"{owner}:{head.get('ref')} heads open PR pool/{repo}#{pr.get('number')}",
            )
    # Last, so a push the pool rules refuse keeps its reason.
    if HTTPS.match(url):
        block(
            "push-https", f"a push to {url if url == remote else f'{remote} ({url})'}"
        )


def current_branch(cwd, gargs):
    return git(cwd, gargs, "symbolic-ref", "--short", "-q", "HEAD") if cwd else None


def destination(spec, cwd, gargs):
    s = spec.lstrip("+")
    dst = s.split(":", 1)[1] if ":" in s else s
    if dst in ("", "HEAD", "@"):
        return current_branch(cwd, gargs)
    return dst[len("refs/heads/") :] if dst.startswith("refs/heads/") else dst


def push_remote(cwd, gargs):
    cur = current_branch(cwd, gargs)
    keys = [f"branch.{cur}.pushRemote"] if cur else []
    keys += ["remote.pushDefault"] + ([f"branch.{cur}.remote"] if cur else [])
    for key in keys:
        val = git(cwd, gargs, "config", "--get", key)
        if val:
            return val
    return "origin"


def push_branch(cwd, gargs, remote):
    """The remote branch a push without a refspec updates, "*" for every
    matching one, or None."""
    if git(cwd, gargs, "config", "--get-all", f"remote.{remote}.push"):
        return None  # configured refspecs: not worth second-guessing
    mode = git(cwd, gargs, "config", "--get", "push.default") or "simple"
    if mode == "matching":
        return "*"
    out = git(
        cwd, gargs, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{push}"
    )
    if out and out.startswith(remote + "/"):
        return out[len(remote) + 1 :]
    # @{push} needs the remote-tracking ref; a fresh clone has none.
    cur = current_branch(cwd, gargs)
    if cur and mode in ("upstream", "tracking"):
        merge = git(cwd, gargs, "config", "--get", f"branch.{cur}.merge")
        if merge:
            return (
                merge[len("refs/heads/") :]
                if merge.startswith("refs/heads/")
                else merge
            )
    return cur


def open_pool_prs(ctx, repo):
    """Open PRs of pool/<repo>; a 404 means there is no such pool repository.
    Any other failure refuses: an empty answer must not read as "no PR". The
    lookups of one call share NET_BUDGET, and one still running when it is
    spent refuses too, before the hook's timeout lets the call run unjudged."""
    import threading
    import time
    import urllib.error
    import urllib.parse
    import urllib.request

    if repo in ctx.prs:
        return ctx.prs[repo]
    stub = os.environ.get("PR_GUARD_PULLS_DIR")
    got = {}

    def fetch():
        try:
            if stub:
                path = os.path.join(stub, repo + ".json")
                got["data"] = []
                if os.path.exists(path):
                    with open(path, encoding="utf-8") as fh:
                        got["data"] = json.load(fh)
            else:
                url = f"{GITEA}/repos/pool/{urllib.parse.quote(repo)}/pulls?state=open&limit=50"
                try:
                    with urllib.request.urlopen(url, timeout=15) as r:
                        got["data"] = json.load(r)
                except urllib.error.HTTPError as e:
                    if e.code != 404:
                        raise
                    got["data"] = []
        except Exception as e:  # raised again in the caller's thread
            got["error"] = e

    worker = threading.Thread(target=fetch, daemon=True)
    worker.start()
    worker.join(max(0.0, ctx.deadline - time.monotonic()))
    if worker.is_alive():
        unsure(f"the open-PR lookups of this call ran past {NET_BUDGET} s")
    err = got.get("error")
    if isinstance(err, (OSError, ValueError)):
        unsure(f"could not list the open PRs of pool/{repo}: {err}")
    if err is not None:
        raise err
    data = got["data"]
    if not isinstance(data, list) or not all(isinstance(p, dict) for p in data):
        unsure(f"unexpected open-PR list for pool/{repo}")
    if len(data) >= 50:
        unsure(f"pool/{repo} has 50+ open PRs, the lookup cannot rule this branch out")
    ctx.prs[repo] = data
    return data


# The variables that re-target what git pushes from (its repository and
# configuration) or writes to (its index and objects too).
GIT_ENV = Rx(r"GIT_(?:DIR|WORK_TREE|COMMON_DIR|INDEX_FILE|OBJECT_DIRECTORY|CONFIG\w*)")
GIT_ENV_WORD = Rx(r"(?<!\w)" + GIT_ENV.pattern + r"(?!\w)")
GIT_WRITE_ONLY = {"GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY"}
# Those an assignment written on git itself may set: a push is judged in the
# repository they name as well as where git runs, a write counts their value.
GIT_PLACE = {"GIT_DIR": "--git-dir", "GIT_WORK_TREE": "--work-tree"}
GIT_WRITE_PLACE = {*GIT_PLACE, "GIT_INDEX_FILE"}
# Assignment words, what may stand before them at a command's start, and what
# follows the name in one written on git: its value, more of them, then git.
GIT_ASSIGNS = r"(?:[A-Za-z_]\w*=[^\s;&|()<>]*[ \t]+)*"
GIT_ENV_HEAD = Rx(r"[ \t]*(?:(?:then|do|else|elif|!)[ \t]+)*" + GIT_ASSIGNS)
GIT_ENV_TAIL = Rx(
    r"=[^\s;&|()<>]*[ \t]+" + GIT_ASSIGNS + r"(?:[^\s;&|()<>]*/)?git(?=[\s;&|)]|$)"
)


def git_env_other(ctx, place):
    """The GIT_ENV variables the call's shell texts name in any form but a
    read ($NAME, ${NAME}, ${NAME:-...}) or an assignment of one in place
    written on git itself: set, exported, unset, read into, declared, looped
    over, assigned in arithmetic or through a subscript, a nameref's target,
    or assigned before a function, a wrapper or any other command."""
    key = ("git-env", len(ctx.texts), tuple(sorted(place)))
    if key not in ctx.devel:
        found = set()
        for text in {ctx.command or "", *ctx.texts}:
            t = braced_text(flat(text))
            for m in GIT_ENV_WORD.finditer(t):
                name, head, tail = m.group(), t[: m.start()], t[m.end() :]
                if head[-1:] == "$" or head[-2:] == "${" and not re.match(":?=", tail):
                    continue  # a read
                seg = head[max(head.rfind(c) for c in ";&|(){}\n") + 1 :]
                if (
                    name in place
                    and GIT_ENV_HEAD.fullmatch(seg)
                    and GIT_ENV_TAIL.match(tail)
                ):
                    continue  # written on git itself
                found.add(name)
        ctx.devel[key] = found
    return ctx.devel[key]


def braced_text(text):
    """text with each word brace-expanded as bash would (braces()), quoted or
    not; a word past braces()' limits stays as written."""
    return re.sub(
        r"[^\s{]*\{\S*", lambda m: " ".join(braces(m.group()) or [m.group()]), text
    )


def tilde_value(v):
    """An assignment value's leading tilde as bash expands it, for
    substitute(): ~+ as $PWD, ~ and ~user as expanduser() does; None for ~-
    (the previous directory) or a form expanduser() leaves as it is."""
    if v[:1] != "~":
        return v
    if v.split("/", 1)[0] == "~+":
        return "$PWD" + v[2:]
    out = os.path.expanduser(v)
    return None if out == v else out


# Shell text that can set or export a variable by a name the guard never sees:
# a nameref, allexport, an arithmetic context, xargs (its words come from a
# pipe), an env given a word only the shell knows. Read in each of the call's
# texts with quotes dropped, brace-expanded.
HIDDEN_SETS = (
    (
        "a nameref",
        Rx(r"(?<![\w-])(?:declare|typeset|local)\s(?:[^;&|\n]*\s)?-[^\s;&|]*[n$`]"),
    ),
    (
        "allexport",
        Rx(
            r"(?<![\w-])set\s(?:[^;&|\n]*\s)?"
            r"(?:-[A-Za-z]*a|-o\s*allexport|[-+][^\s;&|]*[$`])"
        ),
    ),
    (
        "an arithmetic context",
        Rx(
            r"(?<![\w./-])let\s|\(\(|\$\[|\[\[[^\n]*?\s-(?:eq|ne|lt|le|gt|ge)\s"
            r"|(?<![\w-])(?:declare|typeset|local)\s(?:[^;&|\n]*\s)?-[A-Za-z]*i"
            r"|[A-Za-z_]\w*\[(?![0-9]*\]|[@*]\])[^\]\s]*\]"
        ),
    ),
    ("xargs", Rx(r"(?<![\w.-])xargs(?![\w.-])")),
    (
        "env with a word only the shell knows",
        Rx(r"(?:^|[\s;&|(])(?:\S*/)?env\s[^;&|\n]*[$`]"),
    ),
)


def hidden_set(ctx, kinds=None):
    """What of HIDDEN_SETS (only those labelled in kinds, if given) any of the
    call's shell texts holds; None."""
    for text in [ctx.command or "", *ctx.texts]:
        t = braced_text(flat(text))
        for what, rx in HIDDEN_SETS:
            if (kinds is None or what in kinds) and rx.search(t):
                return what
    return None


# The HIDDEN_SETS that can also hide the push itself from the parse: xargs runs
# words from a pipe, env a word only the shell knows (env {} git push).
PUSH_HIDERS = ("xargs", "env with a word only the shell knows")


def push_dynamic(ctx):
    """Refuse a push in a call that sets a variable by a name not written out
    (dynamic_target()), or whose text holds a way to (hidden_set()): it may be
    GIT_DIR or kin, and re-target the push. A push the parse may not have seen
    -- a command with the word push or send-pack -- is refused with xargs or
    such an env alone. Checked at each push, and when the call is judged (a
    loop or a trap may set it after the push runs)."""
    if ctx.pushed and ctx.dynamic:
        unsure(f"{ctx.dynamic[0]} sets a variable whose name only the shell knows")
    what = (
        hidden_set(ctx)
        if ctx.pushed
        else hidden_set(ctx, PUSH_HIDERS)
        if ctx.push_word
        else None
    )
    if what:
        unsure(f"the call holds {what}, which may set GIT_DIR or kin unseen")


def git_placements(before, ctx, cwd, shell_cwd, gargs):
    """The git options a push is judged under: where git runs (cwd, after
    -C; gargs, its options), and, when GIT_DIR or GIT_WORK_TREE is assigned
    on git itself (before: the words before git), where that places it too,
    ~ (tilde_value()) and $PWD expanded in the call's directory (shell_cwd)
    as bash does; where git runs then only when a repository is there. Any
    GIT_ENV variable but the write-only ones set otherwise in the call, or a
    value the guard cannot read, refuses the push."""
    import itertools

    other = sorted(git_env_other(ctx, GIT_PLACE) - GIT_WRITE_ONLY)
    if other:
        unsure(f"{other[0]} is set in the call other than on the git command itself")
    opts = []
    for w in before or ():
        k, _, v = w.partition("=")
        if ASSIGN.match(w) and k in GIT_PLACE:
            tv = tilde_value(v)
            got = substitute(tv, ctx, shell_cwd) if tv is not None else None
            if not got:
                unsure(f"{k} is set to a value the guard cannot read")
            # quoted, a ~ stays literal: judged there too where such a path exists
            here = cwd and v[:1] == "~" and os.path.lexists(os.path.join(cwd, v))
            opts.append(
                [f"{GIT_PLACE[k]}={s}" for s in dict.fromkeys(got + [v] * bool(here))]
            )
    if not opts:
        return [[]]
    ways = [list(c) for c in itertools.product(*opts)]
    if len(ways) > 16:
        unsure("GIT_DIR and GIT_WORK_TREE take too many values")
    if git(cwd, gargs, "rev-parse", "--git-dir") is not None:
        ways.insert(0, [])
    return ways


def git_command(argv, ctx, cwd, lit=None, before=None):
    """lit: argv as literal-aware text, or None. before: the words before git
    (assignments, wrappers), or None."""
    shell_cwd, i, gargs = cwd, 1, []
    while i < len(argv) and argv[i].startswith("-"):
        a = argv[i]
        if a == "-C" and i + 1 < len(argv):
            cwd = resolve(argv[i + 1], cwd)[0]
            i += 2
        elif a in ("-c", "--git-dir", "--work-tree", "--namespace", "--config-env"):
            gargs += argv[i : i + 2]
            i += 2
        else:
            if a.startswith(
                ("--git-dir=", "--work-tree=", "--namespace=", "--config-env=")
            ):
                gargs.append(a)
            i += 1
    sub = argv[i:]
    pin_git(sub, gargs, ctx, cwd)
    if sub[:1] in (["push"], ["send-pack"]):
        ctx.pushed = True
        push_dynamic(ctx)
        for placed in git_placements(before, ctx, cwd, shell_cwd, gargs):
            check_push(sub[1:], ctx, cwd, placed + gargs, send=sub[0] == "send-pack")
    elif sub[:1] == ["obs"]:
        ln = " ".join(["git-obs", *sub[1:]])
        tool_rules(ln, ctx, cwd, own=git_obs_merge(sub[1:], ctx, cwd))
        lsub = lit[i + 1 :] if lit and len(lit) == len(argv) else None
        pr_message(sub[1:], lsub, ctx, cwd)
        lobs = lsub and ["git-obs", *lsub]
        bot_directives("git-obs", ["git-obs", *sub[1:]], (lobs, None), ctx, cwd)
        close_rules(sub[1:], ctx, cwd)
        wide = " ".join([ln, *expansions(sub[1:], ctx, cwd)])
        api_rules(wide, ctx, cwd, reads=git_obs_reads(sub[1:]))
        comment_rules("git-obs", ["git-obs", *sub[1:]], ctx, cwd)
    elif sub[:1] == ["remote"] and sub[1:2] in (["add"], ["set-url"]):
        pos, j = [], 2
        while j < len(sub):
            if sub[j] in ("-t", "-m"):
                j += 2
                continue
            if not sub[j].startswith("-"):
                pos.append(sub[j])
            j += 1
        if len(pos) >= 2:
            ctx.remotes[(cwd, pos[0])] = pos[1]
    return gargs, sub


def git_secrets(argv, gargs, sub, ctx, cwd):
    """git printing a stored credential, handed an askpass program or a
    credential header by its config, or a password in a URL; git obs as
    git-obs."""
    if sub[:1] == ["obs"]:
        git_obs_secret(sub[1:])
        if git_obs_rest(sub[1:])[:1] == ["api"]:
            wide = " ".join(["git-obs", *sub[1:], *expansions(sub[1:], ctx, cwd)])
            auth_rules("git-obs api", sub[1:], wide)
    if sub[:2] == ["credential", "fill"]:
        block("secret-git", "git credential fill")
    if sub[:1] and sub[0].startswith("credential-") and "get" in sub[1:]:
        block("secret-git", f"git {sub[0]} get")
    cfg = [a for a in sub[1:] if a[:1] != "-"] if sub[:1] == ["config"] else []
    setting = cfg[:1] == ["set"]
    cfg = cfg[1:] if setting else cfg
    for a in [*gargs, *cfg[:1]]:
        m = re.search(r"(?i)core\.askpass", a)
        if m and (a in gargs or setting or len(cfg) > 1):
            block("askpass", f"setting {m.group()}")
        m = AUTH_HEADER.search(a) if a in gargs else None
        if m:
            block("auth-header", f"git with a credential header ({m.group(1)})")
    if any(USERINFO.search(a) for a in argv):
        block("auth-url", "git with a password in a URL")


def git_obs_rest(args):
    """git-obs arguments past its global options: its subcommand onwards."""
    i = 0
    while i < len(args) and args[i][:1] == "-":
        a = long_prefix(args[i], GIT_OBS_LONG)
        i += 2 if a in ("-G", "--gitea-login", "--gitea-config") else 1
    return args[i:]


def git_obs_secret(args):
    """git-obs printing its logins: login list, gitcredentials-helper."""
    pos = [a for a in git_obs_rest(args) if a[:1] != "-"]
    if pos[:2] == ["login", "list"]:
        block("secret-git-obs", "git-obs login list")
    if "gitcredentials-helper" in pos:
        block("secret-git-obs", "git-obs gitcredentials-helper")


def git_obs_reads(args):
    """Whether git-obs arguments provably only read: an api call that does, or
    another subcommand, which sends no request of its own making."""
    i = 0
    while i < len(args) and args[i][:1] == "-":
        a = long_prefix(args[i], GIT_OBS_LONG)
        i += 2 if a in ("-G", "--gitea-login", "--gitea-config") else 1
    return args[i : i + 1] != ["api"] or only_reads("git-obs", args, GIT_OBS_LONG)


def guess(run, ctx, cwd, own=False):
    """A command whose name only the shell knows, judged as each guarded tool
    -- as geectl only when it could be geectl: a value naming geectl, or none
    known and a variable named for it; as tea or osc only when it could be
    one, which is refused. A refusal names the variable. own: a command the
    agent runs, which the credential rules judge too."""
    rest = run[1:]
    try:
        tool_rules(" ".join(["git-obs", *rest]), ctx, cwd)
        api_rules(" ".join(["curl", *rest]), ctx, cwd, reads=False)
        gparts = None
        creds = rest[:1] in (["credential"], ["config"], ["-c"]) or (
            rest[:1] and rest[0].startswith("credential-")
        )
        if rest[:1] in (["push"], ["obs"]) or own and creds:
            gparts = git_command(["git", *rest], ctx, cwd)
        held = substitute(run[0], ctx, cwd)
        geectl = (
            held is None
            and re.search(r"(?i)geectl", run[0])
            or any(os.path.basename(h) == "geectl" for h in held or ())
        )
        retired = [
            t
            for t, rx in (("osc", r"(?i)osc"), ("tea", r"(?i)(?<![a-z])tea(?![a-z])"))
            if held is None
            and re.search(rx, run[0])
            or any(os.path.basename(h) == t for h in held or ())
        ]
        if "tea" not in retired and TEA_ARGV.match(" ".join(rest)):
            retired.append("tea")
        if geectl:
            geectl_request_args(["geectl", *rest], ctx, cwd)
            geectl_message(["geectl", *rest], None, ctx, cwd)
            geectl_writes(["geectl", *rest], ctx, cwd)
            geectl_target(["geectl", *rest], ctx, cwd)
            geectl_link(["geectl", *rest], ctx, cwd)
            geectl_cleanup(["geectl", *rest], ctx, cwd)
            geectl_deletes(["geectl", *rest], ctx, cwd)
        if retired:
            block("retired-tool", f"a command that may be {' or '.join(retired)}")
        if own:
            for tool in ("gh", "tea", "git-obs", "secret-tool"):
                secret_rules(tool, [tool, *rest], ctx, cwd)
            if geectl:
                geectl_secret(["geectl", *rest], ctx, cwd)
            if gparts:
                git_secrets(["git", *rest], *gparts, ctx, cwd)
            auth_rules("curl", rest, " ".join(rest))
            if not re.search(r"(?i)osc|obs|tea|geectl", run[0]):
                direct_api("curl", " ".join(rest))
    except Blocked as b:
        raise Blocked(b.rule, b.kind, f"{run[0]}: {b.detail}") from None


def command_words(word, ctx, cwd, depth):
    """The argv spellings of a command held in several words -- a variable
    whose value has spaces, an array ${A[@]} or ${A[*]} -- or None when the
    word is not one. On the call's own command line "$@", "$*" and an unknown
    array are refused, outside a function that passes them on; a script's
    are its arguments, which the guard does not follow."""
    arr = ARRAY_ALL.fullmatch(word)
    if arr and arr.group(1):
        vals = ctx.values.get(arr.group(1))
        if vals:
            return [v.strip("()").split() for v in vals]
    if arr and not ctx.in_function and depth == 0:
        block("command-unknown", word)
    if arr:
        return [[]]
    vals = substitute(word, ctx, cwd)
    if vals and any(len(v.split()) > 1 for v in vals):
        return [v.split() for v in vals]
    return None


def asks_help(args):
    """Whether a tool's arguments ask for its help, which acts on nothing: -h
    or --help before any "--", and not the value of the option before it."""
    for i, a in enumerate(args):
        if a == "--":
            return False
        prev = args[i - 1] if i else ""
        if a in ("-h", "--help") and (not prev.startswith("-") or "=" in prev):
            return True
    return False


def parse_opts(args, valued, long_valued=()):
    """(options as (flag, value), operands) of a getopt-style argument list;
    valued: the short options that take a value, long_valued the long ones."""
    opts, pos, i = [], [], 0
    while i < len(args):
        a = args[i]
        i += 1
        if a == "--":
            pos += args[i:]
            break
        if a.startswith("--"):
            k, eq, v = a.partition("=")
            if not eq and k in long_valued and i < len(args):
                v, i = args[i], i + 1
            opts.append((k, v))
        elif a.startswith("-") and len(a) > 1:
            for j in range(1, len(a)):
                if a[j] in valued:
                    v = a[j + 1 :]
                    if not v and i < len(args):
                        v, i = args[i], i + 1
                    opts.append(("-" + a[j], v))
                    break
                opts.append(("-" + a[j], ""))
        else:
            pos.append(a)
    return opts, pos


def note_writes(name, args, ctx, cwd):
    """Remember the files tee, cp, mv, install, sed -i and curl -o/-O write."""
    dests = []
    if name == "tee":
        dests = parse_opts(args, "")[1]
    elif name in COPY_VALUED:
        opts, pos = parse_opts(args, COPY_VALUED[name], COPY_LONG)
        flags = dict(opts)
        into = flags.get("-t", flags.get("--target-directory"))
        if name == "install" and ("-d" in flags or "--directory" in flags):
            dests = pos
        elif into is None and len(pos) >= 2:
            pos, into = pos[:-1], pos[-1]
            whole = "-T" in flags or "--no-target-directory" in flags
            isdir = any(map(os.path.isdir, locate(into, ctx, cwd)[0] or ()))
            if whole or not (len(pos) > 1 or into.endswith("/") or isdir):
                pos, dests = [], [into]
        if into is not None:
            dests += [os.path.join(into, os.path.basename(s.rstrip("/"))) for s in pos]
    elif name == "sed":
        opts, pos = parse_opts(args, "efl", ("--expression", "--file", "--line-length"))
        flags = {k for k, _ in opts}
        if flags & {"-i", "--in-place"}:
            given = flags & {"-e", "-f", "--expression", "--file"}
            dests = pos if given else pos[1:]
    elif name == "curl":
        import urllib.parse

        opts, pos = parse_opts(args, CURL_VALUED, ("--output", "--output-dir"))
        dests = [v for k, v in opts if k in ("-o", "--output") and v != "-"]
        if {k for k, _ in opts} & {"-O", "--remote-name", "--remote-name-all"}:
            dests += [
                os.path.basename(urllib.parse.urlsplit(u).path)
                for u in pos
                if "://" in u
            ]
        into = [v for k, v in opts if k == "--output-dir"]
        dests = [os.path.join(into[-1], d) if into else d for d in dests if d]
    for d in dests:
        note_written(d, ctx, cwd)


def checkout_units(top):
    """The geectl checkouts an rm of top deletes, top included: a package
    checkout (a git config with geectl.package) is one; a directory holding
    package checkouts counts them, or itself when it holds none; plain
    directories are searched two levels down."""

    def geectl(d):
        return is_geectl_checkout(d)

    def subdirs(d):
        try:
            with os.scandir(d) as it:
                return sorted(
                    e.path
                    for e in it
                    if e.is_dir(follow_symlinks=False) and e.name != ".git"
                )
        except OSError:
            return []

    def unit(d):
        if git(d, ("config", "--get"), "geectl.package"):
            return [d]
        return [s for s in subdirs(d) if geectl(s)] or [d]

    if geectl(top):
        return unit(top)
    found, level = [], [top]
    for _ in range(2):
        below = []
        for d in level[:4096]:
            for s in subdirs(d):
                if geectl(s):
                    found += unit(s)
                else:
                    below.append(s)
        level = below
    return found


# find's tests that narrow a -delete to the files they name.
FIND_NAMED = {"-name", "-iname", "-path", "-ipath", "-wholename", "-regex", "-iregex"}


def rm_checkouts(name, run, ctx, cwd):
    """A recursive rm, or a find -delete with no name test, that deletes two or
    more geectl checkouts at once: siblings' work may live there. An operand only
    the shell knows is not judged."""
    args = run[1:]
    if name == "find":
        named = any(
            a in FIND_NAMED and args[i + 1 : i + 2] not in (["*"], [])
            for i, a in enumerate(args)
        )
        if "-delete" not in args or named:
            return
        while args and (args[0] in ("-H", "-L", "-P") or args[0].startswith("-O")):
            args = args[1:]
        k = next((i for i, a in enumerate(args) if a[:1] in "-(!),"), len(args))
        operands = args[:k] or ["."]
    else:
        opts, operands = parse_opts(args, "")
        if not {k for k, _ in opts} & {"-r", "-R", "--recursive"}:
            return
    units = []
    for raw in operands:
        for p in locate(raw, ctx, cwd)[0] or ():
            if raw.endswith("/"):  # rm and find follow a symlink named so
                p = os.path.realpath(p)
            elif os.path.islink(p):
                continue
            if os.path.isdir(p):
                units += [u for u in checkout_units(p) if u not in units]
    if len(units) > 1:
        top = os.path.commonpath(units)
        names = [os.path.relpath(u, top) for u in units]
        few = ", ".join(names[:3]) + (", …" if len(names) > 3 else "")
        ask(
            ctx,
            "rm-checkouts",
            f"{name} deletes {len(units)} geectl checkouts at once: {few}",
        )


def git_dir(raw, ctx, cwd):
    """Whether raw names a git directory: one named *.git, one holding HEAD and
    objects/, or one only the shell can place."""
    for p in substitute(raw, ctx, cwd) or [None]:
        path = None if p is None else resolve(p.rstrip("/") or "/", cwd)[0]
        if path is None or path.endswith(".git"):
            return True
        if os.path.isfile(os.path.join(path, "HEAD")) and os.path.isdir(
            os.path.join(path, "objects")
        ):
            return True
    return False


def in_stamps(text, ctx, cwd):
    """Whether text names a target-gate component directly under a git
    directory; with no path before it, that directory is cwd."""
    for m in STAMP_WORD.finditer(text):
        s = m.start()
        if s and text[s - 1] == "/":
            if git_dir(PARENT.search(text[: s - 1]).group(), ctx, cwd):
                return True
        elif not cwd or git_dir(cwd, ctx, cwd):
            return True
    return False


def held(word, ctx):
    """The values this call gave the variables a word names, and theirs, as
    written: a value built on a substitution never expands, yet names a path.
    Each variable is visited once, so a value that doubles stays cheap."""
    out, todo, seen = [], [word], set()
    while todo:
        for a, b in VAR_REF.findall(todo.pop()):
            name = a or b
            if name not in seen:
                seen.add(name)
                vals = ctx.values.get(name) or []
                out += vals
                todo += vals
    return out


def stamp_word(word, ctx, cwd, path=False):
    """Whether a word names the stamp directory -- as written, by what its
    variables were given, once expanded, and (path) once placed in cwd, which
    may itself lie inside it."""
    words = [word, *held(word, ctx), *(substitute(word, ctx, cwd) or ())]
    if path:
        words += locate(word, ctx, cwd)[0] or ()
    return any(in_stamps(w, ctx, cwd) for w in words)


def state_path(path):
    """Whether a placed path lies in the state directory, as written or
    through its symlinks."""
    paths = [path] if "\0" in path else [path, os.path.realpath(path)]
    return any(STATE_PATH.search(p) for p in paths)


def state_cwd(cwd):
    """Whether the working directory (each of a loop's) is in the state
    directory."""
    return any(state_path(d) for d in (cwd.dirs if isinstance(cwd, Dirs) else [cwd]))


def state_word(word, ctx, cwd, path=False):
    """Whether a word names the state directory -- as written, by what its
    variables were given, once expanded, and (path) once placed in cwd (each
    directory of a loop), through symlinks."""
    words = [word, *held(word, ctx), *(substitute(word, ctx, cwd) or ())]
    if any(STATE_WORD.search(w) for w in words):
        return True
    for d in (cwd.dirs if isinstance(cwd, Dirs) else [cwd]) if path else ():
        if any(state_path(p) for p in locate(word, ctx, d)[0] or ()):
            return True
    return False


def pinned_script(name, run, ctx, cwd, names=None):
    """Whether this runs one of the skill's scripts in names (None: any) by
    path, unread: canonical()."""
    word = run[0] if names is None or name in names else ""
    if (name in SHELLS or PYTHON.fullmatch(name)) and len(run) > 1:
        word = run[1]
    if "/" not in word or names is not None and os.path.basename(word) not in names:
        return False
    paths = locate(word, ctx, cwd)[0] or []
    real = os.path.realpath(paths[0]) if len(paths) == 1 else ""
    skill = in_skill(real)
    return bool(skill) and canonical(real, skill, ctx, paths[0])


def flat(text):
    """Text as the shell joins its words, for a search: line continuations
    joined, $'...' decoded, then quotes and backslashes dropped."""
    text = text.replace("\\\n", "")
    try:
        text = re.sub(r"\$'((?:[^'\\]|\\.)*)'", lambda m: ansi_c(m.group(1)), text)
    except ValueError:
        pass
    return re.sub(r"[\"'\\]", "", text)


def names_state(text):
    """Whether shell text names the state directory by any piece."""
    return bool(STATE_PIECE.search(flat(text or "")))


def cdpath(ctx):
    """Whether a relative cd may land anywhere: CDPATH set for the call."""
    return bool(os.environ.get("CDPATH")) or "CDPATH=" in (ctx.command or "")


def unplaced(word, ctx, cwd):
    """Whether the guard cannot tell where a write to word lands: a value only
    the shell knows, a brace, glob or {} it does not expand, a path through
    /proc or /dev/fd, or a relative one where the directory is unknown."""
    if "{}" in word or re.search(r"(?:^|/)(?:proc|dev/fd)/", word):
        return True
    for d in cwd.dirs if isinstance(cwd, Dirs) else [cwd]:
        for w in braces(word) or [None]:
            paths = locate(w, ctx, d)[0] if w is not None else None
            if not paths or any(GLOB.search(p) or "/proc/" in p for p in paths):
                return True
    return False


def state_target(name, word, ctx, cwd, sources=()):
    """Whether a word a command writes to lies in the state directory: placed
    (each brace alternative, an option's value after its =, the output of a
    substitution the call can read), as written, by its leaf in any directory,
    or, for a tree writer, above it (state_parent())."""
    parts = filter(None, (word, word.partition("=")[2]))
    words = [w for p in parts for w in braces(p) or [p]]
    words += [x for w in words if "$" in w for x in lit_texts(w, ctx, cwd) or ()]
    return (
        any(state_word(w, ctx, cwd, path=True) for w in words)
        or any(STATE_LEAF.search(flat(w)) for w in words)
        or name in TREE_WRITERS
        and any(state_parent(w, ctx, cwd, name, sources) for w in words)
    )


def write_words(name, args):
    """The words a command writes to, as written -- cp, mv, install, mkdir, rm
    and tar (write_targets()), tee, ln, dd of=, sort -o, rsync's destination
    -- or None: another command, or one it cannot read."""
    if name in ("mkdir", "cp", "mv", "install", "rm", "tar"):
        return write_targets(name, args)
    if name == "tee":
        return [a for a in args if a[:1] != "-"]
    if name == "ln":
        opts, pos = parse_opts(args, "tS", ("--target-directory", "--suffix"))
        into = [v for k, v in opts if k in ("-t", "--target-directory")]
        return into or (pos[-1:] if len(pos) > 1 else None)
    if name == "dd":
        return [a[3:] for a in args if a.startswith("of=")]
    if name == "sort":
        long = ("--key", "--field-separator", "--buffer-size", "--output")
        long += ("--temporary-directory", "--parallel", "--files0-from")
        opts = parse_opts(args, "kStTo", long)[0]
        return [v for k, v in opts if k in ("-o", "--output")]
    if name == "rsync":
        pos = [a for a in args if a[:1] != "-"]
        return pos[-1:] if len(pos) > 1 else None
    return extract_into(name, args)


def extract_into(name, args):
    """The directory an archive extractor writes into: bsdtar as tar, unzip -d,
    7z -o, cpio -p DIR (-i: here), python -m zipfile|tarfile -e ARCHIVE [DIR];
    None for anything else."""
    if name == "bsdtar":
        return write_targets("tar", args)
    if name == "unzip":
        into = [v for k, v in parse_opts(args, "dxP", ())[0] if k == "-d"]
        return into or ["."]
    if name in ("7z", "7za"):
        into = [a[2:] for a in args if a.startswith("-o")]
        return into or ["."]
    if name == "cpio":
        opts, pos = parse_opts(args, "EFHIMORt", ())
        flags = {k for k, _ in opts} | {a for a in args if a.startswith("--")}
        if flags & {"-p", "--pass-through"}:
            return pos[-1:] or None
        return ["."] if flags & {"-i", "--extract"} else []
    if PYTHON.fullmatch(name) and args[:2] in (["-m", "zipfile"], ["-m", "tarfile"]):
        if args[2:3] in (["-e"], ["--extract"]):
            return args[4:5] or ["."]
        return []
    return None


def git_paths(run, ctx=None, before=()):
    """The directories and files a git command writes into: its -C, --git-dir
    and --work-tree, a core.worktree it sets (-c, --config-env), the value of
    a GIT_ENV variable assigned before it (before: the words before git), as
    ${NAME} one the call sets any other way (ctx), the working directory
    without -C, what clone, init, worktree and submodule name, every argument
    of bundle create, and its subcommand's --output, -o and --prefix."""
    out, i, here = [], 1, True
    while i < len(run) and run[i][:1] == "-":
        a = run[i]
        k, eq, v = a.partition("=")
        if a in ("-C", "--git-dir", "--work-tree") and i + 1 < len(run):
            out.append(run[i + 1])
            here = here and a != "-C"
            i += 2
            continue
        if eq and k in ("--git-dir", "--work-tree"):
            out.append(v)
        if a in ("-c", "--config-env"):
            conf = run[i + 1 : i + 2]
        else:
            conf = [v] if eq and k == "--config-env" else []
        for c in conf:
            name, _, val = c.partition("=")
            if name.lower() == "core.worktree" and val:
                # --config-env names the variable that holds the value
                out.append(val if a == "-c" else "${%s}" % val)
        i += 2 if a in ("-c", "--namespace", "--config-env") else 1
    for w in before:
        k, _, v = w.partition("=")
        if ASSIGN.match(w) and GIT_ENV.fullmatch(k.rstrip("+")):
            out.append(tilde_value(v) or "${OLDPWD}")  # an unknown ~ is unplaced
    out += [
        "${%s}" % k for k in sorted(git_env_other(ctx, GIT_WRITE_PLACE) if ctx else ())
    ]
    if run[i : i + 1] in (["clone"], ["init"], ["worktree"], ["submodule"]):
        out += [a for a in run[i + 1 :] if a[:1] != "-"]
    sub, rest = (run[i : i + 1] or [""])[0], run[i + 1 :]
    if sub == "bundle" and rest[:1] == ["create"]:
        out += rest[1:]  # its file among options and revisions
    for j, a in enumerate(rest):
        k, eq, v = a.partition("=")
        if k in GIT_OUTPUTS and ("*" in GIT_OUTPUTS[k] or sub in GIT_OUTPUTS[k]):
            out += [v] if eq else rest[j + 1 : j + 2]
        elif a[:2] == "-o" and len(a) > 2 and sub in GIT_OUTPUTS["-o"]:
            out.append(a[2:])
    return out + (["."] if here else [])


# git's options that name a file or directory a subcommand writes, and the
# subcommands they do it for ("*": any).
GIT_OUTPUTS = {"--output": {"*"}, "--output-directory": {"format-patch"}}
GIT_OUTPUTS |= {"-o": {"format-patch", "archive"}, "--prefix": {"checkout-index"}}


# Commands that write no file, beyond the read-only ones that may look at a stamp.
LOOKERS = {"test", "[", "[[", "diff", "cmp", "sha1sum", "sha256sum", "sha512sum"}
LOOKERS |= {"md5sum", "b2sum", "cksum", "file", "od", "hexdump", "more", "base64"}
LOOKERS |= {"readlink", "realpath", "basename", "dirname", "du", "nl", "cut", "tr"}
LOOKERS |= {"comm", "read", "unset", "shift", "exit", "return", "break", "continue"}


def reader(name, run):
    """Whether a command writes no file of its own: geectl and git subcommands that
    only read, sort without -o, uniq without a second operand, and READERS
    (note_writer() skips the same)."""
    if name == "geectl":
        leaf, args = geectl_sub(run)
        return leaf in GEETL_READS
    if name == "sort":
        return not write_words("sort", run[1:])
    if name == "uniq":
        valued = ("--skip-fields", "--skip-chars", "--check-chars")
        return len(parse_opts(run[1:], "fsw", valued)[1]) < 2
    return name in READERS or name in LOOKERS


# The harness's own files: the installed guard, Claude Code's settings and the
# opencode plugins, below the home directory; the user changes them by hand.
HARNESS = (".claude/hooks", ".claude/settings.json", ".config/opencode/plugins")
# The directories that hold them: a tree written into one lands among them.
HARNESS_PARENTS = (".claude", ".config/opencode")
# Claude Code's settings in any directory: a project's settings.local.json with
# "disableAllHooks" switches the guard off.
CLAUDE_SETTINGS = Rx(r"/\.claude/+settings(?:\.local)?\.json$")
HARNESS_TEXT = Rx(
    r"\.claude/+(?:hooks|settings(?:\.local)?\.json)|opencode/+plugins(?![\w.-])"
)
# Commands that change the files they name in place.
HARNESS_WRITERS = {"sed", "perl", "chmod", "chown", "chgrp", "touch", "truncate"}
HARNESS_WRITERS |= {"shred", "unlink", "rmdir", "setfacl", "chattr", "patch"}


def in_harness(path, parents=False, into=False, under=False):
    """Whether a placed path lies in the harness's files or is a .claude
    settings file anywhere, as written or through its links; parents: or is a
    directory above them, a .claude directory too; into: or is ~/.claude or
    ~/.config/opencode itself, which a tree lands in; under: or lies there."""

    def placed(rels):
        return {
            os.path.normpath(q)
            for h in homes()
            for r in rels
            for q in (os.path.join(h, r), os.path.realpath(os.path.join(h, r)))
        }

    roots, tops = placed(HARNESS), placed(HARNESS_PARENTS)
    for p in {os.path.normpath(path), os.path.realpath(path)}:
        if CLAUDE_SETTINGS.search(p) or parents and p.endswith("/.claude"):
            return True
        if into and p in tops or under and any(within(p, t) for t in tops):
            return True
        for root in roots:
            if p == root or p.startswith(root + "/"):
                return True
            if parents and root.startswith(p.rstrip("/") + "/"):
                return True
    return False


def harness_word(word, ctx, cwd, parents=False, unplaced=True, **where):
    """Whether a word a command writes to lands in the harness's files: placed
    in each directory of a loop, each brace alternative and an option's value
    after its = included; one only the shell can place counts (unplaced) when
    the agent's command names those files. where: in_harness()'s into and
    under."""
    words = [word] + ([word.partition("=")[2]] if word[:1] == "-" else [])
    for w in filter(None, words):
        for alt in braces(w) or [w]:
            for d in cwd.dirs if isinstance(cwd, Dirs) else [cwd]:
                paths = locate(alt, ctx, d)[0]
                if (
                    paths is None
                    and unplaced
                    and HARNESS_TEXT.search(flat(ctx.command or ""))
                ):
                    return True
                if any(in_harness(p, parents, **where) for p in paths or ()):
                    return True
    return False


def harness_touch(name, run, ctx, cwd, before=()):
    """The word a command writes, moves or deletes the harness's files by, or
    None: the targets of cp, mv, install, mkdir, rm, tar, tee, ln, dd, sort -o
    and rsync (of rm and mv, a directory above them too; ~/.claude or
    ~/.config/opencode itself, which a tree lands in) and git (git_paths(),
    before: the words before it), the start of a find that deletes or runs a
    command at or below those two, and the words of a command that changes
    files in place (sed -i, chmod, touch ...)."""
    if reads_only(name, run, ctx, cwd) or name in LOOKERS:
        return None
    if name == "find":
        args, starts = run[1:], []
        while args and (args[0] in ("-H", "-L", "-P") or args[0][:2] == "-O"):
            args = args[1:]
        for a in args[2:] if args[:1] == ["-D"] else args:
            if a[:1] in ("-", "(", "!"):
                break
            starts.append(a)
        starts = starts or ["."]
        return next((w for w in starts if harness_word(w, ctx, cwd, under=True)), None)
    words = git_paths(run, ctx, before) if name == "git" else write_words(name, run[1:])
    if words is not None:
        parents, into = name in ("rm", "mv"), name != "git"
        return next(
            (w for w in words if harness_word(w, ctx, cwd, parents, into=into)), None
        )
    if name in HARNESS_WRITERS:
        args = [a for a in run[1:] if a[:1] != "-"]
        return next(
            (w for w in args if harness_word(w, ctx, cwd, unplaced=False)), None
        )
    return None


# Where the guard looks for the skill checkouts it trusts (skill_dirs()):
# their origin's ref pins them, so no command may move that pin or plant,
# move or remove a checkout there.
TRUSTED_SKILLS = (
    "~/.claude/skills/opensuse-packaging",
    "~/.agents/skills/opensuse-packaging",
    *QE_SKILL_DIRS,
)
# git config's forms that only read.
CONFIG_READS = {"--get", "--get-all", "--get-regexp", "--get-urlmatch", "-l"}
CONFIG_READS |= {"--list", "get", "list"}
SKILLS_TEXT = Rx(r"\.(?:claude|agents)/+skills(?![\w.-])")
PIN_REF_WORD = Rx(r"(?:refs/)?remotes/origin(?:/|$)|origin/")


def trust_roots():
    """The trusted skill locations, as written and resolved through links."""
    locs = [os.path.expanduser(c) for c in TRUSTED_SKILLS]
    if os.environ.get("PR_GUARD_SKILL_DIR"):
        locs.append(os.environ["PR_GUARD_SKILL_DIR"])
    return {q for loc in locs for q in (os.path.normpath(loc), os.path.realpath(loc))}


def in_trust_root(path, parents=False):
    """Whether a placed path is a trusted skill location, a directory above
    one below HOME (parents: any directory above one), or lies in one's
    scripts/."""
    tops = homes()
    for p in {os.path.normpath(path), os.path.realpath(path)}:
        for root in trust_roots():
            if p == root or within(p, os.path.join(root, "scripts")):
                return True
            if root.startswith(p.rstrip("/") + "/") and (
                parents or any(p.startswith(h + "/") for h in tops)
            ):
                return True
    return False


def repo_gitdir(d):
    """The resolved common git directory of the repository around d, or None."""
    if not isinstance(d, str) or isinstance(d, Dirs) or not d:
        return None
    out = git(d, (), "rev-parse", "--path-format=absolute", "--git-common-dir")
    return os.path.realpath(out) if out else None


def skill_gitdirs(ctx):
    """The git directories of the trusted skill checkouts that exist."""
    key = ("skill-gitdirs",)
    if key not in ctx.devel:
        dirs = (repo_gitdir(r) for r in trust_roots() if os.path.isdir(r))
        ctx.devel[key] = {gd for gd in dirs if gd}
    return ctx.devel[key]


def pin_file(path, ctx):
    """Whether a placed path is what pins a trusted checkout: its origin's
    remote-tracking refs, its packed-refs or its config."""
    for gd in skill_gitdirs(ctx):
        pins = (os.path.join(gd, "packed-refs"), os.path.join(gd, "config"))
        origin = os.path.join(gd, "refs", "remotes", "origin")
        for p in {os.path.normpath(path), os.path.realpath(path)}:
            if p in pins or within(p, origin):
                return True
    return False


def trust_word(word, ctx, cwd, parents=False):
    """Whether a word a command writes to plants, moves or removes a trusted
    skill checkout or writes its scripts/ (in_trust_root()), or writes its
    pin (pin_file()); one only the shell can place counts when the call names
    a skills directory."""
    for alt in braces(word) or [word]:
        for d in cwd.dirs if isinstance(cwd, Dirs) else [cwd]:
            paths = locate(alt, ctx, d)[0]
            if paths is None and SKILLS_TEXT.search(flat(ctx.command or "")):
                return True
            for p in paths or ():
                if in_trust_root(p, parents) or pin_file(p, ctx):
                    return True
    return False


def trust_touch(name, run, ctx, cwd):
    """The word a command plants, moves or removes a trusted skill checkout
    by, or writes its scripts/ or its pin by, or None: the targets of cp, mv,
    install, mkdir, rm, tar, tee, ln, dd, sort -o and rsync (of rm and mv,
    any directory above one too), and the words of a command that changes
    files in place (sed -i, chmod, touch ...). git is pin_git()'s."""
    if name == "git" or reads_only(name, run, ctx, cwd) or name in LOOKERS:
        return None
    words = write_words(name, run[1:])
    if words is not None:
        parents = name in ("rm", "mv")
        return next((w for w in words if trust_word(w, ctx, cwd, parents)), None)
    if name in HARNESS_WRITERS:
        args = [a for a in run[1:] if a[:1] != "-"]
        return next((w for w in args if trust_word(w, ctx, cwd)), None)
    return None


# The config keys that can repoint origin or what a fetch writes.
PIN_KEYS = ("remote.", "url.", "include.", "includeif.")
# git fetch's and pull's options that take the next word.
FETCH_VALUED = {"--depth", "--deepen", "--shallow-since", "--shallow-exclude"}
FETCH_VALUED |= {"--upload-pack", "-j", "--jobs", "-o", "--server-option"}
FETCH_VALUED |= {"--negotiation-tip", "--filter", "--refmap"}
PIN_TARGET = "refs/remotes/origin/main"


def covers_pin(dst):
    """Whether a refspec destination can write origin's remote-tracking refs:
    one of them by name (git DWIMs origin/X), or a pattern that reaches them."""
    d = re.sub(r"/+", "/", dst.lstrip("+"))
    if PIN_REF_WORD.match(d):
        return True
    if "*" in d:
        pre = d.split("*", 1)[0]
        return PIN_TARGET.startswith(pre) or pre.startswith("refs/remotes/origin/")
    return False


def git_keys(gargs):
    """The config keys git's -c and --config-env set, lowercased."""
    out = []
    for k, a in enumerate(gargs):
        if a in ("-c", "--config-env") and k + 1 < len(gargs):
            out.append(gargs[k + 1])
        elif a.startswith("--config-env="):
            out.append(a.partition("=")[2])
    return [o.partition("=")[0].lower() for o in out]


def fetch_args(sub):
    """(source, refspecs, whether it names more) of a git fetch or pull."""
    pos, more, i = [], False, 1
    while i < len(sub):
        a = sub[i]
        i += 1
        k = a.partition("=")[0]
        if a == "--":
            pos += sub[i:]
            break
        if a[:1] == "-":
            more = more or k in ("--refmap", "--all", "--multiple", "--mirror")
            more = more or a == "--stdin"
            if k in FETCH_VALUED and "=" not in a:
                i += 1
            continue
        pos.append(a)
    return (pos[0] if pos else None), pos[1:], more


def pin_moves(sub, gargs, broad=False):
    """Whether git sub (its options gargs) can move an origin pin: -c or
    --config-env of a remote.*, url.*, include.* or includeIf.* key; a git
    config write naming one (or renaming a section to remote.origin); an
    update-ref of origin's refs or from stdin; a remote write naming origin,
    or a mirror; a fetch or pull whose refspec or --refmap can write origin's
    refs; a symbolic-ref or replace naming them. broad (in a trusted
    checkout): also every git config or remote write, every fetch or pull
    naming a refspec or a source other than origin, every symbolic-ref and
    replace, and a push to the repository itself."""
    pos = [a for a in sub[1:] if a[:1] != "-"]
    low = [a.lower() for a in sub[1:]]
    if any(k.startswith(PIN_KEYS) for k in git_keys(gargs)):
        return True
    head = sub[:1]
    if head == ["config"]:
        if CONFIG_READS & set(sub[1:]):
            return False
        if broad or any(a.startswith(PIN_KEYS) for a in low):
            return True
        return False
    if head == ["update-ref"]:
        refs = [re.sub(r"/+", "/", a) for a in pos]
        return "--stdin" in sub or any(PIN_REF_WORD.match(a) for a in refs)
    if head == ["remote"]:
        if not pos or pos[0] in ("show", "get-url"):
            return False
        return broad or "origin" in pos[1:3] or any("mirror" in a for a in low)
    if head in (["fetch"], ["pull"]):
        source, refs, more = fetch_args(sub)
        maps = [a.partition("=")[2] for a in sub if a.startswith("--refmap=")]
        maps += [sub[k + 1] for k, a in enumerate(sub[:-1]) if a == "--refmap"]
        dsts = [r.partition(":")[2] for r in refs + maps if ":" in r]
        if any(covers_pin(d) for d in dsts):
            return True
        return broad and (bool(refs) or more or source not in (None, "origin"))
    if head in (["symbolic-ref"], ["replace"]):
        return broad or any(PIN_REF_WORD.match(re.sub(r"/+", "/", a)) for a in pos)
    return False


def push_self(sub, cwd, ctx):
    """Whether a git push writes into a trusted checkout's own repository:
    to . or a path whose repository is one."""
    if sub[:1] != ["push"]:
        return False
    targets, i = [], 1
    while i < len(sub):
        a = sub[i]
        i += 1
        if a == "--repo" and i < len(sub):
            targets.append(sub[i])
            i += 1
        elif a.startswith("--repo="):
            targets.append(a.partition("=")[2])
        elif a in ("-o", "--push-option", "--receive-pack", "--exec"):
            i += 1
        elif a[:1] != "-":
            targets.append(a)
            break
    for t in targets:
        if t == "." or t[:1] in "/~" or t.startswith("./") or t.startswith("../"):
            path = resolve(t, cwd)[0] if isinstance(cwd, str) else None
            gd = repo_gitdir(path) if path else None
            if gd is None and not ctx.depth or gd in skill_gitdirs(ctx):
                return True
    return False


def pin_git(sub, gargs, ctx, cwd):
    """A git command that moves a trusted checkout's pin: pin_moves(broad)
    in such a checkout -- the working directory, -C, --git-dir or
    --work-tree; on the agent's own command line also pin_moves() in one it
    cannot place, and a --global or --system config write of such a key; a
    push into such a checkout's repository; or a clone, init or worktree add
    into a trusted location."""
    what = " ".join(["git", *sub[:2]])
    pos = [a for a in sub[1:] if a[:1] != "-"]
    if sub[:1] in (["clone"], ["init"]) or sub[:2] == ["worktree", "add"]:
        words = pos[1:] if sub[0] == "worktree" else pos
        if sub[0] == "clone" and len(pos) == 1:
            words = [re.sub(r"\.git/*$", "", pos[0].rstrip("/")).rsplit("/", 1)[-1]]
        for w in words or ["."]:
            if trust_word(w, ctx, cwd):
                block("skill-pin", f"{what} {shown(w)}")
        return
    if push_self(sub, cwd, ctx):
        block("skill-pin", f"{what} into a trusted checkout's own repository")
    if {"--global", "--system"} & set(sub) and pin_moves(sub, gargs) and not ctx.depth:
        block("skill-pin", f"{what}: it sets every checkout's origin")
    places = [cwd]
    for k, a in enumerate(gargs):
        if a in ("--git-dir", "--work-tree") and k + 1 < len(gargs):
            places.append(resolve(gargs[k + 1], cwd)[0])
        elif a.startswith(("--git-dir=", "--work-tree=")):
            places.append(resolve(a.partition("=")[2], cwd)[0])
    for d in places:
        gd = repo_gitdir(d)
        if gd is not None and gd in skill_gitdirs(ctx):
            if pin_moves(sub, gargs, broad=True):
                block("skill-pin", f"{what} in {d}")
        # a script's own scratch repositories are often unplaced: there only a
        # trusted checkout refuses
        elif gd is None and not ctx.depth and pin_moves(sub, gargs):
            block("skill-pin", f"{what} in a checkout the guard cannot place")


UNPLACED = "a write the guard cannot place, in a call naming the state directory"


def state_touch(name, run, ctx, cwd, xargs=False, before=()):
    """Why a command touches the state directory, as (detail, kind), or None:
    it writes there (as placed), runs inside it, names it and writes where the
    guard cannot tell, or, in a call naming it, writes anywhere the guard cannot
    place (through what this call made too; any git, when the call sets a
    GIT_ENV variable other than written on git). A look, a copy out of it,
    git's messages and the skill's own scripts run unread (as merged, gate.sh
    writing its stamps) pass. before: the words before the command."""
    if pinned_script(name, run, ctx, cwd, STATE_WRITERS):
        return None
    if reads_only(name, run, ctx, cwd) or name in LOOKERS:
        return None
    unread = pinned_script(name, run, ctx, cwd)
    if name == "git" and ctx.state_named and git_env_other(ctx, GIT_WRITE_PLACE):
        return (f"{UNPLACED} (a GIT_ variable set in it)", "state-unplaced")
    words = git_paths(run, ctx, before) if name == "git" else write_words(name, run[1:])
    if words is not None and not xargs:
        sources = [a for a in run[1:] if a[:1] != "-" and a not in words]
        tool = "unzip" if PYTHON.fullmatch(name) else name  # python -m zipfile -e
        for w in words:
            if state_target(tool, w, ctx, cwd, sources):
                return ("a command touching the state directory", "state")
            if ctx.state_named and (unplaced(w, ctx, cwd) or made(w, ctx, cwd)):
                return (UNPLACED, "state-unplaced")
        for w in words:  # a link or directory made here may lead anywhere
            ctx.made.update(p for p in locate(w, ctx, cwd)[0] or () if p != cwd)
        return None
    if cwd and state_cwd(cwd):
        return ("a command touching the state directory", "state")
    declared = name in DECLARE
    if any(
        state_target(name, a, ctx, cwd)
        for a in run
        if not (declared and ASSIGN.match(a))
    ):
        return ("a command touching the state directory", "state")
    if ctx.state_named and not unread and (xargs or not reader(name, run)):
        return (UNPLACED, "state-unplaced")
    return None


def made(word, ctx, cwd):
    """Whether a write lands through a path this call made before it."""
    paths = locate(word, ctx, cwd)[0] or ()
    return any(
        p == m or p.startswith(m.rstrip("/") + "/") for p in paths for m in ctx.made
    )


def state_block(ctx, detail, kind="state"):
    """Refuse a write into the state directory: from a skill script read
    rather than run unread, saying why it was read."""
    if ctx.unread:
        block("stamp", f"{detail}, in {ctx.unread[-1]}", "state-unread")
    block("stamp", detail, kind)


def reads_only(name, run, ctx, cwd):
    """A look that writes no file: a read-only tool; sed without -i, and awk,
    whose program and options name no stamp or state directory; python -m
    json.tool without an output file."""
    args = run[1:]
    if name in READ_ONLY:
        return not (name == "find" and FIND_ACTS.intersection(run))
    if name in ("sed", "awk", "gawk", "mawk"):
        valued, long_valued = SED_OPTS if name == "sed" else AWK_OPTS
        opts, pos = parse_opts(args, valued, long_valued)
        flags = {k for k, _ in opts}
        if name == "sed" and flags & {"-i", "--in-place"}:
            return False
        given = flags & (SED_PROGRAM if name == "sed" else AWK_PROGRAM)
        files = set(pos[0 if given else 1 :])
        return not any(
            stamp_word(a, ctx, cwd) or state_word(a, ctx, cwd)
            for a in args
            if a not in files
        )
    if PYTHON.fullmatch(name) and args[:1] in (["-m"], ["-mjson.tool"]):
        rest = args[1:] if args[0] == "-mjson.tool" else args[2:]
        if args[0] == "-m" and args[1:2] != ["json.tool"]:
            return False
        return len(parse_opts(rest, "", ("--indent",))[1]) <= 1
    return False


# The working directory after a cd whose target the guard cannot place but
# which names the stamp directory: in_stamps() reads it as inside one.
STAMP_CWD = "/unresolved.git/target-gate"


class Dirs(str):
    """The working directory after a cd to each word of a loop: dirs holds
    them, and the string itself names no directory, so a rule that reads it as
    a path finds nothing there and refuses."""

    def __new__(cls, dirs):
        self = super().__new__(cls, "/(one of several directories)")
        self.dirs = dirs
        return self


def enter(target, ctx, cwd):
    """The directory cd/pushd/env -C moves to -- expanded from what the call
    set, Dirs for several -- or STAMP_CWD (STATE_CWD) when only the shell can
    place it and it names the stamp (state) directory."""
    new = resolve(target, cwd)[0]
    if new is None and not isinstance(cwd, Dirs):
        places = []
        for w in substitute(target, ctx, cwd) or ():
            places += locate(w, ctx, cwd)[0] or [None]  # a glob as the shell expands it
        if places and None not in places:
            if any(stamp_word(p, ctx, cwd, path=True) for p in places):
                return STAMP_CWD
            new = places[0] if len(set(places)) == 1 else Dirs(sorted(set(places)))
    if new is None and stamp_word(target, ctx, cwd):
        return STAMP_CWD
    if new is None and state_word(target, ctx, cwd):
        return STATE_CWD
    return new


def touches_stamp(name, run, outs, ctx, cwd):
    """A command that names the stamp directory, or runs inside it -- but the
    pinned target-gate.sh, a look that writes no file, and git's arguments,
    which are text (branch names, messages, grep patterns)."""
    if pinned_script(name, run, ctx, cwd, ("target-gate.sh",)):
        return False
    if all(t == "/dev/null" for t in outs) and reads_only(name, run, ctx, cwd):
        return False
    if cwd and in_stamps(cwd, ctx, cwd):
        return True
    if name == "git":
        return False
    declared = name in DECLARE
    return any(
        stamp_word(a, ctx, cwd) for a in run if not (declared and ASSIGN.match(a))
    )


# Commands that put a tree into a directory, and those of them whose tree the
# command line does not show (an archive, rsync's DIR/ contents): aimed above the
# state directory, a tree that holds it lands in its place.
EXTRACTORS = {"rsync", "tar", "bsdtar", "unzip", "cpio", "7z", "7za"}
TREE_WRITERS = EXTRACTORS | {"cp", "mv", "ln", "install"}
STATE_PARENT = Rx(r"/\.local(?:/+state)?/*$")


def state_parent(word, ctx, cwd, name="", sources=()):
    """Whether a word (or an option's value after its =) a tree writer aims at,
    placed in cwd (each directory of a loop), lies above the state directory:
    ~/.local or ~/.local/state, and the home directory itself for an archive
    or a tree named .local (or a directory's contents)."""
    names = {os.path.basename(s.rstrip("/")) for s in sources}
    whole = name in EXTRACTORS or names & {".local", ".", ".."} or "" in names
    for w in filter(None, (word, word.partition("=")[2])):
        for d in cwd.dirs if isinstance(cwd, Dirs) else [cwd]:
            for p in locate(w, ctx, d)[0] or ():
                for x in (p, p if "\0" in p else os.path.realpath(p)):
                    if STATE_PARENT.search(x) or whole and x.rstrip("/") in homes():
                        return True
    return False


FD_VAR = Rx(r"[\"']?\$\{?(\w+)\}?[\"']?")
# A descriptor bash allocates into a variable: exec {fd}>&2, {fd}>FILE.
FD_ASSIGN = Rx(r"(?<![\w$])\{(\w+)\}[<>]")


def fd_target(t, ctx, cwd):
    """Whether a >& target names a descriptor, not a file: N, -, or a variable
    holding one -- by its value in this call, or allocated by {name}>."""
    if t.isdigit() or t == "-":
        return True
    m = FD_VAR.fullmatch(t)
    if not m:
        return False
    vals = substitute(t, ctx, cwd)
    if vals:  # a value the call gives it wins over an allocation
        return all(v.isdigit() or v == "-" for v in vals)
    return m.group(1) in ctx.fd_vars


def one_command(argv, redirs, stdin, ctx, cwd, depth, lit=(None, None)):
    """Check one simple command: (the working directory after it, what it
    writes to a pipe). lit: its argv and stdin as literal-aware text."""
    ctx.seq += 1
    ctx.depth = depth
    if argv[:1] == ["coproc"]:  # it runs in the background
        ctx.bg.add(ctx.seq)
        ctx.any_bg = True
    if argv[:1] in (["for"], ["while"], ["until"], ["select"]):  # for note_write
        ctx.loops.append(ctx.seq)
    elif argv[:1] == ["done"] and ctx.loops:
        ctx.loops.pop()
    outs = [
        t
        for op, t in redirs
        if ">" in op and not (op.endswith("&") and fd_target(t, ctx, cwd))
    ]
    for t in outs:
        if stamp_word(t, ctx, cwd, path=True):
            block("stamp", "a redirection into the stamp directory")
        if state_target(">", t, ctx, cwd):
            state_block(ctx, "a redirection into the state directory")
        if harness_word(t, ctx, cwd):
            block("harness-write", f"a redirection to {shown(t)}", "harness")
        if trust_word(t, ctx, cwd):
            block("skill-pin", f"a redirection to {shown(t)}")
        if ctx.state_named and unplaced(t, ctx, cwd):
            state_block(ctx, f"{UNPLACED} (a redirection)", "state-unplaced")
        note_written(t, ctx, cwd)
        if t != "/dev/null":
            where = target_path(t, cwd)
            note_write(ctx, f"a redirection to {t}", where and (where,))
    for op, t in redirs:  # the credential rules judge the agent's own commands
        if depth == 0 and op.lstrip("0123456789") in ("<", "<>"):
            for w in braced([t], "a redirection"):
                cred_word(w, "a redirection", False, ctx, cwd)
    if depth == 0:
        env_secrets(argv)
    run, shell, env, chdir = unwrap(argv, cwd, ctx)
    before = argv[: len(argv) - len(run)]
    # A wrapper runs the printer as is; command -v only looks it up, and
    # xargs hands it names from stdin.
    wrappers = {os.path.basename(w) for w in before}
    if depth == 0 and before and "xargs" not in wrappers:
        if not ("command" in wrappers and {"-v", "-V"} & set(before)):
            for k, w in enumerate(before[1:], 1):
                if os.path.basename(w) == "env":  # one with no command dumps
                    env_secrets(argv[k:])
            if run:
                env_secrets(run)
    first = os.path.basename(run[0]) if run else ""
    reviewer_dynamic(first, argv, run, lit[0], ctx)
    dynamic = dynamic_target(first, argv, run, lit[0])
    if dynamic:  # a push anywhere in the call is refused (judge())
        ctx.dynamic.append(dynamic)
    ctx.push_word = ctx.push_word or bool({"push", "send-pack"} & set(argv))
    if not run and shell is None:
        # Assignments alone: the shell keeps them, and its children see those
        # of names already in the environment.
        for a, la in zip(argv, lit[0] or [None] * len(argv)):
            k = assign(a, la, ctx) if ASSIGN.match(a) else None
            if k and k not in CLEAN_ENV and (k in os.environ or SENSITIVE.fullmatch(k)):
                ctx.exported.append(k)
        if depth == 0:
            assignment_rules(argv)
        return cwd, None
    here = cwd if chdir is None else enter(chdir, ctx, cwd)
    if shell is not None:
        shell_pass(shell, ctx, here, depth)
        if depth == 0:
            assignment_rules(argv)
            before, own = wrapper_words(argv, shell)
            for w in braced(before, os.path.basename(before[0]) if before else ""):
                cred_word(w, os.path.basename(before[0]), False, ctx, here)
            for w in braced(own, "parallel"):
                cred_word(w, "parallel", False, ctx, here)
        return cwd, ("unknown", "a wrapper")
    lrun = (
        lit[0][len(argv) - len(run) :] if lit[0] and len(lit[0]) == len(argv) else None
    )
    if lrun and VARIABLE.search(run[0]) and not VARIABLE.search(lrun[0]):
        run = [lrun[0].translate(UNLITERAL), *run[1:]]  # a quoted or $'...' name
    name = os.path.basename(run[0])
    if VARIABLE.search(name):
        words = command_words(run[0], ctx, here, depth)
        if words is not None:  # a command held in words: judge each spelling
            # An array that appends to itself (CURL=("${CURL[@]}" -4)) spells
            # its own name first: that spelling is each other one plus what it adds.
            base = [w for w in words if w and w[0] != run[0]]
            own = [w[1:] for w in words if w and w[0] == run[0]]
            for w in base + [[*b, *o] for o in own for b in base or [[]]]:
                if w:
                    one_command([*w, *run[1:]], redirs, stdin, ctx, here, depth)
            return cwd, ("unknown", name)
        tools = {os.path.basename(h) for h in substitute(run[0], ctx, here) or ()}
        if not tools and "/" not in run[0] and starts_tool(run[1:]):
            ask(
                ctx,
                "eval-dynamic",
                f"{shown(run[0])} {shown(run[1])[:40]}: the command word is unknown",
            )
        if len(tools) == 1 and tools <= GUARDED | RUNNERS:  # held in a variable
            name = tools.pop()
            run = [name, *run[1:]]
    if name in ctx.wrappers and len(run) > 1:  # a function that runs "$@"
        one_command(run[1:], redirs, stdin, ctx, here, depth)
    note_writer(name, run, ctx, here)
    reviewer_runs(name, run, ctx, here)
    for k in shell_assigned(name, run[1:]):
        ctx.values[k] = ctx.lit_values[k] = []  # a value only the shell knows
    out = ("unknown", name)
    joined = " ".join(run)
    if name in ("cd", "pushd"):
        rest = [a for a in run[1:] if a not in ("-L", "-P", "-e", "-@")]
        new = None if rest[:1] == ["-"] else enter(rest[0] if rest else "~", ctx, cwd)
        if rest and rest[0][:1] not in "/.~$" and cdpath(ctx):
            new = None  # CDPATH may place it anywhere
        return new, None
    if name == "popd":
        return None, None
    if name == "for":
        if run[2:3] == ["in"]:
            ctx.values.setdefault(run[1], []).extend(run[3:])
            words = lrun[3:] if lrun else [None] * len(run[3:])
            ctx.lit_values.setdefault(run[1], []).extend(words)
        return cwd, None
    if depth == 0:  # before a file is read as a program
        credential_read(name, argv, run, ctx, here)
    if touches_stamp(name, run, outs, ctx, here):
        block("stamp", "a command touching the stamp directory")
    wrapped = argv[: len(argv) - len(run)]
    xargs = "xargs" in map(os.path.basename, wrapped)
    hit = harness_touch(name, run, ctx, here, wrapped)
    if hit is not None:
        block("harness-write", f"{name} {shown(hit)}", "harness")
    hit = trust_touch(name, run, ctx, here)
    if hit is not None:
        block("skill-pin", f"{name} {shown(hit)}")
    touched = state_touch(name, run, ctx, here, xargs, wrapped)
    if touched:
        state_block(ctx, *touched)
    note_writes(name, run[1:], ctx, here)
    via = "the arguments xargs adds" if xargs else ""
    if name in ("source", ".") and len(run) > 1:
        review_record(run[1], run[2:], ctx, here, via)
        incoming_record(run[1], run[2:], ctx, here, via)
    elif name not in SHELLS:
        review_record(run[0], run[1:], ctx, here, via)
        incoming_record(run[0], run[1:], ctx, here, via)
    gparts = None
    if name in DECLARE or name == "set":
        note_env(run, ctx)
        for k, a in enumerate(run[1:] if name in DECLARE else (), 1):
            if ASSIGN.match(a) and "-n" not in {
                o for o, _ in parse_opts(run[1:], "")[0]
            }:
                assign(a, lrun[k] if lrun else None, ctx)
    elif VARIABLE.search(name):
        # A path held in a variable is read; a command name, judged as a tool.
        held = substitute(run[0], ctx, here)
        if held and all("/" in h for h in held):
            scan_file(run[0], "auto", ctx, here, depth, env, run=True)
        else:
            guess(run, ctx, here, depth == 0)
    elif name in ("tea", "osc"):
        block("retired-tool", "an osc command" if name == "osc" else "a tea command")
    elif name in ("git-obs", "git", "geectl") and asks_help(run[1:]):
        pass
    elif name == "git-obs":
        tool_rules(joined, ctx, here, own=git_obs_merge(run[1:], ctx, here))
        pr_message(run[1:], lrun and lrun[1:], ctx, here)
        bot_directives("git-obs", run, (lrun, lit[1]), ctx, here)
        close_rules(run[1:], ctx, here)
        wide = " ".join([joined, *expansions(run[1:], ctx, here)])
        api_rules(wide, ctx, here, reads=git_obs_reads(run[1:]))
        comment_rules("git-obs", run, ctx, here, lrun)
    elif name == "git":
        gparts = git_command(run, ctx, here, lrun, before)
    elif name == "geectl":
        geectl_push(run, ctx, here)
        geectl_pool_submit(run, ctx, here)
        geectl_pool_pr_write(run, ctx, here)
        filed = geectl_submit_as_file(run, ctx, here)
        runs = [(run, lrun)] + ([(filed, None)] if filed else [])
        runs += geectl_pairs(run, lrun, ctx, here)
        together = [f for one, _ in runs for f in lockstep_filings(one, ctx, here)]
        geectl_prefetch([one for one, _ in runs], ctx, here)
        for one, lone in runs:
            geectl_request_args(one, ctx, here)
            geectl_arch(one, ctx, here)
            geectl_home_factory(one, ctx, here)
            geectl_change_devel(one, ctx, here)
            geectl_message(one, (lone, lit[1]), ctx, here)
            bot_directives("geectl", one, (lone, lit[1]), ctx, here)
            geectl_writes(one, ctx, here)
            geectl_target(one, ctx, here)
            geectl_link(one, ctx, here)
            geectl_cleanup(one, ctx, here)
            geectl_devel_cleanup(one, ctx, here)
            geectl_deletes(one, ctx, here)
            geectl_skips(one, ctx, here)
            comment_rules("geectl", one, ctx, here, lone)
            geectl_accept_forward(one, ctx, here)
            geectl_live(one, ctx, here)
            gate_commit(one, ctx, here)
            gate_submit(one, ctx, here)
            lockstep_rules(one, (lone, lit[1]), ctx, here, together)
    elif name in HTTP_TOOLS:
        # A URL held in a variable this call assigned is judged by its value.
        held = [
            v for k in re.findall(r"\$\{?(\w+)", joined) for v in ctx.values.get(k, ())
        ]
        text = " ".join([joined, *held, *expansions(run[1:], ctx, here)])
        write = name in HTTPIE and httpie_writes(run)
        reads = {"curl": curl_reads(run[1:]), "wget": wget_reads(run[1:])}
        api_rules(text, ctx, here, write, reads.get(name, httpie_reads(run, stdin)))
    elif name == "trap":  # its command runs in this shell when the call ends
        ops = [k for k, a in enumerate(run) if k and a not in ("--", "-p", "-l", "-P")]
        if len(ops) >= 2 and run[ops[0]] != "-":
            k = ops[0]
            for text in body_texts(
                [run[k]], lrun and lrun[k : k + 1], "trap", ctx, here
            ):
                ctx.traps.append((text, here, depth))
    elif name == "eval":
        for text in body_texts(run[1:], lrun and lrun[1:], "eval", ctx, here):
            run_text(text, "shell", ctx, here, depth)
    elif name == "find":
        find_exec(run, ctx, here, depth)
        if depth == 0:
            rm_checkouts(name, run, ctx, here)
    elif name == "rm":
        if depth == 0:  # the agent's own delete; a script's runs in its own state
            rm_checkouts(name, run, ctx, here)
    elif name in SHELLS:
        interpreter(run, "shell", stdin, env, ctx, here, depth, via)
    elif PYTHON.fullmatch(name):
        interpreter(run, "python", stdin, env, ctx, here, depth)
    elif name in ("node", "nodejs", "perl"):
        interpreter(run, name.replace("nodejs", "node"), stdin, env, ctx, here, depth)
    elif name == "sleep":
        # The call's own wait: Monitor exists to wait, a background call holds
        # nothing, and a script's backoff is the script's.
        if depth == 0 and ctx.tool != "Monitor" and not ctx.background:
            long_sleep(run, ctx, here)
    elif name in ("source", ".") and len(run) > 1:
        scan_file(run[1], "shell", ctx, here, depth)
    elif "/" in run[0]:
        scan_file(run[0], "auto", ctx, here, depth, env, run=True)
    elif name in ("echo", "printf", "cat"):
        out = output(name, run[1:], stdin)
    if depth == 0:
        credential_rules(name, argv, run, gparts, ctx, here)
    if any(op in STDOUT or op in (">&", "1>&") and t != "1" for op, t in redirs):
        out = None
    return cwd, out


def find_exec(run, ctx, cwd, depth):
    """Judge each command find runs, a match's name ({}) held in a variable,
    and the -dir ones run in a directory only find knows."""
    i = 1
    while i < len(run):
        if run[i] not in FIND_EXEC:
            i += 1
            continue
        end = next(
            (j for j in range(i + 1, len(run)) if run[j] in (";", "+")), len(run)
        )
        argv = [PLACEHOLDER.sub("$__arg", a) for a in run[i + 1 : end]]
        where = None if run[i].endswith("dir") else cwd
        if argv:
            one_command(argv, [], None, ctx, where, depth)
        i = end + 1


def function_bodies(items, ctx):
    """{item index: +1 where a function body starts, -1 after it ends}; a
    function whose body runs "$@", "$*" or "$1" as a command joins ctx.wrappers."""
    marks = {}
    for k, item in enumerate(items):
        argv = item[0] if len(item) == 2 else []
        name = argv[1] if argv[:1] == ["function"] and len(argv) > 1 else None
        if name is None and len(argv) == 1 and items[k + 1 : k + 3] == ["(", ")"]:
            name = argv[0]
        if name is None:
            continue
        depth, j = 0, k + 1
        while j < len(items):
            words = items[j][0] if len(items[j]) == 2 else []
            depth += words.count("{") - words.count("}")
            head = [w for w in words if w not in KEYWORDS][:1]
            if head and ARGS_RUN.fullmatch(head[0]):
                ctx.wrappers.add(name)
            if depth <= 0 and "}" in words:
                break
            j += 1
        marks[k + 1] = marks.get(k + 1, 0) + 1
        marks[j + 1] = marks.get(j + 1, 0) - 1
    return marks


def loop_assignments(items, lits):
    """{index of a loop's first command: the assignments its body makes, as
    (word, literal-aware word)}: a variable a loop assigns holds each of its
    values at every point of the loop, the next iteration's included."""
    starts, out = [], {}
    for k, item in enumerate(items):
        if len(item) != 2 or not item[0]:
            continue
        if item[0][0] in ("for", "while", "until", "select"):
            starts.append(k)
        elif item[0][0] == "done" and starts:
            start = starts.pop()
            found = out.setdefault(start, [])
            for j in range(start, k):
                if len(items[j]) != 2 or not items[j][0]:
                    continue
                argv, largv = items[j][0], (lits[j] or (None, None))[0]
                run = unwrap(argv)[0]
                name = os.path.basename(run[0]) if run else ""
                words = argv[: len(argv) - len(run)] if run else argv
                if name in DECLARE:
                    words = [*words, *run[1:]]
                lwords = largv and largv[: len(words)] if name not in DECLARE else None
                for n, w in enumerate(words):
                    if ASSIGN.match(w):
                        found.append((w, lwords[n] if lwords else None))
                for v in shell_assigned(name, run[1:]):
                    found.append((v + "+=", None))  # unknown
    return out


def widen(word, lword, ctx):
    """Give a variable a loop assigns every value it takes there too; one this
    call did not set before, or appended to, becomes unknown."""
    k, v = word.split("=", 1)
    known = ctx.values.get(k.rstrip("+"))
    if k.endswith("+") or not known:
        ctx.values[k.rstrip("+")] = ctx.lit_values[k.rstrip("+")] = []
        return
    ctx.values[k] = known + [v]
    ctx.lit_values[k] = (ctx.lit_values.get(k) or []) + [lword]


def shell_pass(text, ctx, cwd, depth):
    """Walk the simple commands of shell text, following cd, subshells, and
    pipes into a shell or interpreter. Returns what it writes to stdout, as
    literal-aware text: one output() per writer, in order."""
    ctx.state_named = ctx.state_named or names_state(text)  # a script's text too
    ctx.texts.append(text)
    ctx.fd_vars |= set(FD_ASSIGN.findall(text))
    reviewer_text(text, ctx)
    first = len(ctx.docs)
    body = split_heredocs(text, ctx)
    for doc, expands in ctx.docs[first:]:
        if expands:
            for inner in substitutions(doc, quotes=False)[1]:
                shell_pass(inner, ctx, cwd, depth)
    base = len(ctx.subs)
    body = shell_read(body)[0]
    lit = substitutions(body, base=base, lit=True)[0]
    body, inners = substitutions(body, base=base)
    ctx.subs += [None] * len(inners)
    ctx.sub_bodies += inners
    for k, inner in enumerate(inners):
        ctx.subs[base + k] = shell_pass(inner, ctx, cwd, depth)
    items = list(commands(arrays(tokenize(body))))
    lits = list(commands(arrays(tokenize(lit))))
    shape = [len(i) == 2 and (len(i[0]), len(i[1])) or i for i in items]
    if shape != [len(i) == 2 and (len(i[0]), len(i[1])) or i for i in lits]:
        lits = [None] * len(items)  # a literal $'...' split otherwise: all unknown
    stack, out, piped, case, pattern = [], None, None, 0, False
    writers, lpiped, joined = [], None, False
    groups, last = [], (0, -1)  # open ( and { groups; the last command or group
    loops = loop_assignments(items, lits)
    bodies = function_bodies(items, ctx)
    for k, (item, litem) in enumerate(zip(items, lits)):
        for word, lword in loops.get(k, ()):
            widen(word, lword, ctx)
        ctx.in_function += bodies.get(k, 0)
        head = [w for w in item[0] if w not in KEYWORDS][:1] if len(item) == 2 else []
        # A case clause's patterns, up to its ")", are words, not commands.
        if pattern:
            if item == ")" or head == ["esac"]:
                pattern, case = False, case - (head == ["esac"])
            continue
        if head in (["case"], ["esac"]):
            case += 1 if head == ["case"] else -1
            pattern = head == ["case"]
        elif item == ";;":
            pattern = case > 0
        elif item == "|":
            piped = out
            lpiped = writers.pop() if writers else None
            joined = True
        elif item == "&":  # every command of what it backgrounds
            ctx.any_bg = True
            ctx.bg.update(range(last[0], last[1] + 1))
        elif item == "(":
            stack.append(cwd)
            groups.append(ctx.seq + 1)
        elif item == ")":
            cwd = stack.pop() if stack else cwd
            last = (groups.pop() if groups else ctx.seq, ctx.seq)
            out = ("unknown", "a subshell")
            writers.append(out)
        else:
            argv, redirs = item
            largv, lredirs = litem or (None, None)
            stdin, piped = piped, None
            lstdin, lpiped = lpiped, None
            for k, (op, word) in enumerate(redirs):
                lword = lredirs[k][1] if lredirs else None
                if op == "<<" and word[:1] == "\x01" and word[1:].isdigit():
                    doc, expands = ctx.docs[int(word[1:])]
                    stdin, lstdin = (
                        ("text", doc),
                        ("text", doc if expands else literal(doc)),
                    )
                elif op == "<<<":
                    stdin, lstdin = ("text", word), lword and ("text", lword)
                elif op == "<":
                    stdin = lstdin = ("files", [word])
            lit = (largv, lstdin)
            before = cwd
            ctx.pipe += not joined  # a pipeline's commands share its number
            ctx.cur_pipe, joined = ctx.pipe, False
            if argv[:1] == ["{"]:
                groups.append(ctx.seq + 1)
            cwd, out = one_command(argv, redirs, stdin, ctx, cwd, depth, lit)
            closes = argv[-1:] == ["}"] and groups
            last = (groups.pop() if closes else ctx.seq, ctx.seq)
            writers.append(placed(lit_output(argv, redirs, out, lit), ctx, before))
    return [w for w in writers if w is not None]


def placed(out, ctx, cwd):
    """out with the files it names placed where the writer ran, cwd, as it
    opens them (reader_files())."""
    if not out or out[0] != "files":
        return out
    paths = [reader_files(raw, ctx, cwd) for raw in out[1]]
    if None in paths:
        return ("unknown", "a file where only the shell can place it")
    return ("files", [p for ps in paths for p in ps])


def lit_output(argv, redirs, out, lit):
    """What a command writes to stdout (out, as output() says), as
    literal-aware text: echo, printf and cat from their literal-aware words,
    a bare < FILE, as in $(<FILE), its file; None for nothing."""
    largv, lstdin = lit
    run = unwrap(argv)[0]
    if not argv and any(op == "<" for op, _ in redirs):
        return lstdin
    if (
        out is None
        or not run
        or os.path.basename(run[0]) not in ("echo", "printf", "cat")
    ):
        return out
    if largv is None or len(largv) != len(argv):
        return ("unknown", "text the guard could not read literally")
    lrun = largv[len(argv) - len(run) :]
    name, args = os.path.basename(run[0]), lrun[1:]
    if any(BRACES.search(a) for a in args):
        return ("unknown", "a brace expansion")
    if name == "printf" and args and args[0] != "-v":
        convs = PRINTF_CONV.findall(args[0])
        if any(c[1] for c in convs) or len(args) - 1 > len(convs):
            return ("unknown", "a printf width, precision or reused format")
    return output(name, args, lstdin) or ("unknown", "text")


# Credential files, as a normalised path (the file, or anything below the
# directory): tea (git-obs reads it too), osc, gh, netrc, git's two stores, osc's
# cookie jar, an MCP server's key, an SSH private key (id_*, not its .pub), the
# opencode server's password (service.json, service-<version>.json), geectl's
# kept OBS sessions, below any state directory.
CRED_PATH = Rx(
    r"/\.config/(?:tea|geectl|osc|gh)(?:/|$)|/\.local/state/osc(?:/|$)"
    r"|/\.local/state/opencode/service[^/]*\.json$"
    r"|/geectl/session-cookies(?:/|$)"
    r"|/\.(?:netrc|oscrc|git-credentials|config/git/credentials)$"
    r"|/\.config/mcp-[^/]*/api-key$"
    r"|/\.ssh/id_[^/.]*$"
    r"|^/proc/(?:self|thread-self|\d+)(?:/task/\d+)?/environ$"
)
# geectl's logins come from its environment: the secrets, and the variables
# that name a file holding one (or the Gitea SSH key).
GEECTL_SECRET = (
    r"GEECTL_(?:OBS_(?:PASSWORD|APIKEY)|GITEA_(?:TOKEN|SSH_KEY)|SCM_TOKEN)\w*"
)
GEECTL_FILE_VAR = Rx(
    r"GEECTL_(?:(?:OBS_(?:PASSWORD|APIKEY)|GITEA_TOKEN|SCM_TOKEN)_FILE|GITEA_SSH_KEY)\w*"
)
SECRET_VAR = Rx(GEECTL_SECRET)
# ${NAME:+word} and ${NAME+word} print word, not the value.
SECRET_REF = Rx(rf"\$(?:\{{{GEECTL_SECRET}(?!\w)(?!:?\+)\}}?|{GEECTL_SECRET}(?!\w))")
# The same as a word spells them, for a path the guard cannot place.
CRED_WORD = Rx(
    r"(?<![\w.\\-])\.(?:config\}?/+(?:tea|geectl|osc|gh|git/+credentials|mcp-[^/]*/+api-key)"
    r"|local/+state/+osc|local/+state/+opencode/+service[\w.-]*\.json|netrc|oscrc"
    r"|git-credentials|ssh/+id_[\w-]+)(?![\w.-])"
    r"|\$\{?XDG_CONFIG_HOME\}?/+(?:tea|geectl|osc|gh|git/+credentials)(?![\w.-])"
    r"|\$\{?XDG_STATE_HOME\}?/+opencode/+service[\w.-]*\.json(?![\w.-])"
    r"|(?<![\w.-])geectl/+session-cookies(?![\w.-])"
    r"|/proc/+[^/\s]+(?:/+task/+[^/\s]+)?/+environ(?![\w.-])"
    rf"|\$(?:\{{{GEECTL_FILE_VAR.pattern}(?!\w)(?!:?\+)\}}?"
    rf"|{GEECTL_FILE_VAR.pattern}(?!\w))"
)
# The same below $HOME, for a recursive read of a directory above them.
CRED_ROOTS = (
    "/.config/tea",
    "/.config/geectl",
    "/.config/osc",
    "/.config/gh",
    "/.local/state/osc",
)
CRED_ROOTS += ("/.netrc", "/.oscrc", "/.git-credentials", "/.config/git/credentials")
CRED_ROOTS += ("/.config/mcp-", "/.ssh/id_", "/.local/state/opencode/service")
CRED_ROOTS += ("/.local/state/geectl/session-cookies",)
# Names that are credential files wherever they sit.
CRED_NAMES = {"oscrc", "cookiejar"}
# Commands that look at a file without reading it; commands that read a tree.
NO_READ = {"ls", "stat", "test", "[", "[[", "mkdir", "rmdir", "touch", "chmod"}
NO_READ |= {"chown", "readlink", "realpath", "dirname", "basename", "du"}
RECURSIVE = {"grep", "egrep", "fgrep", "rgrep", "zgrep", "ugrep", "rg", "ag", "ack"}
RECURSIVE |= {"cp", "scp", "rsync", "tar", "bsdtar", "zip", "7z", "7za", "diff", "find"}
# A search pattern and a sed or awk program are text, not a file. Per tool: the
# short and long options that take a value, and those that give the pattern
# (a -f FILE is still read).
SEARCH = {"egrep": "grep", "fgrep": "grep", "rgrep": "grep", "zgrep": "grep"}
SEARCH.update({"ugrep": "grep", "ag": "rg", "ack": "rg", "gawk": "awk", "mawk": "awk"})
GREP_GIVEN = {"-e", "-f", "--regexp", "--file"}
PATTERN_OPTS = {
    "grep": (
        "efmABCdD",
        ("--regexp", "--file", "--max-count", "--after-context", "--before-context",
         "--context", "--directories", "--devices", "--include", "--exclude",
         "--exclude-dir", "--exclude-from", "--label"),
        GREP_GIVEN,
    ),
    "rg": (
        "ABCEefgjMmrTtd",
        ("--regexp", "--file", "--glob", "--iglob", "--type", "--type-not",
         "--max-count", "--after-context", "--before-context", "--context",
         "--encoding", "--replace", "--threads", "--max-depth", "--max-columns"),
        GREP_GIVEN,
    ),
    "sed": (*SED_OPTS, SED_PROGRAM),
    "awk": (*AWK_OPTS, AWK_PROGRAM),
}  # fmt: skip
# A grep that prints one build-* setting of an INI file (the skill's scripts
# read build-root from oscrc so): flags that cannot widen the output, and a
# pattern anchored to the key.
KEY_GREP_FLAGS = tuple("ehHsEFGiq")
KEY_GREP_LONG = {"--no-filename", "--with-filename", "--no-messages", "--quiet"}
KEY_GREP_LONG |= {"--extended-regexp", "--fixed-strings", "--basic-regexp"}
KEY_GREP_LONG |= {"--ignore-case", "--silent", "--regexp"}
SPACES = r"(?:\\s\*|\[\[:space:\]\]\*| \*)?"
KEY_LINE = Rx(rf"\^{SPACES}build-[\w-]+{SPACES}=")
# git's and ssh's askpass program: set by a variable or git config, or named
# by the variable.
ASKPASS_SET = Rx(r"(?:GIT|SSH)_ASKPASS\+?=|\w+\+?=.*(?i:core\.askpass)")
ASKPASS_REF = Rx(r"\$\{?(?:GIT|SSH)_ASKPASS\b")
# The tools' own secret printers: gh auth and tea login subcommands.
SECRET_GH = {"token", "status", "git-credential"}
SECRET_TEA = {"helper", "git-credential", "edit", "e"}
TEA_VALUED = {"-l", "--login", "-r", "--repo", "-R", "--remote", "-o", "--output"}
# Header names that carry a credential, a URL's userinfo, wget's password
# options.
AUTH_HEADER = Rx(
    r"(?i)(?<![\w-])((?:proxy-)?authorization|private-token|cookie"
    r"|x-[\w-]*(?:token|api-?key|auth)[\w-]*|api-?key)\s*:(?!=)"
)
USERINFO = Rx(r"://[^/\s:@\"'`]*:[^/\s@\"'`]*@|://[\w-]{20,}@")
WGET_SECRETS = ("--password", "--http-password", "--http-passwd", "--proxy-password")
WGET_SECRETS += ("--proxy-passwd", "--ftp-password", "--ftp-passwd")
# The OBS API: api.opensuse.org, and these first path segments on
# build.opensuse.org (its web pages are no API). Gitea's: src.opensuse.org/api.
OBS_ROOTS = r"source|build|published|request(?!/+show\b)|search|person|group"
OBS_ROOTS += r"|statistics|status|public|trigger|staging|worker|architectures"
OBS_ROOTS += r"|distributions|attribute|comments|configuration|issue_trackers|about"
API_HOSTS = (
    r"api\.opensuse\.org\.?(?::\d+)?(?![\w.-])"
    rf"|build\.opensuse\.org\.?(?::\d+)?/+(?:{OBS_ROOTS})(?![\w-])"
    r"|src\.opensuse\.org\.?(?::\d+)?/+api(?![\w-])"
)
# One in a command-line word, with or without its scheme.
# The userinfo stops at = and (: each is a start of its own, and a run of them
# rescanned from every one was quadratic (100 kB took 50 s).
API_WORD = Rx(rf"(?i)(?:^|(?<=[\s\"'`=(@])|://)(?:[^\s/\"'`@=(]*@)?(?:{API_HOSTS})")


def homes():
    home = os.path.expanduser("~")
    return {home.rstrip("/"), os.path.realpath(home).rstrip("/")} - {""}


def tilde(path):
    """path with the home directory spelled ~."""
    for home in homes():
        if path == home or path.startswith(home + "/"):
            return "~" + path[len(home) :]
    return path


def above_creds(path):
    """Whether a recursive read of path reaches a credential file."""
    if re.fullmatch(r".*/\.config/mcp-[^/]*/?", path):
        return True
    top = path.rstrip("/") + "/"
    state = os.environ.get("XDG_STATE_HOME")
    if state and f"{os.path.normpath(state)}/geectl/session-cookies".startswith(top):
        return True
    return any((h + r).startswith(top) for h in homes() for r in CRED_ROOTS)


def braced(words, what):
    """words as bash's brace expansion leaves them (braces()); one it cannot
    enumerate is refused. Bash expands braces before quote removal, so a quoted
    space inside one alternative does not stop the others from being judged."""
    out = []
    for w in words:
        alts = braces(w)
        if alts is None:
            block(
                "credential-read",
                f"{what} reads {shown(w)[:80]}, a brace expansion past 64 words or 1 KB "
                '(pass a long text as "$(cat FILE)", FILE written in an earlier call)',
            )
        out += alts
    return out


def wrapper_words(argv, shell):
    """The words of a command that runs shell text (unwrap()) other than that
    text and assignments: (the wrappers before it, with their options; GNU
    parallel's own options, and what follows its :::, ::::, :::+ or ::::+ --
    inputs, or files of them)."""
    k = next((i for i, w in enumerate(argv) if os.path.basename(w) == "parallel"), None)
    if k is None:
        n, t = -1, len(argv)
        while t > 0 and n < len(shell):
            t -= 1
            n += len(argv[t]) + 1
        k = t if n == len(shell) and " ".join(argv[t:]) == shell else len(argv)
        return [w for w in argv[:k] if not ASSIGN.match(w)], []
    j = k + 1
    while j < len(argv) and argv[j].startswith("-") and argv[j] != "-":
        if argv[j] == "--":
            j += 1
            break
        j += 2 if argv[j] in PARALLEL_VALUED else 1
    rest = argv[j:]
    end = next((i for i, a in enumerate(rest) if a.startswith(":::")), len(rest))
    inputs = [a for a in rest[end:] if not a.startswith(":::")]
    return [w for w in argv[:k] if not ASSIGN.match(w)], argv[k + 1 : j] + inputs


def env_cred_files():
    """The files geectl's login variables in this environment name."""
    return {
        os.path.realpath(os.path.expanduser(v))
        for k, v in os.environ.items()
        if v and GEECTL_FILE_VAR.fullmatch(k)
    }


def env_secrets(argv):
    """The agent printing geectl's logins from its environment: the whole
    environment (env or printenv with no command or name, export, declare or
    readonly listing, a bare set), or a login variable through printenv,
    declare -p, echo or printf."""
    i = 0
    while i < len(argv) and ASSIGN.match(argv[i]):
        i += 1
    words = argv[i:]
    name = os.path.basename(words[0]) if words else ""
    args = words[1:]
    ops = [a for a in args if a[:1] != "-" or a == "-"]
    flags = "".join(a[1:] for a in args if a[:1] == "-" and a[1:2] != "-")
    dump = False
    if name == "env":
        j = 0
        while j < len(args):
            a = args[j]
            if a in ("-S", "--split-string") or a.startswith(("-S", "--split-string=")):
                return  # runs the command its string holds
            if a == "--":
                j += 1
                break
            if a in ("-u", "--unset", "-C", "--chdir", "-P"):
                j += 2
            elif a[:1] == "-" or ASSIGN.match(a):
                j += 1
            else:
                break
        dump = j >= len(args)
    elif name == "printenv":
        dump = not ops
        for v in ops:
            if SECRET_VAR.fullmatch(v):
                block("credential-read", f"printenv {v}")
    elif name == "export":
        dump = not ops and "f" not in flags
    elif name in ("declare", "typeset", "readonly"):
        dump = not ops and not set(flags) & set("fF")
        for v in ops if "p" in flags else ():
            if SECRET_VAR.fullmatch(v):
                block("credential-read", f"{name} -p {v}")
    elif name == "set":
        dump = not args
    elif name in ("echo", "printf"):
        for a in args:
            m = SECRET_REF.search(a)
            if m:
                block("credential-read", f"{name} prints {m.group(0)}")
    if dump:
        block(
            "credential-read",
            f"{' '.join([name, *args])} prints the environment, geectl's logins with it",
        )


def cred_word(word, what, deep, ctx, cwd):
    """Refuse a word that names a credential file: placed in cwd (each
    directory of a loop) through this call's values, globs, dot segments and
    symlinks, or as written when it cannot be placed; deep (a recursive
    reader), a directory above one; or the askpass variables. A word with a
    space is text, a file that does not exist is not read; an option's value
    follows its "=", and curl's @FILE its "@"."""
    if re.search(r"\s", word):
        return
    if ASKPASS_REF.search(word):
        block("askpass", f"{what} runs or reads the askpass program {shown(word)}")
    parts = [word, word.partition("=")[2], word[1:] if word[:1] == "@" else ""]
    for p in filter(None, parts):
        for d in cwd.dirs if isinstance(cwd, Dirs) else [cwd]:
            paths, why = ([], None) if p[:1] == "-" else locate(p, ctx, d)
            if paths is None and why and os.path.basename(p) in CRED_NAMES:
                block("credential-read", f"{what} reads {p} ({why})")
            for path in filter(os.path.lexists, paths or ()):
                if os.path.realpath(path) in env_cred_files():
                    block(
                        "credential-read", f"{what} reads {tilde(path)}, a geectl login"
                    )
                for x in (path, os.path.realpath(path)):
                    if CRED_PATH.search(x):
                        block("credential-read", f"{what} reads {tilde(x)}")
                    if deep and above_creds(x):
                        block(
                            "credential-read",
                            f"{what} reaches the credential files under {tilde(x)}",
                        )
        if CRED_WORD.search(p):
            block("credential-read", f"{what} reads {shown(p)}")


def cred_operands(name, run):
    """The words of a command that may name a file it reads: all but a search
    tool's pattern, sed's or awk's program, and git-obs's own config
    file, which the tool reads itself. A recursive search with no operand
    reads the working directory."""
    base = SEARCH.get(name, name)
    if base in PATTERN_OPTS:
        valued, long_valued, given = PATTERN_OPTS[base]
        opts, pos = parse_opts(run[1:], valued, long_valued)
        keys = {k for k, _ in opts}
        files = [v for k, v in opts if k in ("-f", "--file")]
        pos = pos if keys & given else pos[1:]
        deep = base == "rg" or name == "rgrep" or keys & {"-r", "-R", "--recursive"}
        deep = deep or "--dereference-recursive" in keys
        deep = deep or "recurse" in [v for k, v in opts if k in ("-d", "--directories")]
        if base in ("grep", "rg") and deep and not pos and not files:
            pos = ["."]
        return [*files, *pos]
    if name != "git-obs":
        return run[1:]
    opt, own, names = ("--gitea-config", r"/\.config/tea/", list(GIT_OBS_LONG))
    out, i = [], 1
    while i < len(run):
        k, eq, v = long_prefix(run[i], names).partition("=")
        if k == opt and not eq and i + 1 < len(run) and re.search(own, run[i + 1]):
            i += 2
            continue
        if not (k == opt and eq and re.search(own, v)):
            out.append(run[i])
        i += 1
    return out


def key_grep(name, args):
    """Whether a grep prints only a build-* setting's lines (KEY_LINE)."""
    if name not in ("grep", "egrep"):
        return False
    opts, pos = parse_opts(args, "e", ("--regexp",))
    if any(k not in KEY_GREP_LONG and k[1:] not in KEY_GREP_FLAGS for k, _ in opts):
        return False
    pats = [v for k, v in opts if k in ("-e", "--regexp")] or pos[:1]
    return bool(pats) and all(KEY_LINE.fullmatch(p) for p in pats)


def credential_read(name, argv, run, ctx, cwd):
    """A command that reads a credential file (cred_word): through a wrapper's
    own words (xargs -a FILE), or its own, unless it only looks (NO_READ, find
    without an action) or prints only a build-* setting (key_grep). Its
    words are judged as bash's brace expansion leaves them."""
    wrapped = [w for w in argv[: len(argv) - len(run)] if not ASSIGN.match(w)]
    wrapped = braced(wrapped, name)
    for w in wrapped:
        cred_word(w, os.path.basename(wrapped[0]), False, ctx, cwd)
    if name in NO_READ and "{" not in run[0]:
        return
    run = braced(run, name)
    if not run:
        return
    name = os.path.basename(run[0])
    if name in NO_READ or name == "find" and not FIND_ACTS.intersection(run):
        return
    if key_grep(name, run[1:]):
        return
    path = run[:1] if "/" in run[0] or VARIABLE.search(run[0]) else []
    for w in path + cred_operands(name, run):
        cred_word(w, name, name in RECURSIVE, ctx, cwd)


def assignment_rules(words):
    """Assignments that hand git or ssh an askpass program."""
    for w in words:
        if ASSIGN.match(w) and ASKPASS_SET.match(w):
            block("askpass", "setting " + w.split("=", 1)[0].rstrip("+"))


def tea_words(args):
    """tea's subcommand words, past its options and their values."""
    out, i = [], 0
    while i < len(args):
        a = args[i]
        i += 1
        if a[:1] != "-":
            out.append(a)
        elif a in TEA_VALUED:
            i += 1
    return out


def secret_rules(name, run, ctx, cwd):
    """The tools' own secret printers: gh auth token|status|git-credential,
    tea login(s) helper|git-credential|edit|e, git-obs login list and
    gitcredentials-helper, a git-credential-* helper's get, secret-tool
    lookup|search, and geectl's (geectl_secret)."""
    args = run[1:]
    pos = [a for a in args if a[:1] != "-"]
    if name == "gh" and pos[:1] == ["auth"] and pos[1:2] and pos[1] in SECRET_GH:
        block("secret-gh", "gh auth " + pos[1])
    if name == "tea":
        words = tea_words([TEA_LONG.sub("--", a) for a in args])
        if words[:1] in (["login"], ["logins"]) and words[1:2]:
            if words[1] in SECRET_TEA:
                block("secret-tea", " ".join(["tea", *words[:2]]))
    if name == "git-obs":
        git_obs_secret(args)
    if name.startswith("git-credential-") and "get" in pos:
        block("secret-git", name + " get")
    if name == "secret-tool" and pos[:1] in (["lookup"], ["search"]):
        block("secret-tool", "secret-tool " + pos[0])
    if name == "geectl":
        geectl_secret(run, ctx, cwd)


def auth_rules(what, args, text):
    """A credential on the command line of an HTTP tool or git-obs
    api: a URL's userinfo, a header that carries one, a user:password or
    bearer token option, a wget password option."""
    if USERINFO.search(text):
        block("auth-url", f"{what} with a password in a URL")
    m = AUTH_HEADER.search(text)
    if m:
        block("auth-header", f"{what} with a credential header ({m.group(1)})")
    if what == "curl":
        users = ("--user", "--proxy-user", "--oauth2-bearer")
        for k, v in parse_opts(args, CURL_VALUED, users)[0]:
            if k in ("-u", "-U", "--user", "--proxy-user") and ":" in v:
                block("auth-user", f"curl {k} with a password")
            if k == "--oauth2-bearer":
                block("auth-user", "curl --oauth2-bearer")
    if what in HTTPIE:
        opts = dict(parse_opts(args, "aA", ("--auth", "--auth-type"))[0])
        auth = opts.get("-a", opts.get("--auth"))
        bearer = opts.get("-A", opts.get("--auth-type")) == "bearer"
        if auth is not None and (bearer or ":" in auth):
            block("auth-user", f"{what} -a with a {'secret' if bearer else 'password'}")
    if what == "wget":
        for a in args:
            k = a.partition("=")[0]
            if k[:3] == "--p" or k[:4] in ("--ht", "--ft"):
                if any(w.startswith(k) for w in WGET_SECRETS):
                    block("auth-user", "wget " + k)


def api_shown(m):
    return re.sub(r"^.*?(?=(?:api|build|src)\.opensuse\.org)", "", m.group(0).lower())


def direct_api(what, text):
    """HTTP to the OBS or Gitea API past geectl and git-obs, which hold the login."""
    m = API_WORD.search(norm_urls(text))
    if m:
        block("api-direct", f"{what} to {api_shown(m)}")


def credential_rules(name, argv, run, gparts, ctx, cwd):
    """The credential rules for a command the agent runs, after the pool rules:
    askpass assignments, the tools' secret printers, a credential
    on an HTTP tool's or git-obs api's command line, and HTTP to the
    OBS or Gitea API past geectl and git-obs. gparts: git's options and
    subcommand, as git_command() parsed them."""
    assignment_rules(argv[: len(argv) - len(run)])
    assignment_rules(run[1:] if name in DECLARE else ())
    if VARIABLE.search(name):
        return  # guess() judged it
    if name in ("git-obs", "git", "geectl") and asks_help(run[1:]):
        return
    secret_rules(name, run, ctx, cwd)
    if gparts:
        git_secrets(run, *gparts, ctx, cwd)
    args = run[1:]
    held = [
        v
        for k in re.findall(r"\$\{?(\w+)", " ".join(run))
        for v in ctx.values.get(k, ())
    ]
    text = " ".join([*run, *held, *expansions(args, ctx, cwd)])
    if name in HTTP_TOOLS:
        auth_rules(name, args, text)
        direct_api(name, text)
    if name == "git-obs" and git_obs_rest(args)[:1] == ["api"]:
        auth_rules("git-obs api", args, text)


def check_write(path, content, ctx):
    if STAMP.search(path.replace(os.sep, "/")):
        block("stamp-write", f"a write to {path}", "stamp")
    placed = os.path.join(ctx.cwd or "/", os.path.expanduser(path))
    if STATE_WORD.search(path) or state_path(os.path.normpath(placed)):
        block("stamp-write", f"a write to {path}", "state")
    if in_harness(os.path.normpath(placed)):
        block("harness-write", f"a write to {path}", "harness")
    if in_trust_root(os.path.normpath(placed)) or pin_file(placed, ctx):
        block("skill-pin", f"a write to {path}")
    # Docs quote the wrong forms on purpose; scripts are where a POST hides.
    if not path.lower().endswith(DOCS):
        lines = "\n".join(code_lines(content))
        for ln in lines.split("\n"):
            m = GEETL_PR_ACT.search(ln)
            if m:
                noun, verb = geectl_act(m)
                block(
                    "merge-geectl",
                    f"a script running a geectl "
                    f"{'PR' if noun == 'pull-request' else noun} {verb}",
                    "merge" if verb in ("merge", "approve") else "act-geectl",
                )
            if geectl_pool_create(ln, ctx, ctx.cwd):
                block("create-geectl", "a script running a geectl PR submit on pool")
            verb = geectl_pool_write(ln)
            if verb:
                block("create-geectl", f"a script running a geectl PR {verb} on pool")
        lines = norm_urls(lines)
        if (
            DO_MERGE.search(lines)
            or MERGE_URL.search(lines)
            and (pool_or_unknown(lines, ctx, ctx.cwd) or not code_reads(lines))
        ):
            block("merge-api", "a script merging a PR")
        if REQUEST_CREATE.search(lines):
            block("request-api", "a script creating a request through the API")
        if PULLS_REF.search(lines) and writes(lines):
            if pool_or_unknown(lines, ctx, ctx.cwd):
                block("create-api", "a script writing to pool pulls")


def judge(ev):
    """Why one tool-call event is refused, or None when it is allowed; an
    Asked when it is allowed only on the user's go. Anything it raises
    refuses the call too: the caller fails closed."""
    inp = ev.get("tool_input") if isinstance(ev, dict) else None
    if not isinstance(inp, dict):
        return None
    cwd = ev.get("cwd") if isinstance(ev.get("cwd"), str) and ev.get("cwd") else None
    ctx = Ctx(cwd, ev.get("tool_name"), inp.get("run_in_background") is True)
    if isinstance(ev.get("agent_type"), str) and ev["agent_type"]:
        ctx.agent = ev["agent_type"]
    try:
        if isinstance(inp.get("command"), str):
            ctx.command = inp["command"]
            ctx.state_named = names_state(ctx.command)
            shell_pass(inp["command"], ctx, cwd, 0)
            while ctx.traps:  # a trap's command runs last, after every write
                text, here, depth = ctx.traps.pop(0)
                ctx.loops = []
                run_text(text, "shell", ctx, here, depth)
            push_dynamic(ctx)
        elif isinstance(inp.get("file_path"), str):
            body = inp.get("content", inp.get("new_string"))
            check_write(inp["file_path"], body if isinstance(body, str) else "", ctx)
        gate_writers(ctx)
    except Blocked as b:
        return str(b)
    if ctx.asks:
        return Asked("pr-guard: " + " · ".join(ctx.asks))
    return None
