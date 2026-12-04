# 02 — Shared infrastructure & conventions

Everything the three upgradeable contracts (Minter, Presale, Vesting) share. The per-contract
docs (03–05) assume this file.

## 1. Contract inventory

| Contract | Upgradeable | Deployed via | Note |
|---|---|---|---|
| `Create2Deployer` | no | plain tx (deterministic via nonce-0 key) | deploys everything else |
| `ERC1967Proxy` | — | `Create2Deployer.deploy` | one per contract, per chain |
| `Minter` / `Presale` / `Vesting` | UUPS | implementation via deployer, proxy via deployer | proxy holds all state |
| `IdoToken` | no | EIP-1167 clone, CREATE2 by the minter | implementation deployed once via deployer |
| `Paymaster` | yes (own scheme) | see 07-paymaster | separate project |

## 2. Upgradeability & storage

### 2.1 UUPS pattern (D3)

- `UUPSUpgradeable` (hand-rolled, zero deps): the **ERC-1967 implementation slot**
  `0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc` holds the
  implementation address; `upgradeToAndCall(newImpl, data)` is `onlyProxy` (the `__self`
  immutable guard) + `_authorizeUpgrade` = `onlyAdmin` in every contract.
- Proxy: `ERC1967Proxy(implementation, initData)` — stores the implementation, then
  `delegatecall`s `initData` (the `initialize(...)` call) into the proxy's storage.
- Upgrades keep the proxy address → the Supra contract-whitelist, paymaster whitelist and
  indexer configs survive upgrades.

### 2.2 Upgrade-safety rules (binding)

1. **Storage layout is append-only across upgrades.** Existing slots may not move, shrink,
   or be reused. Per-contract layouts are pinned in 03–05.
2. **Namespaced storage (D-docs-2):** each contract's mutable state lives at an
   **ERC-7201** slot: `keccak256(abi.encode(uint256(keccak256(namespace)) - 1)) & ~bytes32(uint256(0xff))`.
   The revision implements one `layout()` storage library per contract (pattern below);
   inheritance linearization then has *no* effect on state, and cross-contract/bases
   collisions are impossible by construction.

   | Namespace | Owner |
   |---|---|
   | `ido.minter.storage.v1` | Minter state |
   | `ido.presale.storage.v1` | Presale state |
   | `ido.vesting.storage.v1` | Vesting state |
   | `ido.twostepadmin.storage.v1` | shared `RotationState` |

   ```solidity
   library PresaleStorage {
       bytes32 internal constant NS = keccak256("ido.presale.storage.v1");
       function slot() internal pure returns (bytes32 s) {
           s = keccak256(abi.encode(uint256(NS) - 1)) & ~bytes32(uint256(0xff));
       }
       struct Layout { GlobalConfig config; mapping(...) presales; /* … */ }
       function layout() internal pure returns (Layout storage s) {
           bytes32 s_ = slot(); assembly { s.slot := s_ }
       }
   }
   ```
   Offsets inside each `Layout` keep the field order documented per contract.
3. **Small scalar base contracts** (`Initializable` flags, `ReentrancyGuard` status) keep
   plain private slots — they are frozen forever (never extended across upgrades).
4. Upgrade changes must be checked with a storage-layout diff (`forge inspect
   <Contract> storageLayout` before/after) in CI (10-testing §6).

### 2.3 Storage packing rules (solc)

- solc packs struct members **sequentially and never back-fills a slot**: small fields
  must be declared **before** 32-byte fields, and this order is part of the spec.
- Dynamic members (`address[]`, `string`, `bytes`) inside structs: the fixed part holds a
  **length slot**; elements live at `keccak256(slot_of_length)`.
- Mapping values: the struct layout starts at slot 0 *of the value*; the mapping key
  hash is computed by solc (`keccak256(paddedKey ++ baseSlot)` for the first level).
- Byte offsets are given per field in each contract doc (e.g. `slot 0: 0..20`).

## 3. Initialization

- Implementation constructors must **not** write state (invisible through the proxy).
  `initialize(...)` is `external initializer` and runs via the proxy's constructor
  `delegatecall`.
