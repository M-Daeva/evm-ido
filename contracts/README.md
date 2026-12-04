# Solidity port (0.8.30)

> **⚠ Status note (user feedback, 2026-12-04 13:36):** the user asked only for the Rust
> sketch to be *rewritten in Solidity types/signatures* (they didn't know the Rust type
> equivalents in Solidity) — not for the contract logic to be implemented. The full
> logic below was generated ahead of that intent. **The code is preserved as a draft,
> but it must be revised after the design/technical documentation is completed** (the
> docs phase is the next planned task; per-contract specs will then be implemented
> against the docs, not the other way around).

A 1:1 port of the design sketch in `src/main.rs` (CosmWasm-style) to self-contained
Solidity 0.8.30 — **zero external dependencies** (no OpenZeppelin; everything is
hand-rolled in `utils/`, `proxy/`, `token/`). All decisions from `DISCUSSION.md` §8
(D1–D28) are implemented; the per-contract full specs are the docs-phase deliverable.

Compiled clean with solc 0.8.30 (via the globally installed foundry — nothing is
installed inside the repo; no `foundry.toml` is committed).

## Files

| File | Contents |
|---|---|
| `interfaces/IERC20.sol` | Minimal ERC20 (fund tokens: USDC/USDT) |
| `interfaces/IVRF.sol` | VRF adapter interface — Supra dVRF V3 router implements it natively |
| `interfaces/IPresale.sol` | Presale subset used by Vesting + shared `PresaleConfig`/`UserPosition` structs |
| `interfaces/IMinter.sol` | Minter subset used by Vesting (`mint`, `tokenOwner`) |
| `interfaces/IUniswapV3Pool.sol`, `interfaces/ISwapRouter.sol` | Uniswap V3 claim-swap surface |
| `utils/Initializable.sol` | Init guard for UUPS implementations (no constructors through proxies) |
| `utils/UUPSUpgradeable.sol` | Minimal UUPS (ERC-1967 slot, `__self` proxy-only guard, `upgradeToAndCall`) |
| `utils/TwoStepAdmin.sol` | 2-step admin rotation (D12): `transferAdminOwnership`/`acceptAdminOwnership` |
| `utils/ReentrancyGuard.sol` | `nonReentrant` (proxy-storage-safe: no constructor init) |
| `utils/MerkleProof.sol` | OZ-compatible proof verification |
| `utils/SafeERC20.sol` | Safe transfer/approve/decimals (USDT returns no value) |
| `proxy/ERC1967Proxy.sol` | The UUPS proxy deployed by the factory |
| `proxy/Create2Deployer.sol` | CREATE2 factory → deterministic proxy addresses on every chain (D13) |
| `token/IdoToken.sol` | The ERC20: 6 decimals (D11), minter-gated mint, `burn`/`burnFrom` |
| `Minter.sol` | Token factory (EIP-1167 clones) + Minter/Faucet modes |
| `Presale.sol` | Whitelisted sale + Supra dVRF boost + fee-on-withdraw |
| `Vesting.sol` | Linear vesting + optional Uniswap V3 claim swap + flash loans |

## Rust → Solidity mapping

Naming: the `try_` prefix (CW result convention) is dropped; Rust names are tagged in
the NatSpec (`/// @dev Rust: try_...`). `String` addresses → `address`; tuple keys →
nested mappings (`mapping(address => mapping(address => ...))`).

| Rust (`src/main.rs`) | Solidity | Note |
|---|---|---|
| `constructor(...)` | `initialize(...)` + `ERC1967Proxy` constructor | UUPS: init state via delegatecall, not constructor |
| `GlobalConfig.admin` + `RotationState` | `TwoStepAdmin.rotationState` + per-contract config struct | rotation state shared base |
| `try_update_config` (Option fields) | `updateConfig(ConfigUpdate calldata)` | Options → `setX` flags struct (EVM has no null) |
| `try_confirm_admin_rotation` | `transferAdminOwnership` / `acceptAdminOwnership` | 2 steps as separate functions |
| `try_consume_randomness` | `fulfillRandomWords(uint256,uint256[])` | name is the Supra `functionSig` string |
| `U256` params | `uint256` | ABI-native |
| `u64` storage fields | `uint64` in storage structs | ABI auto-widens to uint256 → the §5.4 convention holds without casts |
| `Vec<String>` | `address[]` | |
| `Option<String>` | `address` + zero = unset | e.g. `vrfRouter`, `liquidityPool`, `merkleRoot == bytes32(0)` |
| `Option<Vec<String>>` (minter whitelist) | `bool whitelistEnabled` + `address[]` | false = permissionless; true+[] = nobody (Some([])) |
| `Option<u64>` (`UserPosition.bought` in vesting) | `uint64 bought` + `bool hasBought` | explicit presence flag |
| `Mode` enum | `uint8 mode` (`MODE_MINTER=1`, `MODE_FAUCET=2`) + flat option fields | |
| CW implicit map keys | explicit params | `createPresale(vestingToken, ...)`, `createVesting(vestingToken, ...)`, `withdrawRevenue(vestingToken, ...)` |
| `query_*` getters | `config()`, `rotationState()` (auto), `presaleConfig()`, `presaleStats()`, `userPosition()`, `vestingConfig()`, `vestingStats()`, `tokenConfig()`, `lastMintDate()` (auto) | |
| "indexer queries" (`query_*_list`) | dropped — indexer API, not contract methods (D2/D19) | events are the data layer |
| Event comments | real `event` declarations | signatures per §9.5 |

Added params with no Rust equivalent (CW proof bytes / keys carry the data there):

