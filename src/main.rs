pub mod presale {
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

    /// to transfer ownership from one address to another in 2 steps (for security reasons) \
    /// used both for app admin and user accounts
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
        /// vesting_token_amount = PRICE_MULTIPLIER * presale_token_amount / scaled_price   \
        /// scaled_price = PRICE_MULTIPLIER * price
        pub scaled_price: u32,
        /// unix timestamp, the config can be updated only before this date
        pub start_date: u64,
        /// unix timestamp
        pub end_date: u64,
        /// max_allocation = base_allocation + base_allocation * scaled_randomness \
        /// scaled_randomness = randomness \ max_allocation_divider
        pub max_allocation_divider: u32,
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
        /// set on the 1st buy when randomness is already known
        pub max_allocation: Option<u64>,
        /// bought vesting token amount
        pub bought: u64,
    }

    // === methods by role ===

    // 1) admin
    pub fn init(vrf: Option<String>, fund_token_whitelist: Vec<String>, presale_fee_bps: u16) {}
    pub fn update_config(
        admin: Option<String>,
        vrf: Option<String>,
        fund_token_whitelist: Option<Vec<String>>,
        presale_fee_bps: Option<u16>,
        is_paused: Option<bool>,
    ) {
    }

    // 2) new admin
    pub fn confirm_admin_rotation() {}

    // 3) fundraiser
    pub fn create_presale(
        fund_token: String,
        scaled_price: u32,
        start_date: u64,
        end_date: u64,
        max_allocation_divider: u32,
        merkle_root: Vec<u8>,
    ) {
    }
    pub fn update_presale_config(
        fund_token: Option<String>,
        scaled_price: Option<u32>,
        start_date: Option<u64>,
        end_date: Option<u64>,
        max_allocation_divider: Option<u32>,
        merkle_root: Option<Vec<u8>>,
    ) {
    }
    pub fn withdraw_revenue(recipient: Option<String>) {}

    // 4) user
    pub fn create_account(fundraiser: String, vesting_token: String) {}
    pub fn buy(fundraiser: String, vesting_token: String, amount: u64) {}
}

pub mod vesting {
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

    /// to transfer ownership from one address to another in 2 steps (for security reasons) \
    /// used both for app admin and user accounts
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
    pub fn init(
        minter: String,
        presale: Option<String>,
        dex: Option<String>,
        flash_loan_fee_token_whitelist: Vec<String>,
        flash_loan_fee: u64,
    ) {
    }
    pub fn update_config(
        admin: Option<String>,
        minter: Option<String>,
        presale: Option<String>,
        dex: Option<String>,
        flash_loan_fee_token_whitelist: Option<Vec<String>>,
        flash_loan_fee: Option<u64>,
        is_paused: Option<bool>,
    ) {
    }

    // 2) new admin
    pub fn confirm_admin_rotation() {}

    // 3) fundraiser
    pub fn create_vesting(start_date: u64, end_date: u64, merkle_root: Option<Vec<u8>>) {}
    pub fn update_vesting_config(
        start_date: Option<u64>,
        end_date: Option<u64>,
        merkle_root: Option<Vec<u8>>,
    ) {
    }

    // 4) user
    pub fn claim(vesting_token: String, recipient: Option<String>) {}
    pub fn flash_loan(vesting_token: String, amount: u64) {}
}

pub mod minter {
    // === singleton storages ===

    pub struct GlobalConfig {
        /// can update GlobalConfig
        pub admin: String,
        /// who can create ERC20 tokens, it's permissionless if None is set
        pub whitelist: Option<Vec<String>>,
        /// enable/disable all non-admin actions
        pub is_paused: bool,
    }

    /// to transfer ownership from one address to another in 2 steps (for security reasons) \
    /// used both for app admin and user accounts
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
        pub metadata: String,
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
        /// can mint/burn
        pub whitelist: Vec<String>,
        /// if true any token holder can burn his tokens in minter
        pub permissionless_burning: bool,
    }

    pub struct FaucetOptions {
        /// amount claimed per request
        pub claimable_amount: u64,
        /// in seconds
        pub claim_cooldown: u64,
    }

    // === methods by role ===

    // 1) admin
    pub fn init(whitelist: Option<Vec<String>>) {}
    pub fn update_config(
        admin: Option<String>,
        whitelist: Option<Vec<String>>,
        is_paused: Option<bool>,
    ) {
    }

    // 2) new admin
    pub fn confirm_admin_rotation() {}

    // 3) token creator
    pub fn create_token(metadata: String, mode: Mode, max_supply: Option<u64>) {}
    pub fn update_token_config(
        owner: Option<String>,
        metadata: Option<String>,
        mode: Option<Mode>,
    ) {
    }

    // 4) minters
    pub fn mint(token: String, amount: u64, recipient: Option<String>) {}
    pub fn burn(token: String, amount: u64) {}

    // 5) users
    pub fn claim(token: String, recipient: Option<String>) {}
    // pub fn burn(token: String, amount: u64) {}
}

fn main() {}
