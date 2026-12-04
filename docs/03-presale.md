# 03 — Presale contract spec

> Rust source: `presale` module of `src/main.rs`. Solidity: `contracts/Presale.sol`
> (draft — to be revised against this spec). Decisions referenced: D5/D6/D8/D9/D10/D16/
> D17/D18/D21/D22/D24/D27/D28; Supra details in 06-vrf-integration.

## 1. Purpose

Collects IDO funds for a **(fundraiser, vesting_token) pair**: whitelisted users buy a
vesting token for a whitelisted 6-decimal stablecoin. Optional Supra dVRF connection
boosts allocations above the merkle base. Config immutable after `start_date`; fee
(bps, snapshotted per presale) charged on revenue withdrawals.

## 2. Constants

```solidity
uint256 PRICE_SCALER = 1e6;                              // scaled_price = 1e6 * price
uint256 FEE_BPS_DENOMINATOR = 10_000;
uint8   RNG_COUNT = 1;                                   // D18/D24: only rngList[0] is used
uint256 NUM_CONFIRMATIONS = 1;                           // tunable (Supra: 1..20)
string  FUNCTION_SIG = "fulfillRandomWords(uint256,uint256[])"; // must match the callback ABI
```

## 3. State layout (namespace `ido.presale.storage.v1`, D-docs-2)

All offsets are relative to the namespace base slot.

### 3.1 `GlobalConfig` — 4 fixed slots (slot 0–3)

| Field | Slot | Bytes | Notes |
|---|---|---|---|
| `address vrfRouter` | 0 | 0..20 | Supra router / IVRF adapter; `0` = VRF off |
| `address vrfClientAddress` | 1 | 0..20 | D28: Supra client wallet passed to `generateRequest` |
| `uint32 randomnessRequestTimeout` | 2 | 0..4 | seconds; after it the allocation is final |
| `uint16 presaleFeeBps` | 2 | 4..6 | seeds new presales (snapshotted into each, D22) |
| `bool paused` | 2 | 6..7 | pause flag |
| `address[] fundTokenWhitelist` | 3 | length | elements at `keccak256(base+3)`; 6-decimal stablecoins |

### 3.2 `PresaleConfig` (mapping value) — 4 slots

key = `(fundraiser, vestingToken)` (`mapping(address => mapping(address => PresaleConfig))`)

| Field | Slot | Bytes |
|---|---|---|
| `address fundToken` | 0 | 0..20 |
| `uint64 scaledPrice` | 0 | 20..28 |
| `uint64 startDate` | 1 | 0..8 |
| `uint64 endDate` | 1 | 8..16 |
| `uint16 presaleFeeBps` | 1 | 16..18 | **snapshot** taken at `createPresale` (D22) |
| `bool initialized` | 1 | 18..19 | existence flag (EVM has no null) |
| `uint256 maxAllocationScaler` | 2 | 0..32 | capped at `type(uint128).max` |
| `bytes32 merkleRoot` | 3 | 0..32 | leaf: `keccak(packed(buyer, uint64 base))` |

### 3.3 `PresaleStats` (mapping value) — 1 slot

key = `(fundraiser, vestingToken)`

| Field | Bytes |
|---|---|
| `uint32 buyers` | 0..4 |
| `uint64 sold` (vesting tokens) | 4..12 |
| `uint64 raised` (fund tokens) | 12..20 |
| `uint64 claimedByFundraiser` (of raised) | 20..28 |

### 3.4 `UserPosition` (mapping value) — 2 slots

key = `(user, fundraiser, vestingToken)` (3-level mapping)

| Field | Slot | Bytes |
|---|---|---|
| `uint64 createdAt` | 0 | 0..8 |
| `uint64 maxAllocation` | 0 | 8..16 | base at `createAccount`; boosted at fulfill |
| `uint64 bought` | 0 | 16..24 |
| `bool isMaxAllocationUpdated` | 0 | 24..25 | false at `createAccount`; true at fulfill / no-VRF |
| `uint256 vrfNonce` | 1 | 0..32 | links to the reverse request map |

