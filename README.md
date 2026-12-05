# evm-boilerplate

Foundry + viem port of the `svm-boilerplate`: an upgradeable Oracle (admin + worker), a typed multichain TS client (Monad first, plus Ethereum, Base, Arbitrum and Optimism), and a **self-hosted** signing guard: HashiCorp Vault plus your own process, with no third-party custody or KMS.

```
contracts/            Solidity (Foundry)
  src/base/           shared errors                       ← packages/base
  src/interfaces/     IOracle: types, events, errors       ← packages/oracle-api
  src/Oracle.sol      UUPS + Ownable2Step + worker role    ← programs/oracle
  src/mocks/          MockERC20 / MockWETH (local tests)
  script/             Deploy.s.sol, Upgrade.s.sol
  test/               unit + fuzz + upgrade + deploy-script tests
scripts/
  common/             browser-safe client: config, provider, signer, tx pipeline, helpers
    schema/abi/       typed `as const` ABIs (bun run codegen)  ← schema/idl + types
  backend/            node only: env, signer sources, Vault client, worker loop
  tests/              vitest on anvil (one fresh anvil per file ≈ new LiteSVM())
    guard/            signing-guard e2e (mock Vault + guard + anvil)
vault/
  signing-guard/      the guard (node, no build step)
  policy.json.tpl     what the worker key may sign
  setup.sh            Vault transit / KV / AppRole / policies
```

## Quick start

```bash
curl -L https://foundry.paradigm.xyz | bash && foundryup   # forge, anvil, cast (1.8+ for Monad mode)
./run.sh setup        # forge-std (git submodule) + bun install
./run.sh build        # forge build + typed ABIs
bun run test-all      # forge tests → vitest on anvil → guard e2e
```

`test-guard` needs `openssl`, `jq` and `curl`. `bun run validate-upgrades` runs the OpenZeppelin storage-layout check before every upgrade.

## Solana → EVM mapping

| svm-boilerplate | here |
|---|---|
| `init` + hardcoded per-cluster admin | `initialize(admin, worker)` runs atomically inside the proxy constructor, so it can't be front-run and no hardcoded admin is needed |
| program upgrade authority | UUPS `upgradeToAndCall`, owner only; ERC-7201 namespaced storage |
| `update_config(Option<Pubkey>)` + `NoParameters` | `updateConfig({worker})`, where zero means keep; empty call reverts `NoParameters` |
| `Record { data ≤ 32, ts }` | same, with `DataTooLong` and a `RecordUpdated` event |
| PDA seeds | proxy address (CREATE2, so it's the same on every chain for the same salt and args) |
| `Cluster` | `Network` + `NETWORK_CONFIG` (viem chain, gas margin, fee cap) |
| `TOKEN_MINTS` | `TOKEN_ADDRESSES`; local mocks use deterministic CREATE2 addresses (like the mint keypairs) |
| `handleTx` + `ResultType.Ixs/…/BroadcastedTx` | `handleTx` + `ResultType.Call / Request / EncodedUnsigned / EncodedSigned / BroadcastedTx`. The return type follows `resultType` |
| `TxSigner` (Kit signers) | viem `LocalAccount`, with sources `vault` / `keystore` / `private_key` (`<NAME>_SOURCE`) |
| LiteSVM provider | anvil per test file + viem `TestClient` (setBalance, time travel, impersonation) |
| IDL converter, interface codegen, update-program-set | **dropped**. viem infers every type from the generated `as const` ABIs |

## Security model

The goal is that **nothing anyone else hosts can ban you or lose your keys**.

1. **On-chain role separation**:
   - The admin (owner and upgrader) should be a **Safe multisig** or a hardware wallet. Both are self-custodial; Safe is canonical on Monad. Admin keys never live on a server.
   - The worker can *only* call `updateRecord`.
   - Admin transfer takes two steps, and renouncing is disabled.
2. **The worker key never touches the backend.** Vault transit can't sign secp256k1, so the key is stored *encrypted by a non-exportable Vault transit key* (`gen-key.ts`). The guard decrypts it once at startup with its own short-lived AppRole token, then revokes that token. After startup, a compromised guard can't read more from Vault.
3. **The guard checks every tx before signing** (`policy.json`):
   - chain and contract allowlist, and allowlisted function selectors only
   - canonical calldata, a pattern for the price argument, and a **deviation circuit breaker**
   - `value = 0`, plus caps on gas limit, max fee and priority fee
   - **type-2 transactions only**: no legacy, no EIP-7702 delegation, no blobs
   - no message or typed-data signing at all (permits and 7702 authorizations can drain without a tx)
   - a rate limit, and a **sticky lockdown** after 5 refusals per hour
4. **The backend authenticates with AppRole.** Tokens are short-lived and IP-bound. The token carries only a marker policy: it can't read the key, it can only *ask*.
5. **The client re-verifies whatever the signer returns**: identical fields, and a recovered signer equal to the pinned address.

The remaining risk is a fully compromised guard host. Worst case, the attacker gets the worker key, which can push bad prices (the circuit breaker no longer applies) and spend the worker's small gas balance. To limit that, keep the guard on its own host, fund the worker with little, and add on-chain bounds if consumers need them.

Production setup: `vault/setup.sh`, then `gen-key.ts` on the guard host, then fill `policy.json.tpl`, then run `node vault/signing-guard/src/server.ts`.

## Monad notes (handled in `tx.ts` / `networks.ts`)

- **You pay for the gas limit, not the gas used.** The estimate margin is 7.5% on Monad (20–30% elsewhere). Pass `gas` explicitly for constant-cost calls.
- **The `pending` nonce behaves like `latest`.** `NonceTracker` hands out nonces locally, so concurrent sends from one key work. This is tested with 5 parallel updates.
- **`eth_maxPriorityFeePerGas` is hardcoded by the node**, so `NETWORK_CONFIG` can override the priority fee. Fee caps refuse to send during spikes.
- **No EIP-4844.** Max contract size is 128 KB. `TIMESTAMP` has 1 s granularity and blocks come faster than that.
- Before the first deploy, check the CREATE2 factory: `cast code 0x4e59b44847b379578588920cA78FbF26c0B4956C --rpc-url monad`. If it's missing, pass `--create2-deployer` to forge.

Token addresses come from the Monad docs and token list, plus canonical addresses on the other chains. Run `bun run check-tokens <Network>` to verify them on-chain before mainnet use.
