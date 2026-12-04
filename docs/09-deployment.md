# 09 — Deployment plan

> Decisions: D3/D13/D18/D26 + docs-phase decisions D-docs-3/D-docs-4.

## 1. Goals

1. **Deterministic addresses**: every contract address precomputable before deployment —
   breaks the deployment-order chicken-and-egg (the vesting init references the presale
   address; the minter whitelist references the vesting address — both are computed from
   salts first, D13).
2. **Identical addresses on Monad and Arbitrum** — same salts + identical bytecode.
3. Everything deployed **through `Create2Deployer`** (D-docs-4), so account-nonce drift
   between chains can never desync addresses.

## 2. Reproducible builds (D-docs-3 — mandatory)

- Pinned compiler: `solc 0.8.30`; pinned optimizer (`optimizer.enabled = true, runs = …`
  — fixed in the repo config, changed only deliberately).
- **Metadata hash disabled** (`settings.metadata.bytecodeHash = "none"` /
  `--no-cbor-metadata`): otherwise the appended metadata hash makes bytecode differ per
  build and every CREATE2 address drifts.
- `__self` immutables are baked into the bytecode and are identical for identical source —
  fine.
- CI check: `forge build` twice → bytecode hashes equal; and per-chain parity check
  (`impl bytecode hash` Monad == Arbitrum).

## 3. Deployer

- **Deploy key**: a fresh dedicated key. `Create2Deployer` is deployed from it with
  **nonce 0 on both chains** → identical deployer address on Monad and Arbitrum
  (prerequisite for cross-chain address parity).
- The deployer address is recorded in the per-chain deployment config (no parity of the
  *deployer* across environments like testnet — only within the mainnet pair).

## 4. Salts (fixed, human-readable)

| Artifact | Salt | Deterministic on |
|---|---|---|
| IdoToken implementation | `keccak256("ido.token.impl.v1")` | both chains |
| Minter implementation | `keccak256("ido.minter.impl.v1")` | both chains |
| Presale implementation | `keccak256("ido.presale.impl.v1")` | both chains |
| Vesting implementation | `keccak256("ido.vesting.impl.v1")` | both chains |
| Minter proxy | `keccak256("ido.minter.v1")` | both chains |
| Presale proxy | `keccak256("ido.presale.v1")` | both chains |
| Vesting proxy | `keccak256("ido.vesting.v1")` | both chains |
| Paymaster (optional parity) | `keccak256("ido.paymaster.v1")` | both chains |
| Token clones | `keccak256(abi.encode(creator, name, symbol))` — computed by the **minter** | both chains (given impl parity, §5) |

Address formula (checked via `Create2Deployer.computeAddress` in the deploy script before
any tx is sent): `addr = keccak256(0xff ++ deployer ++ salt ++ keccak256(initCode))[12:]`,
with proxy `initCode = ERC1967Proxy.creationCode ++ abi.encode(impl, initData)`.

