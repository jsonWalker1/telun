#!/bin/sh
# POC C: run.sh pair | run.sh call   (macOS Bluetooth must be OFF; run in Terminal for mic access)
set -eu
P=${POCC_WORK:-$HOME/hfp-pocc}
HERE=$(cd "$(dirname "$0")" && pwd)
O=$P/build; DB=$O/bond.tlv
[ -f $DB ] || (umask 077; : > $DB)
[ -x $O/hfp-driver ] || swiftc -O -o $O/hfp-driver $HERE/HfpDriver.swift -framework AVFoundation
case "${1:-}" in
  pair) $O/hfp-driver pair $DB $O/skywalk-hfp $O/helper-pair.log 2>&1 | tee -a $O/driver.log ;;
  call) $O/hfp-driver call $DB $O/skywalk-hfp $O/helper-call.log "$(cat $DB.addr)" 2>&1 | tee -a $O/driver.log ;;
  *) echo "usage: run.sh pair|call"; exit 2 ;;
esac
