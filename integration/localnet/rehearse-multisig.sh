#!/usr/bin/env bash
# Localnet rehearsal: custody of the currency's control caps by a Sui multisig.
#
# Shows that a k-of-n multisig can hold and use the DenyCapV2, MetadataCap,
# AdminCap and UpgradeCap, that fewer than k signatures (or the creating
# wallet alone) cannot, and that signers are rotated by moving the caps to a
# new multisig address.
#
# This does not involve Armature: adoption of the TreasuryCap is covered by
# rehearse.sh, and is independent of who holds the other caps. Here the
# TreasuryCap stays with the creating wallet so the script can mint test coins.
#
# Usage:
#   CLIENT_CONFIG=/path/to/client.yaml integration/localnet/rehearse-multisig.sh
#
# CLIENT_CONFIG must point at a THROWAWAY localnet client config (its own
# keystore), not your real wallet: this script creates keys and spends gas.
# Start one as described in rehearse.sh. The signer keys it creates live in that
# keystore; on a real network each signer keeps their key on their own device.
set -euo pipefail

: "${CLIENT_CONFIG:?path to a throwaway localnet client.yaml}"
REPO=$(cd "$(dirname "$0")/../.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
SUI="sui client --client.config $CLIENT_CONFIG"
CFG_DIR=$(cd "$(dirname "$CLIENT_CONFIG")" && pwd)
KEYSTORE=$(awk '/File:/{print $2; exit}' "$CLIENT_CONFIG")
# `sui keytool --keystore-path` is ignored by this CLI version and silently falls
# back to ~/.sui/sui_config, i.e. your real wallet. SUI_CONFIG_DIR is honoured, so
# every keytool call goes through kt(), and we refuse to run unless the throwaway
# keystore really is the one in that directory.
[ "$KEYSTORE" = "$CFG_DIR/sui.keystore" ] || { echo "keystore must be $CFG_DIR/sui.keystore, got $KEYSTORE"; exit 1; }
kt() { SUI_CONFIG_DIR=$CFG_DIR sui keytool "$@"; }
BUILD_ENV=testnet_stillness
PUB=$WORK/Pub.toml
GAS=2000000000

js() { node -p "const d=JSON.parse(require('fs').readFileSync('$1','utf8')); $2"; }
jsin() { node -p "const d=JSON.parse(require('fs').readFileSync(0,'utf8')); $1"; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }

# run <name> <ptb args...>: execute a PTB as the active address.
run() {
  local n=$1; shift
  $SUI ptb "$@" --gas-budget $GAS --json > "$WORK/$n.json" 2> "$WORK/$n.err" \
    || { echo "[$n] FAILED"; tail -5 "$WORK/$n.err"; head -c 800 "$WORK/$n.json"; exit 1; }
  [ "$(js "$WORK/$n.json" 'd.effects.status.status')" = success ] || { echo "[$n] on-chain failure"; exit 1; }
  echo "[$n] ok"
}
# expect_reject <name> <pattern> <ptb args...>: the node must refuse the tx.
expect_reject() {
  local n=$1 pat=$2; shift 2
  if $SUI ptb "$@" --gas-budget $GAS --json > "$WORK/$n.json" 2> "$WORK/$n.err"; then
    echo "[$n] UNEXPECTEDLY SUCCEEDED"; exit 1
  fi
  grep -qE "$pat" "$WORK/$n.err" "$WORK/$n.json" || { echo "[$n] rejected, but not for '$pat'"; cat "$WORK/$n.err"; exit 1; }
  note "node said: $(grep -hoE "($pat)[^\"]{0,110}" "$WORK/$n.err" "$WORK/$n.json" | head -1)"
  echo "[$n] rejected as expected"
}

# ---- multisig helpers -------------------------------------------------------
# A multisig is described by globals: MS_ADDR, MS_PKS (space separated
# flag||pubkey base64), MS_W (weights) and MS_THR (threshold).
new_key() { $SUI new-address ed25519 --json 2>/dev/null | jsin 'd.address'; $SUI switch --address "$ME" > /dev/null 2>&1; }
pubkey() { kt list --json | jsin "d.find(k=>k.suiAddress==='$1').publicBase64Key"; }
set_ms() { # set_ms <threshold> <signer addrs...>
  MS_THR=$1; shift
  MS_PKS=""; MS_W=""
  for a in "$@"; do MS_PKS="$MS_PKS $(pubkey "$a")"; MS_W="$MS_W 1"; done
  MS_ADDR=$(kt multi-sig-address --pks $MS_PKS --weights $MS_W --threshold "$MS_THR" --json | jsin 'd.multisigAddress')
}
fund() { run "fund_$2" --split-coins gas "[3000000000]" --assign s --transfer-objects "[s.0]" "@$1"; }
owner_of() { $SUI object "$1" --json | jsin 'd.owner.AddressOwner || JSON.stringify(d.owner)'; }

# msig_prepare <name> "<signer addrs>" <ptb args...>
# Builds an unsigned tx whose sender is $MS_ADDR, has each listed signer sign it
# with their own key, and combines the partial signatures. Sets TX and MSIG.
msig_prepare() {
  local n=$1 signers=$2; shift 2
  local gas; gas=$($SUI gas "$MS_ADDR" --json | jsin "d.find(c=>c.mistBalance>=500000000).gasCoinId")
  $SUI ptb --sender "@$MS_ADDR" --gas-coin "@$gas" --gas-budget 100000000 --serialize-unsigned-transaction "$@" \
    > "$WORK/$n.tx" 2> "$WORK/$n.err" || { echo "[$n] could not build"; head -20 "$WORK/$n.err"; exit 1; }
  TX=$(grep -v '^$' "$WORK/$n.tx" | tail -1 | tr -d ' \n')
  local sigs=() a
  for a in $signers; do
    sigs+=("$(kt sign --address "$a" --data "$TX" --json | jsin 'd.suiSignature')")
  done
  MSIG=$(kt multi-sig-combine-partial-sig --pks $MS_PKS --weights $MS_W --threshold "$MS_THR" \
           --sigs "${sigs[@]}" --json | jsin 'd.multisigSerialized')
  SIGS=("${sigs[@]}")
}
# msig <name> "<signers>" <ptb args...>: the multisig acts; the tx must succeed.
msig() {
  local n=$1; msig_prepare "$@"
  $SUI execute-signed-tx --tx-bytes "$TX" --signatures "$MSIG" --json > "$WORK/$n.json" 2> "$WORK/$n.err" \
    || { echo "[$n] FAILED"; tail -5 "$WORK/$n.err"; head -c 800 "$WORK/$n.json"; exit 1; }
  [ "$(js "$WORK/$n.json" 'd.effects.status.status')" = success ] || { echo "[$n] on-chain failure"; exit 1; }
  echo "[$n] ok"
}
# msig_reject <name> <pattern> "<signers>" <ptb args...>: the node must refuse it.
# Set PLAIN=1 to submit the first signer's plain signature instead of the multisig.
msig_reject() {
  local n=$1 pat=$2; shift 2
  msig_prepare "$n" "$@"
  local sig=$MSIG; [ "${PLAIN:-0}" = 1 ] && sig=${SIGS[0]}
  if $SUI execute-signed-tx --tx-bytes "$TX" --signatures "$sig" --json > "$WORK/$n.json" 2> "$WORK/$n.err"; then
    echo "[$n] UNEXPECTEDLY SUCCEEDED"; exit 1
  fi
  grep -qE "$pat" "$WORK/$n.err" "$WORK/$n.json" || { echo "[$n] rejected, but not for '$pat'"; cat "$WORK/$n.err"; exit 1; }
  note "node said: $(grep -hoE "($pat)[^\"]{0,110}" "$WORK/$n.err" "$WORK/$n.json" | head -1)"
  echo "[$n] rejected as expected"
}

ME=$($SUI active-address)

step "Create three signers and a 2-of-3 multisig"
S1=$(new_key); S2=$(new_key); S3=$(new_key); S4=$(new_key)   # S4 joins on rotation
set_ms 2 "$S1" "$S2" "$S3"
MS1=$MS_ADDR; MS1_PKS=$MS_PKS; MS1_W=$MS_W; MS1_THR=$MS_THR
note "signers  $S1 $S2 $S3"
note "multisig $MS1 (threshold 2, weights 1 1 1)"
fund "$MS1" ms1

step "Publish awar_currency with the creating wallet ($ME)"
mkdir -p "$WORK/awar"
rsync -a --exclude build --exclude integration --exclude .git "$REPO/" "$WORK/awar/"
(cd "$WORK/awar" && $SUI test-publish --build-env $BUILD_ENV --pubfile-path "$PUB" --gas-budget 20000000000 --json \
   > "$WORK/pub.json" 2> "$WORK/pub.err") || { tail -5 "$WORK/pub.err"; exit 1; }
AW=$(js "$WORK/pub.json" "d.objectChanges.find(c=>c.type==='published').packageId")
ADMIN_CAP=$(js "$WORK/pub.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.endsWith('::admin::AdminCap')).objectId")
UPGRADE_CAP=$(js "$WORK/pub.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.endsWith('::package::UpgradeCap')).objectId")
C1=$AW::cycle_1::CYCLE_1
echo "awar_currency $AW"

step "Create CYCLE_1; the Deny and Metadata caps go straight to the multisig"
run create \
  --move-call "$AW::cycle_1::create" @0xc "@$ADMIN_CAP" 6 '"AWAR"' '"AWAR Cycle 1"' '"Cycle 1"' '"https://example.com/awar-c1.png"' --assign caps \
  --transfer-objects "[caps.0]" "@$ME" \
  --transfer-objects "[caps.1, caps.2]" "@$MS1"
find_obj() { js "$WORK/create.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.includes('$1')).objectId"; }
TREASURYCAP=$(find_obj TreasuryCap); DENYCAP=$(find_obj DenyCapV2); METACAP=$(find_obj MetadataCap)
CURRENCY=$(find_obj 'coin_registry::Currency<')
run give_admin --transfer-objects "[@$ADMIN_CAP, @$UPGRADE_CAP]" "@$MS1"

step "Custody check: who holds what"
for pair in "DenyCapV2:$DENYCAP" "MetadataCap:$METACAP" "AdminCap:$ADMIN_CAP" "UpgradeCap:$UPGRADE_CAP"; do
  [ "$(owner_of "${pair#*:}")" = "$MS1" ] || { echo "${pair%%:*} is not held by the multisig"; exit 1; }
  note "${pair%%:*} -> multisig"
done
[ "$(owner_of "$TREASURYCAP")" = "$ME" ] && note "TreasuryCap -> creating wallet (Armature adoption: see rehearse.sh)"

step "A holder with coins to test against"
B=$(new_key)
fund "$B" b
run mint_b --move-call 0x2::coin::mint_and_transfer "<$C1>" "@$TREASURYCAP" 1000000 "@$B"
BCOIN=$(js "$WORK/mint_b.json" "d.objectChanges.find(c=>c.type==='created'&&c.objectType.includes('Coin<$C1>')).objectId")
as_b() { $SUI switch --address "$B" > /dev/null 2>&1; "$@"; local rc=$?; $SUI switch --address "$ME" > /dev/null 2>&1; return $rc; }
as_b run b_spends_ok --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"

step "The creating wallet alone can no longer blocklist"
expect_reject me_cannot_deny 'owned|Owned|not available|Invalid' \
  --move-call 0x2::coin::deny_list_v2_add "<$C1>" @0x403 "@$DENYCAP" "@$B"

step "Below threshold is refused by the chain"
msig_reject one_signature 'signature|Signature|weight|threshold|Threshold' "$S1" \
  --move-call 0x2::coin::deny_list_v2_add "<$C1>" @0x403 "@$DENYCAP" "@$B"
PLAIN=1 msig_reject plain_single_sig 'signature|Signature|sender|Sender' "$S1" \
  --move-call 0x2::coin::deny_list_v2_add "<$C1>" @0x403 "@$DENYCAP" "@$B"
as_b run b_still_ok --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"

step "2-of-3 blocklists a holder, then restores them"
msig deny_add "$S1 $S3" --move-call 0x2::coin::deny_list_v2_add "<$C1>" @0x403 "@$DENYCAP" "@$B"
as_b expect_reject b_denied "is denied for coin" --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"
msig deny_rm "$S2 $S3" --move-call 0x2::coin::deny_list_v2_remove "<$C1>" @0x403 "@$DENYCAP" "@$B"
as_b run b_restored --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"

step "2-of-3 runs the cycle-end global pause, then lifts it"
msig pause_on "$S1 $S2" --move-call 0x2::coin::deny_list_v2_enable_global_pause "<$C1>" @0x403 "@$DENYCAP"
as_b expect_reject b_paused "globally paused" --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"
msig pause_off "$S2 $S3" --move-call 0x2::coin::deny_list_v2_disable_global_pause "<$C1>" @0x403 "@$DENYCAP"
as_b run b_unpaused --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"

step "2-of-3 edits the coin's display name with the MetadataCap"
msig rename "$S1 $S3" --move-call 0x2::coin_registry::set_name "<$C1>" "@$CURRENCY" "@$METACAP" '"AWAR Cycle 1 (renamed)"'
$SUI object "$CURRENCY" --json > "$WORK/currency.json"
grep -q 'renamed' "$WORK/currency.json" && note "Currency<CYCLE_1> now reads \"AWAR Cycle 1 (renamed)\""
expect_reject me_cannot_rename 'owned|Owned|not available|Invalid' \
  --move-call 0x2::coin_registry::set_name "<$C1>" "@$CURRENCY" "@$METACAP" '"hijacked"'

step "Rotate: signer S3 is replaced by S4 by moving every cap to a new multisig"
set_ms 2 "$S1" "$S2" "$S4"
MS2=$MS_ADDR; MS2_PKS=$MS_PKS; MS2_W=$MS_W; MS2_THR=$MS_THR
note "new multisig $MS2 (signers S1 S2 S4)"
fund "$MS2" ms2
MS_ADDR=$MS1; MS_PKS=$MS1_PKS; MS_W=$MS1_W; MS_THR=$MS1_THR
msig rotate "$S1 $S2" \
  --transfer-objects "[@$DENYCAP, @$METACAP, @$ADMIN_CAP, @$UPGRADE_CAP]" "@$MS2"
for pair in "DenyCapV2:$DENYCAP" "MetadataCap:$METACAP" "AdminCap:$ADMIN_CAP" "UpgradeCap:$UPGRADE_CAP"; do
  [ "$(owner_of "${pair#*:}")" = "$MS2" ] || { echo "${pair%%:*} did not move"; exit 1; }
done
note "all four caps now belong to the new multisig"

step "After rotation: the old multisig is powerless, the new one works"
msig_reject old_ms_after_rotation 'owned|Owned|not available|Invalid|object' "$S1 $S2" \
  --move-call 0x2::coin::deny_list_v2_add "<$C1>" @0x403 "@$DENYCAP" "@$B"
MS_ADDR=$MS2; MS_PKS=$MS2_PKS; MS_W=$MS2_W; MS_THR=$MS2_THR
msig new_ms_deny "$S1 $S4" --move-call 0x2::coin::deny_list_v2_add "<$C1>" @0x403 "@$DENYCAP" "@$B"
as_b expect_reject b_denied_by_ms2 "is denied for coin" --split-coins "@$BCOIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$ME"
msig new_ms_restore "$S2 $S4" --move-call 0x2::coin::deny_list_v2_remove "<$C1>" @0x403 "@$DENYCAP" "@$B"
echo "-- the removed signer S3 cannot take part in the new multisig:"
if msig_prepare removed_signer "$S1 $S3" --move-call 0x2::coin::deny_list_v2_add "<$C1>" @0x403 "@$DENYCAP" "@$B" 2> "$WORK/removed.err"; then
  note "combine accepted the signatures; asking the node"
  if $SUI execute-signed-tx --tx-bytes "$TX" --signatures "$MSIG" --json > "$WORK/removed.json" 2> "$WORK/removed2.err"; then
    echo "[removed_signer] UNEXPECTEDLY SUCCEEDED"; exit 1
  fi
  grep -qE 'Invalid generic signature|Insufficient weight' "$WORK/removed2.err" "$WORK/removed.json" \
    || { echo "[removed_signer] rejected, but not for a signature reason"; cat "$WORK/removed2.err"; exit 1; }
  note "node said: Invalid generic signature (S3 is not a member of the new multisig)"
else
  note "refused before submission: $(head -c 160 "$WORK/removed.err" | tr '\n' ' ')"
fi
echo "[removed_signer] rejected as expected"

printf '\n\033[1;32mMultisig rehearsal passed.\033[0m\n'
