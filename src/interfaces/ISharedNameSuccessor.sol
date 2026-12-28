// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Target interface for holder-initiated token export from SharedNameRegistryV5.
/// `exportToken` reverts the entire export unless the successor returns
/// `ISharedNameSuccessor.onExported.selector`.
interface ISharedNameSuccessor {
    function onExported(
        uint256 tokenId,
        address holder,
        bytes32 namespaceId,
        string calldata label,
        uint64 generation,
        uint64 expiry,
        uint256 annualRenewalPrice,
        uint16 royaltyBps,
        uint64 recordVersion
    ) external returns (bytes4);
}
