// fake 256 bit type as a placeholder
type U256 = u64;

pub mod presale {
    use super::*;

    // === singleton storages ===

    pub struct GlobalConfig {
        /// can update GlobalConfig
        pub admin: String,
        /// Supra VRF router contract https://docs.supra.com/dvrf/overview
        pub vrf_router: Option<String>,
        /// is required by supraRouter.generateRequest
        pub vrf_client_address: Option<String>,
        /// to avoid blocked try_buy in case of VRF failures
        pub randomness_request_timeout: u32,
        /// 6 decimal stablecoins
        pub fund_token_whitelist: Vec<String>,
        /// the fee taken on withdraw_revenue
        pub presale_fee_bps: u16,
        /// enable/disable all non-admin actions
        pub is_paused: bool,
    }

    /// to transfer ownership from one address to another in 2 steps (for security reasons)
    pub struct RotationState {
        pub owner: String,
        pub new_owner: Option<String>,
        /// unix timestamp
        pub expiration_date: u64,
    }

    // === key-value storages ===

    // key = (fundraiser: String, vesting_token: String)
    pub struct PresaleConfig {
        pub fund_token: String,
        /// the contract supports only 6 decimal fund and vesting tokens (to skip decimal conversion)    \
        /// presale_token_amount = floor(scaled_price * vesting_token_amount / PRICE_SCALER)   \
        /// scaled_price = PRICE_SCALER * price
        pub scaled_price: u64,
        /// unix timestamp, the config can be updated only before this date
        pub start_date: u64,
        /// unix timestamp
        pub end_date: u64,
        /// the fee taken on withdraw_revenue, captured on try_create_presale
        pub presale_fee_bps: u16,
        /// max_allocation = floor(base_allocation + base_allocation * randomness / max_allocation_scaler)
        pub max_allocation_scaler: U256,
        /// keccak256 merkle root over leaves = keccak(buyer || base_allocation)
        pub merkle_root: Vec<u8>,
    }

    // key = (fundraiser: String, vesting_token: String)
    pub struct PresaleStats {
        pub buyers: u32,
        /// total sold vesting token amount
        pub sold: u64,
        /// total raised fund token amount
        pub raised: u64,
        /// value in stablecoins requested on withdraw_revenue by fundraiser
        pub claimed_by_fundraiser: u64,
    }

    // key = (user: String, fundraiser: String, vesting_token: String)
    pub struct UserPosition {
        /// unix timestamp, to apply a timeout on randomness request
        pub created_at: u64,
        /// set base_allocation on try_create_account,
        /// set max_allocation on try_consume_randomness (if not timed out)
        pub max_allocation: u64,
        /// false on try_create_account, true on try_consume_randomness
        pub is_max_allocation_updated: bool,
        /// bought vesting token amount
        pub bought: u64,
        /// to link randomness response with the presale and user address
        pub vrf_nonce: U256,
    }

    // key = nonce: U256
    // the reverse direction: the VRF callback carries only (nonce, rng_list),
    // so the position is looked up from the nonce
    pub struct RandomnessRequest {
        pub user: String,
        pub fundraiser: String,
        pub vesting_token: String,
    }

    // === methods by role ===

    // 1) admin
    pub fn constructor(
        vrf_router: Option<String>,
        vrf_client_address: Option<String>,
        randomness_request_timeout: u32,
        fund_token_whitelist: Vec<String>,
        presale_fee_bps: u16,
    ) {
    }
    pub fn try_update_config(
        admin: Option<String>,
        vrf_router: Option<String>,
        vrf_client_address: Option<String>,
        randomness_request_timeout: Option<u32>,
        fund_token_whitelist: Option<Vec<String>>,
        presale_fee_bps: Option<u16>,
        is_paused: Option<bool>,
    ) {
    }

    // 2) new admin
    pub fn try_confirm_admin_rotation() {}

    // 3) VRF router
    /// ignores the callback if it arrives after created_at + randomness_request_timeout
    /// (after the timeout the allocation is final), never reverts
    pub fn try_consume_randomness(nonce: U256, rng_list: Vec<U256>) {}

    // 4) fundraiser
    pub fn try_create_presale(
        fund_token: String,
        scaled_price: u64,
        start_date: u64,
        end_date: u64,
        max_allocation_scaler: U256,
        merkle_root: Vec<u8>,
    ) {
    }
    pub fn try_update_presale_config(
        fund_token: Option<String>,
        scaled_price: Option<u64>,
        start_date: Option<u64>,
        end_date: Option<u64>,
        max_allocation_scaler: Option<U256>,
        merkle_root: Option<Vec<u8>>,
    ) {
    }
    pub fn try_withdraw_revenue(recipient: Option<String>) {}

