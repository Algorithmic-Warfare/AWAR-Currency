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
2. Enable each currency proposal type on the OU with an `EnableProposalType` vote, then `admin_ops::execute_enable_proposal_type<T>`. This works before the currency exists, as long as the `CYCLE_N` module is already published (the type name is needed), so a Tribe can enable a cycle's types ahead of its creation. The OU needs a unique display key per enabled type: enabling `AdoptCurrency<CYCLE_2>` under the key already used for `CYCLE_1` aborts with `EDisplayKeyTaken`, so use one key per cycle, such as `AdoptCurrency_c2`. Config floors apply (see Consequences).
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

## Decisions (2026-12-12)

- **Symbol `AWAR$` and 9 decimals.** `$` is printable ASCII, so the registry accepts it. Symbol and decimals are fixed per coin type; a mistake is fixed by the next cycle's type. With 9 decimals the `u64` supply ceiling is about 18.4 billion whole coins.
- **Initial supply is zero.** Every coin comes from a `MintCoin` proposal. No hard cap is set. No further supply mechanism is planned (decided 2026-12-16): no hard cap, no emission schedule, no automatic burn.
- **Only the OU owner mints and burns (decided 2026-12-16).** The target OU is `0x3d7e0900dfd8be73c144ac1d6a08e960f86d443e3fb0afee21449721be5a04c2` on testnet (`live`). On 2026-12-16 its governance was a Board with one member, the wallet `0xcb53…e208` of the character Ergod. It is a root OU: no controller can act on it from above, execution was not paused, and no bypass type was set up. So every `MintCoin<T>` and `BurnCoin<T>` vote needs Ergod's approval, and nobody else can propose a passing one. To keep it that way:
  - Enable only `AdoptCurrency<T>`, `MintCoin<T>` and `BurnCoin<T>`. Do not enable `MintAllowance<T>` or `ConfigureMintAllowance<T>`: an allowance lets its holder mint without a vote.
  - Set `MintCoin<T>` and `BurnCoin<T>` to an approval threshold of 100% (10000 bps). Then, even if members are added later, nothing is minted or burned without Ergod's vote. With 100%, though, any one later member can also block a mint.
  - Adding a member is an `AddMember` vote (50%), so while the board has one member only Ergod can add one. Any change to the board, or to these thresholds, reopens this decision.

- **Testnet is production.** The game is not on mainnet, so the testnet deployment is the real one.
- **Adoption tests depend on `armature_proposals`.** Whether that dependency lives in the main package or stays in `integration/armature` is still to be settled; the published package should not need Armature to build.
- **Making the package immutable** (destroying the `UpgradeCap`) is a much later decision.
- **Icon (decided 2026-12-16).** `assets/awar-icon.png`, design CI1 (the brush mark, white on ink), 512 × 512 PNG, chosen in design-explorations experiment-002; CI2 (ink on amber) is the fallback. The repo is public so the file can be fetched without a login. `icon_url` at create is the raw URL pinned to commit `8efbc85`:
  `https://raw.githubusercontent.com/Algorithmic-Warfare/AWAR-Currency/8efbc85c7b9ea14897621c3c9a82d1ac10e4fc0f/assets/awar-icon.png`
  The pinned URL serves this exact file whatever happens on branches later. The `MetadataCap` holder can change the icon after creation (ADR 0001).
- **Regulation: keep `make_regulated` (decided 2026-12-16).** The framework marks `coin_registry::make_regulated` as deprecated in favour of `make_compliance_regulated`, so `sui move build` warns. The warning is deliberate:
  - The live Armature release only governs a `DenyCapV2<T>`. Its pause, unpause and deny-address proposals look for one in the OU vault, and nothing in Armature handles a `ComplianceCap<T>`. AWAR-Currency's tests and localnet scripts also expect `DenyCapV2`.
  - `make_compliance_regulated` (the `sui::coin_regulation` freeze list) adds permanent freezes and seizure from frozen addresses. Both are supported on testnet (protocol 146), but AWAR$ needs neither now.
  - **Migration path:** `coin_registry::migrate_to_compliance_cap` turns the `DenyCapV2` into a `ComplianceCap` with the same object id. It is one-way and ignores the legacy deny list from then on, so every denied address must be frozen again in the same transaction. Migrate once Armature can govern a `ComplianceCap`, or if seizure is needed. While the cap stays in the character wallet (see Initial custody), the migration needs no vote.

## Open questions

None.

## Initial custody

The currency is published and created with the Tribe owner's Frontier character wallet. That wallet is therefore the initial holder of the `DenyCapV2`, `MetadataCap`, `AdminCap` and `UpgradeCap`. The `TreasuryCap` goes straight into the OU vault, so minting stays governed by votes.

All four caps have `key, store`, so they can later move to a multisig or another wallet with a plain transfer. No migration is needed.

A cap follows the wallet address, not the Frontier `Character`. The world admin can change a character's address (`update_address`), and a cap already sent to the old address does not follow. Treat the wallet as the custodian, and move the caps deliberately if the character's address changes.

### Decision: character wallet for now, multisig later

No hardware wallet is available yet, so the `DenyCapV2`, `MetadataCap`, `AdminCap` and `UpgradeCap` stay in the character wallet. The `TreasuryCap` is still adopted into the OU vault, so minting stays governed by votes. Move the four caps to a multisig once signers with separate devices exist; the rehearsal below shows the move is one transaction.

Until then, the exposure is that one compromised key can blocklist holders, run the global pause, create or upgrade currencies, and rename the coin. It cannot mint, because the `TreasuryCap` is in the OU.

### Long-term custody: multisig (verified on localnet, not yet adopted)

Holding these caps in a character wallet that is also used for gameplay concentrates risk: one leaked key could blocklist anyone or run the global pause, and the `UpgradeCap` and `AdminCap` can change or create currencies. The recommended end state is a Sui multisig (k-of-n, up to 10 keys), with the character wallet used only as the temporary publisher.

`integration/localnet/rehearse-multisig.sh` verified, on a throwaway localnet with a 2-of-3 multisig:

- `create` can send the `DenyCapV2` and `MetadataCap` straight to the multisig address, and the `AdminCap` and `UpgradeCap` follow in a second transaction. The creating wallet then holds none of them.
- The creating wallet alone cannot blocklist or rename (`owned by account address ..., but given owner/signer`).
- One signature of three is refused by the chain (`Insufficient weight=1 threshold=2`), and so is a plain single-key signature on the multisig's transaction.
- Two of three can blocklist and restore a holder, run and lift the global pause, and rename the coin with the `MetadataCap`.
- A multisig's address is derived from its public keys, weights and threshold, so signers cannot be swapped in place. Rotation is one multisig-signed transaction that moves all four caps to a new multisig. Afterwards the old multisig is refused (`Transaction was not signed by the correct sender`), the new one works, and the removed signer cannot take part (`Invalid generic signature`).

Practical notes:

- Each signer keeps their own private key on their own device. What must be backed up and shared is the multisig configuration (public keys, weights, threshold), which is not secret.
- Use 2-of-3 with equal weights. 1-of-n is single-key risk repeated, and n-of-n is bricked by one lost key.
- On this CLI (1.72.2) `sui keytool --keystore-path` is ignored and keytool falls back to the default wallet. Point it at another keystore with `SUI_CONFIG_DIR`, as the script does.
- Not verified: hardware-wallet signing, mixed key schemes, and a multisig on testnet.
