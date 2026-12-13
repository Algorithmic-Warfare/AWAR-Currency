# 0002. One coin type per activity cycle

- Status: Proposed
- Date: 2026-12-08

## Context

The currency lives in an environment of cycles. A cycle starts, the currency is seeded and used, the cycle ends and everything produced through it is wiped, and the next cycle rebuilds from nothing. Old wealth must not carry over.

On Sui a holder's `Coin<T>` is an object they own. It cannot be burned or reached without their cooperation, so a wipe has to make old balances *inert*, not destroy them. Freezing alone does not wipe: unpausing a reused coin would restore the old balances.

## Decision

Use **a distinct coin type per cycle** (`CYCLE_1`, `CYCLE_2`, ...), each created as a regulated coin (ADR 0001):

1. Cycle N starts: create `CYCLE_N`, adopt its `TreasuryCap` into the OU (ADR 0003), seed through mint proposals.
2. Cycle N runs in that type only.
3. Cycle N ends: enable the global pause on `CYCLE_N`, and burn what the OU treasury still holds with `BurnCoin`. Holders' leftover coins stay in their wallets as frozen dust.
4. Cycle N+1 starts with a fresh type.

Create currencies with `coin_registry::new_currency` (no one-time witness) so a package declaring several key-only types can be published once and each cycle's currency created later. `new_currency` is callable only from the module that defines the type, so there is one module per cycle, sharing the creation recipe through the `awar_currency::cycle::create!` macro. Creation is guarded by an `AdminCap`.

## Consequences

- Nothing carries over, by construction.
- The set of types is fixed at publish time. Running out of pre-declared cycles means publishing another package.
- Each cycle needs its own `AdoptCurrency` vote and its own `DenyCapV2`, so the custody question in ADR 0001 recurs every cycle.
- Each new type starts off wallet and explorer verified lists, so users may have to add it by hand.
- Cycle numbers belong in the coin name and description so retired cycles read as expired. Symbol can stay stable across cycles, which cannot collide, since types differ.
- Anything hardcoding the coin type needs a pointer to the current cycle's type. Armature's currency handlers are generic over `T`, so the OU side is unaffected.
- Fallback if a stable type is ever required: a cycle-scoped balance ledger in a shared object. It loses the standard `Coin<T>` and wallet support.

## Decisions (2026-12-12)

- **No literal wipe.** Freezing the old cycle with the global pause is enough. Leftover balances in holder wallets are frozen dust.
- **No carry-over.** Nothing legitimately carries over between cycles.
- **Many cycles at first.** The Tribe expects to run many cycles until a permanent version exists, at which point the global pause is no longer needed. The permanent version is a later decision.

## Open questions

- How many cycles, how long each lasts, and who ends one (a proposal or an admin action with the `DenyCapV2`).
- How many `cycle_N` modules to pre-declare at the first publish. More can be added later by a compatible package upgrade, which needs the `UpgradeCap`.
