#!/bin/sh
# POC C: build HFPilot's skywalk-hfp helper (recipe = macos/Skywalk/CMakeLists.txt, no cmake here).
set -eu
# Work tree outside the repo (HFPilot + BTstack checkouts, build output); see ../README.md.
P=${POCC_WORK:-$HOME/hfp-pocc}
S=$P/HFPilot/macos/Skywalk; B=$P/btstack; O=$P/build
mkdir -p $O
grep -q "hci_send_cmd(&hci_write_synchronous_flow_control_enable, 1)" $B/src/hci.c
grep -q "hci_stack->synchronous_flow_control_enabled = 1;" $B/src/hci.c
sed -e 's/hci_send_cmd(&hci_write_synchronous_flow_control_enable, 1)/hci_send_cmd(\&hci_write_synchronous_flow_control_enable, 0)/' \
    -e 's/hci_stack->synchronous_flow_control_enabled = 1;/hci_stack->synchronous_flow_control_enabled = 0;/' \
    $B/src/hci.c > $O/hci_skywalk.c
CORE=""
for n in ad_parser btstack_memory btstack_memory_pool btstack_linked_list btstack_util btstack_run_loop btstack_tlv btstack_crypto btstack_ring_buffer hci_cmd hci_dump l2cap l2cap_signaling; do CORE="$CORE $B/src/$n.c"; done
for n in rfcomm sdp_server sdp_client sdp_client_rfcomm sdp_util hfp hfp_hf btstack_link_key_db_memory btstack_link_key_db_tlv; do CORE="$CORE $B/src/classic/$n.c"; done
CORE="$CORE $B/platform/posix/btstack_tlv_posix.c $B/platform/posix/btstack_run_loop_posix.c $O/hci_skywalk.c"
SBC="$(ls $B/3rd-party/bluedroid/encoder/srce/*.c $B/3rd-party/bluedroid/decoder/srce/*.c) $B/src/classic/btstack_sbc_bluedroid.c $B/src/classic/btstack_sbc_plc.c"
APP=""; for n in main transport phone sco_codec call_state caller_id agent_ipc pairing; do APP="$APP $S/$n.c"; done
FLAGS="-std=c11 -O2 -w -I$S -I$B/src -I$B/platform/posix -I$B/3rd-party/bluedroid/encoder/include -I$B/3rd-party/bluedroid/decoder/include"
# Static archives like CMake, so unused objects (BLE crypto) are not linked.
archive() { name=$1; shift; rm -rf $O/obj-$name; mkdir -p $O/obj-$name
  for f in "$@"; do clang $FLAGS -c $f -o $O/obj-$name/$(basename $f .c).o; done
  rm -f $O/lib$name.a; ar rcs $O/lib$name.a $O/obj-$name/*.o; }
archive core $CORE
archive sbc $SBC
clang $FLAGS $APP $O/libsbc.a $O/libcore.a -framework CoreFoundation -framework IOKit -o $O/skywalk-hfp
ls -l $O/skywalk-hfp
