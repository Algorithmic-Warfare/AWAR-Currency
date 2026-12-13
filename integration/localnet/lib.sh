#!/usr/bin/env bash
# Shared helpers for the localnet rehearsals. Source this file; do not run it.
#
# The caller must set, before sourcing: CLIENT_CONFIG (a THROWAWAY localnet
# client.yaml), WORK (a temp directory) and, for publish_armature, ARMATURE_DIR.
# Functions then read these globals as they are set: FW PR (Armature packages),
# OU CAPV TREAS FREEZE (the OU), ADMIN_CAP and ME.

: "${CLIENT_CONFIG:?path to a throwaway localnet client.yaml}"
: "${WORK:?temp dir}"
SUI="sui client --client.config $CLIENT_CONFIG"
BUILD_ENV=testnet_stillness
PUB=$WORK/Pub.toml
GAS=2000000000   # 2 SUI; the framework publish needs well over 0.5 SUI

js() { node -p "const d=JSON.parse(require('fs').readFileSync('$1','utf8')); $2"; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }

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
# The OU needs a UNIQUE display key per enabled type (abort EDisplayKeyTaken), so
# every cycle's types get their own, e.g. AdoptCurrency_c2.
# Production path: an EnableProposalType vote, then admin_ops::execute_enable_proposal_type.
# With scope=yes the borrow scope is currency_scope<$SCOPE_COIN>.
enable_type() {
  local n=$1 T=$2 K=$3 BITS=$4 SC=$5 THR=$6 EP="$FW::enable_proposal_type::EnableProposalType"
  local scope=(--assign cfg cfg1)
  [ "$SC" = yes ] && scope=(--move-call "$PR::type_permissions::currency_scope" "<$SCOPE_COIN>" --assign sc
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

# publish_armature: publishes staking, framework and proposals from a temp copy.
# Sets FW and PR.
publish_armature() {
  : "${ARMATURE_DIR:?path to an armature checkout}"
  mkdir -p "$WORK/arm/packages"
  local p
  for p in armature_staking armature_framework armature_proposals; do
    rsync -a --exclude build --exclude node_modules "$ARMATURE_DIR/packages/$p" "$WORK/arm/packages/"
  done
  publish "$WORK/arm/packages/armature_staking" > /dev/null
  FW=$(publish "$WORK/arm/packages/armature_framework");  echo "armature_framework  $FW"
  PR=$(publish "$WORK/arm/packages/armature_proposals");  echo "armature_proposals  $PR"
}

# create_ou: a single-member OU run by $ME. Sets OU CAPV TREAS FREEZE.
create_ou() {
  run ou --move-call "$FW::governance::init_board" "vector[@$ME]" --assign gi \
         --move-call "$FW::ou::create" gi '"AWAR Test OU"' '"https://example.com/logo.png"'
  local ev="d.events.find(e=>e.type.endsWith('::ou::OUCreated')).parsedJson"
  OU=$(js "$WORK/ou.json" "$ev.ou_id")
  CAPV=$(js "$WORK/ou.json" "$ev.capability_vault_id")
  TREAS=$(js "$WORK/ou.json" "$ev.treasury_id")
  FREEZE=$(js "$WORK/ou.json" "$ev.emergency_freeze_id")
  echo "OU $OU"
}

# adopt_cycle <label> <coin type> <create fn> <symbol> <name> <description> <icon>
# Enables AdoptCurrency<T> (vote), proposes and votes the adoption, then creates the
# currency and adopts its TreasuryCap in ONE PTB. The Deny and Metadata caps go to $ME.
# Sets CAPID (TreasuryCap id, now in the vault), DENYCAP and METACAP.
adopt_cycle() {
  local L=$1 T=$2 CREATE=$3 SYM=$4 NAME=$5 DESC=$6 ICON=$7
  local AP="$PR::adopt_currency::AdoptCurrency<$T>"
  SCOPE_COIN=$T enable_type "en_adopt_$L" "$AP" "AdoptCurrency_$L" adopt_currency no 5000
  run "adopt_submit_$L" --move-call "$PR::adopt_currency::new" "<$T>" --assign payload \
    --move-call 0x1::option::none "<0x1::string::String>" --assign nometa \
    --move-call "$FW::board_voting::submit_proposal" "<$AP>" "@$OU" nometa payload @0x6
  local P; P=$(proposal_id "adopt_submit_$L")
  run "adopt_vote_$L" --move-call "$FW::board_voting::vote" "<$AP>" "@$P" "@$OU" true @0x6
  run "adopt_exec_$L" \
    --move-call "$CREATE" @0xc "@$ADMIN_CAP" 9 "\"$SYM\"" "\"$NAME\"" "\"$DESC\"" "\"$ICON\"" --assign caps \
    --move-call "$FW::board_voting::ticket_from_vote" "<$AP>" "@$OU" "@$P" "@$FREEZE" @0x6 --assign t \
    --move-call "$PR::currency_ops::execute_adopt_currency" "<$T>" "@$CAPV" caps.0 t \
    --transfer-objects "[caps.1, caps.2]" "@$ME"
  CAPID=$(js "$WORK/adopt_exec_$L.json" "d.events.find(e=>e.type.endsWith('::CurrencyAdopted')).parsedJson.treasury_cap_id")
  DENYCAP=$(js "$WORK/adopt_exec_$L.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.includes('DenyCapV2')).objectId")
  METACAP=$(js "$WORK/adopt_exec_$L.json" "d.objectChanges.find(c=>c.objectType&&c.objectType.includes('MetadataCap')).objectId")
  echo "TreasuryCap $CAPID is in the OU vault; DenyCapV2 $DENYCAP is with $ME"
}

# enable_mint <label> <coin type>: enable MintCoin<T> (VAULT_BORROW => 80% floor).
enable_mint() {
  SCOPE_COIN=$2 enable_type "en_mint_$1" "$PR::mint_coin::MintCoin<$2>" "MintCoin_$1" mint yes 8000
}
# mint <name> <coin type> <treasury cap id> <recipient> <amount>: governed mint via the OU.
mint() {
  local n=$1 T=$2 CAP=$3 RCPT=$4 AMT=$5 MP="$PR::mint_coin::MintCoin<$2>"
  run "${n}_submit" --move-call 0x1::option::some "<address>" "@$RCPT" --assign rcpt \
    --move-call "$PR::mint_coin::new" "<$T>" "@$CAP" "$AMT" rcpt --assign payload \
    --move-call 0x1::option::none "<0x1::string::String>" --assign nometa \
    --move-call "$FW::board_voting::submit_proposal" "<$MP>" "@$OU" nometa payload @0x6
  local Q; Q=$(proposal_id "${n}_submit")
  run "${n}_vote" --move-call "$FW::board_voting::vote" "<$MP>" "@$Q" "@$OU" true @0x6
  run "${n}_exec" --move-call "$FW::board_voting::ticket_from_vote" "<$MP>" "@$OU" "@$Q" "@$FREEZE" @0x6 --assign t \
    --move-call "$PR::currency_ops::execute_mint_coin" "<$T>" "@$CAPV" "@$TREAS" t
}
