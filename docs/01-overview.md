# 01 — System overview

## 1. Product summary

The IDO app lets a fundraiser **create a token, sell it in a presale, and distribute it
via linear vesting**. Three independent contracts (per chain, initially **Monad** and
**Arbitrum One**):

| Contract | Job |
|---|---|
| **Minter** | Creates and mints ERC20 tokens. Modes: `Minter` (whitelisted minters — used for IDOs) and `Faucet` (permissionless, amount-per-cooldown). All tokens are **6 decimals** (hardcoded). Burning is done by the token itself (`ERC20Burnable`-style `burn`/`burnFrom`), not the minter. |
| **Presale** | Collects funds for a (fundraiser, vesting-token) pair. Optional **Supra dVRF** connection: `create_account` (merkle proof, once per user) requests randomness; the callback can **boost** the user's `max_allocation` above their merkle `base_allocation`. Config (incl. whitelist merkle root) is **immutable after `start_date`**. Fundraiser withdraws **all** available revenue at any moment; a fee (bps, snapshotted per presale) goes to the admin. |
| **Vesting** | Distributes the vesting token on a **pure linear schedule** (0% at start); cliff = `start_date − presale_end_date` (≥ 0). Reads each user's `bought` once on their first claim, from the linked presale or from a merkle root (cross-chain). Mints **via the minter**. Optionally **swaps the claim through a Uniswap V3 pool** to a user-chosen recipient. Users can **flash-loan** all their unclaimed tokens (one outstanding loan per user per token) for a fixed fee in a whitelisted stablecoin, paid to the admin. |

Common to all three contracts: **UUPS proxies** (upgradeable), **CREATE2 deterministic
addresses** (identical on both chains), **2-step admin rotation** (7-day proposal window),
**pause** via config (disables all non-admin actions except the VRF callback), reentrancy
guards + CEI, events as the data layer, **Envio indexer** serving all list queries.

## 2. Actors

| Actor | Actions |
|---|---|
| **Admin** (protocol) | Deploys + initializes the 3 contracts per chain; updates global configs; tops up the Supra deposit; owns the paymaster and indexer infra. |
| **Fundraiser** | Creates a token via the minter (Minter mode); creates a presale (merkle whitelist sized so the *worst-case* post-randomness allocation fits the token `max_supply`, D6); withdraws revenue; after the presale creates the vesting (merkle root exported from presale events if not same-chain-linked). |
| **User** | Whitelisted via the backend REST API → `createAccount` (merkle proof; VRF request may boost allocation) → `buy` up to `maxAllocation` → after vesting start, `claim` at any moment (optionally swapped) → optional flash loan of unclaimed vesting (fixed fee → admin). |
| **VRF provider** | Supra dVRF V3 (both chains): delivers the randomness word via a callback to the presale. |
| **Paymaster / bundler** | Sponsored `createAccount` + `buy` userOps (ERC-4337, Pimlico infra + our verifying paymaster, D5/D26). |
| **Indexer (Envio)** | Rebuilds the on-chain state from events; the backend serves lists from its GraphQL (D2/D19). |
| **Export script** | Reads presale events (chain A) → builds the vesting merkle root for chain B. |

## 3. Architecture

```mermaid
flowchart LR
    subgraph OFF["Off-chain"]
        AGG["Swap Aggregator<br/>(KyberSwap, DeFiLlama…)"]
        ENVIO["Envio Indexer<br/>Postgres + Hasura GraphQL"]
        BACKEND["Backend / Frontend"]
        EXPORT["Export script<br/>cross-chain merkle"]
    end

    subgraph CHAIN["Contracts — deployed identically on Monad + Arbitrum"]
        PRESALE[("Presale<br/>UUPS proxy")]
        VESTING[("Vesting<br/>UUPS proxy")]
        MINTER[("Minter<br/>UUPS proxy")]
        TOKEN["IdoToken<br/>EIP-1167 clone"]
        VRF["Supra dVRF V3<br/>router + deposit"]
        DEX["Uniswap V3<br/>SwapRouter + pool"]
    end

    USER(["User"])
    FUNDRAISER(["Fundraiser"])

    %% user flows
    USER -.->|"off-chain composed swap"| AGG
    AGG -.->|"swap output → user wallet (D16a)"| USER
    USER -->|"createAccount, buy — 4337 userOp, sponsored"| PRESALE
    USER -->|"claim (plain or swap), flashLoan"| VESTING

    %% fundraiser flows
    FUNDRAISER -->|"createToken"| MINTER
    FUNDRAISER -->|"create/update presale, withdraw revenue"| PRESALE
    FUNDRAISER -->|"create/update vesting"| VESTING

    %% contract graph
    PRESALE -->|"generateRequest"| VRF
    VRF -->|"fulfillRandomWords"| PRESALE
    VESTING -.->|"staticcall userPosition / presaleConfig<br/>(same-chain link only)"| PRESALE
    VESTING -->|"mint"| MINTER
    MINTER -->|"EIP-1167 clone (CREATE2)"| TOKEN
    MINTER -->|"mint"| TOKEN
    VESTING -->|"exactInputSingle"| DEX
    DEX -->|"swapped tokens"| USER

    %% data layer
    PRESALE -. events .-> ENVIO
    VESTING -. events .-> ENVIO
    MINTER -. events .-> ENVIO
    ENVIO -->|"GraphQL"| BACKEND
    BACKEND -.->|"whitelist + merkle proofs"| USER
    EXPORT -.->|"reads presale events (presale chain)"| ENVIO
    EXPORT -.->|"merkle root → createVesting (vesting chain)"| VESTING

    classDef off fill:#f5f5f5,stroke:#999,stroke-width:1px;
    class AGG,ENVIO,BACKEND,EXPORT off;
```

