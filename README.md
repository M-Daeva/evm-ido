**The project description**

The IDO app allows to create a token, sale it and distribute via vesting mechanism. Presale and vesting contracts are independent (it's possible to run a presale on chain A then run a vesting on chain B). However they can be used together on a single chain.

Minter contract is responsible for creating and minting ERC20 tokens (burning is handled by the token contract itself). All tokens created via minter are 6 decimals. It can work in minter (used in this project) and faucet mods.

Presale contract is responsible for collecting presale funds. Presale contract can be connected with a VRF (Supra dVRF). It allows to request randomness on create_account action (merkle proof is required, the action can be executed once per user and presale). The randomness is applied by the VRF callback (try_consume_randomness) to calculate a user's max_allocation based on his base_allocation from merkle whitelist. If the callback arrives after the configured timeout it is ignored and the user buys at base_allocation. The presale config including the whitelist should be set before presale start - after the start thee config becomes immutable. If VRF isn't specified then max_allocation equal base_allocation. A fundraiser can withdraw revenue (fund tokens) at any moment (all available amount). The presale fee will be charged from the withdrawn amount and sent on the admin address. Presale contract accepts whitelisted stablecoins (USDC, USDT - both are 6 decimals) as fund token however a user should be able to pay in an other token. To make it possible the buy transaction (composed off-chain) should include swap via a swap aggregator (like https://docs.kyberswap.com or even an aggregator of aggregators like https://swap.defillama.com) action. User actions on presale (create_account, buy) should be gas-sponsored (via ERC-4337 + paymaster).

Vesting contract is responsible for distributing a vesting token with linear schedule (cliff is defined by the difference between vesting start date and presale end date). It can be connected with presale contract that allows vesting contract to query UserPosition per user once on claim (otherwise it should be set in merkle_root). Vesting contract is connected to minter as it can't mint tokens by itself. Vesting contract can be connected with a DEX contract. In this case (if swap option is selected) on claim token can go from minter to vesting, from vesting to dex, swapped on dex and sent to a specified by user address.

Common logic for all 3 contracts:
1) 2-step admin rotation. To replace the config admin the current admin should call update_config to specify a new admin then the new admin should call confirm_admin_rotation.
2) Contract pauses. The contract can be paused via update_config. It will disable all actions excluding update_config. To unpause use update_config as well.

**Admin flow**

An admin deploys and initializes 3 contracts (presale, vesting, minter) per EVM chain (Monad and Arbitrum initially). At this point his job is done unless the config update isn't required.

**Fundraiser Flow**

A fundraiser creates a token via minter contract. Minter mode should be used for IDO functionality (the contract supports faucet mode which isn't suitable here). Vesting contract should be in MinterOptions.whitelist. Fundraiser creates a presale in presale config. Allocations should be written in merkle whitelist considering their growth due to randomness (if VRF is connected). After the end of presale a fundraiser should prepare vesting in vesting contract. If vesting isn't connected to prersale then merkle whitelist should be written based on UserPosition data from presale contract (the client script to fetch all user accounts is required).

**User Flow**

To participate in a presale a user should find himself in a merkle whitelist (provided via backend REST API) first. When a presale starts he should call create_account to send a randomness request that can increase his allocation. After that he will be able to buy any amount limited by his max_allocation (buying is blocked until the randomness is fulfilled or the configured timeout passes; the allocation is displayed once fulfilled, or as base_allocation after the timeout). Any token whitelisted on a frontend is suitable to participate (it will be swapped to a whitelisted fund token under hood). After presale end a user should wait a vesting start. After that he will be able to claim his vesting tokens (in amount available to claim) at any moment. Optionally he can swap it on claim to an other token whitelisted on frontend. A user also can flash loan tokens (available to claim + tokens locked in vesting, one loan at a time). It will take fixed amount fee in a whitelisted stablecoin and send on config admin address.

