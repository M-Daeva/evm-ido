// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice VRF adapter interface (DISCUSSION.md §5.1): the presale talks to any provider
/// behind this interface. Supra dVRF V3's router implements it natively
/// (https://docs.supra.com/dvrf/build-third-party-evm-networks/request-random-numbers),
/// so on Monad/Arbitrum `vrfRouter` is the Supra router address directly; a dedicated
/// adapter contract can be inserted later without changing the presale.
interface IVRF {
    /// @param functionSig The callback signature string, e.g. "fulfillRandomWords(uint256,uint256[])".
    /// @param rngCount How many random words are requested (the presale uses 1).
    /// @param numConfirmations Number of chain confirmations Supra waits for.
    /// @param clientSeed Extra per-request seed (the presale passes 0; the nonce is unique anyway).
    /// @param clientWalletAddress The whitelisted Supra client wallet paying for the request
    /// (DISCUSSION.md §9.7) — the presale's `vrfClientAddress` config.
    /// @return nonce Unique request id, delivered back to the callback.
    function generateRequest(
        string calldata functionSig,
        uint8 rngCount,
        uint256 numConfirmations,
        uint256 clientSeed,
        address clientWalletAddress
    ) external returns (uint256 nonce);
}
