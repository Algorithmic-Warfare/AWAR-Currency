# 0003. Adopt each currency into an Armature OU

- Status: Proposed (verified in Move tests; not yet on a network)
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
- **Verified in Move tests** (`integration/armature`, run with `sui move test --build-env testnet_stillness`): a registry-created, regulated, key-only `CYCLE_1` is created and adopted in one transaction with `cycle_1::create` feeding `execute_adopt_currency`. The OU then mints to its treasury and to a recipient and burns from the treasury, all through proposals. The `DenyCapV2` and `MetadataCap` stay outside the vault. The package depends on a local Armature checkout by relative path, so adjust or pin a git rev elsewhere.
- **Not verified:** nobody has run adoption on localnet or testnet. Move tests use `test_scenario`, so they do not exercise the real `CoinRegistry` system object (`0xc`), the real `DenyList` (`0x403`), PTB result passing, or signer checks. Rehearse end to end on localnet and record the real PTB commands here before relying on it. Armature's `scripts/localnet-setup.sh` and `make dev` give the exact OU setup.

## Open questions

- Target OU and network (testnet first).
- Coin name, symbol, decimals, description and icon.
- Initial supply: minted at creation, or zero until a `MintCoin` proposal, and whether a fixed cap is needed.
- Custody of `DenyCapV2` and `MetadataCap` (ADR 0001).
- Whether the package should depend on `armature_proposals` for adoption tests, or adoption stays a manual or scripted step.