Renders on GitHub and in VS Code (else paste at https://mermaid.live). The original
design diagram is `evm_ido_app_architecture_diagram.drawio.png` (repo root).

Notes:

- **Presale and vesting are independent and can live on different chains.** A same-chain
  vesting links the presale address (`staticcall` read on first claim); a cross-chain
  vesting uses a merkle root exported from presale events (D7/D9).
- The **presale knows nothing about the minter** (D9): no ownership verification at
  `createPresale` — the (fundraiser, vesting-token) pair is what users verify via the
  frontend/explorer.
- **The vesting must be in the token's minter whitelist** — the minter gates minting
  (D13, 3-hop path: vesting → minter.mint → IdoToken.mint).

## 4. End-to-end lifecycle

1. **Deploy** (per chain): implementations + UUPS proxies via CREATE2 (09-deployment).
2. **Token**: fundraiser `createToken(name, symbol, MODE_MINTER, minterWhitelist=[vesting], …, maxSupply)`.
3. **Presale**: fundraiser `createPresale(...)` with the merkle root + price + dates
   (all configurable only until `startDate`). Whitelist sized for worst-case randomness
   growth ≤ `maxSupply` (D6).
4. **Sale**: users `createAccount` (→ VRF request) → `buy` (sponsored; fund tokens pulled
   after an off-chain-composed aggregator swap; paying in any frontend-whitelisted token).
   Fundraiser `withdrawRevenue` anytime (all available; fee → admin).
5. **Vesting**: fundraiser `createVesting(...)` — same-chain presale link or exported
   merkle root; `startDate ≥ presale endDate` (cliff).
6. **Distribution**: users `claim` (plain or swapped through the Uniswap V3 pool);
   optional flash loans against unclaimed tokens, repaid automatically from claims.

## 5. Core formulas & invariants

**Pricing** (both tokens 6 decimals, no conversion; buy is specified in vesting tokens, D16):

```
presale_token_amount = floor(scaled_price · vesting_token_amount / PRICE_SCALER)
scaled_price = PRICE_SCALER · price          PRICE_SCALER = 1e6
```

**Allocation boost** (VRF, D24): the word is bounded to `[0, scaler)` *in the callback*,
so the formula is exactly the user's original (no `%` inside):

```
randomness      = rngList[0] % max_allocation_scaler        (scaler ∈ (0, 2^128])
max_allocation  = floor(base + base · randomness / max_allocation_scaler)   → boost < 100%
```

Example (user's): base 10 000, randomness 5 000 000, scaler 100 000 000 →
`floor(10 000 + 10 000·5e6/1e8) = 10 500`.

**Vesting** (D7): `claimable = floor(bought · elapsed / (end − start))`, elapsed clamped to
`[0, end−start]`; 0% at start; cliff = `start − presale_end` ≥ 0.

**Flash loan** (D4/D25): limit = **all unclaimed** (`bought − claimed`); one outstanding at
a time (`loan == 0` required); fixed fee → admin (+ `flashFeesAccrued` counter); repayment
**auto-deducted from claim payouts**; claims mint only the **net** payout
(`payout − min(payout, loan)`).

**Supply invariants** (D6/D25):

- Presale cap = Σ max_allocations over the whitelist (randomness-dependent, **no**
  `hard_cap` field, no on-chain supply validation — D23).
- Per user, lifetime minted ≤ `bought` (flash loans are advances against unclaimed tokens,
  repaid from claims) → total minted ≤ Σ bought ≤ the presale share of `maxSupply`. **No
  extra supply headroom is needed for flash loans.**

**Merkle leaves** (packed ABI encoding):

- Presale whitelist: `keccak256(abi.encodePacked(buyer, uint64 baseAllocation))`
- Vesting export:   `keccak256(abi.encodePacked(user, uint64 bought))`

**VRF state machine** (D17): see 03-presale §6. In one line: `createAccount` requests;
buy reverts (`RandomnessPending`) until fulfilled **or** `createdAt + randomnessRequestTimeout`;
the timeout guard lives **inside the callback** — a late callback is ignored, so after the
timeout the allocation is **final** (boosted iff fulfilled in time, base otherwise). No VRF
configured → base allocation final immediately.

**Fund tokens**: only whitelisted **6-decimal stablecoins** (USDC/USDT). The whitelist is
admin-curated; `decimals() == 6` is checked at presale create/update.

## 6. EVM primer (for CosmWasm/SVM readers)

- **No on-chain list queries.** EVM mappings are not iterable; maintaining index arrays
  costs gas on every hot-path write. Lists come from **events + an indexer** (Envio) — the
  "indexer queries" section of the sketch *is* the indexer API, not contract methods (D2/D19).
- **`msg.sender` replaces the signer argument.** Contracts never receive "the caller" as a
  parameter; it is always the tx sender (or, under ERC-4337, the user's *account* address —
  which is why sponsored `createAccount`/`buy` see the user's real address and whitelist
  proofs work unchanged, D26).
- **No constructor state through proxies.** Implementation constructors write to the
  implementation's own storage, invisible through a proxy. Init state is set by
  `initialize(...)` running via `delegatecall` from the proxy (02-contracts-common §3).
- **No chain-level tx expiry.** A signed EVM tx can sit in the mempool and execute much
  later (Solana rejects old-blockhash txs; EVM doesn't). The contract-level analog is the
  Uniswap `deadline` param — here `expiredAt` on the swap claim path (D27).
- **Deterministic addresses (CREATE2).** A contract's address can be fixed before it is
  deployed (`address = keccak256(0xff ++ deployer ++ salt ++ keccak256(initCode))[12:]`).
  Used for identical addresses on both chains and to break deployment-order dependencies
  (e.g. the vesting init references the presale address before either is deployed, D13).
- **Events are the data layer.** Every state change emits an event with indexed filter
  fields; the indexer replays them into a Postgres/GraphQL store.
- **Atomicity of multi-step user flows.** One 4337 userOp is an atomic batch of calls —
  `approve → aggregator swap → approve → buy` cannot be front-run in between, so **no
  EIP-2612 permit is required** (also: USDT doesn't implement permit anyway, D5).
- **`staticcall`** is the EVM equivalent of CW's free query-from-other-contract — the
  vesting's presale reads cost no state writes.

## 7. Decision index (D1–D28)

Full text: `DISCUSSION.md` §8; answers/context in §9–§10.

| # | Topic | Decision |
|---|---|---|
| D1 | VRF | Supra dVRF V3 on both chains; protocol-sponsored deposit |
| D2 | Indexing | Events + Envio indexer; on-chain keeps single-item getters only |
| D3 | Upgradeability | UUPS proxies |
| D4 | Flash loan | All unclaimed; one at a time; fixed fee → admin; repayment auto-deducted from claims |
| D5 | Sponsorship | ERC-4337 + paymaster; approve+swap+buy atomic in one userOp; no permit dependency |
| D6 | Cap | No `hard_cap`; cap = Σ whitelist max_allocations; fundraiser budgets vs `maxSupply` |
| D7 | Vesting | Pure linear from start (0% at start); cliff ≥ 0; date validation on all config paths |
| D8 | Withdraw | Withdraw-all available; fee (bps) deducted → admin |
| D9 | Ownership | Presale has no minter link (cross-chain); users verify the pair |
| D10 | createAccount | Mandatory before buy; single execution; merkle proof required |
| D11 | Decimals | 6 decimals hardcoded in minter tokens; fund tokens restricted to USDC/USDT |
| D12 | Rotation | Proposal expires after a hardcoded 7-day constant |
| D13 | Improvements | CREATE2, EIP-1167 clones, storage packing, reentrancy guards, staticcall |
| D14 | Events | Full event layer (§9.5); custom errors defined in implementation |
| D15 | Proofs | `createAccount` + merkle-mode `claim` take proofs; `buy` doesn't |
| D16 | Buy/swap | Buy amount = vesting tokens wanted; aggregator swap → user wallet → `transferFrom`; claim swap = Uniswap V3, config per vesting, failure reverts the claim |
| D17 | Randomness | State machine in §5 above; timeout guard inside the callback; callback never reverts |
| D18 | Supra ops | No dVRF SDK for third-party EVM → plain viem ops scripts on the Deposit contract |
| D19 | Indexer | Envio HyperIndex, self-hosted |
| D20 | Claim swap | Direct SwapRouter; `liquidityPool` per vesting; **no fee-tier field** (pool pins it); `minAmountOut != 0` = swap; `expiredAt` on the swap path |
| D21 | Events | Single `ConfigUpdated` per contract (full config + rotation payload) |
| D22 | Fee snapshot | `presaleFeeBps` captured into each presale at creation |
| D23 | Cap validation | None on-chain (frontend/community responsibility) |
| D24 | Randomness | `rngList[0] % scaler` (bounded in the callback); boost < 100%; scaler ≤ 2^128 |
| D25 | Flash-loan supply | Advance against unclaimed tokens; claim mints only the net payout → no supply headroom |
| D26 | 4337 | Pimlico hosted infra + self-deployed verifying paymaster |
| D27 | Stale tx | `expiredAt` on the claim swap path (user's naming, not `deadline`) |
| D28 | vrf_client_address | Presale config holds the Supra client wallet passed to `generateRequest` (§9.7) |
