#!/bin/zsh
# Assembles boards/src/*.html (template bodies) into boards/*.html, then renders JPGs.
cd "$(dirname "$0")"
for f in boards/src/*.html; do
  n=${f:t}
  { cat boards/_head.txt; cat $f; printf '\n</script>\n</body></html>\n'; } > boards/$n
done
[[ "$1" == "--no-render" ]] || ./render.sh "${@}"