### 3.5 `RandomnessRequest` (mapping value) — 3 slots

key = `nonce` (`mapping(uint256 => RandomnessRequest)`) — **reverse lookup** (D17): the
callback carries only `(nonce, rngList)`, so the position is recovered from the nonce.

| Field | Slot | Bytes |
|---|---|---|
| `address user` | 0 | 0..20 |
| `address fundraiser` | 1 | 0..20 |
| `address vestingToken` | 2 | 0..20 |
| `bool exists` | 2 | 20..21 | deleted when consumed/ignored |

## 4. Functions

### 4.1 Admin & rotation

| Function | Caller | Modifiers | Semantics |
|---|---|---|---|
| `initialize(initialAdmin, vrfRouter, vrfClientAddress, randomnessRequestTimeout, fundTokenWhitelist, presaleFeeBps)` | proxy constructor | `initializer` | sets config; validates (§4.6); **emits `ConfigUpdated`** (D-docs-1) |
| `updateConfig(ConfigUpdate)` | admin | `onlyAdmin` | partial updates via `setX` flags; validates result; emits `ConfigUpdated` |
| `transferAdminOwnership(newAdmin)` | admin | `onlyAdmin` | rotation step 1 (02 §4) |
| `acceptAdminOwnership()` | pending admin | — | rotation step 2 (02 §4) |
| `upgradeToAndCall(...)` | admin, via proxy | `onlyProxy` + `onlyAdmin` | UUPS |

### 4.2 Fundraiser

**`createPresale(vestingToken, fundToken, scaledPrice, startDate, endDate, maxAllocationScaler, merkleRoot)`**
— permissionless (D9: no minter link; users verify the pair). `msg.sender` = fundraiser.

Reverts: `Paused` | `ZeroAddress` (fund/vesting token) | `PresaleAlreadyExists` |
`InvalidDates` (`endDate > startDate`) | `InvalidConfig` (`scaledPrice > 0`, `merkleRoot != 0`,
`0 < maxAllocationScaler <= 2^128`) | `FundTokenNotWhitelisted` | `InvalidFundTokenDecimals`
(`decimals() == 6`).

Effects: config + `initialized = true`; `presaleFeeBps` **snapshotted** from the global.
Event: `PresaleCreated(fundraiser, vestingToken, fundToken, scaledPrice, startDate, endDate, merkleRoot)`.

**`updatePresaleConfig(vestingToken, PresaleConfigUpdate)`** — fundraiser only, **before
`startDate` only** (after start the config is immutable). `msg.sender` is the key.

Reverts: `Paused` | `PresaleNotFound` | `ConfigImmutable` (`now >= startDate`) | per-field
validations as in `createPresale` | `InvalidDates` on the result. Event: `PresaleConfigUpdated`.

**`withdrawRevenue(vestingToken, recipient)`** — withdraws **all** available at any moment (D8).
`recipient == 0` → the fundraiser.

```
available       = raised − claimedByFundraiser            (> 0 else NothingToWithdraw)
fee             = available · presaleFeeBps / 10_000      (snapshot value, D22)
fundraiserAmount = available − fee
```

CEI: `claimedByFundraiser = raised` **before** the transfers (all effects first). Transfers:
`fundToken.safeTransfer(recipient, fundraiserAmount)`, then `fundToken.safeTransfer(admin, fee)`.
Event: `RevenueWithdrawn(fundraiser, vestingToken, recipient, fundraiserAmount, fee)`.

### 4.3 User

**`createAccount(fundraiser, vestingToken, baseAllocation, proof)`** — `msg.sender` = user;
merkle proof required, **single execution** per (user, presale) (D10). `baseAllocation` is an
explicit param (in CosmWasm the proof bytes carry the leaf data).

Reverts: `Paused` | `PresaleNotFound` | `PresaleEnded` (`now >= endDate` — no VRF spend after
the sale) | `AccountAlreadyExists` (`createdAt != 0`) | `InvalidProof`.

