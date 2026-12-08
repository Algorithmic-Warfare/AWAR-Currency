# 0001. The currency is a regulated coin with an open-supply TreasuryCap

- Status: Accepted
- Date: 2026-12-08

## Context

`AWAR-Currency` is the Tribe's sovereign currency, a Move `Coin<T>` on Sui. Two capabilities are required:

- **Minting**, which needs a `TreasuryCap<T>`.
- **Blocklisting** addresses, which needs the coin to be *regulated* and yields a `DenyCapV2<T>`.

A coin can only be made regulated at creation. `make_regulated` is irreversible and cannot be added after publish.

## Decision

- Create every currency as a regulated coin through `sui::coin_registry` (`new_currency` or `new_currency_with_otw`, then `make_regulated`, then `finalize`). The registry route replaces the older `coin::create_regulated_currency_v2`.
- Create it with `allow_global_pause = true`. The flag is irreversible per coin, and it gives a hard "freeze everything" switch (see ADR 0002).
- Keep supply **open**. Never call `make_supply_fixed*` or `make_supply_burn_only*`: they consume the `TreasuryCap` into the `Currency`, and Armature needs the cap to mint and burn (ADR 0003).
- Claim the `MetadataCap` at creation (`finalize` returns it).

## Consequences

- Three capabilities exist per coin: `TreasuryCap<T>`, `DenyCapV2<T>`, `MetadataCap<T>`.
- A blocked address cannot use the coin as a transaction input immediately, and cannot receive it from the next epoch.
- **Open:** Armature's `AdoptCurrency<T>` takes only the `TreasuryCap<T>`. Nothing in Armature holds a `DenyCapV2<T>`, so blocklisting authority sits with whoever holds it, outside OU governance. Who holds it (a multisig, or a new Armature proposal type) is undecided.
- Wallet-visible properties: name, symbol, decimals, icon URL and description. Decimals and symbol are fixed once created. Name, description and icon are changeable by the `MetadataCap` holder. Only the coin type (package ID, module, struct) is globally unique. Symbols and names are not, so spoofing is prevented only off-chain, by wallet verified lists and published canonical types.
