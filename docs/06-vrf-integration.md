# 06 — Supra dVRF V3 integration (VRF)

> Decisions: D1, D17, D18, D24, D28; model + addresses verified in §4.2/§9.1/§9.7 of
> DISCUSSION.md. Docs: https://docs.supra.com/dvrf (request API, subscription model,
> migration-to-dvrf-3.0, networks).

## 1. Provider model

**Supra dVRF V3**, deployed on **both Monad mainnet and Arbitrum One mainnet** (testnets in
§4). Subscription model: the protocol holds a **native-coin deposit** in Supra's **Deposit
contract**; each fulfilled callback is paid from it (callback gas + a **30% Supra service
fee**). The protocol (admin) tops the deposit up; users pay nothing for VRF (D1).

Two whitelist entries exist for one Supra account (D28, §9.7):

| Entry | Who | Role |
|---|---|---|
| **Client wallet** (`vrfClientAddress` in presale config) | the admin's wallet, self-whitelisted | the *payer* — its deposit balance funds requests; passed as `clientWalletAddress` to `generateRequest` |
| **Presale contract** (proxy address) | the callback receiver | whitelisted per contract for callback gas config |

**Addresses** (verify at implementation against the Supra docs):

| Chain | Router | Deposit |
|---|---|---|
| Monad mainnet | `0x8c009E02C1902126bB88901084B3f0714c6d4304` | `0xe0d19f368F273e4f4b30490C804097ec6ec7cd4e` |
| Arbitrum One mainnet | `0x7d86fbfc0701d0bf273fd550eb65be1002ed304e` | `0x96c12b50DDC7236dAFaBf7736bAeD7BD92B5CD86` |
| Monad testnet | `0x6D46C098996AD584c9C40D6b4771680f54cE3726` | `0x5427Ddf5e255609dc061B1e46f032D337ea3ABAd` |
| Arbitrum Sepolia | `0xF8B0eF4e20feD60eB3485a2Dc95C3BBdAa1D24df` | `0xcdc10cbc38ad401403edbe26916e3899ffe5cd59` |

## 2. Adapter interface (`IVRF`)

The presale depends only on `IVRF` (see 02 §11):

```solidity
interface IVRF {
    function generateRequest(string calldata functionSig, uint8 rngCount,
        uint256 numConfirmations, uint256 clientSeed, address clientWalletAddress)
        external returns (uint256 nonce);
}
```

The Supra router **implements this natively** — on Monad/Arbitrum `vrfRouter` is the Supra
router address directly; a dedicated adapter contract can be inserted later (swap the
config address) without touching the presale. The callback contract **is** the presale:
`functionSig = "fulfillRandomWords(uint256,uint256[])"`, shape fixed `(uint256 nonce,
uint256[] rngList)`, guarded by `msg.sender == vrfRouter`, pause-exempt, never reverting
(03-presale §4.4, §6).

**Presale config invariants (D28):** `vrfRouter` and `vrfClientAddress` are set/unset
together (validated in `initialize`/`updateConfig`); `randomnessRequestTimeout > 0` when
VRF is on. **No deposit contract address lives inside the presale** (D18) — the deposit is
a Supra-side account, managed by ops scripts.

## 3. Request & callback flow

```
createAccount ──▶ router.generateRequest(FUNCTION_SIG, rngCount=1, numConfirmations=1,
                                          clientSeed=0, vrfClientAddress) ──▶ nonce
presale stores mapping(nonce → (user, fundraiser, vestingToken))          (D17 reverse lookup)
…
Supra relayer ──▶ presale.fulfillRandomWords(nonce, [word])               (paid from the deposit)
```

- `rngCount = 1` — only `rngList[0]` is used (D24). `numConfirmations = 1` for fast UX
  (commit-reveal + on-chain validated; tunable, Supra range 1..20).
- Failed callbacks are **auto-retried every 6h for up to 48h** — the callback must never
  revert (it handles all states gracefully instead, D17).
- If the deposit balance is below `getMinBalanceLimit(...)`, **new requests revert** →
  `createAccount` reverts atomically (no partial state) and the user retries after a top-up.
  This is the designed failure mode; the timeout guard (D17) additionally guarantees buys
  unblock after `randomnessRequestTimeout` even if delivery stalls.

## 4. Deposit contract surface (ops scripts)

```solidity
addClientToWhitelist(uint128 maxGasPrice, uint128 maxGasLimit) payable        // self-whitelist (client wallet)
addContractToWhitelist(address contractAddress, uint128 callbackGasPrice, uint128 callbackGasLimit)
depositFund() payable
withdrawFund(uint128 amount)                                                  // blocked while requests are pending
getMinBalanceLimit(uint128 maxGasPrice, uint128 maxGasLimit) returns (uint256)
// minBalance = 30 · maxGasPrice · (maxGasLimit + verificationGasValue)
```

**No dVRF TypeScript SDK exists for third-party EVM chains** (`supra-ts-sdk` is Supra-L1
only) → plain **viem ops scripts** (D18). The web UI (supra.com/data/dvrf) is MetaMask-based
and should be skipped.

## 5. Ops scripts spec (`scripts/vrf.mjs`, viem)

One script per chain, env-driven: `RPC_URL`, `PK` (client-wallet private key), `CHAIN`
(selects the deposit/whitelist addresses), `DEPOSIT`, `ROUTER`, `PRESALE` where needed.
Dry-run mode (`--dry-run`) prints the encoded calldata without sending.

| Command | Calls | Notes |
|---|---|---|
| `vrf whitelist-client --max-gas-price <wei> --max-gas-limit <units>` | `addClientToWhitelist` | once per chain; run **from the client wallet** (self-whitelist) |
| `vrf whitelist-contract --address <presale-proxy> --callback-gas-price <wei> --callback-gas-limit <units>` | `addContractToWhitelist` | once per deployed presale proxy; **UUPS keeps the proxy address → survives upgrades** |
| `vrf deposit --amount <native>` | `depositFund{value}` | top-ups |
| `vrf status` | `getMinBalanceLimit` + `provider.getBalance(deposit)` | prints balance, min-balance, and 50/25/10/5% warnings |
| `vrf withdraw --amount <native>` | `withdrawFund` | blocked while requests are pending |

**Recommended starting gas config** (tune after observing callbacks):

| Param | Value | Rationale |
|---|---|---|
| `callbackGasLimit` | 200–300k | the callback = 1 mapping lookup + 2 storage writes + 1 event |
| `callbackGasPrice` | 2–3× the chain's typical gas price | raise if callbacks lag |
| `maxGasPrice` / `maxGasLimit` (subscription) | above the per-contract values | e.g. 0.1 gwei / 500k → minBalance ≈ `30 · 1e8 · ~5e5 ≈ 0.0015` native |

**Monitoring:** a cron job runs `vrf status`; Supra additionally sends email alerts at
50/25/10/5% of the min balance. Below min balance, requests revert — this is an ops alarm,
not a protocol failure (D17 keeps users unblocked).

## 6. Fork/testnet notes

- Supra's off-chain relayer does not exist on a fork: even with the real router/deposit
  addresses, **fulfillments must be simulated** (`vm.prank(router)`) — registration/deposit
  calls themselves are real and testable (10-testing §4).
- True end-to-end randomness: Monad testnet / Arbitrum Sepolia (§1 addresses) (10-testing §5).
