#!/usr/bin/env bash
# Localnet rehearsal: add a new cycle to an already-published package by a
# compatible upgrade, instead of pre-declaring cycle modules.
#
# Publishes awar_currency with only cycle_1, runs cycle 1 (create-and-adopt, mint),
# upgrades the package to add cycle_2, runs cycle 2 through the same Armature OU,
# then ends cycle 1 with the global pause and shows cycle 2 is unaffected.
#
# Usage:
#   CLIENT_CONFIG=/path/to/client.yaml ARMATURE_DIR=/path/to/armature \
#     integration/localnet/rehearse-upgrade.sh
# CLIENT_CONFIG must be a THROWAWAY localnet config; see rehearse.sh.
set -euo pipefail

: "${CLIENT_CONFIG:?path to a throwaway localnet client.yaml}"
: "${ARMATURE_DIR:?path to an armature checkout}"
REPO=$(cd "$(dirname "$0")/../.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

step "Publish Armature, then awar_currency v1 with ONLY cycle_1"
publish_armature
rsync -a --exclude build --exclude integration --exclude .git "$REPO/" "$WORK/awar/"
ls "$WORK/awar/sources"
AW1=$(publish "$WORK/awar"); echo "awar_currency v1    $AW1"
ADMIN_CAP=$(js "$WORK/pub.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.endsWith('::admin::AdminCap')).objectId")
UPGRADE_CAP=$(js "$WORK/pub.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.endsWith('::package::UpgradeCap')).objectId")
C1=$AW1::cycle_1::CYCLE_1
ME=$($SUI active-address)

step "Create a single-member OU"
create_ou

step "Cycle 1: create-and-adopt, then mint"
adopt_cycle c1 "$C1" "$AW1::cycle_1::create" 'AWAR$' 'AWAR Cycle 1' 'Cycle 1' 'https://example.com/awar-c1.png'
CAPID1=$CAPID; DENYCAP1=$DENYCAP
enable_mint c1 "$C1"
mint mint_c1 "$C1" "$CAPID1" "$ME" 1000000
COIN1=$(js "$WORK/mint_c1_exec.json" "d.objectChanges.find(c=>c.type==='created'&&c.objectType.includes('Coin<$C1>')).objectId")

step "Upgrade the package: add cycle_2 (a copy of cycle_1 with the names changed)"
sed 's/CYCLE_1/CYCLE_2/g; s/cycle_1/cycle_2/g; s/Cycle 1/Cycle 2/g' "$REPO/sources/cycle_1.move" > "$WORK/awar/sources/cycle_2.move"
(cd "$WORK/awar" && $SUI test-upgrade --build-env $BUILD_ENV --pubfile-path "$PUB" -c "$UPGRADE_CAP" \
   --gas-budget 20000000000 --json > "$WORK/upg.json" 2> "$WORK/upg.err") \
  || { echo "[upgrade] FAILED"; tail -8 "$WORK/upg.err"; head -c 600 "$WORK/upg.json"; exit 1; }
[ "$(js "$WORK/upg.json" 'd.effects.status.status')" = success ] || { echo "[upgrade] on-chain failure"; exit 1; }
AW2=$(js "$WORK/upg.json" "d.objectChanges.find(c=>c.type==='published').packageId")
echo "awar_currency v2    $AW2"
[ "$AW1" != "$AW2" ] || { echo "upgrade did not produce a new package id"; exit 1; }
C2=$AW2::cycle_2::CYCLE_2
note "CYCLE_1 type: $C1"
note "CYCLE_2 type: $C2   (defined by the upgrade, so it carries the v2 package id)"

step "Cycle 2: the v1 AdminCap creates it, and Armature adopts the new type"
adopt_cycle c2 "$C2" "$AW2::cycle_2::create" 'AWAR$' 'AWAR Cycle 2' 'Cycle 2' 'https://example.com/awar-c2.png'
CAPID2=$CAPID; DENYCAP2=$DENYCAP
enable_mint c2 "$C2"
mint mint_c2 "$C2" "$CAPID2" "$ME" 2000000
COIN2=$(js "$WORK/mint_c2_exec.json" "d.objectChanges.find(c=>c.type==='created'&&c.objectType.includes('Coin<$C2>')).objectId")
[ "$CAPID1" != "$CAPID2" ] || { echo "both cycles share one TreasuryCap?"; exit 1; }
note "two currencies, two TreasuryCaps, both in the same OU vault"

step "Cycle 1 still works after the upgrade (the v1 type is unchanged)"
mint mint_c1_after "$C1" "$CAPID1" "$ME" 500

step "End cycle 1: pause it. Cycle 2 keeps working; the OU can still mint cycle 1"
B=$($SUI new-address ed25519 --json 2>/dev/null | node -p "JSON.parse(require('fs').readFileSync(0,'utf8')).address")
$SUI switch --address "$ME" > /dev/null 2>&1
run pause_c1 --move-call 0x2::coin::deny_list_v2_enable_global_pause "<$C1>" @0x403 "@$DENYCAP1"
expect_reject c1_frozen "globally paused" --split-coins "@$COIN1" "[1000]" --assign c --transfer-objects "[c.0]" "@$B"
run c2_unaffected --split-coins "@$COIN2" "[1000]" --assign c --transfer-objects "[c.0]" "@$B"
mint mint_c1_paused "$C1" "$CAPID1" "$ME" 100

printf '\n\033[1;32mUpgrade rehearsal passed.\033[0m\n'
