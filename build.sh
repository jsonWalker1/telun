#!/bin/sh
# Telun test builds: ./build.sh android|macos|index|adopt (tools/build.py; names and index in docs/releasing.md).
exec python3 -I "$(dirname "$0")/tools/build.py" "$@"
