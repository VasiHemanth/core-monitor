#!/bin/bash
# Exercise the same executable and invocation name used by the CLI release.
set -euo pipefail
CLI=$1
TMP=$(mktemp -d)
PID=
cleanup() {
  if [[ -n "$PID" ]]; then
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

"$CLI" --help | grep -q 'coresor inspect'
"$CLI" | grep -q 'coresor inspect'

set +e
"$CLI" inspect --pid 0 --json > "$TMP/invalid.json"
invalid_status=$?
"$CLI" inspect --pid 2147483647 --seconds 1 --json > "$TMP/missing.json"
missing_status=$?
set -e
[[ "$invalid_status" == 2 && "$missing_status" == 1 ]]

/usr/bin/yes >/dev/null &
PID=$!
"$CLI" inspect --pid "$PID" --seconds 1 --json > "$TMP/report.json"
"$CLI" inspect --pid "$PID" --seconds 1 > "$TMP/report.txt"
grep -q "PID $PID" "$TMP/report.txt"

python3 - "$TMP" "$PID" <<'PY'
import json
import sys
from pathlib import Path

root, pid = Path(sys.argv[1]), int(sys.argv[2])
def read(name):
    result = json.loads((root / (name + ".json")).read_text())
    assert result["schemaVersion"] == 1, result
    return result

assert read("invalid")["error"]["code"] == "invalid_arguments"
assert read("missing")["error"]["code"] == "process_not_found"
report = read("report")
assert report["process"]["pid"] == pid, report
assert report["window"]["elapsedSeconds"] >= 0.9, report
assert report["cpu"]["value"]["cpuTimeSeconds"] > 0, report
assert report["cpu"]["value"]["energyJoules"] >= 0, report
assert report["memoryFootprintBytes"]["value"] > 0, report
assert report["gpuTimeSeconds"]["value"] is None, report
assert report["threadQoS"]["kind"] == "inferred", report
PY

# An exited target must never produce a misleading zero-energy success.
sleep 2 &
PID_EXITING=$!
set +e
"$CLI" inspect --pid "$PID_EXITING" --seconds 3 --json > "$TMP/exited.json"
exit_status=$?
set -e
wait "$PID_EXITING"
[[ "$exit_status" == 1 ]]
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["error"]["code"] == "process_changed"' "$TMP/exited.json"
