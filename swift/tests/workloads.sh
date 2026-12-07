#!/bin/bash
set -euo pipefail
CLI=$1
"$CLI" status --seconds 1 --json | python3 -c '
import json, sys
status = json.load(sys.stdin)
assert status["schemaVersion"] == 1
cores = status["cores"]
assert cores and len({core["id"] for core in cores}) == len(cores)
assert all(0 <= core["loadPercent"] <= 100 for core in cores)
assert any(core["tier"] for core in cores)
'
TMP=$(mktemp -d)
PID=
PID2=
PARENT=
cleanup() {
  for pid in "$PID" "$PID2" "$PARENT"; do
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  done
  rm -rf "$TMP"
}
trap cleanup EXIT
mkdir -p "$TMP/Fixture.app/Contents/MacOS"
clang -x c -o "$TMP/Fixture.app/Contents/MacOS/coresor-fixture" - <<'C'
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc > 1) {
        int child = fork();
        if (child < 0) return 1;
        if (child == 0) {
            sleep(2);
            return 0;
        }
        waitpid(child, 0, 0);
    }
    while (1) { rand(); }
}
C
codesign --force --sign - "$TMP/Fixture.app/Contents/MacOS/coresor-fixture"
"$TMP/Fixture.app/Contents/MacOS/coresor-fixture" >/dev/null &
PID=$!
"$CLI" top --sort cpu --name coresor-fixture --limit 1 --seconds 1 --json > "$TMP/top.json"
"$CLI" inspect --name coresor-fixture --seconds 1 --json > "$TMP/name.json"
"$CLI" watch --app Fixture --seconds 2 --jsonl > "$TMP/capture.jsonl"
"$CLI" compare "$TMP/capture.jsonl" "$TMP/capture.jsonl" --before-units 10 --after-units 10 --json > "$TMP/compare.json"
head -n 1 "$TMP/capture.jsonl" > "$TMP/incomplete.jsonl"
if "$CLI" compare "$TMP/incomplete.jsonl" "$TMP/capture.jsonl" --json > "$TMP/incomplete.json"; then
  echo "Truncated capture unexpectedly accepted" >&2
  exit 1
fi
"$TMP/Fixture.app/Contents/MacOS/coresor-fixture" >/dev/null &
PID2=$!
if "$CLI" inspect --name coresor-fixture --seconds 1 --json > "$TMP/ambiguous.json"; then
  echo "Ambiguous process name unexpectedly accepted" >&2
  exit 1
fi
"$TMP/Fixture.app/Contents/MacOS/coresor-fixture" helper >/dev/null &
PARENT=$!
"$CLI" watch --pid "$PARENT" --seconds 3 --jsonl > "$TMP/tree.jsonl"
"$CLI" compare "$TMP/tree.jsonl" "$TMP/tree.jsonl" --json > "$TMP/partial.json"

python3 - "$TMP" "$PID" "$PID2" "$PARENT" <<'PY'
import json, sys
from pathlib import Path

root = Path(sys.argv[1])
pid, pid2, parent = map(int, sys.argv[2:])
def read(filename):
    return json.loads((root / filename).read_text())

top = read("top.json")
assert top["processes"][0]["pid"] == pid, top
assert top["processes"][0]["cpuPercent"] > 0, top
assert read("name.json")["process"]["pid"] == pid
frames = [json.loads(line) for line in (root / "capture.jsonl").read_text().splitlines()]
assert len(frames) == 2 and frames[-1]["final"], frames
assert frames[0]["target"]["name"] == "Fixture", frames
assert frames[0]["members"] == [pid], frames
assert frames[0]["measurements"]["cpuTimeSeconds"]["value"] > 0, frames
comparison = read("compare.json")
assert comparison["cpuEnergyJoules"]["difference"] == 0, comparison
assert comparison["cpuEnergyJoulesPerUnit"]["difference"] == 0, comparison
assert read("incomplete.json")["error"]["code"] == "invalid_capture"
ambiguous = read("ambiguous.json")["error"]
assert ambiguous["code"] == "ambiguous_process", ambiguous
assert {row["pid"] for row in ambiguous["candidates"]} == {pid, pid2}, ambiguous

tree = [json.loads(line) for line in (root / "tree.jsonl").read_text().splitlines()]
assert parent in tree[0]["members"] and len(tree[0]["members"]) == 2, tree
assert any(frame["departed"] for frame in tree), tree
assert tree[-1]["members"] == [parent], tree
partial = read("partial.json")["cpuEnergyJoules"]
assert partial["before"]["value"] is not None, partial
assert not partial["before"]["complete"] and partial["difference"] is None, partial
PY
