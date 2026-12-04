# 04 — Vesting contract spec

> Rust source: `vesting` module of `src/main.rs`. Solidity: `contracts/Vesting.sol`
> (draft — to be revised against this spec). Decisions referenced: D4/D7/D9/D13/D19/D20/
> D25/D27; Uniswap details in §9.4 of DISCUSSION.md.

## 1. Purpose

Distributes the vesting token on a **pure linear schedule** (0% at start, D7); cliff =
`startDate − presale_end_date` (≥ 0). Per-user `bought` is resolved **once** on the first
claim: from the linked presale contract (`staticcall`, takes precedence) or from a merkle
root (cross-chain mode). Mints via the minter (3-hop: vesting → minter.mint → token.mint).
Optionally swaps the claim through a **Uniswap V3 pool**. Users can **flash-loan** all their
unclaimed tokens (one outstanding loan per user per token) for a fixed fee in a whitelisted
stablecoin, sent to the admin.

## 2. State layout (namespace `ido.vesting.storage.v1`, D-docs-2)

### 2.1 `GlobalConfig` — 5 fixed slots

| Field | Slot | Bytes | Notes |
|---|---|---|---|
| `address minter` | 0 | 0..20 | mint authority (D13) |
| `address presale` | 1 | 0..20 | `0` = merkle mode only |
| `address dexRouter` | 2 | 0..20 | Uniswap V3 SwapRouter; `0` = swaps disabled |
| `uint64 flashLoanFee` | 3 | 0..8 | **storage u64 / interface uint256** (§5.4) |
| `bool paused` | 3 | 8..9 | |
| `address[] flashLoanFeeTokenWhitelist` | 4 | length | elements at `keccak256(base+4)`; 6-decimal stablecoins |

### 2.2 `VestingConfig` (mapping value) — 3 slots

key = `vestingToken` (`mapping(address => VestingConfig)`)

| Field | Slot | Bytes | Notes |
|---|---|---|---|
| `address fundraiser` | 0 | 0..20 | token owner per the minter registry |
| `uint64 startDate` | 0 | 20..28 | config mutable only before this |
| `uint64 endDate` | 1 | 0..8 | |
| `bool initialized` | 1 | 8..9 | existence flag |
| `address liquidityPool` | 1 | 9..29 | Uniswap V3 pool; `0` = plain claims only |
| `bytes32 merkleRoot` | 2 | 0..32 | `0` = presale-linked (or cross-chain root) |

**No fee-tier field** (D20, round-3 Q3): a V3 pool address uniquely pins `(token0, token1, fee)`
and the fee is immutable on the pool — the claim reads `pool.fee()` at execution time.

### 2.3 `VestingStats` (mapping value) — 1 slot

| Field | Bytes |
|---|---|
| `uint32 users` | 0..4 |
| `uint64 claimed` (total paid out) | 4..12 |
| `uint64 flashFeesAccrued` (counter, not a balance) | 12..20 |

### 2.4 `UserPosition` (mapping value) — 1 slot

key = `(user, vestingToken)` (`mapping(address => mapping(address => UserPosition))`)

| Field | Bytes | Notes |
|---|---|---|
| `uint64 bought` | 0..8 | set once on the first claim (presale link or merkle) |
| `uint64 loan` | 8..16 | current outstanding flash loan |
| `uint64 claimed` | 16..24 | lifetime claimed |
| `bool hasBought` | 24..25 | presence flag for `bought` (Option) |

## 3. Functions

### 3.1 Admin & rotation

| Function | Caller | Modifiers | Semantics |
|---|---|---|---|
| `initialize(initialAdmin, minter, presale, dexRouter, flashLoanFeeTokenWhitelist, flashLoanFee)` | proxy constructor | `initializer` | `flashLoanFee` u256 → u64 (bounds-checked); **emits `ConfigUpdated`** (D-docs-1) |
| `updateConfig(ConfigUpdate)` | admin | `onlyAdmin` | `setX` flags; `minter != 0` enforced; emits `ConfigUpdated` |
| `transferAdminOwnership` / `acceptAdminOwnership` | admin / pending | — | rotation (02 §4) |
| `upgradeToAndCall(...)` | admin, via proxy | `onlyProxy` + `onlyAdmin` | UUPS |

### 3.2 Fundraiser

**`createVesting(vestingToken, startDate, endDate, liquidityPool, merkleRoot)`** —
`msg.sender` must be the token **owner per the minter registry** (`IMinter(minter).tokenOwner`).
At least one source of `bought` amounts must exist (presale link or merkle root).

