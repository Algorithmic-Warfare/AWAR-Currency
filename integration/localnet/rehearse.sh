#!/usr/bin/env bash
# Localnet rehearsal: create a regulated cycle currency and adopt it into an
# Armature OU through the production handlers, then exercise mint, blocklist and
# global pause on a real chain.
#
# Usage:
#   CLIENT_CONFIG=/path/to/client.yaml ARMATURE_DIR=/path/to/armature \
#     integration/localnet/rehearse.sh
#
# CLIENT_CONFIG must point at a THROWAWAY localnet client config (its own
# keystore), not your real wallet: this script creates addresses and spends gas.
# Start one with:  sui genesis --working-dir D -f --with-faucet && \
#                  sui start --network.config D --with-faucet=127.0.0.1:9123
# Armature is published from a temporary copy, so neither repo is modified.
set -euo pipefail

: "${CLIENT_CONFIG:?path to a throwaway localnet client.yaml}"
: "${ARMATURE_DIR:?path to an armature checkout}"
REPO=$(cd "$(dirname "$0")/../.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

step "Publish Armature (from a temp copy) and awar_currency"
publish_armature
rsync -a --exclude build --exclude integration --exclude .git "$REPO/" "$WORK/awar/"
AW=$(publish "$WORK/awar");                              echo "awar_currency       $AW"
ADMIN_CAP=$(js "$WORK/pub.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.endsWith('::admin::AdminCap')).objectId")
C1=$AW::cycle_1::CYCLE_1
ME=$($SUI active-address)

step "Create a single-member OU"
create_ou

step "Create CYCLE_1 and adopt its TreasuryCap in ONE PTB (symbol AWAR\$, 9 decimals)"
adopt_cycle c1 "$C1" "$AW::cycle_1::create" 'AWAR$' 'AWAR Cycle 1' 'Cycle 1' 'https://example.com/awar-c1.png'

step "Enable MintCoin<CYCLE_1> (VAULT_BORROW => 80% floor) and mint 1,000,000 to the creator"
enable_mint c1 "$C1"
mint mint1 "$C1" "$CAPID" "$ME" 1000000
COIN=$(js "$WORK/mint1_exec.json" "d.objectChanges.find(c=>c.type==='created'&&c.objectType.includes('Coin<$C1>')).objectId")

step "Blocklist: a second address is denied, then restored"
B=$($SUI new-address ed25519 --json 2>/dev/null | node -p "JSON.parse(require('fs').readFileSync(0,'utf8')).address")
$SUI switch --address "$ME" > /dev/null 2>&1
run fund_b --split-coins gas "[5000000000]" --assign s --transfer-objects "[s.0]" "@$B"
run send_b --split-coins "@$COIN" "[100000]" --assign c --transfer-objects "[c.0]" "@$B"
BCOIN=$(js "$WORK/send_b.json" "d.objectChanges.find(c=>c.type==='created'&&c.objectType.includes('Coin<$C1>')).objectId")
as_b() { $SUI switch --address "$B" > /dev/null 2>&1; "$@"; local rc=$?; $SUI switch --address "$ME" > /dev/null 2>&1; return $rc; }
as_b run b_ok --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"
run deny_add --move-call 0x2::coin::deny_list_v2_add "<$C1>" @0x403 "@$DENYCAP" "@$B"
as_b expect_reject b_denied "is denied for coin" --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"
run deny_rm --move-call 0x2::coin::deny_list_v2_remove "<$C1>" @0x403 "@$DENYCAP" "@$B"
as_b run b_ok_again --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"

step "Cycle end: global pause freezes everyone, the OU can still mint, then lift"
run pause_on --move-call 0x2::coin::deny_list_v2_enable_global_pause "<$C1>" @0x403 "@$DENYCAP"
expect_reject me_paused "globally paused" --split-coins "@$COIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$B"
mint mint2 "$C1" "$CAPID" "$B" 500
run pause_off --move-call 0x2::coin::deny_list_v2_disable_global_pause "<$C1>" @0x403 "@$DENYCAP"
run me_ok --split-coins "@$COIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$B"

printf '\n\033[1;32mRehearsal passed.\033[0m\n'
