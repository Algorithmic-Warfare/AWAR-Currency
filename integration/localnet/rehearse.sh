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
SUI="sui client --client.config $CLIENT_CONFIG"
BUILD_ENV=testnet_stillness
PUB=$WORK/Pub.toml
GAS=2000000000   # 2 SUI; the framework publish needs well over 0.5 SUI

js() { node -p "const d=JSON.parse(require('fs').readFileSync('$1','utf8')); $2"; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

# run <name> <ptb args...>: execute a PTB, fail the script if it fails.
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
  grep -q "$pat" "$WORK/$n.err" "$WORK/$n.json" || { echo "[$n] rejected, but not for '$pat'"; cat "$WORK/$n.err"; exit 1; }
  echo "[$n] rejected as expected ($pat)"
}
publish() { # publish <dir>  -> prints package id
  (cd "$1" && $SUI test-publish --build-env $BUILD_ENV --pubfile-path "$PUB" --gas-budget 20000000000 --json \
     > "$WORK/pub.json" 2> "$WORK/pub.err") || { tail -5 "$WORK/pub.err"; exit 1; }
  js "$WORK/pub.json" "d.objectChanges.find(c=>c.type==='published').packageId"
}
proposal_id() { js "$WORK/$1.json" "d.objectChanges.find(c=>c.type==='created'&&c.objectType.includes('::proposal::Proposal<')).objectId"; }

# enable_type <name> <payload type> <display key> <permission fn> <scope yes|no> <approval bps>
# Production path: an EnableProposalType vote, then admin_ops::execute_enable_proposal_type.
enable_type() {
  local n=$1 T=$2 K=$3 BITS=$4 SC=$5 THR=$6 EP="$FW::enable_proposal_type::EnableProposalType"
  local scope=(--assign cfg cfg1)
  [ "$SC" = yes ] && scope=(--move-call "$PR::type_permissions::currency_scope" "<$C1>" --assign sc
                            --move-call "$FW::proposal::with_borrow_scope" cfg1 sc --assign cfg)
  run "${n}_submit" \
    --move-call "$PR::type_permissions::$BITS" --assign bits \
    --move-call "$FW::proposal::new_config" 5000 "$THR" 0 604800000 0 0 --assign c0 \
    --move-call "$FW::proposal::with_permissions" c0 bits --assign cfg1 "${scope[@]}" \
    --move-call 0x1::type_name::with_defining_ids "<$T>" --assign tn \
    --move-call 0x1::ascii::string "\"$K\"" --assign key \
    --move-call "$FW::enable_proposal_type::new" key tn cfg --assign payload \
    --move-call 0x1::option::none "<0x1::string::String>" --assign nometa \
    --move-call "$FW::board_voting::submit_proposal" "<$EP>" "@$OU" nometa payload @0x6
  local P; P=$(proposal_id "${n}_submit")
  run "${n}_vote" --move-call "$FW::board_voting::vote" "<$EP>" "@$P" "@$OU" true @0x6
  run "${n}_exec" \
    --move-call "$FW::board_voting::ticket_from_vote" "<$EP>" "@$OU" "@$P" "@$FREEZE" @0x6 --assign t \
    --move-call "$FW::admin_ops::execute_enable_proposal_type" "<$T>" "@$OU" t
}

step "Publish Armature (from a temp copy) and awar_currency"
mkdir -p "$WORK/arm/packages"
for p in armature_staking armature_framework armature_proposals; do
  rsync -a --exclude build --exclude node_modules "$ARMATURE_DIR/packages/$p" "$WORK/arm/packages/"
done
rsync -a --exclude build --exclude integration --exclude .git "$REPO/" "$WORK/awar/"
publish "$WORK/arm/packages/armature_staking" > /dev/null
FW=$(publish "$WORK/arm/packages/armature_framework");  echo "armature_framework  $FW"
PR=$(publish "$WORK/arm/packages/armature_proposals");  echo "armature_proposals  $PR"
AW=$(publish "$WORK/awar");                              echo "awar_currency       $AW"
ADMIN_CAP=$(js "$WORK/pub.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.endsWith('::admin::AdminCap')).objectId")
C1=$AW::cycle_1::CYCLE_1
ME=$($SUI active-address)

