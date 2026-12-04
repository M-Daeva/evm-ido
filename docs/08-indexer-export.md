# 08 — Indexer (Envio) + cross-chain export script

> Decisions: D2, D19; background §9.2 of DISCUSSION.md. On EVM, **events + an indexer are
> THE data layer** — mappings aren't iterable, so all "list" queries from the sketch are
> served here, not by contract methods.

## 1. Envio HyperIndex setup (D19)

Self-hosted, one project per chain (or one project with both networks), indexing our three
contracts. Stack: `config.yaml` (chains, contract addresses, event signatures) +
`schema.graphql` (entities) + `src/` TS handlers; `pnpm envio dev` = local Docker stack
(Postgres + Hasura, password `testing`); `pnpm envio start` = production. Data source:
HyperSync (token) or our own RPC URL. Prereqs: Node 22+, pnpm, Docker.

`config.yaml` skeleton (one network shown):

```yaml
name: ido-indexer
networks:
  - id: 1                                   # chain id of the network
    rpc_config:
      url: ${RPC_URL}                       # or hypersync config
    start_block: <deploy-block>
    contracts:
      - name: Presale
        address: <presale-proxy>            # proxy address — stable across UUPS upgrades
        handler: ./src/Presale.ts
        events:
          - event: ConfigUpdated(address indexed,address,uint64,address,address,uint32,address[],uint16,bool)
          - event: PresaleCreated(address indexed,address indexed,address,uint64,uint64,uint64,bytes32)
          - event: PresaleConfigUpdated(address indexed,address indexed)
          - event: AccountCreated(address indexed,address indexed,address indexed,uint64,uint256)
          - event: RandomnessFulfilled(address indexed,address indexed,address indexed,uint256)
          - event: Bought(address indexed,address indexed,address indexed,uint256,uint256,uint64)
          - event: RevenueWithdrawn(address indexed,address indexed,address,uint256,uint256)
      - name: Vesting
        address: <vesting-proxy>
        handler: ./src/Vesting.ts
        events: [ ConfigUpdated(…), VestingCreated(…), VestingConfigUpdated(…), Claimed(…), FlashLoanTaken(…), FlashLoanRepaid(…) ]
      - name: Minter
        address: <minter-proxy>
        handler: ./src/Minter.ts
        events: [ ConfigUpdated(…), TokenCreated(…), TokenConfigUpdated(…), Minted(…), FaucetClaimed(…) ]
```

## 2. Schema (draft `schema.graphql`)

```graphql
# ---------- Presale ----------
type Presale {
  id: ID!                      # "fundraiser-vestingToken"
  fundraiser: String!
  vestingToken: String!
  fundToken: String!
  scaledPrice: BigInt!
  startDate: BigInt!
  endDate: BigInt!
  presaleFeeBps: Int!          # snapshot (D22)
  maxAllocationScaler: BigInt!
  merkleRoot: String!
  buyers: Int!
  sold: BigInt!
  raised: BigInt!
  claimedByFundraiser: BigInt!
  positions: [UserPosition!]! @derivedFrom(field: "presale")
}
type UserPosition {
  id: ID!                      # "user-fundraiser-vestingToken"
  user: String!
  presale: Presale!
  baseAllocation: BigInt!
  maxAllocation: BigInt!
  isMaxAllocationUpdated: Boolean!
  bought: BigInt!
  createdAt: BigInt!
  vrfNonce: BigInt
  randomness: BigInt
  remaining: BigInt!           # derived: maxAllocation - bought
  isTimedOut: Boolean!         # derived: !isMaxAllocationUpdated && now > createdAt + timeout
}

# ---------- Vesting ----------
type Vesting {
  id: ID!                      # vestingToken
  vestingToken: String!
  fundraiser: String!
  startDate: BigInt!
  endDate: BigInt!
  liquidityPool: String
  merkleRoot: String
  users: Int!
  claimed: BigInt!
  flashFeesAccrued: BigInt!
}
type VestingPosition {
  id: ID!                      # "user-vestingToken"
  user: String!
  vesting: Vesting!
  bought: BigInt!
  loan: BigInt!
  claimed: BigInt!
}
type Claim { id: ID!, user: String!, vestingToken: String!, recipient: String!,
             amount: BigInt!, loanRepaid: BigInt!, tokenOut: String!, timestamp: BigInt! }
type FlashLoan { id: ID!, user: String!, vestingToken: String!, amount: BigInt!,
                 feeToken: String!, fee: BigInt!, timestamp: BigInt! }

# ---------- Minter ----------
type Token {
  id: ID!                      # token address
  owner: String!
  name: String!
  symbol: String!
  mode: Int!
  maxSupply: BigInt!
  isImmutable: Boolean!
  mints: [Mint!]! @derivedFrom(field: "token")
}
type Mint { id: ID!, token: Token!, minter: String!, to: String!, amount: BigInt!, timestamp: BigInt! }
```

