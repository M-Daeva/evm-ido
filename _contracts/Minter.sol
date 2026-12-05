// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Initializable} from "./utils/Initializable.sol";
import {UUPSUpgradeable} from "./utils/UUPSUpgradeable.sol";
import {TwoStepAdmin} from "./utils/TwoStepAdmin.sol";
import {IdoToken} from "./token/IdoToken.sol";
import {IMinter} from "./interfaces/IMinter.sol";

/// @title Minter — ERC20 factory (Rust: `minter` module)
/// @notice Creates 6-decimal ERC20 tokens (each an EIP-1167 clone of IdoToken deployed
/// via CREATE2) and mints them in two modes:
/// - Minter mode (used for IDOs): only whitelisted minters (the vesting contract) can mint;
/// - Faucet mode: anyone can claim a fixed amount per cooldown period.
/// Burning is handled by the token itself (IdoToken.burn / burnFrom).
///
/// Storage layout (append-only across upgrades):
/// - Initializable: `_initialized`/`_initializing` (packed)
/// - TwoStepAdmin: `rotationState` (admin+expiration, pendingAdmin)
/// - GlobalConfig `_config` (packed: flags + whitelist pointer)
/// - `_tokenConfigs` mapping, `lastMintDate` mapping, `tokenImplementation`
contract Minter is IMinter, Initializable, UUPSUpgradeable, TwoStepAdmin {
    uint8 public constant MODE_MINTER = 1;
    uint8 public constant MODE_FAUCET = 2;

    /// @dev Rust: GlobalConfig { admin, whitelist: Option<Vec>, is_paused }.
    /// `whitelistEnabled == false` = permissionless token creation (Rust None);
    /// `whitelistEnabled == true` + empty list = nobody can create tokens (Rust Some([])).
    struct GlobalConfig {
        bool whitelistEnabled;
        bool paused;
        address[] whitelist; // who can create tokens (if enabled)
    }

    /// @dev Rust: TokenConfig { owner, mode, is_immutable } + Mode::Minter(MinterOptions)
    /// / Mode::Faucet(FaucetOptions). The enum is flattened into `mode` + option fields.
    struct TokenConfig {
        address owner;
        uint8 mode; // MODE_MINTER | MODE_FAUCET
        bool isImmutable; // becomes true on the 1st mint
        uint64 claimableAmount; // MODE_FAUCET
        uint64 claimCooldown; // MODE_FAUCET, seconds
        bool initialized;
        address[] minterWhitelist; // MODE_MINTER — who can mint
    }

    /// @dev Rust: try_update_config — Option fields become `setX` flags.
    struct ConfigUpdate {
        bool setWhitelist;
        bool whitelistEnabled;
        address[] whitelist;
        bool setPaused;
        bool paused;
    }

    /// @dev Rust: try_update_token_config(owner, mode, max_supply).
    struct TokenConfigUpdate {
        bool setOwner;
        address owner;
        bool setMode;
        uint8 mode;
        address[] minterWhitelist;
        uint64 claimableAmount;
        uint64 claimCooldown;
        bool setMaxSupply;
        uint256 maxSupply;
    }

    GlobalConfig internal _config;
    mapping(address token => TokenConfig) private _tokenConfigs;
    mapping(address user => mapping(address token => uint64)) public lastMintDate;

    /// @dev The IdoToken implementation the clones point to. No CosmWasm analog
    /// (EIP-1167 needs a template contract); admin-updatable — existing clones keep
    /// pointing at their original implementation, only new tokens use the new one.
    address public tokenImplementation;

    event ConfigUpdated(
        address indexed admin,
        address pendingNewAdmin,
        uint64 rotationExpirationDate,
        address[] whitelist,
        bool isPaused
    );
    event TokenCreated(
        address indexed token,
        address indexed owner,
        string name,
        string symbol,
        uint256 maxSupply,
        uint8 mode
    );
    event TokenConfigUpdated(address indexed token);
    event Minted(address indexed token, address indexed minter, address indexed to, uint256 amount);
    event FaucetClaimed(address indexed token, address indexed user, uint256 amount);

    error Paused();
    error InvalidConfig();
    error InvalidMode();
    error NotTokenCreator();
    error TokenAlreadyExists();
    error UnknownToken();
    error NotTokenOwner();
    error TokenConfigImmutable();
    error NotMinter();
    error EmptyMetadata();
    error FaucetCooldown();
    error ZeroAmount();

    modifier whenNotPaused() {
        require(!_config.paused, Paused());
        _;
    }

    /// @dev Rust: constructor(whitelist: Option<Vec>).
    /// `initialAdmin` is explicit because the proxy is deployed by the Create2Deployer
    /// (msg.sender during initialize is the deployer, not the admin).
    function initialize(
        address initialAdmin,
        bool whitelistEnabled,
        address[] calldata whitelist,
        address tokenImplementation_
    ) external initializer {
        require(initialAdmin != address(0), ZeroAddress());
        require(tokenImplementation_.code.length > 0, InvalidConfig());
        rotationState.admin = initialAdmin;
        _config.whitelistEnabled = whitelistEnabled;
        _config.whitelist = whitelist;
        tokenImplementation = tokenImplementation_;
    }

    /// @dev Rust: try_update_config (admin / whitelist / is_paused options).
    function updateConfig(ConfigUpdate calldata u) external onlyAdmin {
        if (u.setWhitelist) {
            _config.whitelistEnabled = u.whitelistEnabled;
            _config.whitelist = u.whitelist;
        }
        if (u.setPaused) {
            _config.paused = u.paused;
        }
        _configChanged();
    }

    /// @dev Rust: try_confirm_admin_rotation → transferAdminOwnership / acceptAdminOwnership
    /// (inherited from TwoStepAdmin).

    /// @dev Rust: try_create_token(name, symbol, mode, max_supply).
    /// The token address is deterministic: CREATE2 salt = keccak256(msg.sender, name, symbol),
    /// so re-creating the same tuple reverts (TokenAlreadyExists).
    function createToken(
        string calldata name,
        string calldata symbol,
        uint8 mode,
        address[] calldata minterWhitelist,
        uint64 claimableAmount,
        uint64 claimCooldown,
        uint256 maxSupply
    ) external whenNotPaused returns (address token) {
        require(bytes(name).length > 0 && bytes(symbol).length > 0, EmptyMetadata());
        if (_config.whitelistEnabled) {
            require(_isInArray(_config.whitelist, msg.sender), NotTokenCreator());
        }
        _validateMode(mode, claimableAmount, claimCooldown);

        token = _deployToken(keccak256(abi.encode(msg.sender, name, symbol)));
        IdoToken(token).initialize(name, symbol, address(this), maxSupply);

        TokenConfig storage c = _tokenConfigs[token];
        c.owner = msg.sender;
        c.mode = mode;
        c.claimableAmount = claimableAmount;
        c.claimCooldown = claimCooldown;
        c.minterWhitelist = minterWhitelist;
        c.initialized = true;

        emit TokenCreated(token, msg.sender, name, symbol, maxSupply, mode);
    }

    /// @dev Rust: try_update_token_config(owner, mode, max_supply) — owner-only and only
    /// before the first mint (after it the config is immutable).
    function updateTokenConfig(address token, TokenConfigUpdate calldata u)
        external
        whenNotPaused
    {
        TokenConfig storage c = _tokenConfigs[token];
        require(c.initialized, UnknownToken());
        require(msg.sender == c.owner, NotTokenOwner());
        require(!c.isImmutable, TokenConfigImmutable());

        if (u.setOwner) {
            require(u.owner != address(0), ZeroAddress());
            c.owner = u.owner;
        }
        if (u.setMode) {
            _validateMode(u.mode, u.claimableAmount, u.claimCooldown);
            c.mode = u.mode;
            c.claimableAmount = u.claimableAmount;
            c.claimCooldown = u.claimCooldown;
            c.minterWhitelist = u.minterWhitelist;
        }
        if (u.setMaxSupply) {
            IdoToken(token).setMaxSupply(u.maxSupply);
        }
        emit TokenConfigUpdated(token);
    }

    /// @dev Rust: try_mint(token, amount, recipient?) — Minter mode only, whitelisted
    /// minters only (in the IDO flow this is the vesting contract). recipient 0 = msg.sender.
    function mint(address token, uint256 amount, address recipient) external whenNotPaused {
        require(amount > 0, ZeroAmount());
        TokenConfig storage c = _tokenConfigs[token];
        require(c.initialized, UnknownToken());
        require(c.mode == MODE_MINTER, InvalidMode());
        require(_isInArray(c.minterWhitelist, msg.sender), NotMinter());

        address to = recipient == address(0) ? msg.sender : recipient;
        if (!c.isImmutable) {
            c.isImmutable = true; // the config becomes immutable on the 1st mint
        }
        IdoToken(token).mint(to, amount);
        emit Minted(token, msg.sender, to, amount);
    }

    /// @dev Rust: try_claim(token, recipient?) — Faucet mode: claimable_amount per
    /// claim_cooldown per user. recipient 0 = msg.sender.
    function claim(address token, address recipient) external whenNotPaused {
        TokenConfig storage c = _tokenConfigs[token];
        require(c.initialized, UnknownToken());
        require(c.mode == MODE_FAUCET, InvalidMode());

        uint64 last = lastMintDate[msg.sender][token];
        require(block.timestamp >= uint256(last) + c.claimCooldown, FaucetCooldown());

        address to = recipient == address(0) ? msg.sender : recipient;
        lastMintDate[msg.sender][token] = uint64(block.timestamp);
        if (!c.isImmutable) {
            c.isImmutable = true;
        }
        IdoToken(token).mint(to, c.claimableAmount);
        emit FaucetClaimed(token, msg.sender, c.claimableAmount);
    }

    /// @dev Rust: query_global_config.
    function config() external view returns (GlobalConfig memory) {
        return _config;
    }

    /// @dev Rust: query_rotation_state → rotationState() auto-getter (TwoStepAdmin).

    /// @dev Rust: query_token_config.
    function tokenConfig(address token) external view returns (TokenConfig memory) {
        return _tokenConfigs[token];
    }

    /// @dev Rust: query_last_mint_date → lastMintDate() auto-getter.

    /// @dev Used by the vesting to check that msg.sender owns the vesting token.
    function tokenOwner(address token) external view returns (address) {
        return _tokenConfigs[token].owner;
    }

    /// @notice Replace the IdoToken implementation used for new clones (existing clones
    /// are unaffected — each clone's bytecode pins its own implementation).
    function setTokenImplementation(address newImplementation) external onlyAdmin {
        require(newImplementation.code.length > 0, InvalidConfig());
        tokenImplementation = newImplementation;
    }

    /// @dev Emit the full resulting config on updateConfig and rotation changes (D21).
    function _configChanged() internal override {
        emit ConfigUpdated(
            rotationState.admin,
            rotationState.pendingAdmin,
            rotationState.rotationExpirationDate,
            _config.whitelist,
            _config.paused
        );
    }

    function _authorizeUpgrade(address) internal override onlyAdmin {}

    function _validateMode(uint8 mode, uint64 claimableAmount, uint64 claimCooldown)
        private
        pure
    {
        if (mode == MODE_MINTER) {
            // the minter whitelist may be empty (nobody can mint)
        } else if (mode == MODE_FAUCET) {
            require(claimableAmount > 0 && claimCooldown > 0, InvalidMode());
        } else {
            revert InvalidMode();
        }
    }

    function _isInArray(address[] storage arr, address value) private view returns (bool) {
        for (uint256 i = 0; i < arr.length; i++) {
            if (arr[i] == value) {
                return true;
            }
        }
        return false;
    }

    /// @dev EIP-1167 minimal proxy clone via CREATE2.
    function _deployToken(bytes32 salt) private returns (address token) {
        bytes memory code = abi.encodePacked(
            hex"3d602d80600a3d3981f3363d3d373d3d3d363d73",
            tokenImplementation,
            hex"5af43d82803e903d91602b57fd5bf3"
        );
        assembly {
            token := create2(0, add(code, 0x20), mload(code), salt)
        }
        require(token != address(0), TokenAlreadyExists());
    }
}
