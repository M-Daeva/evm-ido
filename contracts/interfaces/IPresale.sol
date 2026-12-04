// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice The subset of the Presale used by the Vesting contract.
/// The structs are shared with the Presale implementation (ABI-identical storage):
/// presale-config reads and per-user positions are consumed by the vesting claim path.
interface IPresale {
    // NOTE: field order is storage-optimized (solc packs members sequentially and never
    // back-fills a slot, so small fields must precede the 32-byte fields).
    struct PresaleConfig {
        address fundToken; // slot 0: 0..20
        uint64 scaledPrice; // slot 0: 20..28
        uint64 startDate; // slot 1: 0..8
        uint64 endDate; // slot 1: 8..16
        uint16 presaleFeeBps; // slot 1: 16..18 — snapshot at presale creation (D22)
        bool initialized; // slot 1: 18..19
        uint256 maxAllocationScaler; // slot 2
        bytes32 merkleRoot; // slot 3
    }

    struct UserPosition {
        uint64 createdAt;
        uint64 maxAllocation; // base allocation after createAccount, boosted after the VRF callback
        uint64 bought;
        bool isMaxAllocationUpdated;
        uint256 vrfNonce;
    }

    function presaleConfig(address fundraiser, address vestingToken)
        external
        view
        returns (PresaleConfig memory);

    function userPosition(address user, address fundraiser, address vestingToken)
        external
        view
        returns (UserPosition memory);
}