**Rule:** a new implementation always gets a **new salt** (`…impl.v2`), never an address
reuse; proxy salts never change (the proxy address is the contract's identity).

## 5. Token-address parity

The EIP-1167 clone bytecode embeds `tokenImplementation`, so a token created by the same
creator with the same `(name, symbol)` has the **same address on both chains** iff
`tokenImplementation` is identical (guaranteed by D-docs-3/4). Tokens created on one chain
only simply have no counterpart. The minter itself enforces the salt collision
(`TokenAlreadyExists`) — same tuple twice on one chain is impossible.

## 6. Per-chain environment table

Fill at deploy time from official sources; Supra addresses are in 06-vrf-integration §1.

| Item | Monad | Arbitrum One | Source to verify |
|---|---|---|---|
| Chain id | (fill) | 42161 | — |
| Supra router / deposit | see 06 §1 | see 06 §1 | Supra networks doc |
| USDC | native USDC (fill from Circle/official listing) | `0xaf88d065e77c8cC2239327C5EDb3A432268e5831` | official listings |
| USDT | (fill) | `0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9` | official listings |
| Uniswap V3 SwapRouter (`dexRouter`) | from Uniswap deployment docs | from Uniswap deployment docs | docs.uniswap.org deployment addresses |
| 4337 EntryPoint | `0x4337084d9e255ff0702461cf8895ce9e3b5ff108` | standard (verify) | Monad AA docs / Pimlico |
| Pimlico bundler RPC | (fill) | (fill) | Pimlico dashboard |

Fund-token whitelists (`fundTokenWhitelist`, `flashLoanFeeTokenWhitelist`) are admin
config values, not compile-time constants — USDC/USDT per chain.

## 7. Deployment runbook (per chain; scripted + verifiable)

**Phase 0 — build & verify:** reproducible build (§2); record impl bytecode hashes.

**Phase 1 — deployer + implementations:**

1. Deploy `Create2Deployer` (nonce-0 key).
2. Deploy the 4 implementations via `Create2Deployer.deploy(salt, implCreationCode)`.
   (No proxies needed for the IdoToken template — it is *not* proxied; the clones point at
   the implementation directly.)

**Phase 2 — precompute + proxies:**

3. Script computes all proxy addresses via `computeAddress` with the **final init data**
   (the init data is part of `initCode`, hence of the address — a changed init value
   changes the address; the script pins init data before deployment).
4. Deploy proxies in any order (addresses are fixed) — recommended order for
   straightforward verification:
   - **Minter proxy** `initialize(initialAdmin, whitelistEnabled, [creatorWhitelist], idoTokenImpl)`
   - **Presale proxy** `initialize(initialAdmin, vrfRouter, vrfClientAddress, timeout, [USDC, USDT], presaleFeeBps)`
   - **Vesting proxy** `initialize(initialAdmin, minterProxy, presaleProxy, dexRouter, [USDC, USDT], flashLoanFee)`
5. Verify proxies + impls on the chain explorer; verify the stored addresses equal the
   precomputed ones (script assertion).

**Phase 3 — integrations:**

6. **Supra** (06 §5): `vrf whitelist-client` (client wallet) → `vrf whitelist-contract
   --address <presale-proxy>` → `vrf deposit`.
7. **Paymaster** (07 §7): deploy, whitelist presale proxy + fund tokens + aggregators,
   fund, wire monitoring.
8. **Indexer** (08 §1): `config.yaml` with the proxy addresses + deploy-block; `envio
   start`; smoke-query a `ConfigUpdated` entity (genesis event from `initialize`, D-docs-1).
9. **Smoke test** (per chain, scripted):
   - create a test token (Minter mode, vesting whitelisted), a tiny presale (no VRF or
     VRF depending on stage), `createAccount` + `buy` (sponsored userOp via Pimlico),
     `withdrawRevenue` (fee math), vesting `createVesting` + `claim` (plain + swap),
     flash loan + repayment;
   - on testnet: full VRF cycle through the real Supra relayer.

## 8. Upgrade runbook

Per 02 §13: build → layout diff (append-only) → deploy new impl (new salt) →
`upgradeToAndCall` by the admin → explorer verification → smoke tests. The proxy address
is stable → Supra whitelisting, paymaster whitelist and indexer config survive upgrades.

## 9. Emergency procedures

- **Pause** (any contract): admin `updateConfig(setPaused=true)` — immediate; VRF callback
  stays live (by design); unpause via `updateConfig`.
- **VRF deposit low**: `vrf status` alarm → `vrf deposit`.
- **Paymaster abuse**: pause paymaster → rotate sponsor key → unpause.
- **Admin key compromise**: `transferAdminOwnership` + `acceptAdminOwnership` to a fresh
  key (7-day window; if the old key is compromised, rotate and monitor — upgrades/pause
  are the admin's powers).