- `initialize(initialAdmin, ...)` — the proxy is deployed by `Create2Deployer`, so the
  deploy-time `msg.sender` is not the admin.
- `createAccount(..., baseAllocation, proof)` — leaf data passed explicitly.
- `claim(..., bought, proof)` — same, merkle-mode first claim.
- `flashLoan(vestingToken, amount, feeToken)` — the fee token is picked from the
  whitelist (the `FlashLoanTaken` event carries it).
- `createToken(name, symbol, mode, minterWhitelist, claimableAmount, claimCooldown, maxSupply)`
  — `Mode` flattened.
- `Minter.tokenImplementation` (+ `setTokenImplementation`) — the EIP-1167 template
  address; no CW analog. Existing clones keep their original implementation.

## Storage packing (verified via `forge inspect`)

Structs are ordered so solc packs them tightly (solc packs members sequentially and
never back-fills a slot — small fields must precede 32-byte fields):

| Struct | Slots |
|---|---|
| `Presale.GlobalConfig` | 3 |
| `Presale.PresaleConfig` (mapping value) | 4 |
| `Presale.PresaleStats` | 1 |
| `Presale.UserPosition` | 2 |
| `Presale.RandomnessRequest` | 3 |
| `Vesting.GlobalConfig` | 4 |
| `Vesting.VestingConfig` | 3 |
| `Vesting.VestingStats` | 1 |
| `Vesting.UserPosition` | 1 |
| `Minter.TokenConfig` | 3 |
| `TwoStepAdmin.RotationState` | 2 |

Hot paths: `buy` reads 1 presale config + 1 position + 1 stats struct;
`claim` reads 1 vesting config + 1 position + 1 stats struct.

## Key semantics implemented

- **Presale**: merkle leaf `keccak256(abi.encodePacked(buyer, uint64 baseAllocation))`;
  config immutable after `startDate`; fee bps snapshotted at creation (D22);
  `withdrawRevenue` withdraws all available, fee → admin; buy amount = vesting tokens,
  cost = `floor(scaledPrice * vesting / PRICE_SCALER)` (`PRICE_SCALER = 1e6`),
  pulled via `transferFrom` (approve+aggregator-swap+buy are one atomic userOp, D5).
- **VRF (D17/D24/D28)**: `createAccount` stores `mapping(nonce → position)` and calls
  `IVRF(vrfRouter).generateRequest(FUNCTION_SIG, 1, 1, 0, vrfClientAddress)`;
  `fulfillRandomWords` is pause-exempt, never reverts, ignores unknown/duplicate/timed-out
  nonces; `randomness = rngList[0] % scaler`; `max = floor(base + base*randomness/scaler)`,
  saturating into uint64; buy reverts until fulfilled or
  `createdAt + randomnessRequestTimeout`. `maxAllocationScaler` is capped at
  `type(uint128).max` at config time so the boost arithmetic cannot overflow.
  No VRF → `max == base` immediately.
- **Vesting (D4/D7/D20/D25/D27)**: pure linear from `startDate`; cliff =
  `startDate − presale.endDate` validated at create/update; bought resolved once on the
  first claim (presale link takes precedence over the merkle root); flash loan = all
  unclaimed, one outstanding, fixed fee → admin (+`flashFeesAccrued`), repayment
  auto-deducted from claims and only the net payout is minted; swap via Uniswap V3
  `exactInputSingle` with `tokenOut`/fee read from the pool (no fee-tier field, 10.3),
  `minAmountOut != 0` = swap, `expiredAt` required + enforced on the swap path only (D27).
- **Common**: 2-step admin rotation (7-day hardcoded window, D12), pause (all non-admin
  actions except the VRF callback), reentrancy guards + CEI on `buy`, `withdrawRevenue`,
  `createAccount`, `claim`, `flashLoan`; single `ConfigUpdated` event per contract
  emitted on `updateConfig` and on both rotation steps (D21); custom errors.
- **Events** exactly as in DISCUSSION.md §9.5.

## Deploying (docs phase will spec this fully)

All three contracts are UUPS: deploy implementations, then deploy `ERC1967Proxy` via
`Create2Deployer.deploy(salt, abi.encodePacked(type(ERC1967Proxy).creationCode,
abi.encode(impl, initData)))`. All proxy addresses are precomputable from the salts, so
the vesting init can reference the presale address before anything is deployed (D13).
Order: deploy `IdoToken` impl → minter proxy (init with the token impl) → presale proxy →
vesting proxy (init with minter + presale). Supra whitelisting/deposits are viem ops
scripts (D18); the paymaster, Envio indexer and export script are separate deliverables.

## Compile check

```sh
# from a scratch dir (nothing installed in the repo):
mkdir -p /tmp/verify && cp -r contracts /tmp/verify/contracts && cd /tmp/verify
printf '[profile.default]\nsrc = "contracts"\nout = "out"\nlibs = []\n' > foundry.toml
forge build        # uses the globally installed forge; solc 0.8.30 is fetched on demand
forge build --sizes
```

Runtime sizes (EIP-170 limit 24,576 B): Presale 23,088 (margin ~1.5 kB — future
additions may need `via_ir` or splitting), Vesting 21,925, Minter 13,631, IdoToken 6,197.

## Open items for the docs phase

- Emitting `ConfigUpdated` in `initialize` (currently only on updates/rotation, per D21)
  — decide for indexer genesis.
- Upgrade-layout discipline + whether to move configs to ERC-7201 namespaced storage.
- Test plan (§9.6): mock Supra router unit tests, fork tests, testnet staging.
