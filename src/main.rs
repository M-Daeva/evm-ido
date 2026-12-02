// fake 256 bit type as a placeholder
type U256 = u64;

pub mod presale {
    use super::*;

    // === singleton storages ===

    pub struct GlobalConfig {
        /// can update GlobalConfig
        pub admin: String,
        /// ORAO VRF contract https://github.com/orao-network/zkvrf
        pub vrf: Option<String>,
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
        /// max_allocation = floor(base_allocation + base_allocation * scaled_randomness) \
        /// scaled_randomness = randomness \ max_allocation_scaler
        pub max_allocation_scaler: u32,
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
        /// set base_allocation on try_create_account,
        /// set max_allocation on the 1st buy when randomness is already known
        pub max_allocation: u64,
        /// bought vesting token amount
        pub bought: u64,
    }

    // === methods by role ===

    // 1) admin
    pub fn constructor(
        vrf: Option<String>,
        fund_token_whitelist: Vec<String>,
        presale_fee_bps: u16,
    ) {
    }
    pub fn try_update_config(
        admin: Option<String>,
        vrf: Option<String>,
        fund_token_whitelist: Option<Vec<String>>,
        presale_fee_bps: Option<u16>,
        is_paused: Option<bool>,
    ) {
    }

    // 2) new admin
    pub fn try_confirm_admin_rotation() {}

    // 3) fundraiser
    pub fn try_create_presale(
        fund_token: String,
        scaled_price: u32,
        start_date: u64,
        end_date: u64,
        max_allocation_scaler: u32,
        merkle_root: Vec<u8>,
    ) {
    }
    pub fn try_update_presale_config(
        fund_token: Option<String>,
        scaled_price: Option<u32>,
        start_date: Option<u64>,
        end_date: Option<u64>,
        max_allocation_scaler: Option<u32>,
        merkle_root: Option<Vec<u8>>,
    ) {
    }
    pub fn try_withdraw_revenue(recipient: Option<String>) {}

    // 4) user
    pub fn try_create_account(fundraiser: String, vesting_token: String, proof: Vec<u8>) {}
    pub fn try_buy(fundraiser: String, vesting_token: String, vesting_token_amount: U256) {}

    // queries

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
        /// a DEX contract with a pool where the vesting token can be sold
        pub dex: Option<String>,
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
        dex: Option<String>,
        flash_loan_fee_token_whitelist: Vec<String>,
        flash_loan_fee: U256,
    ) {
    }
    pub fn try_update_config(
        admin: Option<String>,
        minter: Option<String>,
        presale: Option<String>,
        dex: Option<String>,
        flash_loan_fee_token_whitelist: Option<Vec<String>>,
        flash_loan_fee: Option<U256>,
        is_paused: Option<bool>,
    ) {
    }

    // 2) new admin
    pub fn try_confirm_admin_rotation() {}

    // 3) fundraiser
    pub fn try_create_vesting(start_date: u64, end_date: u64, merkle_root: Option<Vec<u8>>) {}
    pub fn try_update_vesting_config(
        start_date: Option<u64>,
        end_date: Option<u64>,
        merkle_root: Option<Vec<u8>>,
    ) {
    }

    // 4) user
    pub fn try_claim(
        vesting_token: String,
        recipient: Option<String>,
        token_out: Option<String>,
        min_amount_out: Option<U256>,
        proof: Option<Vec<u8>>,
    ) {
    }
    pub fn try_flash_loan(vesting_token: String, amount: U256) {}

    // queries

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
        name: Option<String>,
        symbol: Option<String>,
        mode: Option<Mode>,
        max_supply: Option<U256>,
    ) {
    }

    // 4) minters
    pub fn try_mint(token: String, amount: U256, recipient: Option<String>) {}

    // 5) users
    pub fn try_claim(token: String, recipient: Option<String>) {}

    // queries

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
}

fn main() {}
