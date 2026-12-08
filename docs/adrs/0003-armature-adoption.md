# 0003. Adopt each currency into an Armature OU

- Status: Proposed (not verified end to end)
- Date: 2026-12-08

## Context

Armature is the on-chain OU (organisational unit) governance, treasury and capability framework for the Trinary Exchange platform, in Move for Sui. Local copy: `~/Codebases/github.com/loash-industries/armature`. Relevant pieces:

- `docs/proposal-types.md`: the currency proposal types (`AdoptCurrency<T>`, `MintCoin<T>`, `MintAllowance<T>`, `ConfigureMintAllowance<T>`, `BurnCoin<T>`, `ReturnCurrencyCap<T>`) with permission bits and vote floors.
- `packages/armature_proposals/sources/currency/`: the handlers (`currency_ops.move`).
- `packages/armature_framework/sources/treasury_vault.move`: per-type `Balance<T>` storage in the OU treasury.
- `docs/package-boundaries.md`, `docs/staked-governance.md`, `packages/armature_staking/`.

The currency package needs no Armature dependency. Armature handlers are generic over `T` with no bounds, and never touch the registry or coin metadata. They only receive a `TreasuryCap<T>`, which is `key + store` for any `T`.

## Decision

The OU governs minting and burning. This package only creates the coin and its caps. Intended flow per cycle:

1. Publish the package. The publisher receives an `AdminCap`.
2. Enable `AdoptCurrency<T>` on the target OU if tribe setup has not (a vote).
3. Propose `AdoptCurrency<T>`. The payload does not name the cap, so the proposal can be voted before the currency exists.
4. In one execution PTB, call `cycle_N::create` (returns `TreasuryCap`, `DenyCapV2`, `MetadataCap` by value) and pass the `TreasuryCap` into `currency_ops::execute_adopt_currency`. The `TreasuryCap` never rests in a wallet. The `AdminCap` holder signs.
5. Afterwards mint and burn go through `MintCoin<T>`, `BurnCoin<T>`, or the `MintAllowance<T>` bypass.

## Consequences

- Cautions: whoever holds the `TreasuryCap` before adoption can mint freely, so create and adopt in one PTB, or keep the cap on one controlled key. Adoption is effectively one-way: recovering the cap needs a vote-gated `ReturnCurrencyCap<T>`.
- `MetadataCap<T>` cannot be claimed after adoption without a vote-gated borrow of the `TreasuryCap`, so decide at creation who holds it. It is needed to retire a cycle's name, description and icon.
- **Not verified:** nobody has run adoption on localnet or testnet, and Armature's own tests only cover `has drop` coin types with test-only caps, not registry-created key-only ones. Rehearse end to end and record the real PTB commands in this ADR before relying on it. Check Armature's test suite or `make dev` for the exact PTB shape.

## Open questions

- Target OU and network (testnet first).
- Coin name, symbol, decimals, description and icon.
- Initial supply: minted at creation, or zero until a `MintCoin` proposal, and whether a fixed cap is needed.
- Custody of `DenyCapV2` and `MetadataCap` (ADR 0001).
- Whether the package should depend on `armature_proposals` for adoption tests, or adoption stays a manual or scripted step.