- `initialAdmin` is an **explicit param**: the proxy is deployed by `Create2Deployer`,
  so the deploy-time `msg.sender` is the deployer, not the admin.
- D-docs-1: `initialize` **emits `ConfigUpdated`** at the end (indexer genesis).

## 4. Two-step admin rotation (D12)

Shared base, state at `ido.twostepadmin.storage.v1`:

```
RotationState { address admin; uint64 rotationExpirationDate; address pendingAdmin }
slot 0: admin (0..20) | rotationExpirationDate (20..28)
slot 1: pendingAdmin (0..20)
```

| Function | Caller | Effect |
|---|---|---|
| `transferAdminOwnership(newAdmin)` | current admin | `pendingAdmin = newAdmin`, `rotationExpirationDate = now + ROTATION_PERIOD`; emits `ConfigUpdated` |
| `acceptAdminOwnership()` | the pending admin | within the window: `admin = pendingAdmin`, pending cleared; emits `ConfigUpdated` |

- `ROTATION_PERIOD = 7 days` — a hardcoded constant (D12).
- Errors: `NotAdmin`, `NotPendingAdmin`, `RotationExpired`, `ZeroAddress`.
- Both steps emit `ConfigUpdated` (D21).
- Rotation is **not** blocked by pause (admin actions work while paused).

## 5. Pause

- `paused` lives in each contract's global config; `updateConfig` is the only toggle.
- `whenNotPaused` guards **all non-admin actions**, with one exception:
  **`fulfillRandomWords` is pause-exempt** — a reverted callback loses the randomness
  forever (Supra retries are a limited budget; §5.1 of DISCUSSION.md).
- `updateConfig`, rotation steps, `upgradeToAndCall` and all getters work while paused.
- Admin actions are guarded by `onlyAdmin`, never by `whenNotPaused`.

## 6. Reentrancy & CEI

- `nonReentrant` (hand-rolled; **no constructor init** — the guard treats the
  zero-initialized proxy slot as "not entered" via a `!= 2` check) on every function that
  calls out: `buy`, `withdrawRevenue`, `createAccount` (VRF call), `claim`, `flashLoan`.
- **Checks → Effects → Interactions** on those paths: all state writes and stat updates
  happen before the external calls (`transferFrom`, `mint`, `generateRequest`, router
  swap); events fire after interactions.
- External token calls go through `SafeERC20` (USDT returns no value; failures bubble).
- Cross-contract reads (`vesting → presale`) are `view` calls → compiler-enforced
  `staticcall`, free of reentrancy risk (D13).

## 7. Data-type conventions (§5.4)

| Storage | Interface (params/returns/events) | Rationale |
|---|---|---|
| `uint64` for amounts/dates, `uint32` counts, `uint16` bps | `uint256` (and `uint64` where the ABI type was decided as such — see per-contract signatures) | packing in storage; ABI auto-widens `uint64` → `uint256`, so the convention holds without casts |
| `Option<String>` → `address`; `0` = unset | `address` | no null in EVM storage |
| `Option<Vec<String>>` → `bool xEnabled` + `address[]` | both | `false` = permissionless; `true` + `[]` = nobody |
| `Option<u64>` → `uint64` + `bool hasX` | `uint256` + `bool` | explicit presence flag |
| `Option` update params → `bool setX` flags in an update struct | calldata struct | `updateConfig(ConfigUpdate calldata u)` pattern |

**Do not "align" storage fields to U256** — this was a past mistake; storage stays small
for packing, interfaces are wide.

## 8. Merkle leaves

| Use | Leaf |
|---|---|
| Presale whitelist (`createAccount`) | `keccak256(abi.encodePacked(buyer, uint64 baseAllocation))` |
| Vesting export / merkle-mode claim | `keccak256(abi.encodePacked(user, uint64 bought))` |

Proof verification is OpenZeppelin-compatible: sibling pairs are value-ordered,
`keccak256(abi.encodePacked(lower, higher))` (`MerkleProof.verify`). The export script and
the frontend must use the same encoding (08-indexer-export §5).

## 9. Events

### 9.1 `ConfigUpdated` (D21 + D-docs-1)

