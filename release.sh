#!/bin/sh
# Telun release tool; policy and workflow: docs/releasing.md. Plan only unless --release is given.
exec python3 -I "$(dirname "$0")/tools/release.py" "$@"
