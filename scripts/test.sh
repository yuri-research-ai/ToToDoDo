#!/bin/bash
# Runs the test suite. The Command Line Tools' SwiftPM (swiftbuild backend) sometimes
# omits the TestingMacros plugin when recompiling test targets; pass it explicitly.
set -euo pipefail
cd "$(dirname "$0")/.."
PLUGINS="$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins/testing"
# Tests log to a temporary directory, never to ~/Library/Logs/ToToDoDo.
export TOTODODO_LOG_DIR="${TOTODODO_LOG_DIR:-$(mktemp -d -t totododo-test-logs)}"
exec swift test -Xswiftc -plugin-path -Xswiftc "$PLUGINS" "$@"