    // 5) user
    pub fn try_create_account(fundraiser: String, vesting_token: String, proof: Vec<u8>) {}
    pub fn try_buy(fundraiser: String, vesting_token: String, vesting_token_amount: U256) {}

    // contract queries

    pub fn query_global_config() -> GlobalConfig {
        unimplemented!()
    }
    pub fn query_rotation_state() -> RotationState {
        unimplemented!()
    }
    pub fn query_presale_config(fundraiser: String, vesting_token: String) -> PresaleConfig {
        unimplemented!()
    }
    pub fn query_presale_stats(fundraiser: String, vesting_token: String) -> PresaleStats {
        unimplemented!()
    }
    pub fn query_user_position(
        user: String,
        fundraiser: String,
        vesting_token: String,
    ) -> UserPosition {
        unimplemented!()
    }

    // indexer queries

    pub fn query_fundraiser_and_vesting_token_list(
        amount: u32,
        // (fundraiser, vesting_token)
        start_after: Option<(String, String)>,
        // (fundraiser, vesting_token)
    ) -> Vec<(String, String)> {
        unimplemented!()
    }
    pub fn query_fundraiser_list(
        vesting_token: String,
        amount: u32,
        // fundraiser
        start_after: Option<String>,
        // fundraiser
    ) -> Vec<String> {
        unimplemented!()
    }
    pub fn query_vesting_token_list(
        fundraiser: String,
        amount: u32,
        // vesting_token
        start_after: Option<String>,
        // vesting_token
    ) -> Vec<String> {
        unimplemented!()
    }
    pub fn query_user_position_list(
        user: String,
        amount: u32,
        // (fundraiser, vesting_token)
        start_after: Option<(String, String)>,
        // (fundraiser, vesting_token, user_position)
    ) -> Vec<(String, String, UserPosition)> {
        unimplemented!()
    }
    pub fn query_presale_stats_list(
        amount: u32,
        // (fundraiser, vesting_token)
        start_after: Option<(String, String)>,
        // (fundraiser, vesting_token, presale_stats)
    ) -> Vec<(String, String, PresaleStats)> {
        unimplemented!()
    }
    pub fn query_total_fundraiser_list(
        amount: u32,
        // (fundraiser, vesting_token)
        start_after: Option<(String, String)>,
        // (fundraiser, vesting_token)
    ) -> Vec<(String, String)> {
        unimplemented!()
    }
    pub fn query_total_vesting_token_list(
        amount: u32,
        // (fundraiser, vesting_token)
        start_after: Option<(String, String)>,
        // (fundraiser, vesting_token)
    ) -> Vec<(String, String)> {
        unimplemented!()
    }
    pub fn query_total_user_list(
        amount: u32,
        // (fundraiser, vesting_token)
        start_after: Option<(String, String)>,
        // (fundraiser, vesting_token, user)
    ) -> Vec<(String, String, String)> {
        unimplemented!()
    }

    // events

    // event ConfigUpdated(address indexed admin, address pendingNewAdmin, uint64 rotationExpirationDate, address vrfRouter, address vrfClientAddress, uint32 randomnessRequestTimeout, address[] fundTokenWhitelist, uint16 presaleFeeBps, bool isPaused);
    // event PresaleCreated(address indexed fundraiser, address indexed vestingToken, address fundToken, uint64 scaledPrice, uint64 startDate, uint64 endDate, bytes32 merkleRoot);
    // event PresaleConfigUpdated(address indexed fundraiser, address indexed vestingToken);
    // event AccountCreated(address indexed user, address indexed fundraiser, address indexed vestingToken, uint64 baseAllocation, uint256 vrfNonce);
    // event RandomnessFulfilled(address indexed user, address indexed fundraiser, address indexed vestingToken, uint256 randomness);
    // event Bought(address indexed user, address indexed fundraiser, address indexed vestingToken, uint256 vestingTokenAmount, uint256 fundTokenAmount, uint64 maxAllocation);
    // event RevenueWithdrawn(address indexed fundraiser, address indexed vestingToken, address recipient, uint256 fundraiserAmount, uint256 feeAmount);
}

pub mod vesting {
    use super::*;

    // === singleton storages ===

    pub struct GlobalConfig {
        /// can update GlobalConfig
        pub admin: String,
        /// minter contract
        pub minter: String,
        /// if None then merkle_root is used to set UserPosition.bought
        pub presale: Option<String>,
        /// a DEX router contract to sell a vesting token via a specified pool
        pub dex_router: Option<String>,
        /// 6 decimal stablecoins
        pub flash_loan_fee_token_whitelist: Vec<String>,
        /// fee taken on flash_loan
        pub flash_loan_fee: u64,
        /// enable/disable all non-admin actions
        pub is_paused: bool,
    }

