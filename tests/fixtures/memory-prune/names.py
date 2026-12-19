"""Print a memory graph's entity names and from>to relations, sorted, on one line."""

import json
import sys

out = []
for line in open(sys.argv[1], encoding="utf-8"):
    if line.strip():
        r = json.loads(line)
        out.append(r["name"] if r["type"] == "entity" else f"{r['from']}>{r['to']}")
print(" ".join(sorted(out)))
