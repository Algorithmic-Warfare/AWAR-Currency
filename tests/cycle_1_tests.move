#[test_only]
module awar_currency::cycle_1_tests;

use awar_currency::admin::{Self, AdminCap};
use awar_currency::cycle_1::{Self, CYCLE_1};
use std::unit_test::assert_eq;
use sui::coin::{Self, TreasuryCap, DenyCapV2};
use sui::coin_registry::{Self, CoinRegistry, Currency, MetadataCap};
use sui::deny_list;
use sui::test_scenario::{Self as ts, Scenario};

const ADMIN: address = @0xA;
const BLOCKED: address = @0xB;
const DECIMALS: u8 = 6;

/// Registry exists (system-created in reality) and the publisher holds AdminCap.
fun setup(): Scenario {
    let mut s = ts::begin(@0x0);
    let registry = coin_registry::create_coin_data_registry_for_testing(s.ctx());
    coin_registry::share_for_testing(registry);
    s.next_tx(ADMIN);
    admin::init_for_testing(s.ctx());
    s
}

/// Run `create` as ADMIN and park the three caps with ADMIN.
fun create_cycle(s: &mut Scenario) {
    s.next_tx(ADMIN);
    let mut registry = s.take_shared<CoinRegistry>();
    let admin_cap = s.take_from_sender<AdminCap>();
    let (treasury_cap, deny_cap, metadata_cap) = cycle_1::create(
        &mut registry,
        &admin_cap,
        DECIMALS,
        b"AWAR".to_string(),
        b"AWAR Cycle 1".to_string(),
        b"Cycle 1 of the Tribe currency".to_string(),
        b"https://example.com/awar-c1.png".to_string(),
        s.ctx(),
    );
    transfer::public_transfer(treasury_cap, ADMIN);
    transfer::public_transfer(deny_cap, ADMIN);
    transfer::public_transfer(metadata_cap, ADMIN);
    s.return_to_sender(admin_cap);
    ts::return_shared(registry);
}

#[test]
fun creates_regulated_currency_with_all_three_caps() {
    let mut s = setup();
    create_cycle(&mut s);

    s.next_tx(ADMIN);
    let currency = s.take_shared<Currency<CYCLE_1>>();
    let treasury_cap = s.take_from_sender<TreasuryCap<CYCLE_1>>();
    let deny_cap = s.take_from_sender<DenyCapV2<CYCLE_1>>();
    let metadata_cap = s.take_from_sender<MetadataCap<CYCLE_1>>();

    // Metadata as given.
    assert_eq!(currency.decimals(), DECIMALS);
    assert_eq!(currency.symbol(), b"AWAR".to_string());
    assert_eq!(currency.name(), b"AWAR Cycle 1".to_string());

    // Regulated, and the registry points at the caps we hold.
    assert!(currency.is_regulated());
    assert_eq!(currency.deny_cap_id(), option::some(object::id(&deny_cap)));
    assert_eq!(currency.treasury_cap_id(), option::some(object::id(&treasury_cap)));
    assert_eq!(currency.metadata_cap_id(), option::some(object::id(&metadata_cap)));

    // Supply must stay open: Armature needs the TreasuryCap to mint and burn.
    assert!(!currency.is_supply_fixed());
    assert!(!currency.is_supply_burn_only());

    ts::return_shared(currency);
    s.return_to_sender(treasury_cap);
    s.return_to_sender(deny_cap);
    s.return_to_sender(metadata_cap);
    s.end();
}

#[test]
fun treasury_cap_can_mint_and_burn() {
    let mut s = setup();
    create_cycle(&mut s);

    s.next_tx(ADMIN);
    let mut treasury_cap = s.take_from_sender<TreasuryCap<CYCLE_1>>();
    let minted = coin::mint(&mut treasury_cap, 1_000, s.ctx());
    assert_eq!(treasury_cap.total_supply(), 1_000);
    coin::burn(&mut treasury_cap, minted);
    assert_eq!(treasury_cap.total_supply(), 0);

    s.return_to_sender(treasury_cap);
    s.end();
}

#[test]
fun deny_cap_blocks_and_unblocks_an_address() {
    let mut s = setup();
    create_cycle(&mut s);

    s.next_tx(ADMIN);
    let mut deny_cap = s.take_from_sender<DenyCapV2<CYCLE_1>>();
    let mut list = deny_list::new_for_testing(s.ctx());

    coin::deny_list_v2_add(&mut list, &mut deny_cap, BLOCKED, s.ctx());
    assert!(coin::deny_list_v2_contains_next_epoch<CYCLE_1>(&list, BLOCKED));

    coin::deny_list_v2_remove(&mut list, &mut deny_cap, BLOCKED, s.ctx());
    assert!(!coin::deny_list_v2_contains_next_epoch<CYCLE_1>(&list, BLOCKED));

    std::unit_test::destroy(list);
    s.return_to_sender(deny_cap);
    s.end();
}

#[test]
fun global_pause_is_available_for_cycle_end() {
    let mut s = setup();
    create_cycle(&mut s);

    s.next_tx(ADMIN);
    let mut deny_cap = s.take_from_sender<DenyCapV2<CYCLE_1>>();
    let mut list = deny_list::new_for_testing(s.ctx());

    assert!(!coin::deny_list_v2_is_global_pause_enabled_next_epoch<CYCLE_1>(&list));
    coin::deny_list_v2_enable_global_pause(&mut list, &mut deny_cap, s.ctx());
    assert!(coin::deny_list_v2_is_global_pause_enabled_next_epoch<CYCLE_1>(&list));

    std::unit_test::destroy(list);
    s.return_to_sender(deny_cap);
    s.end();
}

/// A cycle's currency can be created exactly once.
#[test, expected_failure(abort_code = coin_registry::ECurrencyAlreadyExists)]
fun creating_the_same_cycle_twice_aborts() {
    let mut s = setup();
    create_cycle(&mut s);
    create_cycle(&mut s);
    s.end();
}