    /// to transfer ownership from one address to another in 2 steps (for security reasons)
    pub struct RotationState {
        pub owner: String,
        pub new_owner: Option<String>,
        /// unix timestamp
        pub expiration_date: u64,
    }

    // === key-value storages ===

    // key = vesting_token: String (can be set only by the token owner - checked by comparing with minter config)
    pub struct VestingConfig {
        pub fundraiser: String,
        /// unix timestamp, the config can be updated only before this date
        pub start_date: u64,
        /// unix timestamp
        pub end_date: u64,
        /// a pool to sell the vesting token
        pub liquidity_pool: Option<String>,
        /// keccak256 merkle root over leaves = keccak(user || bought)
        pub merkle_root: Option<Vec<u8>>,
    }

    // key = vesting_token: String
    pub struct VestingStats {
        pub users: u32,
        /// total vesting token amount claimed by users
        pub claimed: u64,
        /// total flash loan fees paid by users
        pub flash_fees_accrued: u64,
    }

    // key = (user: String, vesting_token: String)
    pub struct UserPosition {
        /// taken from merkle_root (on the 1st claim) or presale contract
        pub bought: Option<u64>,
        /// current flash loan amount
        pub loan: u64,
        /// vesting token amount claimed by the user
        pub claimed: u64,
    }

    // === methods by role ===

    // 1) admin
    pub fn constructor(
        minter: String,
        presale: Option<String>,
        dex_router: Option<String>,
        flash_loan_fee_token_whitelist: Vec<String>,
        flash_loan_fee: U256,
    ) {
    }
    pub fn try_update_config(
        admin: Option<String>,
        minter: Option<String>,
        presale: Option<String>,
        dex_router: Option<String>,
        flash_loan_fee_token_whitelist: Option<Vec<String>>,
        flash_loan_fee: Option<U256>,
        is_paused: Option<bool>,
    ) {
    }

    // 2) new admin
    pub fn try_confirm_admin_rotation() {}

    // 3) fundraiser
    pub fn try_create_vesting(
        start_date: u64,
        end_date: u64,
        liquidity_pool: Option<String>,
        merkle_root: Option<Vec<u8>>,
    ) {
    }
    pub fn try_update_vesting_config(
        start_date: Option<u64>,
        end_date: Option<u64>,
        liquidity_pool: Option<String>,
        merkle_root: Option<Vec<u8>>,
    ) {
    }

    // 4) user
    /// if min_amount_out is set (swap) then expired_at is required:
    /// revert if block.timestamp > expired_at (stale tx protection, D27)
    pub fn try_claim(
        vesting_token: String,
        recipient: Option<String>,
        min_amount_out: Option<U256>,
        expired_at: Option<u64>,
        proof: Option<Vec<u8>>,
    ) {
    }
    pub fn try_flash_loan(vesting_token: String, amount: U256) {}

    // contract queries

    pub fn query_global_config() -> GlobalConfig {
        unimplemented!()
    }
    pub fn query_rotation_state() -> RotationState {
        unimplemented!()
    }
    pub fn query_vesting_config(vesting_token: String) -> VestingConfig {
        unimplemented!()
    }
    pub fn query_vesting_stats(vesting_token: String) -> VestingStats {
        unimplemented!()
    }
    pub fn query_user_position(user: String, vesting_token: String) -> UserPosition {
        unimplemented!()
    }

    // indexer queries

    pub fn query_fundraiser_list(
        vesting_token: String,
        amount: u32,
        // fundraiser
        start_after: Option<String>,
        // fundraiser
    ) -> Vec<String> {
        unimplemented!()
    }
    pub fn query_vesting_token_list(
        amount: u32,
        // vesting_token
        start_after: Option<String>,
        // vesting_token
    ) -> Vec<String> {
        unimplemented!()
    }
    pub fn query_user_position_list(
        user: String,
        amount: u32,
        // vesting_token
        start_after: Option<String>,
        // (vesting_token, user_position)
    ) -> Vec<(String, UserPosition)> {
        unimplemented!()
    }
    pub fn query_vesting_stats_list(
        amount: u32,
        // vesting_token
        start_after: Option<String>,
        // (vesting_token, vesting_stats)
    ) -> Vec<(String, VestingStats)> {
        unimplemented!()
    }
    pub fn query_total_fundraiser_list(
        amount: u32,
        // vesting_token
        start_after: Option<String>,
        // (vesting_token, fundraiser)
    ) -> Vec<(String, String)> {
        unimplemented!()
    }
    pub fn query_total_user_list(
        amount: u32,
        // vesting_token
        start_after: Option<String>,
        // (vesting_token, user)
    ) -> Vec<(String, String)> {
        unimplemented!()
    }

