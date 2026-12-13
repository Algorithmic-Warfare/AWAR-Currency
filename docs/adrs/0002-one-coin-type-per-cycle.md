# 0002. One coin type per activity cycle

- Status: Proposed (upgrade path verified on localnet)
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

Create currencies with `coin_registry::new_currency` (no one-time witness) so a cycle's currency is created in a later transaction than the package publish. `new_currency` is callable only from the module that defines the type, so there is one module per cycle, sharing the creation recipe through the `awar_currency::cycle::create!` macro. Creation is guarded by an `AdminCap`.

The package is published with `cycle_1` only. Each later cycle adds one `cycle_N` module by a compatible package upgrade (needs the `UpgradeCap`). Cycle modules are not pre-declared, because the number of cycles is not known.

## Consequences

- Nothing carries over, by construction.
- A new cycle needs a package upgrade, so the `UpgradeCap` stays in active use and cannot be burned while cycles continue. Burning it, which makes the package immutable, is the way to end the cycle series once a permanent version exists.
- A type added by an upgrade is named by the upgrade's package id, not the original one (`CYCLE_2` is `<v2 id>::cycle_2::CYCLE_2`). Keep a list of each cycle's full type. Armature enables types by defining id, so it handles this.
- Each cycle's proposal types need their own display keys in the OU (see ADR 0003).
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

## Verification

`integration/localnet/rehearse-upgrade.sh` publishes with `cycle_1` only, runs cycle 1 (create-and-adopt, governed mint), upgrades the package to add `cycle_2`, then runs cycle 2 through the same OU using the AdminCap from the first publish. It confirmed:

- The upgrade yields a new package id, and `CYCLE_2` carries it. `CYCLE_1`'s type is unchanged and keeps working (a governed mint after the upgrade succeeded).
- The old `AdminCap` creates `CYCLE_2`, and Armature enables, adopts and mints the new type. Both `TreasuryCap`s sit in one OU vault.
- Pausing `CYCLE_1` freezes holders' `CYCLE_1` coins, while `CYCLE_2` coins still move and the OU can still mint `CYCLE_1`.
- Not verified: an upgrade signed by a multisig, and the same flow on testnet.