step "Create a single-member OU"
run ou --move-call "$FW::governance::init_board" "vector[@$ME]" --assign gi \
       --move-call "$FW::ou::create" gi '"AWAR Test OU"' '"https://example.com/logo.png"'
OU=$(js "$WORK/ou.json" "d.events.find(e=>e.type.endsWith('::ou::OUCreated')).parsedJson.ou_id")
CAPV=$(js "$WORK/ou.json" "d.events.find(e=>e.type.endsWith('::ou::OUCreated')).parsedJson.capability_vault_id")
TREAS=$(js "$WORK/ou.json" "d.events.find(e=>e.type.endsWith('::ou::OUCreated')).parsedJson.treasury_id")
FREEZE=$(js "$WORK/ou.json" "d.events.find(e=>e.type.endsWith('::ou::OUCreated')).parsedJson.emergency_freeze_id")
echo "OU $OU"

step "Enable AdoptCurrency<CYCLE_1> (vote; no permission floor)"
enable_type en_adopt "$PR::adopt_currency::AdoptCurrency<$C1>" AdoptCurrency adopt_currency no 5000

step "Propose, vote, then create CYCLE_1 and adopt its TreasuryCap in ONE PTB"
AP="$PR::adopt_currency::AdoptCurrency<$C1>"
run adopt_submit --move-call "$PR::adopt_currency::new" "<$C1>" --assign payload \
  --move-call 0x1::option::none "<0x1::string::String>" --assign nometa \
  --move-call "$FW::board_voting::submit_proposal" "<$AP>" "@$OU" nometa payload @0x6
P=$(proposal_id adopt_submit)
run adopt_vote --move-call "$FW::board_voting::vote" "<$AP>" "@$P" "@$OU" true @0x6
run adopt_exec \
  --move-call "$AW::cycle_1::create" @0xc "@$ADMIN_CAP" 6 '"AWAR"' '"AWAR Cycle 1"' '"Cycle 1"' '"https://example.com/awar-c1.png"' --assign caps \
  --move-call "$FW::board_voting::ticket_from_vote" "<$AP>" "@$OU" "@$P" "@$FREEZE" @0x6 --assign t \
  --move-call "$PR::currency_ops::execute_adopt_currency" "<$C1>" "@$CAPV" caps.0 t \
  --transfer-objects "[caps.1, caps.2]" "@$ME"
CAPID=$(js "$WORK/adopt_exec.json" "d.events.find(e=>e.type.endsWith('::CurrencyAdopted')).parsedJson.treasury_cap_id")
DENYCAP=$(js "$WORK/adopt_exec.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.includes('DenyCapV2')).objectId")
echo "TreasuryCap $CAPID is in the OU vault; DenyCapV2 $DENYCAP is with $ME"

step "Enable MintCoin<CYCLE_1> (VAULT_BORROW => 80% floor) and mint 1,000,000 to the creator"
MP="$PR::mint_coin::MintCoin<$C1>"
enable_type en_mint "$MP" MintCoin mint yes 8000
mint() { # mint <name> <recipient> <amount>
  run "$1_submit" --move-call 0x1::option::some "<address>" "@$2" --assign rcpt \
    --move-call "$PR::mint_coin::new" "<$C1>" "@$CAPID" "$3" rcpt --assign payload \
    --move-call 0x1::option::none "<0x1::string::String>" --assign nometa \
    --move-call "$FW::board_voting::submit_proposal" "<$MP>" "@$OU" nometa payload @0x6
  local Q; Q=$(proposal_id "$1_submit")
  run "$1_vote" --move-call "$FW::board_voting::vote" "<$MP>" "@$Q" "@$OU" true @0x6
  run "$1_exec" --move-call "$FW::board_voting::ticket_from_vote" "<$MP>" "@$OU" "@$Q" "@$FREEZE" @0x6 --assign t \
    --move-call "$PR::currency_ops::execute_mint_coin" "<$C1>" "@$CAPV" "@$TREAS" t
}
mint mint1 "$ME" 1000000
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
mint mint2 "$B" 500
run pause_off --move-call 0x2::coin::deny_list_v2_disable_global_pause "<$C1>" @0x403 "@$DENYCAP"
run me_ok --split-coins "@$COIN" "[1000]" --assign c --transfer-objects "[c.0]" "@$B"

printf '\n\033[1;32mRehearsal passed.\033[0m\n'