Effects (CEI order): `createdAt = now`, `maxAllocation = baseAllocation`; then:
- **VRF configured** (`vrfRouter != 0`): `nonce = IVRF(vrfRouter).generateRequest(FUNCTION_SIG, 1, 1, 0, vrfClientAddress)`;
  `vrfNonce = nonce`; store `RandomnessRequest(user, fundraiser, vestingToken, exists=true)`.
  (If `generateRequest` reverts — e.g. the Supra deposit is below min balance — the whole tx
  reverts atomically; the user retries.)
- **No VRF**: `isMaxAllocationUpdated = true` immediately (base is final, D17).

Event: `AccountCreated(user, fundraiser, vestingToken, baseAllocation, vrfNonce)`.

**`buy(fundraiser, vestingToken, vestingTokenAmount)`** — `msg.sender` = user; the amount is the
**vesting-token amount wanted** (D16).

Reverts: `Paused` | `PresaleNotFound` | `PresaleNotActive` (`now ∈ [startDate, endDate]`,
end inclusive) | `ZeroAmount` | `AccountNotCreated` | `RandomnessPending` (§6) |
`MaxAllocationExceeded` | `SoldOverflow` / `RaisedOverflow` (u64 stats caps).

Effects (CEI): stats (`sold`, `raised`, `buyers++` on the first buy) and `bought += amount`
**before** the transfer; then

```
fundTokenAmount = floor(scaledPrice · vestingTokenAmount / PRICE_SCALER)     (floor favors the buyer, D16)
fundToken.safeTransferFrom(msg.sender, address(this), fundTokenAmount)
```

The approval comes from the same atomic userOp that composed the aggregator swap (D5/D16).
Event: `Bought(user, fundraiser, vestingToken, vestingTokenAmount, fundTokenAmount, maxAllocation)`.

### 4.4 VRF callback

**`fulfillRandomWords(nonce, rngList)`** — the Supra callback (`msg.sender` must equal the
configured `vrfRouter`; otherwise return). **Pause-exempt, never reverts** (D17): Supra
auto-retries failed callbacks every 6h for up to 48h — a revert wastes the retry budget.

```
if (msg.sender != vrfRouter || rngList.length == 0) return;
req = _vrfRequests[nonce]; if (!req.exists) return;                       // unknown → ignore
p = positions[req.user][req.fundraiser][req.vestingToken];
if (p.isMaxAllocationUpdated || now >= p.createdAt + randomnessRequestTimeout) {
    delete _vrfRequests[nonce]; return;                                    // duplicate / timed out → ignore (D17)
}
randomness = rngList[0] % maxAllocationScaler;                             // bounded to [0, scaler), D24
p.maxAllocation = saturateU64(p.maxAllocation + p.maxAllocation * randomness / scaler);  // boost < 100%
p.isMaxAllocationUpdated = true;
delete _vrfRequests[nonce];
emit RandomnessFulfilled(user, fundraiser, vestingToken, randomness);
```

### 4.5 Getters (single-item only — D2/D19)

`config()`, `rotationState()` (auto), `presaleConfig(fundraiser, vestingToken)`,
`presaleStats(fundraiser, vestingToken)`, `userPosition(user, fundraiser, vestingToken)`.
All list queries are served by the indexer (08).

### 4.6 Global config validation (on `initialize`/`updateConfig`)

```
presaleFeeBps <= 10_000
(vrfRouter == 0) == (vrfClientAddress == 0)          // D28: set/unset together
vrfRouter != 0  ⇒  randomnessRequestTimeout > 0
```

## 5. Events

Per §9.5 of DISCUSSION.md; `ConfigUpdated` per 02 §9.1. Signatures:

