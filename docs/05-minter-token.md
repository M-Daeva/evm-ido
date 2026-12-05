# 05 — Minter + IdoToken spec

> Rust source: `minter` module of `src/main.rs`. Solidity: `contracts/Minter.sol` +
> `contracts/token/IdoToken.sol` (draft — to be revised against this spec). Decisions
> referenced: D11/D13; token creation was a CW20-in-contract in the original design —
> on EVM each token is its **own ERC20 contract** created by the minter factory (§5.2 of
> DISCUSSION.md).

## 1. Minter — purpose

Creates and mints ERC20 tokens. Two modes:

| Mode | Mint authority | Use |
|---|---|---|
| `Minter` (`MODE_MINTER = 1`) | whitelisted addresses only (the vesting contract for IDOs) | IDO |
| `Faucet` (`MODE_FAUCET = 2`) | anyone, `claimableAmount` per `claimCooldown` per user | testnets/freebies |

- All tokens are **6 decimals** (hardcoded in IdoToken, D11).
- **Burning is handled by the token itself** (`burn`/`burnFrom`), no minter mediation.
- Token config (owner, mode, `maxSupply`) is **immutable after the 1st mint**.
- Metadata (name/symbol) lives in the ERC20 — set at creation, immutable.

## 2. Minter state layout (namespace `ido.minter.storage.v1`, D-docs-2)

### 2.1 `GlobalConfig` — 2 fixed slots

| Field | Slot | Bytes | Notes |
|---|---|---|---|
| `bool whitelistEnabled` | 0 | 0..1 | `false` = permissionless token creation (Rust `None`); `true` + `[]` = nobody (Rust `Some([])`) |
| `bool paused` | 0 | 1..2 | |
| `address[] whitelist` | 1 | length | elements at `keccak256(base+1)`; who can create tokens (if enabled) |

### 2.2 `TokenConfig` (mapping value) — 3 fixed slots + array payload

key = `tokenAddress` (`mapping(address => TokenConfig)`)

| Field | Slot | Bytes | Notes |
|---|---|---|---|
| `address owner` | 0 | 0..20 | can update the config / owns the token |
| `uint8 mode` | 0 | 20..21 | `1` = MINTER, `2` = FAUCET |
| `bool isImmutable` | 0 | 21..22 | set on the 1st mint (config frozen) |
| `uint64 claimableAmount` | 0 | 22..30 | FAUCET: per-claim amount |
| `uint64 claimCooldown` | 1 | 0..8 | FAUCET: seconds |
| `bool initialized` | 1 | 8..9 | existence flag |
| `address[] minterWhitelist` | 2 | length | elements at `keccak256(base+2)`; MINTER: who can mint |

> **Corrected 2026-12-05 (revision):** the previous table placed `claimCooldown` at
> 30..38 and `initialized` at 38..39 — impossible: solc packs greedily but never splits an
> item across the 32-byte slot boundary (`30 + 8 > 32`), so `claimCooldown` starts slot 1.
> Verified against `forge inspect Minter storageLayout`. The **field order is unchanged**
> (it matches the Rust struct); only the byte offsets were miscomputed.

### 2.3 Other state

| State | Type | Notes |
|---|---|---|
| `lastMintDate` | `mapping(user => mapping(token => uint64))` | faucet cooldown anchor |
| `tokenImplementation` | `address` | the IdoToken template the EIP-1167 clones point to; admin-updatable — **existing clones keep their original implementation**, only new tokens use the new one |

## 3. Minter functions

### 3.1 Admin & rotation

| Function | Caller | Semantics |
|---|---|---|
| `initialize(initialAdmin, whitelistEnabled, whitelist, tokenImplementation)` | proxy constructor | code-length check on the template; **emits `ConfigUpdated`** (D-docs-1) |
| `updateConfig(ConfigUpdate)` | admin | whitelist mode + list, pause; emits `ConfigUpdated` |
| `setTokenImplementation(newImplementation)` | admin | code check; future clones only |
| `transferAdminOwnership` / `acceptAdminOwnership` | admin / pending | rotation (02 §4) |
| `upgradeToAndCall(...)` | admin, via proxy | UUPS |

### 3.2 Token creator

**`createToken(name, symbol, mode, minterWhitelist, claimableAmount, claimCooldown, maxSupply)`**
→ `returns (address token)` — `msg.sender` becomes the owner. Gated by the global creator
whitelist when enabled.

1. Validate: metadata non-empty; creator whitelisted (if enabled); mode
   (MINTER: whitelist may be empty = nobody can mint; FAUCET: `claimableAmount`/`claimCooldown` > 0).
2. **Deploy an EIP-1167 minimal-proxy clone** of `tokenImplementation` via **CREATE2** with
   `salt = keccak256(abi.encode(msg.sender, name, symbol))` — deterministic per
   (creator, name, symbol); recreating the same tuple reverts (`TokenAlreadyExists`).
   Clone bytecode: `3d602d80600a3d3981f3363d3d373d3d3d363d73 ++ tokenImplementation ++ 5af43d82803e903d91602b57fd5bf3`.
