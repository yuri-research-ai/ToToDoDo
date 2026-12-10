#!/bin/bash
# Runs the test suite. The Command Line Tools' SwiftPM (swiftbuild backend) sometimes
# omits the TestingMacros plugin when recompiling test targets; pass it explicitly.
set -euo pipefail
cd "$(dirname "$0")/.."
PLUGINS="$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins/testing"
exec swift test -Xswiftc -plugin-path -Xswiftc "$PLUGINS" "$@"
