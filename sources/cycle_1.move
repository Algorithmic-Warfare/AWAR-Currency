/// Cycle 1 currency. One module per cycle, copied from this template with the
/// type and module name changed.
///
/// `CYCLE_1` is key-only and never constructed: it exists only as a type tag.
module awar_currency::cycle_1;

use awar_currency::admin::AdminCap;
use awar_currency::cycle;
use std::string::String;
use sui::coin::{TreasuryCap, DenyCapV2};
use sui::coin_registry::{CoinRegistry, MetadataCap};

public struct CYCLE_1 has key {
    id: UID,
}

/// Create cycle 1's regulated currency. Returns all three caps by value so a
/// single PTB can route the `TreasuryCap` straight into Armature's
/// `execute_adopt_currency` without it ever resting in a wallet.
public fun create(
    registry: &mut CoinRegistry,
    admin: &AdminCap,
    decimals: u8,
    symbol: String,
    name: String,
    description: String,
    icon_url: String,
    ctx: &mut TxContext,
): (TreasuryCap<CYCLE_1>, DenyCapV2<CYCLE_1>, MetadataCap<CYCLE_1>) {
    cycle::create!<CYCLE_1>(registry, admin, decimals, symbol, name, description, icon_url, ctx)
}