3. `IdoToken(token).initialize(name, symbol, address(this), maxSupply)`.
4. Store `TokenConfig` (owner, mode, options, `initialized = true`).
5. Event: `TokenCreated(token, owner, name, symbol, maxSupply, mode)`.

**`updateTokenConfig(token, TokenConfigUpdate)`** — owner only, **before the 1st mint**
(`isImmutable`), `whenNotPaused`. Updates owner / mode+options / `maxSupply`
(→ `IdoToken.setMaxSupply`). Event: `TokenConfigUpdated`.

### 3.3 Minters

**`mint(token, amount, recipient)`** — MINTER mode only; `msg.sender` must be in the
token's `minterWhitelist` (in the IDO flow this is the **vesting** contract).
`recipient == 0` → `msg.sender`. First mint sets `isImmutable = true`. Then
`IdoToken(token).mint(to, amount)`. Event: `Minted(token, minter, to, amount)`.

### 3.4 Faucet users

**`claim(token, recipient)`** — FAUCET mode; per-user cooldown:
`now >= lastMintDate[user][token] + claimCooldown` (else `FaucetCooldown`); sets
`lastMintDate`; mints `claimableAmount`. Event: `FaucetClaimed(token, user, claimableAmount)`.

### 3.5 Getters

`config()`, `rotationState()` (auto), `tokenConfig(token)`, `lastMintDate` (auto),
`tokenOwner(token)` (used by the vesting's ownership check). Lists via the indexer (08).

## 4. Minter events & errors

```solidity
event ConfigUpdated(address indexed admin, address pendingNewAdmin, uint64 rotationExpirationDate,
    address[] whitelist, bool isPaused);
event TokenCreated(address indexed token, address indexed owner, string name, string symbol,
    uint256 maxSupply, uint8 mode);
event TokenConfigUpdated(address indexed token);
event Minted(address indexed token, address indexed minter, address indexed to, uint256 amount);
event FaucetClaimed(address indexed token, address indexed user, uint256 amount);
// Burned does NOT exist here — the token emits ERC20 Transfer(account, 0, amount) itself.

error Paused(); error InvalidConfig(); error InvalidMode(); error NotTokenCreator();
error TokenAlreadyExists(); error UnknownToken(); error NotTokenOwner();
error TokenConfigImmutable(); error NotMinter(); error EmptyMetadata();
error FaucetCooldown(); error ZeroAmount();
```

## 5. IdoToken spec

The ERC20 created by the minter. Standard functions (`transfer`, `approve`, `transferFrom`,
`balanceOf`, `allowance`, `totalSupply`, `name`, `symbol`) plus:

| Function | Caller | Semantics |
|---|---|---|
| `initialize(name, symbol, minter, maxSupply)` | minter, once | metadata + mint authority + supply cap (`0` = unlimited) |
| `decimals()` | anyone | constant **6** (D11) |
| `mint(to, amount)` | **only minter** | `totalSupply + amount <= maxSupply` when capped; emits `Transfer(0, to, amount)` |
| `setMaxSupply(newMaxSupply)` | **only minter** | **before the 1st mint only** (config immutable on 1st mint) |
| `burn(amount)` | any holder | own tokens |
| `burnFrom(account, amount)` | allowance holder | burns `account`'s tokens within allowance |

Notes:

- **Clone semantics (EIP-1167):** the implementation is deployed once; each token is a
  minimal proxy that `delegatecall`s it. `initialize` writes to the **clone's** storage,
  not the implementation's. Upgrading `tokenImplementation` in the minter affects only
  future tokens.
- All `mint` calls arrive via the minter (the only authority); the vesting never holds
  mint rights directly (D13: vesting → minter.mint → token.mint).
- Events: `Transfer`, `Approval` only — the indexer joins minter events with these.

## 6. Deterministic token addresses

`token = create2(minter, salt=keccak256(packed(creator, name, symbol)), initCodeHash(EIP-1167 clone))`.
With reproducible builds and identical `tokenImplementation` addresses on both chains
(D-docs-3/4), the **same (creator, name, symbol) yields the same token address on Monad and
Arbitrum** — convenient for users and indexers. See 09-deployment §5.

## 7. Size (measured after the revision, `forge build --sizes`)

| Contract | Runtime | EIP-170 limit |
|---|---|---|
| Minter | 12,566 B | 24,576 B |
| IdoToken | 3,964 B | 24,576 B |

Comfortable headroom.

## 8. Revision checklist (draft → spec)

- [x] Emit `ConfigUpdated` in `initialize` (D-docs-1).
- [x] Move state to the `ido.minter.storage.v1` ERC-7201 namespace (D-docs-2).
- [x] Keep §2 layout byte-exact (offsets in §2.2 corrected — see the note there; the
      pre-revision draft's struct order was already right).