## 3. Handlers (outline)

| Event | Handler |
|---|---|
| `ConfigUpdated` (any contract) | upsert the per-contract config entity (add `PresaleConfig`/`VestingConfig`/`MinterConfig` entities as needed); `paused` flag |
| `PresaleCreated` | `Presale.set` (counters 0; snapshot the fee) |
| `AccountCreated` | `UserPosition.set` (base = max; bought 0; `vrfNonce`) |
| `RandomnessFulfilled` | update position: `maxAllocation`, `isMaxAllocationUpdated`, `randomness` |
| `Bought` | position `bought += amount`; presale `sold += amount`, `raised += fundAmount`; `buyers += 1` on first buy |
| `RevenueWithdrawn` | `claimedByFundraiser = raised` (matches the contract's `claimedByFundraiser := raised` semantics) |
| `VestingCreated` / `VestingConfigUpdated` | `Vesting` upsert |
| `Claimed` | position upsert (`claimed += amount`, `loan -= loanRepaid`); `vesting.claimed += amount`; `Claim` row |
| `FlashLoanTaken` / `FlashLoanRepaid` | position `loan` update; `vesting.flashFeesAccrued += fee`; `FlashLoan` row |
| `TokenCreated` | `Token.set` |
| `Minted` / `FaucetClaimed` | `Mint` row; `Token.isImmutable` after the first mint |

Handlers are **idempotent** (Envio re-runs them on reorgs — never assume "first event
only"; recompute from the event payload + stored state, e.g. `claimed = claimed + amount`).

## 4. Serving

- Backend queries the Hasura GraphQL endpoint (`http://localhost:8080/v1/graphql` in dev)
  and serves the frontend: presale lists, per-user positions/allocations (incl. the
  pre-buy "max allocation display" state machine), vesting claimable amounts, token lists.
- The frontend derives `claimable` per vesting position with the linear formula
  (`bought · elapsed / (end − start)`) — same formula as the contract (04 §3.3).
- Fallback (if Envio is ever dropped): the backend subscribes to `eth_getLogs` and keeps a
  Postgres mirror — the event layer makes this a drop-in replacement (§9.2).

## 5. Cross-chain export script spec (`scripts/export-vesting-merkle.mjs`)

**Purpose:** presale on chain A, merkle-mode vesting on chain B (no presale link possible
cross-chain, D9). The fundraiser runs it **after the presale ends**; the output root goes
into `createVesting(..., merkleRoot)` on chain B (cliff: `startDate ≥ presale endDate`).

**Inputs (env/args):**

| Var | Meaning |
|---|---|
| `PRESALE_INDEXER_URL` | Envio Hasura GraphQL of the presale chain |
| `PRESALE_ID` | `"fundraiser-vestingToken"` (or repeat for all presales) |
| `OUT_DIR` | output directory |

**Pipeline:**

1. Query all `UserPosition`s of the presale with `bought > 0` (vesting only matters for
   actual buyers; empty-bought users are irrelevant — verify this against the frontend's
   expectations and document it).
2. **Leaf encoding** — must match the contract exactly (02 §8):
   `leaf = keccak256(abi.encodePacked(user, uint64(bought)))` (8-byte big-endian `bought`).
   Use `@openzeppelin/merkle-tree` `StandardMerkleTree` with types `["address","uint64"]`
   (its leaf = `keccak256(abi.encodePacked(values...))` and its pair-hashing is the same
   value-ordered concat as the on-chain `MerkleProof.verify`) — and cross-check the first
   leaf against a hand-rolled `ethers` computation in the script itself.
3. Build the tree → `root`.
4. **Verify**: re-verify a random 10% sample (and 100% in CI mode) of proofs with an
   independent implementation of the OZ ordering (`hash(lower ++ higher)`); assert root
   stability across runs (same data → same root).
5. **Outputs**:
   - `merkle.json` — `{ presaleId, chain, blockNumber, count, root, leaves }` + per-user
     `{ user, bought, proof[] }`;
   - `proofs/` — per-user proof files the backend serves to users for their `claim` calls;
   - `summary.csv` — human-readable report (users, amounts, total);
   - the **root** printed for the `createVesting` call.
6. **Idempotent & auditable**: script logs the query, the leaf list hash, and the root;
   re-running after new events changes the root → the fundraiser must re-run `createVesting`
   *before* `startDate` only (config immutable after it).

**Notes:**

- The merkle-mode `claim` passes `(bought, proof)` per user — the backend serves them from
  `proofs/`.
- If the vesting is same-chain linked to the presale, **no export is needed** (the contract
  reads positions directly); the script is for cross-chain (or deliberately merkle-based)
  vestings.
