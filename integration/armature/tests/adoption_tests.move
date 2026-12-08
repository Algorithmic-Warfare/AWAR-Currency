#[test_only]
module awar_currency_armature_it::adoption_tests;

use armature::board_voting;
use armature::capability_vault::CapabilityVault;
use armature::emergency::EmergencyFreeze;
use armature::governance;
use armature::ou::{Self, OU};
use armature::proposal::{Self, Proposal};
use armature::treasury_vault::TreasuryVault;
use armature_proposals::adopt_currency::{Self, AdoptCurrency};
use armature_proposals::burn_coin::{Self, BurnCoin};
use armature_proposals::currency_ops;
use armature_proposals::mint_coin::{Self, MintCoin};
use armature_proposals::type_permissions;
use awar_currency::admin::{Self, AdminCap};
use awar_currency::cycle_1::{Self, CYCLE_1};
use std::string;
use sui::clock::{Self, Clock};
use sui::coin::{Coin, TreasuryCap, DenyCapV2};
use sui::coin_registry::{Self, CoinRegistry, Currency, MetadataCap};
use sui::test_scenario::{Self as ts, Scenario};

const CREATOR: address = @0xA;
const RECIPIENT: address = @0xB;

// === Setup ===

fun begin(): (Scenario, Clock) {
    let mut s = ts::begin(@0x0);
    let registry = coin_registry::create_coin_data_registry_for_testing(s.ctx());
    coin_registry::share_for_testing(registry);

    s.next_tx(CREATOR);
    admin::init_for_testing(s.ctx());
    let init = governance::init_board(vector[CREATOR]);
    ou::create(
        &init,
        string::utf8(b"Test OU"),
        string::utf8(b"https://example.com/logo.png"),
        s.ctx(),
    );

    let mut clock = clock::create_for_testing(s.ctx());
    clock.set_for_testing(1000);
    (s, clock)
}

fun enable_type<T>(s: &mut Scenario, type_key: vector<u8>, bits: u64) {
    s.next_tx(CREATOR);
    let mut ou = s.take_shared<OU>();
    let config = proposal::new_config(5_000, 5_000, 0, 604_800_000, 0, 0)
        .with_permissions(bits)
        .with_borrow_scope(type_permissions::currency_scope<CYCLE_1>());
    ou.test_enable_type<T>(type_key.to_ascii_string(), config);
    ts::return_shared(ou);
}

/// Submit and pass a proposal with a single-member board.
fun submit_and_vote<P: store>(s: &mut Scenario, clock: &Clock, payload: P) {
    s.next_tx(CREATOR);
    let ou = s.take_shared<OU>();
    board_voting::submit_proposal(&ou, option::some(string::utf8(b"p")), payload, clock, s.ctx());
    ts::return_shared(ou);

    s.next_tx(CREATOR);
    let mut proposal = s.take_shared<Proposal<P>>();
    let vote_ou = s.take_shared_by_id<OU>(proposal.ou_id());
    board_voting::vote(&mut proposal, &vote_ou, true, clock, s.ctx());
    ts::return_shared(vote_ou);
    ts::return_shared(proposal);
}

/// The whole point: one transaction creates the cycle's currency and hands its
/// TreasuryCap straight to the adoption handler. Returns the cap id.
fun create_and_adopt(s: &mut Scenario, clock: &Clock): ID {
    enable_type<AdoptCurrency<CYCLE_1>>(s, b"AdoptCurrency", type_permissions::adopt_currency());
    submit_and_vote(s, clock, adopt_currency::new<CYCLE_1>());

    s.next_tx(CREATOR);
    let mut ou = s.take_shared<OU>();
    let mut vault = s.take_shared<CapabilityVault>();
    let proposal = s.take_shared<Proposal<AdoptCurrency<CYCLE_1>>>();
    let freeze = s.take_shared<EmergencyFreeze>();
    let mut registry = s.take_shared<CoinRegistry>();
    let admin_cap = s.take_from_sender<AdminCap>();

    let (treasury_cap, deny_cap, metadata_cap) = cycle_1::create(
        &mut registry,
        &admin_cap,
        6,
        b"AWAR".to_string(),
        b"AWAR Cycle 1".to_string(),
        b"Cycle 1".to_string(),
        b"https://example.com/c1.png".to_string(),
        s.ctx(),
    );
    let cap_id = object::id(&treasury_cap);

    let ticket = board_voting::ticket_from_vote(&mut ou, proposal, &freeze, clock, s.ctx());
    currency_ops::execute_adopt_currency<CYCLE_1>(&mut vault, treasury_cap, ticket);

    // The other two caps are not adoptable and stay with the creator.
    transfer::public_transfer(deny_cap, CREATOR);
    transfer::public_transfer(metadata_cap, CREATOR);

    assert!(vault.contains(cap_id));
    assert!(vault.ids_for_type<TreasuryCap<CYCLE_1>>().contains(&cap_id));

    s.return_to_sender(admin_cap);
    ts::return_shared(registry);
    ts::return_shared(freeze);
    ts::return_shared(vault);
    ts::return_shared(ou);
    cap_id
}

