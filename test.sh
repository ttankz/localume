#!/bin/bash
# Run the tests
set -euo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d)
swiftc Sources/Core.swift Sources/Update.swift Sources/Engines.swift Tests/main.swift -lsqlite3 -o "$T/tests"
"$T/tests"
