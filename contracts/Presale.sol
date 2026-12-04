// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Initializable} from "./utils/Initializable.sol";
import {UUPSUpgradeable} from "./utils/UUPSUpgradeable.sol";
import {TwoStepAdmin} from "./utils/TwoStepAdmin.sol";
import {ReentrancyGuard} from "./utils/ReentrancyGuard.sol";
import {MerkleProof} from "./utils/MerkleProof.sol";
import {SafeERC20} from "./utils/SafeERC20.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {IVRF} from "./interfaces/IVRF.sol";
import {IPresale} from "./interfaces/IPresale.sol";

/// @title Presale — collects IDO funds (Rust: `presale` module)
/// @notice Whitelisted (merkle) sale of a vesting token for a whitelisted 6-decimal
/// stablecoin. Optional Supra dVRF connection: createAccount requests randomness which
/// can boost the buyer's allocation (D17/D24). The presale config is immutable after
/// startDate; the fee (bps, snapshotted at creation, D22) is charged on revenue
/// withdrawals and sent to the admin. Users pay in the fund token directly — paying in
/// other tokens is composed off-chain (aggregator swap → user wallet → transferFrom).
///
/// Merkle leaf: keccak256(abi.encodePacked(buyer, uint64 baseAllocation)).
///
/// Storage layout (append-only across upgrades):
/// - Initializable: `_initialized`/`_initializing` (packed)
/// - TwoStepAdmin: `rotationState` (admin+expiration, pendingAdmin)
/// - ReentrancyGuard: `_reentrancyStatus`
/// - GlobalConfig `_config` (vrfRouter | vrfClientAddress+timeout+fee+paused | whitelist)
/// - `_presales`, `_stats`, `_positions`, `_vrfRequests` mappings
contract Presale is IPresale, Initializable, UUPSUpgradeable, TwoStepAdmin, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @dev presale_token_amount = floor(scaled_price * vesting_token_amount / PRICE_SCALER);
    /// scaled_price = PRICE_SCALER * price (both tokens have 6 decimals, so no conversion).
    uint256 public constant PRICE_SCALER = 1e6;
    /// @dev D18: rngCount = 1 (only rngList[0] is used), numConfirmations = 1 (tunable).
    uint8 public constant RNG_COUNT = 1;
    uint256 public constant NUM_CONFIRMATIONS = 1;
    /// @dev The callback signature string passed to generateRequest — must match
    /// fulfillRandomWords' ABI signature exactly. Rust: try_consume_randomness.
    string public constant FUNCTION_SIG = "fulfillRandomWords(uint256,uint256[])";
    uint256 public constant FEE_BPS_DENOMINATOR = 10_000;

    /// @dev Rust: GlobalConfig. vrfRouter and vrfClientAddress are set/unset together
    /// (D28): 0/0 = no VRF (max_allocation == base_allocation).
    struct GlobalConfig {
        address vrfRouter; // Supra dVRF router (or an IVRF adapter)
        address vrfClientAddress; // whitelisted Supra client wallet paying for requests (§9.7)
        uint32 randomnessRequestTimeout; // seconds; after it the allocation is final
        uint16 presaleFeeBps; // seeds new presales (snapshotted into each)
        bool paused;
        address[] fundTokenWhitelist; // 6-decimal stablecoins (USDC/USDT)
    }

    /// @dev Rust: PresaleStats (1 storage slot).
    struct PresaleStats {
        uint32 buyers;
        uint64 sold; // total vesting token amount sold
        uint64 raised; // total fund token amount raised
        uint64 claimedByFundraiser; // of `raised`
    }

    /// @dev Rust: RandomnessRequest — reverse lookup from the VRF nonce to the position
    /// (the callback carries only (nonce, rngList), D17).
    struct RandomnessRequest {
        address user;
        address fundraiser;
        address vestingToken;
        bool exists;
    }

    /// @dev Rust: try_update_config — Option fields become `setX` flags.
    struct ConfigUpdate {
        bool setVrf;
        address vrfRouter;
        address vrfClientAddress;
        bool setRandomnessRequestTimeout;
        uint32 randomnessRequestTimeout;
        bool setFundTokenWhitelist;
        address[] fundTokenWhitelist;
        bool setPresaleFeeBps;
        uint16 presaleFeeBps;
        bool setPaused;
        bool paused;
    }

    /// @dev Rust: try_update_presale_config — only before startDate.
    struct PresaleConfigUpdate {
        bool setFundToken;
        address fundToken;
        bool setScaledPrice;
        uint64 scaledPrice;
        bool setStartDate;
        uint64 startDate;
        bool setEndDate;
        uint64 endDate;
        bool setMaxAllocationScaler;
        uint256 maxAllocationScaler;
        bool setMerkleRoot;
        bytes32 merkleRoot;
    }

    GlobalConfig internal _config;
    mapping(address fundraiser => mapping(address vestingToken => IPresale.PresaleConfig))
        private _presales;
    mapping(address fundraiser => mapping(address vestingToken => PresaleStats)) private _stats;
    mapping(address user => mapping(address fundraiser => mapping(address vestingToken => IPresale.UserPosition)))
        private _positions;
    mapping(uint256 nonce => RandomnessRequest) private _vrfRequests;

    event ConfigUpdated(
        address indexed admin,
        address pendingNewAdmin,
        uint64 rotationExpirationDate,
        address vrfRouter,
        address vrfClientAddress,
        uint32 randomnessRequestTimeout,
        address[] fundTokenWhitelist,
        uint16 presaleFeeBps,
        bool isPaused
    );
    event PresaleCreated(
        address indexed fundraiser,
        address indexed vestingToken,
        address fundToken,
        uint64 scaledPrice,
        uint64 startDate,
        uint64 endDate,
        bytes32 merkleRoot
    );
    event PresaleConfigUpdated(address indexed fundraiser, address indexed vestingToken);
    event AccountCreated(
        address indexed user,
        address indexed fundraiser,
        address indexed vestingToken,
        uint64 baseAllocation,
        uint256 vrfNonce
    );
    event RandomnessFulfilled(
        address indexed user,
        address indexed fundraiser,
        address indexed vestingToken,
        uint256 randomness
    );
    event Bought(
        address indexed user,
        address indexed fundraiser,
        address indexed vestingToken,
        uint256 vestingTokenAmount,
        uint256 fundTokenAmount,
        uint64 maxAllocation
    );
    event RevenueWithdrawn(
        address indexed fundraiser,
        address indexed vestingToken,
        address recipient,
        uint256 fundraiserAmount,
        uint256 feeAmount
    );

    error Paused();
    error ZeroAmount();
    error InvalidConfig();
    error InvalidDates();
    error PresaleAlreadyExists();
    error PresaleNotFound();
    error ConfigImmutable();
    error FundTokenNotWhitelisted();
    error InvalidFundTokenDecimals();
    error NothingToWithdraw();
    error PresaleEnded();
    error AccountAlreadyExists();
    error AccountNotCreated();
    error RandomnessPending();
    error MaxAllocationExceeded();
    error PresaleNotActive();
    error SoldOverflow();
    error RaisedOverflow();

    modifier whenNotPaused() {
        require(!_config.paused, Paused());
        _;
    }

    /// @dev Rust: constructor(vrf_router, vrf_client_address, randomness_request_timeout,
    /// fund_token_whitelist, presale_fee_bps).
    /// `initialAdmin` is explicit because the proxy is deployed by the Create2Deployer
    /// (msg.sender during initialize is the deployer, not the admin).
    function initialize(
        address initialAdmin,
        address vrfRouter,
        address vrfClientAddress,
        uint32 randomnessRequestTimeout,
        address[] calldata fundTokenWhitelist,
        uint16 presaleFeeBps
    ) external initializer {
        require(initialAdmin != address(0), ZeroAddress());
        rotationState.admin = initialAdmin;
        _config.vrfRouter = vrfRouter;
        _config.vrfClientAddress = vrfClientAddress;
        _config.randomnessRequestTimeout = randomnessRequestTimeout;
        _config.fundTokenWhitelist = fundTokenWhitelist;
        _config.presaleFeeBps = presaleFeeBps;
        _validateConfig(_config);
    }

    /// @dev Rust: try_update_config.
    function updateConfig(ConfigUpdate calldata u) external onlyAdmin {
        if (u.setVrf) {
            _config.vrfRouter = u.vrfRouter;
            _config.vrfClientAddress = u.vrfClientAddress;
        }
        if (u.setRandomnessRequestTimeout) {
            _config.randomnessRequestTimeout = u.randomnessRequestTimeout;
        }
        if (u.setFundTokenWhitelist) {
            _config.fundTokenWhitelist = u.fundTokenWhitelist;
        }
        if (u.setPresaleFeeBps) {
            _config.presaleFeeBps = u.presaleFeeBps;
        }
        if (u.setPaused) {
            _config.paused = u.paused;
        }
        _validateConfig(_config);
        _configChanged();
    }

    /// @dev Rust: try_confirm_admin_rotation → transferAdminOwnership / acceptAdminOwnership
    /// (inherited from TwoStepAdmin).

    /// @dev Rust: try_create_presale — key (fundraiser, vesting_token); fundraiser =
    /// msg.sender, so vestingToken is an explicit param here. Permissionless (D9: the
    /// presale knows nothing about the minter; users verify the pair).
    function createPresale(
        address vestingToken,
        address fundToken,
        uint64 scaledPrice,
        uint64 startDate,
        uint64 endDate,
        uint256 maxAllocationScaler,
        bytes32 merkleRoot
    ) external whenNotPaused {
        require(vestingToken != address(0) && fundToken != address(0), ZeroAddress());
        require(!_presales[msg.sender][vestingToken].initialized, PresaleAlreadyExists());
        require(endDate > startDate, InvalidDates());
        require(scaledPrice > 0, InvalidConfig());
        require(merkleRoot != bytes32(0), InvalidConfig());
        // scaler cap keeps the boost arithmetic overflow-free: base <= 2^64, randomness
        // < scaler <= 2^128 => base * randomness < 2^192 (< 2^256) (§3.5, D24)
        require(
            maxAllocationScaler > 0 && maxAllocationScaler <= type(uint128).max,
            InvalidConfig()
        );
        require(_isWhitelisted(fundToken), FundTokenNotWhitelisted());
        require(SafeERC20.safeDecimals(IERC20(fundToken)) == 6, InvalidFundTokenDecimals());

        IPresale.PresaleConfig storage c = _presales[msg.sender][vestingToken];
        c.fundToken = fundToken;
        c.scaledPrice = scaledPrice;
        c.startDate = startDate;
        c.endDate = endDate;
        c.presaleFeeBps = _config.presaleFeeBps; // snapshot (D22)
        c.maxAllocationScaler = maxAllocationScaler;
        c.merkleRoot = merkleRoot;
        c.initialized = true;

        emit PresaleCreated(msg.sender, vestingToken, fundToken, scaledPrice, startDate, endDate, merkleRoot);
    }

    /// @dev Rust: try_update_presale_config — fundraiser-only, before startDate only
    /// (after start the config is immutable).
    function updatePresaleConfig(address vestingToken, PresaleConfigUpdate calldata u)
        external
        whenNotPaused
    {
        IPresale.PresaleConfig storage c = _presales[msg.sender][vestingToken];
        require(c.initialized, PresaleNotFound());
        require(block.timestamp < c.startDate, ConfigImmutable());

        if (u.setFundToken) {
            require(u.fundToken != address(0), ZeroAddress());
            require(_isWhitelisted(u.fundToken), FundTokenNotWhitelisted());
            require(
                SafeERC20.safeDecimals(IERC20(u.fundToken)) == 6,
                InvalidFundTokenDecimals()
            );
            c.fundToken = u.fundToken;
        }
        if (u.setScaledPrice) {
            require(u.scaledPrice > 0, InvalidConfig());
            c.scaledPrice = u.scaledPrice;
        }
        if (u.setStartDate) {
            c.startDate = u.startDate;
        }
        if (u.setEndDate) {
            c.endDate = u.endDate;
        }
        if (u.setMaxAllocationScaler) {
            require(
                u.maxAllocationScaler > 0 && u.maxAllocationScaler <= type(uint128).max,
                InvalidConfig()
            );
            c.maxAllocationScaler = u.maxAllocationScaler;
        }
        if (u.setMerkleRoot) {
            require(u.merkleRoot != bytes32(0), InvalidConfig());
            c.merkleRoot = u.merkleRoot;
        }
        require(c.endDate > c.startDate, InvalidDates());

        emit PresaleConfigUpdated(msg.sender, vestingToken);
    }

    /// @dev Rust: try_withdraw_revenue(recipient?) — withdraws ALL available funds at any
    /// moment (D8); the fee (bps, from the snapshot) goes to the admin. recipient 0 = fundraiser.
    function withdrawRevenue(address vestingToken, address recipient)
        external
        whenNotPaused
        nonReentrant
    {
        IPresale.PresaleConfig storage c = _presales[msg.sender][vestingToken];
        require(c.initialized, PresaleNotFound());
        PresaleStats storage s = _stats[msg.sender][vestingToken];

        uint256 available = uint256(s.raised) - s.claimedByFundraiser;
        require(available > 0, NothingToWithdraw());

        uint256 fee = available * c.presaleFeeBps / FEE_BPS_DENOMINATOR;
        uint256 fundraiserAmount = available - fee;
        address to = recipient == address(0) ? msg.sender : recipient;
        s.claimedByFundraiser = s.raised; // effects before interactions

        IERC20 fundToken = IERC20(c.fundToken);
        fundToken.safeTransfer(to, fundraiserAmount);
        if (fee > 0) {
            fundToken.safeTransfer(rotationState.admin, fee);
        }
        emit RevenueWithdrawn(msg.sender, vestingToken, to, fundraiserAmount, fee);
    }

    /// @dev Rust: try_create_account(fundraiser, vesting_token, proof) — user =
    /// msg.sender. Merkle proof required, single execution per (user, presale). Requests
    /// VRF randomness if configured (the word may boost the allocation on the callback).
    /// `baseAllocation` is explicit because the leaf data must be passed alongside the
    /// proof in Solidity (in CosmWasm the proof bytes carry it).
    function createAccount(
        address fundraiser,
        address vestingToken,
        uint64 baseAllocation,
        bytes32[] calldata proof
    ) external whenNotPaused nonReentrant {
        IPresale.PresaleConfig storage c = _presales[fundraiser][vestingToken];
        require(c.initialized, PresaleNotFound());
        require(block.timestamp < c.endDate, PresaleEnded()); // no VRF spend after the sale
        IPresale.UserPosition storage p = _positions[msg.sender][fundraiser][vestingToken];
        require(p.createdAt == 0, AccountAlreadyExists());

        require(
            MerkleProof.verify(
                proof,
                c.merkleRoot,
                keccak256(abi.encodePacked(msg.sender, baseAllocation))
            ),
            MerkleProof.InvalidProof()
        );

        p.createdAt = uint64(block.timestamp);
        p.maxAllocation = baseAllocation;

        address router = _config.vrfRouter;
        if (router == address(0)) {
            // no VRF: the base allocation is final immediately (D17)
            p.isMaxAllocationUpdated = true;
        } else {
            uint256 nonce = IVRF(router).generateRequest(
                FUNCTION_SIG,
                RNG_COUNT,
                NUM_CONFIRMATIONS,
                0,
                _config.vrfClientAddress
            );
            p.vrfNonce = nonce;
            _vrfRequests[nonce] = RandomnessRequest({
                user: msg.sender,
                fundraiser: fundraiser,
                vestingToken: vestingToken,
                exists: true
            });
        }
        emit AccountCreated(msg.sender, fundraiser, vestingToken, baseAllocation, p.vrfNonce);
    }

    /// @dev The Supra callback (Rust: try_consume_randomness). Exempt from pause and
    /// NEVER reverts (Supra retries failed callbacks every 6h for up to 48h — D17):
    /// unknown nonces, duplicates and timed-out requests are ignored. The timeout guard
    /// lives here, so after `createdAt + randomnessRequestTimeout` the allocation is
    /// final (boosted iff fulfilled in time, base otherwise).
    function fulfillRandomWords(uint256 nonce, uint256[] calldata rngList) external {
        if (msg.sender != _config.vrfRouter) return;
        if (rngList.length == 0) return;

        RandomnessRequest memory req = _vrfRequests[nonce];
        if (!req.exists) return;

        IPresale.UserPosition storage p = _positions[req.user][req.fundraiser][req.vestingToken];
        if (
            p.isMaxAllocationUpdated
                || block.timestamp >= uint256(p.createdAt) + _config.randomnessRequestTimeout
        ) {
            delete _vrfRequests[nonce]; // timed out or already fulfilled: ignore (D17)
            return;
        }

        IPresale.PresaleConfig storage c = _presales[req.fundraiser][req.vestingToken];
        // randomness = rngList[0] % scaler (bounded to [0, scaler), D24);
        // max_allocation = floor(base + base * randomness / scaler) — boost < 100%,
        // saturating-bound-checked into uint64
        uint256 randomness = rngList[0] % c.maxAllocationScaler;
        uint256 base = p.maxAllocation;
        uint256 boosted = base + base * randomness / c.maxAllocationScaler;
        p.maxAllocation = boosted > type(uint64).max ? type(uint64).max : uint64(boosted);
        p.isMaxAllocationUpdated = true;

        delete _vrfRequests[nonce];
        emit RandomnessFulfilled(req.user, req.fundraiser, req.vestingToken, randomness);
    }

    /// @dev Rust: try_buy(fundraiser, vesting_token, vesting_token_amount: U256) — user =
    /// msg.sender. `vestingTokenAmount` is the vesting-token amount wanted; the fund-token
    /// cost = floor(scaled_price * vesting / PRICE_SCALER) (D16) and is pulled via
    /// transferFrom (the composed buy tx approves it, D5).
    function buy(address fundraiser, address vestingToken, uint256 vestingTokenAmount)
        external
        whenNotPaused
        nonReentrant
    {
        IPresale.PresaleConfig storage c = _presales[fundraiser][vestingToken];
        require(c.initialized, PresaleNotFound());
        require(
            block.timestamp >= c.startDate && block.timestamp <= c.endDate,
            PresaleNotActive()
        );
        require(vestingTokenAmount > 0, ZeroAmount());

        IPresale.UserPosition storage p = _positions[msg.sender][fundraiser][vestingToken];
        require(p.createdAt != 0, AccountNotCreated());

        // D17: buying is blocked until the randomness is fulfilled or the timeout passes
        if (!p.isMaxAllocationUpdated) {
            require(
                block.timestamp >= uint256(p.createdAt) + _config.randomnessRequestTimeout,
                RandomnessPending()
            );
        }

        require(
            vestingTokenAmount <= uint256(p.maxAllocation) - p.bought,
            MaxAllocationExceeded()
        );

        uint256 fundTokenAmount = uint256(c.scaledPrice) * vestingTokenAmount / PRICE_SCALER;
        require(fundTokenAmount <= type(uint64).max, RaisedOverflow());

        PresaleStats storage s = _stats[fundraiser][vestingToken];
        uint256 newSold = uint256(s.sold) + vestingTokenAmount;
        uint256 newRaised = uint256(s.raised) + fundTokenAmount;
        require(newSold <= type(uint64).max, SoldOverflow());
        require(newRaised <= type(uint64).max, RaisedOverflow());

        if (p.bought == 0) {
            s.buyers += 1;
        }
        p.bought += uint64(vestingTokenAmount); // <= maxAllocation <= uint64.max
        s.sold = uint64(newSold);
        s.raised = uint64(newRaised);

        IERC20(c.fundToken).safeTransferFrom(msg.sender, address(this), fundTokenAmount);
        emit Bought(
            msg.sender,
            fundraiser,
            vestingToken,
            vestingTokenAmount,
            fundTokenAmount,
            p.maxAllocation
        );
    }

    /// @dev Rust: query_global_config.
    function config() external view returns (GlobalConfig memory) {
        return _config;
    }

    /// @dev Rust: query_rotation_state → rotationState() auto-getter (TwoStepAdmin).

    /// @dev Rust: query_presale_config.
    function presaleConfig(address fundraiser, address vestingToken)
        external
        view
        returns (IPresale.PresaleConfig memory)
    {
        return _presales[fundraiser][vestingToken];
    }

    /// @dev Rust: query_presale_stats.
    function presaleStats(address fundraiser, address vestingToken)
        external
        view
        returns (PresaleStats memory)
    {
        return _stats[fundraiser][vestingToken];
    }

    /// @dev Rust: query_user_position.
    function userPosition(address user, address fundraiser, address vestingToken)
        external
        view
        returns (IPresale.UserPosition memory)
    {
        return _positions[user][fundraiser][vestingToken];
    }

    /// @dev Emit the full resulting config on updateConfig and rotation changes (D21).
    function _configChanged() internal override {
        emit ConfigUpdated(
            rotationState.admin,
            rotationState.pendingAdmin,
            rotationState.rotationExpirationDate,
            _config.vrfRouter,
            _config.vrfClientAddress,
            _config.randomnessRequestTimeout,
            _config.fundTokenWhitelist,
            _config.presaleFeeBps,
            _config.paused
        );
    }

    function _authorizeUpgrade(address) internal override onlyAdmin {}

    function _validateConfig(GlobalConfig storage cfg) private view {
        require(cfg.presaleFeeBps <= FEE_BPS_DENOMINATOR, InvalidConfig());
        // D28: vrfRouter and vrfClientAddress are set/unset together
        require((cfg.vrfRouter == address(0)) == (cfg.vrfClientAddress == address(0)), InvalidConfig());
        if (cfg.vrfRouter != address(0)) {
            require(cfg.randomnessRequestTimeout > 0, InvalidConfig());
        }
    }

    function _isWhitelisted(address fundToken) private view returns (bool) {
        address[] storage whitelist = _config.fundTokenWhitelist;
        for (uint256 i = 0; i < whitelist.length; i++) {
            if (whitelist[i] == fundToken) {
                return true;
            }
        }
        return false;
    }
}
