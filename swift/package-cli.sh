#!/bin/bash
# Build and package the standalone Coresor command.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
mkdir -p build
cp "$(swift build -c release --show-bin-path)/Coresor" build/coresor
codesign --force --sign - --identifier com.coresor.cli build/coresor
(cd build && ditto -c -k coresor CoresorCLI.zip)
echo "Built build/CoresorCLI.zip"