    // events

    // event ConfigUpdated(address indexed admin, address pendingNewAdmin, uint64 rotationExpirationDate, address minter, address presale, address dexRouter, address[] flashLoanFeeTokenWhitelist, uint256 flashLoanFee, bool isPaused);
    // event VestingCreated(address indexed vestingToken, address indexed fundraiser, uint64 startDate, uint64 endDate, bytes32 merkleRoot);
    // event VestingConfigUpdated(address indexed vestingToken);
    // event Claimed(address indexed user, address indexed vestingToken, address recipient, uint256 amount, uint256 loanRepaid, address tokenOut);
    // event FlashLoanTaken(address indexed user, address indexed vestingToken, uint256 amount, address feeToken, uint256 fee);
    // event FlashLoanRepaid(address indexed user, address indexed vestingToken, uint256 amount);
}

pub mod minter {
    use super::*;

    // === singleton storages ===

    pub struct GlobalConfig {
        /// can update GlobalConfig
        pub admin: String,
        /// who can create ERC20 tokens, it's permissionless if None is set
        pub whitelist: Option<Vec<String>>,
        /// enable/disable all non-admin actions
        pub is_paused: bool,
    }

    /// to transfer ownership from one address to another in 2 steps (for security reasons)
    pub struct RotationState {
        pub owner: String,
        pub new_owner: Option<String>,
        /// unix timestamp
        pub expiration_date: u64,
    }

    // === key-value storages ===

    // key = token_address: String
    pub struct TokenConfig {
        /// can update the TokenConfig
        pub owner: String,
        pub mode: Mode,
        /// the config becomes immutable on the 1st mint
        pub is_immutable: bool,
    }

    pub enum Mode {
        /// can be minted by whitelisted addresses, can be limited by a token total supply
        Minter(MinterOptions),
        /// can be minted by anyone but limited by amount per period
        Faucet(FaucetOptions),
    }

    pub struct MinterOptions {
        /// can mint
        pub whitelist: Vec<String>,
    }

    pub struct FaucetOptions {
        /// amount claimed per request
        pub claimable_amount: u64,
        /// in seconds
        pub claim_cooldown: u64,
    }

    // key = (user: String, token_address: String)
    pub struct LastMintDate(u64);

    // === methods by role ===

    // 1) admin
    pub fn constructor(whitelist: Option<Vec<String>>) {}
    pub fn try_update_config(
        admin: Option<String>,
        whitelist: Option<Vec<String>>,
        is_paused: Option<bool>,
    ) {
    }

    // 2) new admin
    pub fn try_confirm_admin_rotation() {}

    // 3) token creator
    pub fn try_create_token(name: String, symbol: String, mode: Mode, max_supply: Option<U256>) {}
    pub fn try_update_token_config(
        owner: Option<String>,
        mode: Option<Mode>,
        max_supply: Option<U256>,
    ) {
    }

    // 4) minters
    pub fn try_mint(token: String, amount: U256, recipient: Option<String>) {}

    // 5) users
    pub fn try_claim(token: String, recipient: Option<String>) {}

    // contract queries

    pub fn query_global_config() -> GlobalConfig {
        unimplemented!()
    }
    pub fn query_rotation_state() -> RotationState {
        unimplemented!()
    }
    pub fn query_token_config(token_address: String) -> TokenConfig {
        unimplemented!()
    }
    pub fn query_last_mint_date(user: String, token_address: String) -> u64 {
        unimplemented!()
    }

    // indexer queries

    pub fn query_token_config_list(
        owner: String,
        amount: u32,
        // token_address: String
        start_after: Option<String>,
        // (token_address, token_config)
    ) -> Vec<(String, TokenConfig)> {
        unimplemented!()
    }
    pub fn query_total_token_config_list(
        amount: u32,
        // token_address: String
        start_after: Option<String>,
        // (token_address, token_config)
    ) -> Vec<(String, TokenConfig)> {
        unimplemented!()
    }

    // event ConfigUpdated(address indexed admin, address pendingNewAdmin, uint64 rotationExpirationDate, address[] whitelist, bool isPaused);
    // event TokenCreated(address indexed token, address indexed owner, string name, string symbol, uint256 maxSupply, uint8 mode);
    // event TokenConfigUpdated(address indexed token);
    // event Minted(address indexed token, address indexed minter, address indexed to, uint256 amount);
    // event FaucetClaimed(address indexed token, address indexed user, uint256 amount);
}

fn main() {}
