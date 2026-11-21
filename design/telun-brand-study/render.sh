#!/bin/zsh
# Renders every board in boards/ to screenshots/<name>.jpg using headless Chrome for Testing.
# Usage: ./render.sh [board-name ...]
set -e
cd "$(dirname "$0")"
CHROME="${CHROME:-$HOME/Library/Caches/ms-playwright/chromium-1243/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing}"
boards=("$@"); [[ ${#boards} -eq 0 ]] && boards=(boards/*.html(:t:r))
mkdir -p screenshots
for b in $boards; do
  # First pass: let the page lay out and report its own height (board.js writes data-h on <html>).
  h=$("$CHROME" --headless=new --disable-gpu --window-size=1920,1200 --virtual-time-budget=6000 --dump-dom "file://$PWD/boards/$b.html" 2>/dev/null | grep -o 'data-h="[0-9]*"' | head -1 | grep -o '[0-9]*'); h=${h:-1200}
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=1.5 \
    --window-size=1920,$h --virtual-time-budget=6000 --screenshot="$PWD/screenshots/$b.png" "file://$PWD/boards/$b.html" >/dev/null 2>&1
  sips -s format jpeg -s formatOptions 88 "screenshots/$b.png" --out "screenshots/$b.jpg" >/dev/null && rm "screenshots/$b.png"
  echo "rendered screenshots/$b.jpg"
done
