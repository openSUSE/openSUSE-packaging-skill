#!/bin/bash
# test-memory-prune.sh — proves contrib/container/memory-prune drops old batch
# entities and unkept prefixes with the relations naming them, keeps the rest,
# writes nothing without --write, backs the graph up before writing, and stops
# on a line that is not an entity or relation.
# Exit 0 = all assertions hold. Run from anywhere; paths are self-relative.
# shellcheck disable=SC2015  # `cond && pass ... || fail ...` is this suite's assertion idiom
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
MP="$HERE/../contrib/container/memory-prune"
fails=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; fails=$((fails+1)); }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
G="$W/m/memory.jsonl"; mkdir -p "$W/m"
cp "$HERE/fixtures/memory-prune/graph.jsonl" "$G"
cp "$G" "$W/orig"
names() { python3 -I "$HERE/fixtures/memory-prune/names.py" "$1"; }

out=$(python3 -I "$MP" "$G" --batches-before 2026-06-01 --keep-prefix obs --keep-prefix devel:tools 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q 'would prune .*: 3 of 7 entities (2 batches before 2026-06-01, 1 other prefixes), 1 of 2 relations' <<<"$out" \
  && cmp -s "$G" "$W/orig" && pass "without --write it reports and writes nothing" || fail "dry run: rc=$rc $out"

out=$(MEMORY_FILE_PATH="$G" python3 -I "$MP" --batches-before 2026-06-01 --keep-prefix obs --keep-prefix devel:tools --write 2>&1); rc=$?
got=$(names "$G")
[ "$rc" = 0 ] && [ "$got" = "devel:tools/bar obs/batch-2099-01-01 obs/foo obs/foo>devel:tools/bar plain" ] && grep -q '^written; backup: ' <<<"$out" \
  && pass "old batches and unkept prefixes go with their relations; new batches, kept prefixes and plain names stay" \
  || fail "write: rc=$rc got=$got $out"
bak=$(find "$W/m" -name 'memory.jsonl.bak-*')
[ -n "$bak" ] && cmp -s "$bak" "$W/orig" && [ "$(find "$W/m" -mindepth 1 | wc -l)" = 2 ] \
  && pass "the graph is backed up beside it first, no temporary file left" || fail "backup: $(find "$W/m")"

rm -f "$W/m"/*; cp "$W/orig" "$G"; printf 'not json\n' >> "$G"; cp "$G" "$W/bad"
out=$(python3 -I "$MP" "$G" --batches-before 2026-06-01 --write 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q 'not an entity or relation; nothing written' <<<"$out" && cmp -s "$G" "$W/bad" \
  && [ "$(find "$W/m" -mindepth 1 | wc -l)" = 1 ] \
  && pass "a line it cannot read stops it, the graph untouched and no backup" || fail "bad line: rc=$rc $out"

if [ "$(id -u)" != 0 ]; then
  rm -f "$W/m"/*; cp "$W/orig" "$G"; chmod 555 "$W/m"
  out=$(python3 -I "$MP" "$G" --batches-before 2026-06-01 --write 2>&1); rc=$?; chmod 755 "$W/m"
  [ "$rc" = 1 ] && grep -q 'write failed .*as it was' <<<"$out" && ! grep -q '^written' <<<"$out" && cmp -s "$G" "$W/orig" \
    && [ "$(find "$W/m" -mindepth 1 | wc -l)" = 1 ] \
    && pass "a write it cannot make leaves the graph as it was and says so" || fail "write failure: rc=$rc $out"
fi

out=$(python3 -I "$MP" "$W/orig" --prefixes); rc=$?
[ "$rc" = 0 ] && grep -qE '^ +3 obs$' <<<"$out" && grep -qE '^ +1 \(no prefix\)$' <<<"$out" \
  && pass "--prefixes counts the entities per first part" || fail "prefixes: $out"

# Only an entity's own name part makes it a batch; a raw U+2028 inside a string is
# one line, not two; a symlinked graph stays a symlink.
mkdir -p "$W/d"; D="$W/d/real.jsonl"; ln -s real.jsonl "$W/d/link.jsonl"
python3 -I -c 'import json, sys
rows = [{"type": "entity", "name": "obs/pkg/update-2020-01-01-notes", "entityType": "note", "observations": ["a\u2028b"]},
        {"type": "entity", "name": "obs/batch-2020-01-01", "entityType": "batch", "observations": []}]
open(sys.argv[1], "w", encoding="utf-8").write("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))' "$D"
out=$(python3 -I "$MP" "$W/d/link.jsonl" --batches-before 2026-06-01 --write 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(names "$D")" = "obs/pkg/update-2020-01-01-notes" ] && [ -L "$W/d/link.jsonl" ] \
  && pass "a deeper note is no batch, U+2028 stays in its line, the symlink's target is pruned" \
  || fail "name parts/U+2028/symlink: rc=$rc got=$(names "$D") $out"
printf '\xff\n' > "$W/d/bin.jsonl"
out=$(python3 -I "$MP" "$W/d/bin.jsonl" 2>&1); rc=$?
[ "$rc" = 1 ] && ! grep -q Traceback <<<"$out" && pass "a file that is not UTF-8 is refused without a traceback" \
  || fail "non-UTF-8: rc=$rc $out"

out=$(env -u MEMORY_FILE_PATH python3 -I "$MP" 2>&1); rc=$?
[ "$rc" = 2 ] && pass "no file and no MEMORY_FILE_PATH is a usage error" || fail "no file: rc=$rc $out"

[ $fails -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
