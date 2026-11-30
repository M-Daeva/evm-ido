**The project description**

The IDO app allows to create a token, sale it and distribute via vesting mechanism. Presale and vesting contracts are independent (it's possible to run a presale on chain A then run a vesting on chain B). Meanwhile they can be used together on a single chain.

Presale contract can be connected with a VRF. It allows to 

User actions on presale are gas-sponsored.

**Admin flow**

An admin deploys 3 contracts (presale, vesting, minter) per EVM chain (Monad and Arbitrum initially). Vesting contract can query UserPosition per user once on claim (otherwise it should be set in merkle_root).

**Fundraiser Flow**

Fundraiser creates a token via minter contract. Minter mode should be used for IDO functionality (the contract supports faucet mode which isn't suitable here). Vesting contract should be in MinterOptions.whitelist.

