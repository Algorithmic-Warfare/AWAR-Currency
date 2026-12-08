/// Shared creation recipe for a cycle's regulated currency.
///
/// This is a macro, not a generic function: `coin_registry::new_currency<T>`
/// is only callable from the module that defines `T`, and a generic helper
/// can't satisfy that. The macro expands inside each `cycle_N` module.
///
/// Creation is regulated, irreversibly (`make_regulated`), with
/// `allow_global_pause = true` so the whole coin can be frozen at cycle end.
/// Supply is left open: do NOT call `make_supply_fixed*`, which consumes the
/// `TreasuryCap` that Armature needs to adopt.
module awar_currency::cycle;

use awar_currency::admin::AdminCap;
use std::string::String;
use sui::coin::{TreasuryCap, DenyCapV2};
use sui::coin_registry::{CoinRegistry, MetadataCap};

public macro fun create<$T>(
    $registry: &mut CoinRegistry,
    $admin: &AdminCap,
    $decimals: u8,
    $symbol: String,
    $name: String,
    $description: String,
    $icon_url: String,
    $ctx: &mut TxContext,
): (TreasuryCap<$T>, DenyCapV2<$T>, MetadataCap<$T>) {
    let _ = $admin;
    let ctx = $ctx;
    let (mut init, treasury_cap) = sui::coin_registry::new_currency<$T>(
        $registry,
        $decimals,
        $symbol,
        $name,
        $description,
        $icon_url,
        ctx,
    );
    let deny_cap = init.make_regulated(true, ctx);
    let metadata_cap = init.finalize(ctx);
    (treasury_cap, deny_cap, metadata_cap)
}
