// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Initializable} from "./utils/Initializable.sol";
import {UUPSUpgradeable} from "./utils/UUPSUpgradeable.sol";
import {TwoStepAdmin} from "./utils/TwoStepAdmin.sol";
import {ReentrancyGuard} from "./utils/ReentrancyGuard.sol";
import {MerkleProof} from "./utils/MerkleProof.sol";
import {SafeERC20} from "./utils/SafeERC20.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {IMinter} from "./interfaces/IMinter.sol";
import {IPresale} from "./interfaces/IPresale.sol";
import {ISwapRouter} from "./interfaces/ISwapRouter.sol";
import {IUniswapV3Pool} from "./interfaces/IUniswapV3Pool.sol";

/// @title Vesting — linear vesting distribution (Rust: `vesting` module)
/// @notice Pure linear schedule (0% at start, D7), cliff = startDate − presale endDate.
/// The bought amount per user comes from the presale contract (read once on the first
/// claim) or from a merkle root (when no presale is linked — e.g. cross-chain). Mints via
/// the minter. Optionally swaps the claim through a Uniswap V3 pool (D20). Users can
/// flash-loan all their unclaimed tokens (one outstanding loan at a time, D4/D25) for a
/// fixed fee in a whitelisted stablecoin, sent to the admin.
///
/// Merkle leaf: keccak256(abi.encodePacked(user, uint64 bought)).
///
/// Storage layout (append-only across upgrades):
/// - Initializable: `_initialized`/`_initializing` (packed)
/// - TwoStepAdmin: `rotationState` (admin+expiration, pendingAdmin)
/// - ReentrancyGuard: `_reentrancyStatus`
/// - GlobalConfig `_config` (minter | presale | dexRouter+flashLoanFee+paused | whitelist)
/// - `_vestingConfigs`, `_stats`, `_positions` mappings
contract Vesting is Initializable, UUPSUpgradeable, TwoStepAdmin, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @dev Rust: GlobalConfig. `flashLoanFee` is uint64 in storage, uint256 in the
    /// interface (§5.4 convention).
    struct GlobalConfig {
        address minter;
        address presale; // 0 = no presale link (merkle mode only)
        address dexRouter; // 0 = swaps disabled
        uint64 flashLoanFee; // fixed fee charged on flash loans
        bool paused;
        address[] flashLoanFeeTokenWhitelist; // 6-decimal stablecoins
    }

    /// @dev Rust: VestingConfig keyed by vesting_token. Field order is storage-optimized
    /// (solc packs members sequentially and never back-fills a slot): 3 slots total.
    struct VestingConfig {
        address fundraiser; // slot 0: 0..20
        uint64 startDate; // slot 0: 20..28
        uint64 endDate; // slot 1: 0..8
        bool initialized; // slot 1: 8..9
        address liquidityPool; // slot 1: 9..29 — 0 = plain claims only
        bytes32 merkleRoot; // slot 2 — 0 = presale-linked
    }

    /// @dev Rust: VestingStats (1 storage slot).
    struct VestingStats {
        uint32 users;
        uint64 claimed; // total vesting token amount claimed by users
        uint64 flashFeesAccrued; // total flash loan fees paid by users
    }

    /// @dev Rust: UserPosition (1 storage slot). bought is Option — `hasBought` is its
    /// explicit presence flag (EVM storage has no null); it is set on the first claim.
    struct UserPosition {
        uint64 bought;
        uint64 loan; // current outstanding flash loan
        uint64 claimed;
        bool hasBought;
    }

    /// @dev Rust: try_update_config — Option fields become `setX` flags.
    struct ConfigUpdate {
        bool setMinter;
        address minter;
        bool setPresale;
        address presale;
        bool setDexRouter;
        address dexRouter;
        bool setFlashLoanFeeTokenWhitelist;
        address[] flashLoanFeeTokenWhitelist;
        bool setFlashLoanFee;
        uint256 flashLoanFee; // U256 interface, u64 storage
        bool setPaused;
        bool paused;
    }

    /// @dev Rust: try_update_vesting_config — fundraiser-only, before startDate only.
    struct VestingConfigUpdate {
        bool setStartDate;
        uint64 startDate;
        bool setEndDate;
        uint64 endDate;
        bool setLiquidityPool;
        address liquidityPool;
        bool setMerkleRoot;
        bytes32 merkleRoot;
    }

    GlobalConfig internal _config;
    mapping(address vestingToken => VestingConfig) private _vestingConfigs;
    mapping(address vestingToken => VestingStats) private _stats;
    mapping(address user => mapping(address vestingToken => UserPosition)) private _positions;

    event ConfigUpdated(
        address indexed admin,
        address pendingNewAdmin,
        uint64 rotationExpirationDate,
        address minter,
        address presale,
        address dexRouter,
        address[] flashLoanFeeTokenWhitelist,
        uint256 flashLoanFee,
        bool isPaused
    );
    event VestingCreated(
        address indexed vestingToken,
        address indexed fundraiser,
        uint64 startDate,
        uint64 endDate,
        bytes32 merkleRoot
    );
    event VestingConfigUpdated(address indexed vestingToken);
    event Claimed(
        address indexed user,
        address indexed vestingToken,
        address recipient,
        uint256 amount,
        uint256 loanRepaid,
        address tokenOut // 0 on a plain claim; read from the pool on a swap
    );
    event FlashLoanTaken(
        address indexed user,
        address indexed vestingToken,
        uint256 amount,
        address feeToken,
        uint256 fee
    );
    event FlashLoanRepaid(address indexed user, address indexed vestingToken, uint256 amount);

    error Paused();
    error ZeroAmount();
    error InvalidConfig();
    error InvalidDates();
    error VestingAlreadyExists();
    error VestingNotFound();
    error ConfigImmutable();
    error NotTokenOwner();
    error PresaleConfigNotFound();
    error CliffTooShort();
    error InvalidPool();
    error SwapNotConfigured();
    error Expired();
    error VestingNotStarted();
    error NothingToClaim();
    error LoanOutstanding();
    error LoanTooLarge();
    error FeeTokenNotWhitelisted();
    error ClaimedOverflow();
    error FeesOverflow();

    modifier whenNotPaused() {
        require(!_config.paused, Paused());
        _;
    }

    /// @dev Rust: constructor(minter, presale?, dex_router?, fee_whitelist, flash_loan_fee).
    /// `initialAdmin` is explicit because the proxy is deployed by the Create2Deployer
    /// (msg.sender during initialize is the deployer, not the admin).
    function initialize(
        address initialAdmin,
        address minter,
        address presale,
        address dexRouter,
        address[] calldata flashLoanFeeTokenWhitelist,
        uint256 flashLoanFee // U256 interface, u64 storage
    ) external initializer {
        require(initialAdmin != address(0) && minter != address(0), ZeroAddress());
        require(flashLoanFee <= type(uint64).max, InvalidConfig());
        rotationState.admin = initialAdmin;
        _config.minter = minter;
        _config.presale = presale;
        _config.dexRouter = dexRouter;
        _config.flashLoanFee = uint64(flashLoanFee);
        _config.flashLoanFeeTokenWhitelist = flashLoanFeeTokenWhitelist;
    }

    /// @dev Rust: try_update_config.
    function updateConfig(ConfigUpdate calldata u) external onlyAdmin {
        if (u.setMinter) {
            require(u.minter != address(0), ZeroAddress());
            _config.minter = u.minter;
        }
        if (u.setPresale) {
            _config.presale = u.presale;
        }
        if (u.setDexRouter) {
            _config.dexRouter = u.dexRouter;
        }
        if (u.setFlashLoanFeeTokenWhitelist) {
            _config.flashLoanFeeTokenWhitelist = u.flashLoanFeeTokenWhitelist;
        }
        if (u.setFlashLoanFee) {
            require(u.flashLoanFee <= type(uint64).max, InvalidConfig());
            _config.flashLoanFee = uint64(u.flashLoanFee);
        }
        if (u.setPaused) {
            _config.paused = u.paused;
        }
        _configChanged();
    }

    /// @dev Rust: try_confirm_admin_rotation → transferAdminOwnership / acceptAdminOwnership
    /// (inherited from TwoStepAdmin).

    /// @dev Rust: try_create_vesting — key vesting_token (CW key → explicit param).
    /// The caller must own the token per the minter registry. At least one source of
    /// bought amounts is required (presale link or merkle root).
    function createVesting(
        address vestingToken,
        uint64 startDate,
        uint64 endDate,
        address liquidityPool,
        bytes32 merkleRoot
    ) external whenNotPaused {
        require(vestingToken != address(0), ZeroAddress());
        require(endDate > startDate, InvalidDates());
        require(_config.presale != address(0) || merkleRoot != bytes32(0), InvalidConfig());

        address owner = IMinter(_config.minter).tokenOwner(vestingToken);
        require(owner == msg.sender, NotTokenOwner());

        VestingConfig storage c = _vestingConfigs[vestingToken];
        require(!c.initialized, VestingAlreadyExists());
        c.fundraiser = msg.sender;
        c.startDate = startDate;
        c.endDate = endDate;
        c.liquidityPool = liquidityPool;
        c.merkleRoot = merkleRoot;
        c.initialized = true;

        _checkPool(vestingToken, liquidityPool);
        _checkCliff(vestingToken, msg.sender, startDate);

        emit VestingCreated(vestingToken, msg.sender, startDate, endDate, merkleRoot);
    }

    /// @dev Rust: try_update_vesting_config — fundraiser-only, before startDate only.
    function updateVestingConfig(address vestingToken, VestingConfigUpdate calldata u)
        external
        whenNotPaused
    {
        VestingConfig storage c = _vestingConfigs[vestingToken];
        require(c.initialized, VestingNotFound());
        require(msg.sender == c.fundraiser, NotTokenOwner());
        require(block.timestamp < c.startDate, ConfigImmutable());

        if (u.setStartDate) {
            c.startDate = u.startDate;
        }
        if (u.setEndDate) {
            c.endDate = u.endDate;
        }
        if (u.setLiquidityPool) {
            c.liquidityPool = u.liquidityPool;
        }
        if (u.setMerkleRoot) {
            c.merkleRoot = u.merkleRoot;
        }
        require(c.endDate > c.startDate, InvalidDates());
        require(_config.presale != address(0) || c.merkleRoot != bytes32(0), InvalidConfig());

        _checkPool(vestingToken, c.liquidityPool);
        _checkCliff(vestingToken, c.fundraiser, c.startDate);

        emit VestingConfigUpdated(vestingToken);
    }

    /// @dev Rust: try_claim(vesting_token, recipient?, min_amount_out?, expired_at?, proof?).
    /// - `minAmountOut != 0` selects the swap path; `expiredAt` is required and enforced
    ///   iff swapping (D27 — revert if block.timestamp > expiredAt, stale tx protection).
    /// - `bought` + `proof` are used on the first claim in merkle mode (the leaf data is
    ///   passed explicitly in Solidity). On a presale-linked first claim they are ignored.
    /// - A flash loan repayment is auto-deducted from the payout (D4/D25); only the net
    ///   payout is minted (per user minted <= bought; no supply headroom needed).
    function claim(
        address vestingToken,
        address recipient,
        uint256 minAmountOut,
        uint64 expiredAt,
        uint64 bought,
        bytes32[] calldata proof
    ) external whenNotPaused nonReentrant {
        VestingConfig storage c = _vestingConfigs[vestingToken];
        require(c.initialized, VestingNotFound());
        require(block.timestamp >= c.startDate, VestingNotStarted());

        address user = msg.sender;
        UserPosition storage p = _positions[user][vestingToken];
        VestingStats storage s = _stats[vestingToken];

        if (!p.hasBought) {
            // first claim: resolve the bought amount from the presale link or the merkle
            // root (the presale link takes precedence when both are present)
            uint64 totalBought = _resolveBought(user, c, vestingToken, bought, proof);
            require(totalBought > 0, NothingToClaim());
            p.hasBought = true;
            p.bought = totalBought;
            s.users += 1;
        }

        _executeClaim(c, vestingToken, recipient, minAmountOut, expiredAt);
    }

    /// @dev Rust: try_flash_loan(vesting_token, amount) — `feeToken` was added: the fee
    /// is paid in a token from the whitelist (the FlashLoanTaken event carries it).
    /// One outstanding loan per user per token (D4); the limit is all unclaimed tokens.
    /// The loaned tokens are minted on demand (D25): repayment is auto-deducted from
    /// future claims, so the per-user total minted stays <= bought.
    function flashLoan(address vestingToken, uint256 amount, address feeToken)
        external
        whenNotPaused
        nonReentrant
    {
        VestingConfig storage c = _vestingConfigs[vestingToken];
        require(c.initialized, VestingNotFound());
        UserPosition storage p = _positions[msg.sender][vestingToken];
        require(p.hasBought, NothingToClaim());
        require(amount > 0, ZeroAmount());
        require(p.loan == 0, LoanOutstanding());
        require(amount <= uint256(p.bought) - p.claimed, LoanTooLarge());
        require(_isWhitelisted(feeToken), FeeTokenNotWhitelisted());

        VestingStats storage s = _stats[vestingToken];
        uint64 fee = _config.flashLoanFee;
        uint256 newFees = uint256(s.flashFeesAccrued) + fee;
        require(newFees <= type(uint64).max, FeesOverflow());
        s.flashFeesAccrued = uint64(newFees);
        p.loan = uint64(amount); // amount <= bought <= uint64.max — effects before interactions

        IMinter(_config.minter).mint(vestingToken, amount, msg.sender);
        IERC20(feeToken).safeTransferFrom(msg.sender, rotationState.admin, fee);
        emit FlashLoanTaken(msg.sender, vestingToken, amount, feeToken, fee);
    }

    /// @dev Rust: query_global_config.
    function config() external view returns (GlobalConfig memory) {
        return _config;
    }

    /// @dev Rust: query_rotation_state → rotationState() auto-getter (TwoStepAdmin).

    /// @dev Rust: query_vesting_config.
    function vestingConfig(address vestingToken) external view returns (VestingConfig memory) {
        return _vestingConfigs[vestingToken];
    }

    /// @dev Rust: query_vesting_stats.
    function vestingStats(address vestingToken) external view returns (VestingStats memory) {
        return _stats[vestingToken];
    }

    /// @dev Rust: query_user_position.
    function userPosition(address user, address vestingToken)
        external
        view
        returns (UserPosition memory)
    {
        return _positions[user][vestingToken];
    }

    /// @dev Emit the full resulting config on updateConfig and rotation changes (D21).
    function _configChanged() internal override {
        emit ConfigUpdated(
            rotationState.admin,
            rotationState.pendingAdmin,
            rotationState.rotationExpirationDate,
            _config.minter,
            _config.presale,
            _config.dexRouter,
            _config.flashLoanFeeTokenWhitelist,
            _config.flashLoanFee,
            _config.paused
        );
    }

    function _authorizeUpgrade(address) internal override onlyAdmin {}

    /// @dev Static validation of the pool: it must be a contract containing the vesting
    /// token. The pool is immutable after creation, so claim needs no re-validation;
    /// tokenOut and the fee tier are read from it at claim time (D20, §10.3).
    function _checkPool(address vestingToken, address liquidityPool) private view {
        if (liquidityPool == address(0)) return;
        require(liquidityPool.code.length > 0, InvalidPool());
        IUniswapV3Pool pool = IUniswapV3Pool(liquidityPool);
        require(pool.token0() == vestingToken || pool.token1() == vestingToken, InvalidPool());
    }

    /// @dev Deliver phase of claim: payout/repayment/stats (CEI), then mint or swap, then
    /// events. Split out of claim() to keep the stack usage within the 16-slot limit.
    function _executeClaim(
        VestingConfig storage c,
        address vestingToken,
        address recipient,
        uint256 minAmountOut,
        uint64 expiredAt
    ) private {
        address user = msg.sender;
        UserPosition storage p = _positions[user][vestingToken];
        VestingStats storage s = _stats[vestingToken];

        (uint256 payout, uint256 loanRepaid) = _takePayout(c, p, s);
        uint256 net = payout - loanRepaid;

        address to = recipient == address(0) ? user : recipient;
        address tokenOut = address(0);
        if (minAmountOut != 0) {
            tokenOut = _swap(vestingToken, to, net, minAmountOut, expiredAt);
        } else if (net > 0) {
            // plain claim: mint only the net payout (loan repayment is not re-minted, D25)
            IMinter(_config.minter).mint(vestingToken, net, to);
        }

        if (loanRepaid > 0) {
            emit FlashLoanRepaid(user, vestingToken, loanRepaid);
        }
        emit Claimed(user, vestingToken, to, payout, loanRepaid, tokenOut);
    }

    /// @dev Compute the payout, apply the flash-loan repayment and update the stats
    /// (CEI: all effects before the mint/swap interactions).
    function _takePayout(
        VestingConfig storage c,
        UserPosition storage p,
        VestingStats storage s
    ) private returns (uint256 payout, uint256 loanRepaid) {
        // linear schedule (D7): claimable = bought * elapsed / (end - start)
        uint64 end = block.timestamp < c.endDate ? uint64(block.timestamp) : c.endDate;
        uint256 claimable = uint256(p.bought) * (end - c.startDate) / (c.endDate - c.startDate);
        payout = claimable - p.claimed;
        require(payout > 0, NothingToClaim());

        // flash loan repayment is auto-deducted from the payout
        loanRepaid = payout >= p.loan ? p.loan : payout;
        p.loan -= uint64(loanRepaid);
        p.claimed += uint64(payout); // payout <= claimable <= bought <= uint64.max
        uint256 newClaimed = uint256(s.claimed) + payout;
        require(newClaimed <= type(uint64).max, ClaimedOverflow());
        s.claimed = uint64(newClaimed);
    }

    /// @dev Resolve the bought amount on the first claim: presale link (staticcall) or
    /// merkle proof; the presale link takes precedence when both are configured.
    function _resolveBought(
        address user,
        VestingConfig storage c,
        address vestingToken,
        uint64 bought,
        bytes32[] calldata proof
    ) private view returns (uint64) {
        if (_config.presale != address(0)) {
            return IPresale(_config.presale).userPosition(user, c.fundraiser, vestingToken)
                .bought;
        }
        require(
            MerkleProof.verify(
                proof,
                c.merkleRoot,
                keccak256(abi.encodePacked(user, bought))
            ),
            MerkleProof.InvalidProof()
        );
        return bought;
    }

    /// @dev cliff = vesting startDate − presale endDate must be >= 0 (D7).
    function _checkCliff(address vestingToken, address owner, uint64 startDate) private view {
        if (_config.presale == address(0)) return;
        IPresale.PresaleConfig memory pc =
            IPresale(_config.presale).presaleConfig(owner, vestingToken);
        require(pc.initialized, PresaleConfigNotFound());
        require(startDate >= pc.endDate, CliffTooShort());
    }

    /// @dev Swap `amountIn` through the configured Uniswap V3 pool (D20): mint to this
    /// contract, approve the router, exactInputSingle with `expiredAt` as the deadline
    /// (D27). The swap reverts the whole claim if it cannot fill at minAmountOut.
    function _swap(
        address vestingToken,
        address to,
        uint256 amountIn,
        uint256 minAmountOut,
        uint64 expiredAt
    ) private returns (address tokenOut) {
        address poolAddr = _vestingConfigs[vestingToken].liquidityPool;
        require(poolAddr != address(0), SwapNotConfigured());
        IUniswapV3Pool pool = IUniswapV3Pool(poolAddr);
        address t0 = pool.token0();
        address t1 = pool.token1();
        if (t0 == vestingToken) {
            tokenOut = t1;
        } else if (t1 == vestingToken) {
            tokenOut = t0;
        } else {
            revert InvalidPool();
        }
        uint24 fee = pool.fee(); // the pool address pins the tier — read, not stored (10.3)
        address router = _config.dexRouter;
        require(router != address(0), SwapNotConfigured());

        if (amountIn == 0) {
            return tokenOut; // the whole payout went to loan repayment — nothing to swap
        }
        require(expiredAt != 0 && block.timestamp <= expiredAt, Expired());

        IMinter(_config.minter).mint(vestingToken, amountIn, address(this));
        IERC20(vestingToken).safeApprove(router, amountIn);
        ISwapRouter(router).exactInputSingle(
            ISwapRouter.ExactInputSingleParams({
                tokenIn: vestingToken,
                tokenOut: tokenOut,
                fee: fee,
                recipient: to,
                deadline: expiredAt,
                amountIn: amountIn,
                amountOutMinimum: minAmountOut,
                sqrtPriceLimitX96: 0
            })
        );
    }

    function _isWhitelisted(address feeToken) private view returns (bool) {
        address[] storage whitelist = _config.flashLoanFeeTokenWhitelist;
        for (uint256 i = 0; i < whitelist.length; i++) {
            if (whitelist[i] == feeToken) {
                return true;
            }
        }
        return false;
    }
}
