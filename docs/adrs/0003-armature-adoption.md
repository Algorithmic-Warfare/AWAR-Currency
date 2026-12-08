# 0003. Adopt each currency into an Armature OU

- Status: Proposed (verified in Move tests and on a localnet; not yet on testnet)
- Date: 2026-12-08

## Context

Armature is the on-chain OU (organisational unit) governance, treasury and capability framework for the Trinary Exchange platform, in Move for Sui. Local copy: `~/Codebases/github.com/loash-industries/armature`. Relevant pieces:

- `docs/proposal-types.md`: the currency proposal types (`AdoptCurrency<T>`, `MintCoin<T>`, `MintAllowance<T>`, `ConfigureMintAllowance<T>`, `BurnCoin<T>`, `ReturnCurrencyCap<T>`) with permission bits and vote floors.
- `packages/armature_proposals/sources/currency/`: the handlers (`currency_ops.move`).
- `packages/armature_framework/sources/treasury_vault.move`: per-type `Balance<T>` storage in the OU treasury.
- `docs/package-boundaries.md`, `docs/staked-governance.md`, `packages/armature_staking/`.

The currency package needs no Armature dependency. Armature handlers are generic over `T` with no bounds, and never touch the registry or coin metadata. They only receive a `TreasuryCap<T>`, which is `key + store` for any `T`.

## Decision

The OU governs minting and burning. This package only creates the coin and its caps. Flow per cycle, as run by `integration/localnet/rehearse.sh`:

1. Publish the package. The publisher receives an `AdminCap`.
2. Enable each currency proposal type on the OU with an `EnableProposalType` vote, then `admin_ops::execute_enable_proposal_type<T>`. This works before the currency exists, because the `CYCLE_N` types are declared at publish, so a Tribe can enable a whole set of cycles ahead of time. Config floors apply (see Consequences).
3. Propose `AdoptCurrency<CYCLE_N>`. The payload does not name the cap, so it can be voted before the currency exists.
4. In one execution PTB: `cycle_N::create(@0xc, admin_cap, ...)` returns `(TreasuryCap, DenyCapV2, MetadataCap)`, `board_voting::ticket_from_vote` yields the ticket, `currency_ops::execute_adopt_currency(vault, caps.0, ticket)` stores the cap, and the other two caps are transferred to the custodian. The `TreasuryCap` never rests in a wallet. The `AdminCap` holder signs.
5. Afterwards mint and burn go through `MintCoin<T>`, `BurnCoin<T>`, or the `MintAllowance<T>` bypass.

## Consequences

- Cautions: whoever holds the `TreasuryCap` before adoption can mint freely, so create and adopt in one PTB, or keep the cap on one controlled key. Adoption is effectively one-way: recovering the cap needs a vote-gated `ReturnCurrencyCap<T>`.
- `MetadataCap<T>` cannot be claimed after adoption without a vote-gated borrow of the `TreasuryCap`, so decide at creation who holds it. It is needed to retire a cycle's name, description and icon.
- **Verified in Move tests** (`integration/armature`, `sui move test --build-env testnet_stillness`): create-and-adopt in one transaction, then mint to the treasury and to a recipient, and burn. The `DenyCapV2` and `MetadataCap` stay outside the vault. These tests enable types with Armature's test-only seam, which skips config floors.
- **Verified on a localnet** (`integration/localnet/rehearse.sh`, which publishes Armature and this package, builds a single-member OU and runs everything below through production handlers):
  - Enabling `AdoptCurrency<CYCLE_1>` and `MintCoin<CYCLE_1>` by `EnableProposalType` vote.
  - Create-and-adopt in one PTB against the real `CoinRegistry` (`0xc`). The registry's `Currency<CYCLE_1>` is shared, the `TreasuryCap` lands in the OU's vault, and a `CurrencyAdopted` event fires.
  - A `MintCoin` proposal minting 1,000,000 units to an address. The wallet shows the coin as `AWAR Cycle 1`, `1.00 AWAR` (name, symbol and decimals come from the registry).
  - Blocklisting on the real deny list (`0x403`): a denied address's spend is rejected by the node (`Address ... is denied for coin ...::cycle_1::CYCLE_1`) and works again once removed.
  - Global pause: all spends are rejected (`Coin type is globally paused for use`), the OU can still mint while paused, and spends work again after the pause is lifted.
- **Findings from the rehearsal:**
  - Config floors bite. Any type holding `VAULT_BORROW` (`MintCoin`, `MintAllowance`, `BurnCoin`) needs an approval threshold of at least 80% (`EThresholdBelowMinimum`, abort 12). `AdoptCurrency` (`VAULT_STORE`) has no floor. A first attempt at 50% for `MintCoin` aborted.
  - Mint proposals need the `borrow_scope` set to `type_permissions::currency_scope<T>()`, applied in the enable config.
  - The framework publish needs a gas budget well above 0.5 SUI. The script uses 2 SUI.
  - Use a throwaway client config for localnet runs. `sui start` binds JSON-RPC to `0.0.0.0` whatever the node config says.
- **Not verified:** testnet, multi-member boards and real vote timing and delays (the rehearsal uses a single member and zero delay), `BurnCoin` and `MintAllowance` on a real chain, wallet and explorer rendering beyond the CLI, and the receive-side deny effect that only starts at the next epoch.

## Open questions

- Target OU and network (testnet first).
- Coin name, symbol, decimals, description and icon.
- Initial supply: minted at creation, or zero until a `MintCoin` proposal, and whether a fixed cap is needed.
- Custody of `DenyCapV2` and `MetadataCap` (ADR 0001).
- Whether the package should depend on `armature_proposals` for adoption tests, or adoption stays a manual or scripted step.