One event per contract carrying the **full resulting config + rotation payload**; emitted
on `updateConfig`, **both** rotation steps, and (D-docs-1) at the end of `initialize`:

```
// Presale
event ConfigUpdated(address indexed admin, address pendingNewAdmin, uint64 rotationExpirationDate,
    address vrfRouter, address vrfClientAddress, uint32 randomnessRequestTimeout,
    address[] fundTokenWhitelist, uint16 presaleFeeBps, bool isPaused);
// Vesting
event ConfigUpdated(address indexed admin, address pendingNewAdmin, uint64 rotationExpirationDate,
    address minter, address presale, address dexRouter,
    address[] flashLoanFeeTokenWhitelist, uint256 flashLoanFee, bool isPaused);
// Minter
event ConfigUpdated(address indexed admin, address pendingNewAdmin, uint64 rotationExpirationDate,
    address[] whitelist, bool isPaused);
```

### 9.2 Domain events

Declared per contract (03–05). Rules:

- Emitted on every state-changing function, after effects (CEI order).
- ≤ 3 `indexed` fields (addresses/keys first) — these are the indexer's filter keys.
- `bytes32 merkleRoot` in creation events is **not** indexed (roots are filterable via the
  keyed token addresses; indexing costs gas on every emission).
- ERC20 `Transfer`/`Approval` are emitted by the token itself, not the minter
  (`Minted`/`FaucetClaimed` are the minter's own records).

## 10. Custom errors

- One `error` per failure condition, `<ContractName>-specific`, no string messages
  (gas + ABI clarity). Full lists per contract in 03–05; shared ones:
  `ZeroAddress`, `NotAdmin`, `NotPendingAdmin`, `RotationExpired`, `Paused`,
  `ReentrantCall`, `AlreadyInitialized`, `InvalidProof`, `NotProxy`,
  `InvalidImplementation`.

## 11. Interfaces (ABI contracts)

| Interface | Consumer | Notes |
|---|---|---|
| `IERC20` | presale, vesting | minimal ERC20 + `decimals()` |
| `IVRF` | presale | VRF adapter (06-vrf-integration); Supra's router satisfies it natively |
| `IMinter` | vesting | `mint`, `tokenOwner` |
| `IPresale` | vesting | `presaleConfig`, `userPosition` + shared structs |
| `ISwapRouter` | vesting | `exactInputSingle` only |
| `IUniswapV3Pool` | vesting | `token0`, `token1`, `fee` |

**ABI-identity rule:** structs shared between a contract and its interface
(`IPresale.PresaleConfig`, `IPresale.UserPosition`) must keep field order identical —
the vesting decodes presale return data with these layouts.

## 12. Constants

| Constant | Value | Where |
|---|---|---|
| `PRICE_SCALER` | `1e6` | Presale |
| `FEE_BPS_DENOMINATOR` | `10_000` | Presale |
| `ROTATION_PERIOD` | `7 days` | TwoStepAdmin |
| `RNG_COUNT` | `1` | Presale (only `rngList[0]` used) |
| `NUM_CONFIRMATIONS` | `1` (tunable) | Presale |
| `FUNCTION_SIG` | `"fulfillRandomWords(uint256,uint256[])"` | Presale — must match the callback ABI exactly |
| `DECIMALS` | `6` | IdoToken (D11) |
| `MODE_MINTER` / `MODE_FAUCET` | `1` / `2` | Minter |
| `max_allocation_scaler` cap | `type(uint128).max` | Presale (overflow-free boost arithmetic) |

## 13. Upgrade runbook (summary)

1. Compile the new implementation with the pinned settings (09-deployment §2) — bytecode
   must differ from the old one (self-check: `forge inspect` diff).
2. Storage-layout diff vs the deployed implementation: **append-only** (§2.2).
3. Deploy the implementation (via `Create2Deployer` with a new salt) — never reuse an
   implementation address.
4. Admin calls `upgradeToAndCall(newImpl, data)` on the proxy (`data` empty unless a
   migration function exists; migrations must be idempotent).
5. Verify on the explorer + emit post-upgrade smoke checks (10-testing §6).
