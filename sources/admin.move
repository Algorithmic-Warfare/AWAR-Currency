/// Publisher-held authority to create a cycle's currency.
///
/// `coin_registry::new_currency` can only be called from the module that
/// defines the coin type, and the creating function is `public`, so it needs a
/// guard. Without one, anyone could create (and so hold the `TreasuryCap` of)
/// a cycle's currency before the Tribe does.
module awar_currency::admin;

public struct AdminCap has key, store {
    id: UID,
}

fun init(ctx: &mut TxContext) {
    transfer::transfer(AdminCap { id: object::new(ctx) }, ctx.sender());
}

#[test_only]
public fun init_for_testing(ctx: &mut TxContext) {
    init(ctx);
}
