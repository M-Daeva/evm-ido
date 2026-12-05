// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal merkle proof verification (OpenZeppelin-compatible: sibling pairs are
/// ordered by value, `keccak256(abi.encodePacked(lower, higher))`).
///
/// Leaf encodings used in this repo (see the contracts):
/// - presale: keccak256(abi.encodePacked(buyer, uint64 baseAllocation))
/// - vesting: keccak256(abi.encodePacked(user, uint64 bought))
library MerkleProof {
    error InvalidProof();

    function verify(bytes32[] calldata proof, bytes32 root, bytes32 leaf)
        internal
        pure
        returns (bool)
    {
        bytes32 hash = leaf;
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 side = proof[i];
            hash = hash <= side
                ? keccak256(abi.encodePacked(hash, side))
                : keccak256(abi.encodePacked(side, hash));
        }
        return hash == root;
    }
}