fun execute_mint(s: &mut Scenario, clock: &Clock) {
    s.next_tx(CREATOR);
    let mut ou = s.take_shared<OU>();
    let mut cap_vault = s.take_shared<CapabilityVault>();
    let mut treasury = s.take_shared<TreasuryVault>();
    let proposal = s.take_shared<Proposal<MintCoin<CYCLE_1>>>();
    let freeze = s.take_shared<EmergencyFreeze>();
    let ticket = board_voting::ticket_from_vote(&mut ou, proposal, &freeze, clock, s.ctx());
    currency_ops::execute_mint_coin<CYCLE_1>(&mut cap_vault, &mut treasury, ticket, s.ctx());
    ts::return_shared(freeze);
    ts::return_shared(treasury);
    ts::return_shared(cap_vault);
    ts::return_shared(ou);
}

// === Tests ===

#[test]
fun adopts_a_registry_created_regulated_currency() {
    let (mut s, clock) = begin();
    let cap_id = create_and_adopt(&mut s, &clock);

    // The registry's view still points at the cap, now living in the OU vault.
    s.next_tx(CREATOR);
    let currency = s.take_shared<Currency<CYCLE_1>>();
    let deny_cap = s.take_from_sender<DenyCapV2<CYCLE_1>>();
    let metadata_cap = s.take_from_sender<MetadataCap<CYCLE_1>>();
    assert!(currency.is_regulated());
    assert!(currency.treasury_cap_id() == option::some(cap_id));
    assert!(currency.deny_cap_id() == option::some(object::id(&deny_cap)));

    // The deny and metadata caps were not adopted: they are not in the vault.
    let vault = s.take_shared<CapabilityVault>();
    assert!(!vault.contains(object::id(&deny_cap)));
    assert!(!vault.contains(object::id(&metadata_cap)));
    ts::return_shared(vault);

    ts::return_shared(currency);
    s.return_to_sender(deny_cap);
    s.return_to_sender(metadata_cap);
    clock.destroy_for_testing();
    s.end();
}

#[test]
fun ou_mints_to_treasury_and_recipient_then_burns() {
    let (mut s, clock) = begin();
    let cap_id = create_and_adopt(&mut s, &clock);
    enable_type<MintCoin<CYCLE_1>>(&mut s, b"MintCoin", type_permissions::mint());
    enable_type<BurnCoin<CYCLE_1>>(&mut s, b"BurnCoin", type_permissions::burn_coin());

    // Mint into the treasury.
    submit_and_vote(&mut s, &clock, mint_coin::new<CYCLE_1>(cap_id, 1_000_000, option::none()));
    execute_mint(&mut s, &clock);
    s.next_tx(CREATOR);
    let treasury = s.take_shared<TreasuryVault>();
    assert!(treasury.balance<CYCLE_1>() == 1_000_000);
    ts::return_shared(treasury);

    // Mint directly to a recipient.
    submit_and_vote(&mut s, &clock, mint_coin::new<CYCLE_1>(cap_id, 500, option::some(RECIPIENT)));
    execute_mint(&mut s, &clock);
    s.next_tx(RECIPIENT);
    let coin = s.take_from_sender<Coin<CYCLE_1>>();
    assert!(coin.value() == 500);
    s.return_to_sender(coin);

    // Burn from the treasury.
    submit_and_vote(&mut s, &clock, burn_coin::new<CYCLE_1>(cap_id, 400_000));
    s.next_tx(CREATOR);
    let mut ou = s.take_shared<OU>();
    let mut cap_vault = s.take_shared<CapabilityVault>();
    let mut treasury = s.take_shared<TreasuryVault>();
    let proposal = s.take_shared<Proposal<BurnCoin<CYCLE_1>>>();
    let freeze = s.take_shared<EmergencyFreeze>();
    let ticket = board_voting::ticket_from_vote(&mut ou, proposal, &freeze, &clock, s.ctx());
    currency_ops::execute_burn_coin<CYCLE_1>(&mut cap_vault, &mut treasury, ticket, s.ctx());
    assert!(treasury.balance<CYCLE_1>() == 600_000);
    ts::return_shared(freeze);
    ts::return_shared(treasury);
    ts::return_shared(cap_vault);
    ts::return_shared(ou);

    clock.destroy_for_testing();
    s.end();
}
