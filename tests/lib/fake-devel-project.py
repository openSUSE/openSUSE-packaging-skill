#!/usr/bin/env python3
"""`geectl remote devel-project PKG --format json` for openSUSE:Factory, as
geectl 0.3.6 answers it, for the suites' fake geectl.

  fake-devel-project.py PKG META INDEX

META is the fixture of Factory's package meta (JSON; missing: the package
is absent; "@ERR": the read fails), INDEX the fixture of Factory's git index
pkgs/_meta/devel_packages (missing: a 404; "@ERR" or "@500": a server error).
The meta's devel answers first; a meta with none falls back to the index,
whose failed, empty or garbled read fails the call, never "no devel".
"""

import json
import os
import sys


def fail(code, context, rc):
    msg = {
        "not_found": "the requested resource does not exist",
        "server_error": "the server returned an error",
    }[code]
    sys.stderr.write(
        json.dumps({"error": {"code": code, "context": context, "message": msg}}) + "\n"
    )
    sys.exit(rc)


def answer(pkg, project, package, source):
    print(
        json.dumps(
            {
                "devel_package": package,
                "devel_project": project,
                "package": pkg,
                "project": "openSUSE:Factory",
                "source": source,
            }
        )
    )
    sys.exit(0)


pkg, meta_f, index_f = sys.argv[1:4]
if not os.path.exists(meta_f):
    answer(pkg, None, None, None)
text = open(meta_f).read()
if text.strip().startswith("@"):
    fail("server_error", "500 Internal Server Error", 6)
devel = json.loads(text).get("devel")
if devel:
    answer(pkg, devel.get("project"), devel.get("package"), "obs-meta")
if not os.path.exists(index_f):
    fail("not_found", "404 Not Found", 3)
body = open(index_f).read()
if body.strip().startswith("@"):
    fail("server_error", "500 Internal Server Error", 6)
if not body.strip():
    fail("server_error", "empty devel_packages index", 6)
index = {}
for n, line in enumerate(body.splitlines(), 1):
    f = line.split()
    if len(f) not in (1, 2) or f[0] in index:
        fail("server_error", "unexpected devel_packages line %d: %r" % (n, line), 6)
    index[f[0]] = f[1] if len(f) == 2 else None
if index.get(pkg):
    answer(pkg, index[pkg], pkg, "devel-packages")
answer(pkg, None, None, None)