Reverts: `Paused` | `ZeroAddress` | `InvalidDates` (`endDate > startDate`) | `InvalidConfig`
(no presale link and `merkleRoot == 0`) | `NotTokenOwner` | `VestingAlreadyExists` |
`PresaleConfigNotFound` / `CliffTooShort` (§3.4) | `InvalidPool` (§3.5).

Event: `VestingCreated(vestingToken, fundraiser, startDate, endDate, merkleRoot)`.

**`updateVestingConfig(vestingToken, VestingConfigUpdate)`** — fundraiser only, **before
`startDate` only**. Same result-validation as `createVesting`.
Event: `VestingConfigUpdated`.

### 3.3 User

**`claim(vestingToken, recipient, minAmountOut, expiredAt, bought, proof)`** —
`msg.sender` = user; `recipient == 0` → user.

| Param | Semantics |
|---|---|
| `minAmountOut` | `0` = plain claim; `!= 0` = **swap path** (D20, confirmed 10.5): the whole claim reverts if the pool can't fill at this price |
| `expiredAt` | **required and enforced iff a swap executes** (D27): `revert Expired()` if `now > expiredAt`; flows into the router's `deadline`. Frontend sets now+20 min. Plain claims ignore it. |
| `bought`, `proof` | used **only on the first claim in merkle mode** (leaf data passed explicitly); ignored when the presale link is used |

Steps:

1. `now >= startDate` else `VestingNotStarted`.
2. **First claim** (`!hasBought`): resolve `bought` (§3.4); require `> 0`; `hasBought = true`;
   `stats.users++`.
3. **Payout** (linear schedule, D7):
   ```
   end'      = min(now, endDate)
   claimable = bought · (end' − startDate) / (endDate − startDate)
   payout    = claimable − claimed          (> 0 else NothingToClaim)
   ```
4. **Flash-loan repayment** (D4/D25): `loanRepaid = min(payout, loan)`; `loan -= loanRepaid`;
   `claimed += payout` (stats checked for u64 overflow). CEI: all effects before interactions.
5. **Deliver `net = payout − loanRepaid`**:
   - plain: `IMinter(minter).mint(vestingToken, net, to)` — **only the net is minted** (D25);
     if `net == 0` nothing is minted.
   - swap: `_swap(...)` (§3.6); if `net == 0` no swap is performed (nothing to sell).
6. Events: `FlashLoanRepaid(user, vestingToken, loanRepaid)` if `loanRepaid > 0`; then
   `Claimed(user, vestingToken, to, payout, loanRepaid, tokenOut)` (`tokenOut == 0` on plain claims).

**`flashLoan(vestingToken, amount, feeToken)`** — `msg.sender` = user; `feeToken` picked from
the whitelist (carried in the event).

Reverts: `Paused` | `VestingNotFound` | `NothingToClaim` (`!hasBought` — i.e. vesting started
and the position was resolved via a first claim) | `ZeroAmount` | `LoanOutstanding`
(`loan != 0` — **one outstanding loan per user per token**, D4) | `LoanTooLarge`
(`amount > bought − claimed` — the limit is **all unclaimed** = claimable + locked) |
`FeeTokenNotWhitelisted`.

Effects (CEI): `flashFeesAccrued += flashLoanFee`; `loan = amount`; then
`IMinter(minter).mint(vestingToken, amount, msg.sender)` (the loan is **minted on demand** —
it is an advance against unclaimed tokens, so per-user lifetime minted stays `≤ bought`, D25)
and `feeToken.safeTransferFrom(msg.sender, admin, flashLoanFee)`.
Event: `FlashLoanTaken(user, vestingToken, amount, feeToken, flashLoanFee)`.

