#!/bin/bash
# Run the tests
set -euo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d)
swiftc Sources/Core.swift Sources/Update.swift Sources/Engines.swift Sources/Cloud.swift Sources/Limits.swift Sources/Continue.swift Tests/main.swift -lsqlite3 -o "$T/tests"
"$T/tests"