```solidity
event PresaleCreated(address indexed fundraiser, address indexed vestingToken, address fundToken,
    uint64 scaledPrice, uint64 startDate, uint64 endDate, bytes32 merkleRoot);
event PresaleConfigUpdated(address indexed fundraiser, address indexed vestingToken);
event AccountCreated(address indexed user, address indexed fundraiser, address indexed vestingToken,
    uint64 baseAllocation, uint256 vrfNonce);
event RandomnessFulfilled(address indexed user, address indexed fundraiser, address indexed vestingToken,
    uint256 randomness);
event Bought(address indexed user, address indexed fundraiser, address indexed vestingToken,
    uint256 vestingTokenAmount, uint256 fundTokenAmount, uint64 maxAllocation);
event RevenueWithdrawn(address indexed fundraiser, address indexed vestingToken, address recipient,
    uint256 fundraiserAmount, uint256 feeAmount);
```

## 6. VRF state machine (D17)

```mermaid
stateDiagram-v2
    [*] --> BaseFinal: createAccount, no VRF configured
    [*] --> Pending: createAccount, VRF configured

    Pending --> Boosted: fulfillRandomWords in time
    Pending --> Pending: duplicate / unknown nonce / wrong caller — ignored
    Pending --> BaseFinal: timeout passes, buy unlocked at base

    note right of Boosted
        max = base · (1 + rnd / scaler)
    end note
    note right of BaseFinal
        allocation FINAL: late callbacks are ignored
        (the timeout guard lives inside the callback)
    end note
```

`buy` guard: `revert RandomnessPending()` iff `!isMaxAllocationUpdated && now < createdAt + timeout`.
After the timeout the buy proceeds at base — and because the timeout guard lives **inside the
callback**, a late word can never re-open the allocation. The indexer derives the displayed
allocation from `AccountCreated`/`RandomnessFulfilled`/`Bought` + the timeout.

## 7. Errors

```solidity
error Paused(); error ZeroAmount(); error InvalidConfig(); error InvalidDates();
error PresaleAlreadyExists(); error PresaleNotFound(); error ConfigImmutable();
error FundTokenNotWhitelisted(); error InvalidFundTokenDecimals(); error NothingToWithdraw();
error PresaleEnded(); error AccountAlreadyExists(); error AccountNotCreated();
error RandomnessPending(); error MaxAllocationExceeded(); error PresaleNotActive();
error SoldOverflow(); error RaisedOverflow();
```

## 8. Invariants & edge cases

- `bought ≤ maxAllocation ≤ uint64.max` per position; `sold`/`raised` fit u64 (checked).
- The scaler cap (`≤ 2^128`) keeps the boost arithmetic overflow-free:
  `base ≤ 2^64`, `randomness < 2^128` → `base · randomness < 2^192`.
- `createAccount` is blocked after `endDate` — the protocol doesn't pay for VRF on a dead sale.
- Buying during `[startDate, endDate]` inclusive; the config is frozen **at** `startDate`
  (updates require `now < startDate`).
- Fee snapshot (D22): a later global `presaleFeeBps` change never touches existing presales.
- No `hard_cap` field, no on-chain supply validation (D6/D23): the cap is
  Σ whitelist max_allocations; the fundraiser budgets vs the token's `maxSupply`.
- `fulfillRandomWords` must remain **non-reverting** across all future upgrades — this is a
  stated invariant, tested (10-testing §3).

## 9. Gas & size notes

Hot path `buy`: reads 1 `PresaleConfig` (4 slots) + 1 `UserPosition` (2) + 1 `PresaleStats` (1),
writes position + stats, one `transferFrom`. Contract size (draft, pre-revision): **23,088 B**
against the EIP-170 limit of 24,576 B — margin ~1.5 kB; future additions may require `via_ir`
or splitting the contract. Watch this in CI (10-testing §6).

## 10. Revision checklist (draft → spec)

- [ ] Emit `ConfigUpdated` in `initialize` (D-docs-1).
- [ ] Move state to the `ido.presale.storage.v1` ERC-7201 namespace (D-docs-2).
- [ ] Keep §3 layout byte-exact (field order is the spec).
