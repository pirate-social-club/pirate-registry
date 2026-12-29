// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ISharedNameSuccessor} from "../../src/interfaces/ISharedNameSuccessor.sol";
import {ISharedNameRegistryV5} from "../../src/interfaces/ISharedNameRegistryV5.sol";

/// @notice Minimal test-only successor contract recording exported tokens cleanly.
contract MockSuccessorV5 is ISharedNameSuccessor {
    struct ExportedToken {
        bool exists;
        address holder;
        bytes32 namespaceId;
        string label;
        uint64 generation;
        uint64 expiry;
        uint256 annualRenewalPrice;
        uint16 royaltyBps;
        uint64 recordVersion;
    }

    address public immutable sourceRegistry;
    mapping(uint256 => ExportedToken) private _tokens;
    uint256 public exportCount;

    constructor(address sourceRegistry_) {
        sourceRegistry = sourceRegistry_;
    }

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
    ) external override returns (bytes4) {
        require(msg.sender == sourceRegistry, "wrong source");
        require(!_tokens[tokenId].exists, "duplicate export");
        _tokens[tokenId] = ExportedToken({
            exists: true,
            holder: holder,
            namespaceId: namespaceId,
            label: label,
            generation: generation,
            expiry: expiry,
            annualRenewalPrice: annualRenewalPrice,
            royaltyBps: royaltyBps,
            recordVersion: recordVersion
        });
        exportCount++;
        return ISharedNameSuccessor.onExported.selector;
    }

    function exportedToken(uint256 tokenId) external view returns (ExportedToken memory) {
        return _tokens[tokenId];
    }

    function readInheritedRecord(uint256 tokenId, bytes32 key) external view returns (bytes memory) {
        require(_tokens[tokenId].exists, "not exported");
        return ISharedNameRegistryV5(sourceRegistry).record(tokenId, key);
    }
}

/// @notice Test successor that returns a bad magic selector (must revert entire export).
contract BadMagicSuccessorV5 is ISharedNameSuccessor {
    function onExported(uint256, address, bytes32, string calldata, uint64, uint64, uint256, uint16, uint64)
        external
        pure
        override
        returns (bytes4)
    {
        return bytes4(0xdeadbeef);
    }
}

/// @notice Test successor that reverts half way (must roll back export state and burn).
contract RevertingSuccessorV5 is ISharedNameSuccessor {
    error HalfwayFailure();

    uint256 public sideEffect;

    function onExported(uint256, address, bytes32, string calldata, uint64, uint64, uint256, uint16, uint64)
        external
        override
        returns (bytes4)
    {
        sideEffect++;
        revert HalfwayFailure();
    }
}

/// @notice Test successor that tries to reenter the registry during `onExported`.
contract ReentrantSuccessorV5 is ISharedNameSuccessor {
    ISharedNameRegistryV5 public immutable target;
    uint8 public mode; // 1=exportToken, 2=renew, 3=setRecord, 4=withdraw
    address public payee;
    bool public attempted;
    bytes public revertData;

    constructor(ISharedNameRegistryV5 target_, address payee_) {
        target = target_;
        payee = payee_;
    }

    function setMode(uint8 mode_) external {
        mode = mode_;
        attempted = false;
        revertData = "";
    }

    function onExported(
        uint256 tokenId,
        address,
        bytes32,
        string calldata,
        uint64,
        uint64 expiry,
        uint256,
        uint16,
        uint64
    ) external override returns (bytes4) {
        if (!attempted && mode != 0) {
            attempted = true;
            if (mode == 1) {
                try target.exportToken(tokenId) {}
                catch (bytes memory err) {
                    revertData = err;
                }
            } else if (mode == 2) {
                try target.renew(tokenId, 1, expiry, type(uint256).max, block.timestamp) {}
                catch (bytes memory err) {
                    revertData = err;
                }
            } else if (mode == 3) {
                try target.setRecord(tokenId, bytes32(uint256(1)), hex"cafe") {}
                catch (bytes memory err) {
                    revertData = err;
                }
            } else if (mode == 4) {
                try target.withdraw(payee) {}
                catch (bytes memory err) {
                    revertData = err;
                }
            }
        }
        return ISharedNameSuccessor.onExported.selector;
    }
}
