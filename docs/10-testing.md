# 10 — Test plan

> Per §9.6 of DISCUSSION.md: the EVM analog of program dumps + IDL is **Foundry fork
> testing** + vendored/interface'd third-party contracts. Three layers: unit (mocks) →
> fork (real chain state) → testnet (real VRF).

## 1. Tooling

- **Foundry** (`forge test`, `forge snapshot`); a `foundry.toml` is added to the repo for
  the test phase (D-docs-5) — pinned solc `0.8.30` + the D-docs-3 settings.
- Third-party open-source contracts (Uniswap v3-core/v3-periphery) as git submodules —
  real pools deployable in `setUp`.
- Supra's contracts are closed-source: test against the small `IVRF`/deposit interfaces
  (their "IDL") + a `MockSupraRouter` for unit tests (06 §6).
- CI: `forge test` + gas snapshots + contract-size check + storage-layout diff (02 §2.2).

## 2. Mocks

| Mock | Behavior |
|---|---|
| `MockSupraRouter` | records `generateRequest` calls; `fulfill(nonce, [word])` delivers any word to the presale; failure/latency simulation (never delivers / delivers late) |
| `MockPool` | configurable `token0/token1/fee` + swap fill rate |
| `MockRouter` | captures `exactInputSingle` params, reverts on demand (under-fill / expired) |
| `MockERC20` | 6-decimal fund token with a USDT-style no-return-value variant |

## 3. Unit tests (mocks, fast, no RPC)

### Presale

- **createPresale**: whitelist + `decimals() == 6` enforcement (incl. USDT no-return path),
  scaler cap `2^128`, zero/invalid params, duplicate revert, fee snapshot (change global
  bps after creation → withdrawal still uses the snapshot, D22).
- **createAccount**: merkle proof pass/fail (incl. leaf encoding regression tests),
  `AccountAlreadyExists`, blocked after `endDate`, VRF requested with
  `(FUNCTION_SIG, 1, 1, 0, vrfClientAddress)`, nonce → `RandomnessRequest` reverse map,
  no-VRF path sets `isMaxAllocationUpdated` immediately.
- **fulfillRandomWords** — the four flow cases (D17/§10.1):
  1. fulfill in time → `max = base·(1 + rnd/scaler)` (test the user's 10 000/5 000 000/
     100 000 000 → 10 500 example), event;
  2. late fulfill (`now ≥ createdAt + timeout`) → ignored, position unchanged, request
     record deleted — **allocation stays final at base**;
  3. duplicate (flag set) → ignored;
  4. unknown nonce / empty rngList / wrong caller → ignored; **never reverts**, and works
     while **paused**.
