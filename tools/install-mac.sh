#!/bin/sh
# Installs a built Telun.app into /Applications in one step: copied next to it first, then swapped in with an
# atomic rename (renamex_np RENAME_SWAP). Deleting the old app and copying the new one in its place lets the system
# see the Control Center extension before its app; chronod then drops the extension "as a safeguard" and every
# Telun control the user added disappears from Control Center (PROD-57, 2026-12-27).
# Usage: tools/install-mac.sh builds/macos/Telun-macOS-….app
set -eu
SRC="${1:?usage: tools/install-mac.sh path/to/Telun.app}"
DEST=/Applications/Telun.app
# Outside /Applications (nothing registers it there), on the same volume (the rename cannot cross volumes).
STAGE="$(mktemp -d "${TMPDIR:-/private/tmp}/telun-install.XXXXXX")/Telun.app"
ditto "$SRC" "$STAGE"
pkill -x Telun 2>/dev/null || true
# A running Control Center extension keeps serving the old controls (the system reuses the process), so it goes too.
pkill -x TelunControls 2>/dev/null || true
if [ -d "$DEST" ]; then
  python3 -I -c 'import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
if libc.renamex_np(sys.argv[1].encode(), sys.argv[2].encode(), 0x2) != 0:  # RENAME_SWAP
    sys.exit("renamex_np: " + os.strerror(ctypes.get_errno()))' "$STAGE" "$DEST"
else
  mv "$STAGE" "$DEST"
fi
# After the swap the staging path holds the old app.
rm -rf "$(dirname "$STAGE")"
open "$DEST"
echo "installed $DEST"
