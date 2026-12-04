# IDO App on EVM — Design & Technical Documentation

> **Status (2026-12-04):** docs phase complete. This tree is the **normative specification**
> for the implementation. The discussion that produced it lives in [`DISCUSSION.md`](../DISCUSSION.md)
> (decisions **D1–D28** in §8, follow-up answers §9, resolved round-3 items §10, log §11).
> The Solidity draft in [`contracts/`](../contracts/README.md) was written *before* these
> docs (see the status note in `contracts/README.md`) and **must be revised against this
> spec** — where they disagree, this spec wins.

## Document map

| Doc | Contents |
|---|---|
| [01-overview.md](01-overview.md) | System overview: actors, flows, architecture, cross-chain model, formulas & invariants, EVM primer (for CosmWasm/SVM readers), decision index D1–D28 |
| [02-contracts-common.md](02-contracts-common.md) | Shared infrastructure: UUPS + CREATE2, storage rules & packing, admin rotation, pause, reentrancy, type conventions, events, errors, interfaces |
| [03-presale.md](03-presale.md) | Presale contract spec: state layout, methods, modifiers, events, errors, VRF state machine |
| [04-vesting.md](04-vesting.md) | Vesting contract spec: linear schedule, claim paths (plain/swap), flash loans |
| [05-minter-token.md](05-minter-token.md) | Minter + IdoToken spec: factory, modes, EIP-1167 clones, mint/burn |
| [06-vrf-integration.md](06-vrf-integration.md) | Supra dVRF V3 integration: adapter interface, subscription model, viem ops scripts |
| [07-paymaster.md](07-paymaster.md) | Gas sponsorship: ERC-4337 + verifying paymaster policy, composed buy |
| [08-indexer-export.md](08-indexer-export.md) | Envio HyperIndex schema + handlers, cross-chain export script spec |
| [09-deployment.md](09-deployment.md) | Deployment plan: reproducible builds, CREATE2 salts, addresses, runbook |
| [10-testing.md](10-testing.md) | Test plan: unit/mock, fork, testnet staging layers |

## Relationship to other files

| File | Role |
|---|---|
| `README.md` (repo root) | User-facing project description; will be updated with this spec's data + the architecture diagram link *after* the contracts revision |
| `src/main.rs` | The original design sketch (CosmWasm-style structs + signatures) — kept as a reference |
| `DISCUSSION.md` | Working document: findings, decisions D1–D28, answers, log |
| `KNOWLEDGE.md` | Claude's internal working notes (not documentation) |
| `contracts/` | Solidity 0.8.30 draft port — to be revised against this spec |
| `evm_ido_app_architecture_diagram.drawio.png` | Architecture diagram (drawio XML embedded in the PNG) |

## Naming conventions

The sketch uses CosmWasm idioms; the Solidity implementation uses EVM idioms:

| Sketch (`src/main.rs`) | Solidity | Rule |
|---|---|---|
| `try_*` methods | no prefix | CW `Result` convention dropped; mapping kept in NatSpec `@dev Rust:` tags |
| `String` address / tuple keys | `address` + nested `mapping` | EVM computes mapping slot hashes itself |
| `Option<String>` | `address`; `address(0)` = unset | EVM storage has no null |
| `Option<Vec<String>>` | `bool <name>Enabled` + `address[]` | `false` = permissionless (None), `true` + `[]` = nobody (Some([])) |
| `Option<u64>` | `uint64` + `bool hasX` | explicit presence flag |
| `u64` storage fields | `uint64` in storage structs | ABI auto-widens to `uint256` externally |
| `U256` params/returns | `uint256` | §5.4 type convention: storage small, interface wide |
| enum | `uint8` + flattened option fields | no Solidity enum in storage structs |
| `query_*` getters | single-item getters only | lists are the indexer's job (D2/D19) |
| event comments | real `event` declarations | signatures in §9.5 of DISCUSSION.md |

## Decisions made *in* the docs phase

These resolve the open items from `contracts/README.md` and are binding on the contracts revision:

- **D-docs-1 — `ConfigUpdated` at initialize:** every contract emits its `ConfigUpdated`
  event once at the end of `initialize`. Extends D21 (which covered updates + rotation);
  gives the indexer a genesis config snapshot without special-casing getter reads.
- **D-docs-2 — ERC-7201 namespaced storage:** the three upgradeable contracts (and the
  shared `TwoStepAdmin` base) anchor their mutable state at ERC-7201 namespaced slots
  (one namespace per contract, see 02-contracts-common §2.3). Upgrade safety no longer
  depends on inheritance linearization.
- **D-docs-3 — Reproducible builds:** pinned solc `0.8.30`, fixed optimizer settings,
  bytecode metadata hash disabled (`bytecodeHash: "none"`). Required for identical
  CREATE2 addresses across Monad and Arbitrum (see 09-deployment §2).
- **D-docs-4 — Everything deployed via CREATE2:** implementations *and* proxies are
  deployed through the `Create2Deployer` with fixed salts, so every address (including
  the per-token EIP-1167 clones, which embed the IdoToken implementation) is identical
  on both chains and immune to account-nonce drift (see 09-deployment §4).
- **D-docs-5 — Foundry for tests:** a `foundry.toml` is added to the repo in the test
  phase (the earlier compile checks deliberately avoided committing one). See 10-testing §1.

## Suggested reading order

1. `01-overview.md` — the 10-minute system picture (includes the EVM primer).
2. `02-contracts-common.md` — rules every contract obeys.
3. The per-contract specs `03-…`/`04-…`/`05-…` (any order).
4. The integration specs `06-…` (Supra), `07-…` (paymaster), `08-…` (indexer/export).
5. `09-deployment.md` and `10-testing.md` — how it goes to production.