- **buy**: window bounds (start/end inclusive), `RandomnessPending` before fulfill/timeout,
  proceeds at base after timeout (and a later word can't change it), `MaxAllocationExceeded`,
  cost = `floor(scaledPrice·vesting/1e6)` rounding cases, first-buy `buyers++`, u64 stats
  overflow guards, `transferFrom` pull (approve missing → revert).
- **withdrawRevenue**: fee math (user's 100k/200bps → 98k/2k example), recipient
  semantics, all-available semantics, `claimedByFundraiser` advance (CEI — reentrancy
  attempt via a malicious fund token reverts), `NothingToWithdraw`.
- **Config**: `ConfigUpdated` on `initialize` (D-docs-1), `updateConfig`, both rotation
  steps; vrf pair rule (set/unset together); timeout > 0 iff VRF; rotation expiry (7-day
  window); pause blocks everything except admin + `fulfillRandomWords`.

### Vesting

- **createVesting/update**: token-owner gate via minter registry, presale-link-or-merkle
  requirement, cliff `startDate ≥ presale.endDate` (both violation and edge equality),
  pool validation (no code / doesn't contain the token), config immutable after start.
- **claim — plain**: linear schedule table tests (0%/25%/50%/100%), first-claim `bought`
  resolution (presale link precedence over merkle; merkle proof pass/fail), recipient
  semantics, `NothingToClaim` at 0 elapsed.
- **claim — swap**: `tokenOut` derivation (both pool sides), `fee` read from the pool,
  `minAmountOut` enforcement (under-fill → whole claim reverts), `expiredAt` enforcement
  (exactly `now == expiredAt` passes, `now > expiredAt` reverts; plain claims ignore it),
  router params recorded by `MockRouter` match the spec (deadline = `expiredAt`,
  `sqrtPriceLimitX96 = 0`).
- **flash loan lifecycle** (user's example: 100k bought, 5k claimed, 3k claimable, 92k
  locked → loan 95k): limit = `bought − claimed`, one-outstanding rule, fee → admin +
  `flashFeesAccrued`, mint-on-demand, **repayment auto-deducted** across multiple claims,
  per-user lifetime minted ≤ bought (assert via token balances), post-repayment position
  returns to normal vesting.
- **stats**: `users` counted once per first claim; u64 overflow guards.

### Minter / IdoToken

- `createToken`: creator-whitelist matrix (disabled / enabled / `Some([])` = nobody),
  mode validation, deterministic clone address (salt regression test), `TokenAlreadyExists`
  on re-creation.
- `mint`: whitelist gate, first-mint immutability (`updateTokenConfig` + `setMaxSupply`
  revert after), `maxSupply` cap.
- `claim` (faucet): cooldown math incl. first-claim (`lastMintDate == 0`) case.
- IdoToken: 6 decimals, `onlyMinter`, `burn`/`burnFrom` (allowance math), ERC20 standard
  behaviors, `initialize` once-only, `setMaxSupply` before-first-mint only.

### Common

- UUPS: `upgradeToAndCall` via proxy only + admin only; state survives an upgrade with an
  appended field (layout test).
- Reentrancy: malicious-token callback into `buy`/`claim`/`withdrawRevenue` reverts.

## 4. Fuzz & invariant tests

- Schedule monotonicity: `claimable(t1) ≤ claimable(t2)` for `t1 ≤ t2`; Σ payouts ≤ bought.
- Flash-loan invariant: `loan + claimed ≤ bought`; lifetime minted ≤ bought.
- Boost arithmetic: random `base ∈ [0, 2^64)`, `rnd < scaler ≤ 2^128` → `max ≤ 2^64 − 1`,
  boost < 100%.
- Merkle: random trees (incl. odd leaf counts, duplicate leaves) verified against the
  reference implementation semantics (OZ ordering).
- Buy fuzz: random amounts/dates → no revert except the documented errors; stats always
  consistent.

## 5. Fork tests (per chain: Monad + Arbitrum — `vm.createSelectFork`)

- **Supra**: real `addClientToWhitelist` / `addContractToWhitelist` / `depositFund` /
  `getMinBalanceLimit` calls against the real Deposit contract at the real address
  (06 §1) — registration + deposit lifecycle are real on a fork; **fulfillments are
  simulated** (`vm.prank(router)` — the relayer doesn't exist on a fork).
- **Uniswap V3**: deploy a real pool (vendored v3-core/periphery) in `setUp`; claim-swap
  through the real SwapRouter; assert `exactInputSingle` fills and the recipient gets
  `tokenOut`; under-liquidity → claim reverts.
- **USDC/USDT**: real token contracts (transfer/approve quirks — USDT no-return path via
  `SafeERC20`).
- **Gas snapshots**: record hot paths (`createAccount`, `buy`, `claim` plain/swap,
  `flashLoan`) as regression baselines.

## 6. Testnet staging (real VRF end-to-end)

Monad testnet + Arbitrum Sepolia (Supra deployed on both, 06 §1): full lifecycle with the
real relayer — `createAccount` → real callback → boost applied → `buy`; late-callback and
timeout scenarios (short configured timeout); sponsored userOps through Pimlico's testnet
bundler; Envio indexer running against the testnet deployments; export-script dry run.

## 7. Release checklist

- [ ] All unit + fuzz suites green on both chains' fork targets
- [ ] Storage-layout diff clean (02 §2.2), contract sizes under EIP-170 with the recorded
      margins (03 §9, 04 §7, 05 §7)
- [ ] Gas snapshots within budget
- [ ] Testnet VRF + sponsorship E2E passed
- [ ] Indexer entities complete after a scripted full lifecycle
- [ ] Export script verified (root reproducible; proofs verify against the on-chain semantics)