Loan lifecycle (user's example, verified in D4): 100k bought, 5k claimed, 3k claimable,
92k locked → loan 95k; afterwards the claimable remainder is effectively frozen until
repayment (each claim repays `min(payout, loan)` first); after full repayment the position
continues normal vesting.

### 3.4 `bought` resolution & cliff

- **Presale link** (takes precedence when configured): `staticcall`
  `IPresale(presale).userPosition(user, c.fundraiser, vestingToken).bought`. Cross-chain
  presales cannot be linked (addresses are chain-local) — they use the merkle root (D9).
- **Merkle mode**: `MerkleProof.verify(proof, merkleRoot, keccak256(abi.encodePacked(user, uint64 bought)))`.
- **Cliff** (D7): at create/update, when the presale link is configured:
  `IPresale(presale).presaleConfig(fundraiser, vestingToken)` must exist
  (`PresaleConfigNotFound`) and `startDate >= pc.endDate` (`CliffTooShort`).
  Skipped when `presale == 0` (merkle mode).

### 3.5 Pool validation (at create/update only)

`liquidityPool == 0` → plain claims only. Otherwise: the address must have code and
contain the vesting token (`pool.token0() == vestingToken || pool.token1() == vestingToken`,
else `InvalidPool`). The pool is immutable after creation, so claims need no re-validation.

### 3.6 Swap path (D20)

```
tokenOut = pool.token0() == vestingToken ? pool.token1() : pool.token0()   // derived, not a param
fee      = pool.fee()                       // read, not stored (10.3)
require(router != 0)                        // SwapNotConfigured
require(expiredAt != 0 && now <= expiredAt) // Expired (D27) — enforced iff a swap executes

mint(vestingToken, net, address(this))
vestingToken.approve(router, net)
router.exactInputSingle(ExactInputSingleParams(
    tokenIn: vestingToken, tokenOut, fee, recipient: to, deadline: expiredAt,
    amountIn: net, amountOutMinimum: minAmountOut, sqrtPriceLimitX96: 0))
```

Any failure (pool can't fill, price moved, expiry) **reverts the whole claim** — atomic
(D20). The user is never forced through a possibly-illiquid pool: `minAmountOut == 0`
selects the plain path.

### 3.7 Getters

`config()`, `rotationState()` (auto), `vestingConfig(vestingToken)`,
`vestingStats(vestingToken)`, `userPosition(user, vestingToken)`. Lists are the indexer's
job (08).

## 4. Events

```solidity
event VestingCreated(address indexed vestingToken, address indexed fundraiser,
    uint64 startDate, uint64 endDate, bytes32 merkleRoot);
event VestingConfigUpdated(address indexed vestingToken);
event Claimed(address indexed user, address indexed vestingToken, address recipient,
    uint256 amount, uint256 loanRepaid, address tokenOut);   // tokenOut = 0 on plain claims
event FlashLoanTaken(address indexed user, address indexed vestingToken, uint256 amount,
    address feeToken, uint256 fee);
event FlashLoanRepaid(address indexed user, address indexed vestingToken, uint256 amount);
// + ConfigUpdated (02 §9.1)
```

## 5. Errors

```solidity
error Paused(); error ZeroAmount(); error InvalidConfig(); error InvalidDates();
error VestingAlreadyExists(); error VestingNotFound(); error ConfigImmutable();
error NotTokenOwner(); error PresaleConfigNotFound(); error CliffTooShort();
error InvalidPool(); error SwapNotConfigured(); error Expired(); error VestingNotStarted();
error NothingToClaim(); error LoanOutstanding(); error LoanTooLarge();
error FeeTokenNotWhitelisted(); error ClaimedOverflow(); error FeesOverflow();
```

## 6. Invariants & edge cases

- Per user: `claimed ≤ bought` and lifetime **minted ≤ bought** (flash loans are advances
  repaid from payouts; claims mint only the net). Total minted ≤ Σ bought ≤ the presale
  share of `maxSupply` → **no supply headroom for flash loans** (D25).
- `loan ≤ bought − claimed` at all times; `loan` decreases only via claim repayments.
- The schedule is monotonic in `now`; `payout` per claim is `> 0` (else revert).
- First claim requires `now >= startDate` (0% at start — no TGE unlock).
- Cliff holds on every config path: `createVesting`, `updateVestingConfig` (and global
  `presale` changes are validated at those points, not on `updateConfig`).
- Swap token-out/fee are always derived from the pool — no stale config copies possible.
- Presale reads are `staticcall`s (compiler-enforced on `view` targets) — free, no
  reentrancy surface (D13).

## 7. Gas & size notes

Hot path `claim`: reads 1 `VestingConfig` (3 slots) + 1 `UserPosition` (1) + 1 `VestingStats` (1),
writes position + stats, mints, optionally swaps. Contract size (draft, pre-revision):
**21,925 B** (EIP-170 limit 24,576 B).

## 8. Revision checklist (draft → spec)

- [ ] Emit `ConfigUpdated` in `initialize` (D-docs-1).
- [ ] Move state to the `ido.vesting.storage.v1` ERC-7201 namespace (D-docs-2).
- [ ] Keep §2 layout byte-exact; `flashLoanFee` stays u64 in storage (§5.4 convention).
