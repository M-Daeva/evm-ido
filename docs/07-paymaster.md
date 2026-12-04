# 07 — Gas sponsorship: ERC-4337 + verifying paymaster

> Decisions: D5, D26; rationale in §5.5/§9.3 of DISCUSSION.md. The paymaster is a
> **separate deliverable** (own project, may use OpenZeppelin v5 — the zero-dep rule
> applies only to the three core contracts).

## 1. Scope

Sponsor exactly two user actions on the **presale**: `createAccount` and `buy`
(README's sponsorship promise; claims are user-paid). Everything else is rejected by the
paymaster policy.

## 2. Architecture

- **ERC-4337 EntryPoint**: deployed on both chains (Monad: `0x4337084d9e255ff0702461cf8895ce9e3b5ff108`;
  Arbitrum: standard — verify the exact version address at implementation).
- **Bundler/paymaster infra: Pimlico** (hosted; EntryPoint v0.6–v0.8) — no relayer to run (D26).
- **Accounts**: any 4337 smart account (Safe, ZeroDev, …) and **EIP-7702 EOAs on Monad**
  (7702 keeps the user's address → `msg.sender` = the user's address → **merkle whitelist
  proofs work unchanged**).
- **Paymaster**: self-deployed **verifying paymaster** (OZ v5 `BasePaymaster`), one per
  chain, funded with native coin by the admin.

## 3. Composed buy userOp

One atomic userOp = one batch of calls; `msg.sender` is the user's account throughout:

```
calls = [
  approve(fundToken, aggregator,  maxInput),   // user pays in any frontend-whitelisted token
  aggregator.swap(..., recipient: user),       // output (fund token) → user wallet (D16a)
  approve(fundToken, presale,   cost),         // computed by the frontend quote
  presale.buy(fundraiser, vestingToken, amount),
]
```

Atomicity makes **EIP-2612 permits unnecessary** (approve→swap→buy cannot be front-run;
USDT has no permit anyway, D5). `createAccount` userOps contain the single
`createAccount(...)` call.

## 4. Paymaster policy (validatePaymasterUserOp)

| # | Rule | Detail |
|---|---|---|
| 1 | **Target+selector whitelist** | every call must target the **presale proxy** with selector `createAccount(address,address,uint64,bytes32[])` or `buy(address,address,uint256)`; OR `approve` on a **fund-token whitelist** (USDC/USDT); OR a whitelisted **aggregator contract** (composed buy only). Anything else → `reject`. |
| 2 | **≥ 1 sponsored action** | at least one call must be a presale `createAccount`/`buy` (prevents the paymaster funding pure-approve spam). |
| 3 | **ECDSA signature** | valid signature over the ERC-4337 userOp hash (`getUserOpHash`) by the backend sponsor key; `paymasterAndData = paymaster ++ sig`. Invalid/missing → `reject`. |
| 4 | **Gas caps** | `verificationGasLimit` cap (e.g. 100k) and per-userOp `callGasLimit` cap (**~1M**) — bounds sponsor cost per userOp; excess → `reject`. |
| 5 | **Pausable** | admin can pause sponsorship instantly (fraud/incident response). |
| 6 | **Admin-withdrawable** | admin withdraws the MON/ETH balance; the paymaster holds no user funds. |

`postOp` = no-op (`postOpReverted` tolerated — the paymaster pays regardless). Sponsorship
cost ≈ (gasUsed + overhead) × gasPrice + EntryPoint postOp charge; the admin funds and
monitors the balance per chain.

## 5. Backend signing service

- Endpoint (internal): `POST /sponsor-paymaster-signature` with the userOp; the backend
  checks the user is eligible (whitelisted — the backend serves the merkle data anyway),
  then returns an ECDSA signature over `EntryPoint.getUserOpHash(userOp)` for the
  configured chain id.
- Replay safety: the userOp hash covers `nonce`/`initCode`/`callData` — the EntryPoint
  increments the account nonce on execution, so signatures can't be replayed.
- Key management: the sponsor key lives in the backend's KMS/secret store; rotation =
  paymaster owner calls a `setSigner` function.

## 6. Rejected alternatives (recorded rationale)

| Alternative | Why rejected |
|---|---|
| ERC-2771 trusted-forwarder meta-tx | must run + fund + trust a relayer server; worse wallet support (D5) |
| Multicall3 for sponsored actions | executes with `msg.sender = Multicall3` — breaks every `msg.sender`-keyed state machine; a `delegatecall` variant preserves the sender but can't move tokens (§9.3) |
| EIP-2612 permit | not a dependency — the atomic userOp already prevents front-running; USDT lacks permit (§5.5) |
| EOA relay (protocol pays gas, refunds) | pre-4337 pattern; worse UX, custom infra — superseded by the bundler/paymaster stack |

Multicall3 retains a legitimate (non-sponsored) role: batching plain EOA calls, e.g. a
user claiming **several vesting positions in one tx** (§9.3) — frontend convenience only.

## 7. Ops

1. Deploy the paymaster per chain (same salt via the deployer if cross-chain parity is
   desired, D-docs-4), set owner + signer, whitelist the presale proxy + fund tokens +
   aggregator addresses.
2. Fund with native coin; wire `vrf`-style monitoring (`paymaster status` script: balance,
   daily spend, pause state).
3. Incident: pause → investigate → unpause/rotate signer → withdraw.
4. The paymaster whitelist is address-based → **survives UUPS upgrades** of the presale
   (the proxy address is stable).
