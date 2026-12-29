// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC165} from "@openzeppelin/contracts/interfaces/IERC165.sol";
import {IERC2981} from "@openzeppelin/contracts/interfaces/IERC2981.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {NameLabel} from "./NameLabel.sol";
import {SharedNameKeysV5} from "./SharedNameKeysV5.sol";
import {SharedNameMetadataV5} from "./SharedNameMetadataV5.sol";
import {ISharedNameRegistryV5} from "./interfaces/ISharedNameRegistryV5.sol";
import {ISharedNameSuccessor} from "./interfaces/ISharedNameSuccessor.sol";

/// @notice Immutable MegaETH shared registry (version 5). See docs/shared-name-scope-v5.md.
/// Sale policy and pull-withdrawal properties derive from this repository's
/// protocol-2 SLDRegistry; its deployed source and terms remain unchanged.
contract SharedNameRegistryV5 is IERC4906, ERC721, EIP712, ReentrancyGuardTransient, ISharedNameRegistryV5 {
    using SafeERC20 for IERC20;

    bytes4 private constant ERC4906_INTERFACE_ID = bytes4(0x49064906);

    uint16 public constant override PROTOCOL_VERSION = 5;
    uint256 public constant YEAR = 365 days;
    uint256 public constant GRACE = 30 days;
    uint256 public constant MAX_PURCHASE_YEARS = 5;
    uint256 public constant MAX_RENEWAL_YEARS = 5;
    uint256 public constant MAX_REMAINING = 3650 days;
    uint256 public constant MAX_RECORD_BYTES = 1024;
    uint256 public constant MAX_AUTHORITY_LIFETIME = 30 days;
    uint256 public constant MAX_ATTESTATION_SUBMIT_WINDOW = 1 days;
    uint256 public constant TIMELOCK_DELAY = 7 days;
    uint256 public constant MAX_GRANT_LIFETIME = 15 minutes;
    uint256 public constant NOT_FOR_SALE = type(uint256).max;
    uint256 public constant MAX_LENGTH_TIERS = 10;
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant MAX_SELL_PRICE = MAX_PURCHASE_YEARS * uint256(type(uint128).max);
    uint8 public constant MAX_CHECKERS = 32;

    bytes32 public constant CLAIM_TYPEHASH = keccak256(
        "FreeClaim(bytes32 requestId,bytes32 communityId,bytes32 namespaceId,string label,address recipient,uint64 generation,uint64 authorityRevision,uint64 policyRevision,uint64 scopeRevision,bytes32 scopeAuthorizationHash,uint64 issuedAt,uint64 deadline,uint8 years_,uint256 maxCost)"
    );
    bytes32 public constant SCOPE_AUTHORIZATION_TYPEHASH = keccak256(
        "ScopeAuthorization(bytes32 namespaceId,bytes32 communityId,bytes32 installationId,address controller,bytes32 namespaceAuthorizationHash,uint64 namespaceAuthorizationRevision,bytes32 evidenceHash)"
    );
    bytes32 public constant ATTESTATION_TYPEHASH = keccak256(
        "NamespaceAttestation(uint8 action,bytes32 namespaceId,address controller,bytes32 authorizationHash,bytes32 evidenceHash,uint64 observedAt,uint64 validUntil,uint64 submitBy,uint64 checkerEpoch,uint64 expectedRevision)"
    );

    struct TokenState {
        bytes32 namespaceId;
        bytes32 nameKey;
        uint64 generation;
        uint64 expiry;
        uint16 royaltyBps;
        bool exported;
        uint256 annualRenewalPrice;
    }

    struct PremiumPrice {
        uint256 primaryPrice;
        uint128 annualRenewalPrice;
        bool set;
    }

    address public admin;
    address public pendingAdmin;
    address public treasury;
    address public immutable override paymentToken;

    uint16 public override defaultPirateFeeBps;
    uint8 public override checkerThreshold;
    uint64 public override checkerEpoch;
    uint8 private _pendingLowerThreshold;
    uint64 private _pendingLowerThresholdReadyAt;
    address[] private _checkerList;
    mapping(address => bool) private _isChecker;
    mapping(address => uint64) private _pendingCheckerAdd;

    uint256 private _pirateOwed;
    uint256 private _totalPayeeOwed;
    mapping(address => uint256) private _owed;

    mapping(bytes32 => Authority) private _authorities;
    mapping(bytes32 => SuccessorState) private _successors;
    mapping(bytes32 => SaleConfig) private _saleConfigs;
    mapping(bytes32 => PriceTier[]) private _lengthPrices;
    mapping(bytes32 => Policy) private _policies;
    mapping(bytes32 => mapping(bytes32 => Scope)) private _scopes;
    mapping(bytes32 => PremiumPrice) private _premiumPrices;
    mapping(bytes32 => address) private _reservations;
    // Pending voluntary operator handover (proposed by the current operator).
    mapping(bytes32 => address) private _pendingOperators;
    // Bumped on rebind or retiring operator replacement so per-label premium
    // prices, reservations and allowed sellers written by the prior operator stop applying.
    mapping(bytes32 => uint64) private _overrideEpochs;
    mapping(bytes32 => mapping(uint64 => mapping(address => bool))) private _sellers;
    mapping(bytes32 => uint64) private _generations;
    mapping(uint256 => TokenState) private _tokens;
    mapping(uint256 => string) private _labels;
    mapping(uint256 => address) private _managers;
    mapping(uint256 => uint64) private _recordVersions;
    mapping(uint256 => mapping(uint64 => mapping(bytes32 => bytes))) private _records;
    mapping(bytes32 => mapping(bytes32 => mapping(bytes32 => ClaimReceipt))) private _receipts;

    modifier onlyAdmin() {
        if (msg.sender != admin) revert Unauthorized();
        _;
    }

    modifier onlyController(bytes32 namespaceId) {
        Authority storage a = _authority(namespaceId);
        if (msg.sender != a.controller) revert Unauthorized();
        _;
    }

    modifier onlyLiveController(bytes32 namespaceId) {
        Authority storage a = _authority(namespaceId);
        if (msg.sender != a.controller) revert Unauthorized();
        if (block.timestamp >= a.validUntil) revert AuthorityUnavailable();
        _;
    }

    modifier onlyOperator(bytes32 namespaceId) {
        _authority(namespaceId);
        address op = _saleConfigs[namespaceId].operator;
        if (op == address(0) || msg.sender != op) revert Unauthorized();
        _;
    }

    modifier onlyLiveOperator(bytes32 namespaceId) {
        Authority storage a = _authority(namespaceId);
        address op = _saleConfigs[namespaceId].operator;
        if (op == address(0) || msg.sender != op) revert Unauthorized();
        if (block.timestamp >= a.validUntil) revert AuthorityUnavailable();
        _;
    }

    constructor(
        address admin_,
        address paymentToken_,
        address treasury_,
        address[] memory initialCheckers_,
        uint8 initialThreshold_
    ) ERC721("Community Names", "NAMES") EIP712("Community Names", "5") {
        if (block.chainid != 4326 && block.chainid != 6343 && block.chainid != 31337) {
            revert UnsupportedChain();
        }
        uint256 count = initialCheckers_.length;
        if (
            admin_ == address(0) || paymentToken_.code.length == 0 || count == 0 || count > MAX_CHECKERS
                || initialThreshold_ == 0 || initialThreshold_ > count
        ) {
            revert InvalidConfiguration();
        }
        admin = admin_;
        paymentToken = paymentToken_;
        _setTreasury(treasury_);
        checkerEpoch = 1;
        checkerThreshold = initialThreshold_;
        for (uint256 i; i < count; ++i) {
            address c = initialCheckers_[i];
            if (c == address(0) || _isChecker[c]) revert InvalidConfiguration();
            _isChecker[c] = true;
            _checkerList.push(c);
            emit CheckerAdded(c, 1);
        }
        emit CheckerThresholdChanged(initialThreshold_, 1);
        emit AdminTransferred(address(0), admin_);
    }

    function visibleLength(string calldata label) public pure returns (uint256) {
        return NameLabel.visibleLength(bytes(label));
    }

    function namespaceIdFor(string memory tld) public pure returns (bytes32) {
        return SharedNameKeysV5.namespaceIdFor(tld);
    }

    // These are the fixed constructor values. Preserve the public metadata
    // surface without carrying generic string/URI construction into runtime.
    function name() public pure override returns (string memory) {
        return "Community Names";
    }

    function symbol() public pure override returns (string memory) {
        return "NAMES";
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        TokenState storage t = _tokens[tokenId];
        return
            SharedNameMetadataV5.render(_labels[tokenId], _authorities[t.namespaceId].tld, t.expiry, _status(tokenId));
    }

    function supportsInterface(bytes4 interfaceId) public view override(ERC721, IERC165) returns (bool) {
        return interfaceId == ERC4906_INTERFACE_ID || interfaceId == type(IERC2981).interfaceId
            || super.supportsInterface(interfaceId);
    }

    function royaltyInfo(uint256 tokenId, uint256 salePrice)
        external
        view
        override
        returns (address receiver, uint256 royaltyAmount)
    {
        Status state = _status(tokenId);
        if (state != Status.Active && state != Status.Grace) return (address(0), 0);
        TokenState storage t = _tokens[tokenId];
        uint16 bps = t.royaltyBps;
        if (bps == 0) return (address(0), 0);
        return (_saleConfigs[t.namespaceId].payee, Math.mulDiv(salePrice, bps, BPS_DENOMINATOR));
    }

    function eip712Domain()
        public
        view
        override
        returns (
            bytes1 fields,
            string memory name_,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            bytes32 salt,
            uint256[] memory extensions
        )
    {
        return (hex"0f", "Community Names", "5", block.chainid, address(this), bytes32(0), new uint256[](0));
    }

    function nameKeyFor(bytes32 namespaceId, string memory label) public pure returns (bytes32) {
        return SharedNameKeysV5.nameKeyFor(namespaceId, label);
    }

    function tokenIdFor(bytes32 nameKey, uint64 generation) public pure returns (uint256) {
        return SharedNameKeysV5.tokenIdFor(nameKey, generation);
    }

    // ---------------------------------------------------------------------
    // Residual platform governance (checkers, fee defaults/discounts, treasury)
    // ---------------------------------------------------------------------

    function checkers() external view returns (address[] memory) {
        return _checkerList;
    }

    function isChecker(address checker) external view returns (bool) {
        return _isChecker[checker];
    }

    function pendingCheckerAdd(address checker) external view returns (uint64) {
        return _pendingCheckerAdd[checker];
    }

    function pendingLowerThreshold() external view returns (uint8 threshold, uint64 readyAt) {
        return (_pendingLowerThreshold, _pendingLowerThresholdReadyAt);
    }

    /// @notice Immediately removes a checker and advances `checkerEpoch`,
    /// invalidating all outstanding unsubmitted attestations. Refuses if the
    /// remaining count would drop below `checkerThreshold`.
    function removeChecker(address checker) external onlyAdmin {
        if (!_isChecker[checker] || _checkerList.length - 1 < checkerThreshold) {
            revert InvalidConfiguration();
        }
        _isChecker[checker] = false;
        uint256 len = _checkerList.length;
        for (uint256 i; i < len; ++i) {
            if (_checkerList[i] == checker) {
                _checkerList[i] = _checkerList[len - 1];
                _checkerList.pop();
                break;
            }
        }
        uint64 epoch = ++checkerEpoch;
        emit CheckerRemoved(checker, epoch);
    }

    /// @notice Immediately raises the checker threshold (stricter security),
    /// clearing any pending threshold lowering and advancing `checkerEpoch`.
    function raiseCheckerThreshold(uint8 newThreshold) external onlyAdmin {
        if (newThreshold <= checkerThreshold || newThreshold > _checkerList.length) {
            revert InvalidConfiguration();
        }
        checkerThreshold = newThreshold;
        _clearPendingLowerThreshold();
        uint64 epoch = ++checkerEpoch;
        emit CheckerThresholdChanged(newThreshold, epoch);
    }

    function proposeAddChecker(address checker) external onlyAdmin {
        if (
            checker == address(0) || _isChecker[checker] || _pendingCheckerAdd[checker] != 0
                || _checkerList.length >= MAX_CHECKERS
        ) {
            revert InvalidConfiguration();
        }
        uint64 readyAt = uint64(block.timestamp + TIMELOCK_DELAY);
        _pendingCheckerAdd[checker] = readyAt;
        emit CheckerAddProposed(checker, readyAt);
    }

    function cancelAddChecker(address checker) external onlyAdmin {
        if (_pendingCheckerAdd[checker] == 0) revert InvalidConfiguration();
        delete _pendingCheckerAdd[checker];
        emit CheckerAddCancelled(checker);
    }

    function executeAddChecker(address checker) external onlyAdmin {
        uint64 readyAt = _pendingCheckerAdd[checker];
        if (readyAt == 0 || _isChecker[checker] || _checkerList.length >= MAX_CHECKERS) {
            revert InvalidConfiguration();
        }
        if (block.timestamp < readyAt) revert TimelockActive(readyAt);
        delete _pendingCheckerAdd[checker];
        _isChecker[checker] = true;
        _checkerList.push(checker);
        uint64 epoch = ++checkerEpoch;
        emit CheckerAdded(checker, epoch);
    }

    function proposeLowerThreshold(uint8 newThreshold) external onlyAdmin {
        if (newThreshold == 0 || newThreshold >= checkerThreshold) revert InvalidConfiguration();
        uint64 readyAt = uint64(block.timestamp + TIMELOCK_DELAY);
        _pendingLowerThreshold = newThreshold;
        _pendingLowerThresholdReadyAt = readyAt;
        emit CheckerThresholdLowerProposed(newThreshold, readyAt);
    }

    function cancelLowerThreshold() external onlyAdmin {
        if (_pendingLowerThreshold == 0) revert InvalidConfiguration();
        _clearPendingLowerThreshold();
    }

    function executeLowerThreshold() external onlyAdmin {
        uint8 nextThreshold = _pendingLowerThreshold;
        uint64 readyAt = _pendingLowerThresholdReadyAt;
        if (nextThreshold == 0 || nextThreshold >= checkerThreshold || nextThreshold > _checkerList.length) {
            revert InvalidConfiguration();
        }
        if (block.timestamp < readyAt) revert TimelockActive(readyAt);
        _pendingLowerThreshold = 0;
        _pendingLowerThresholdReadyAt = 0;
        checkerThreshold = nextThreshold;
        uint64 epoch = ++checkerEpoch;
        emit CheckerThresholdChanged(nextThreshold, epoch);
    }

    function _clearPendingLowerThreshold() private {
        uint8 pending = _pendingLowerThreshold;
        if (pending != 0) {
            _pendingLowerThreshold = 0;
            _pendingLowerThresholdReadyAt = 0;
            emit CheckerThresholdLowerCancelled(pending);
        }
    }

    function setDefaultPirateFeeBps(uint16 newDefaultFeeBps) external onlyAdmin {
        if (newDefaultFeeBps > BPS_DENOMINATOR) revert InvalidConfiguration();
        defaultPirateFeeBps = newDefaultFeeBps;
        emit DefaultPirateFeeBpsChanged(newDefaultFeeBps);
    }

    function setPirateFeeBps(bytes32 namespaceId, uint16 newFeeBps) external onlyAdmin {
        _authority(namespaceId);
        SaleConfig storage sc = _saleConfigs[namespaceId];
        if (newFeeBps >= sc.pirateFeeBps) revert InvalidConfiguration();
        sc.pirateFeeBps = newFeeBps;
        emit PirateFeeBpsChanged(namespaceId, newFeeBps);
    }

    function transferAdmin(address newAdmin) external onlyAdmin {
        if (newAdmin == address(0)) revert InvalidConfiguration();
        pendingAdmin = newAdmin;
        emit AdminTransferStarted(newAdmin);
    }

    function acceptAdmin() external {
        if (msg.sender != pendingAdmin) revert Unauthorized();
        address old = admin;
        admin = msg.sender;
        pendingAdmin = address(0);
        emit AdminTransferred(old, msg.sender);
    }

    /// @notice Pays all owed platform funds and surplus to the current treasury
    /// before switching `treasury` to `treasury_`.
    function setTreasury(address treasury_) external onlyAdmin nonReentrant {
        if (treasury_ == address(0) || treasury_ == address(this)) revert InvalidConfiguration();
        _sweep();
        _setTreasury(treasury_);
    }

    // ---------------------------------------------------------------------
    // Permissionless checker-attested namespace lifecycle
    // ---------------------------------------------------------------------

    function attestationHash(NamespaceAttestation calldata att) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    ATTESTATION_TYPEHASH,
                    uint8(att.action),
                    att.namespaceId,
                    att.controller,
                    att.authorizationHash,
                    att.evidenceHash,
                    att.observedAt,
                    att.validUntil,
                    att.submitBy,
                    att.checkerEpoch,
                    att.expectedRevision
                )
            )
        );
    }

    /// @notice Opens a TLD permissionlessly in one transaction when called by
    /// the checker-attested controller. Writes policy, tiers, overrides,
    /// reservations and optional initial scope before enabling issuance/sales.
    function openNamespace(
        string calldata tld,
        NamespaceAttestation calldata att,
        bytes[] calldata checkerSigs,
        OpenConfig calldata config
    ) external returns (bytes32 namespaceId) {
        namespaceId = namespaceIdFor(tld);
        if (bytes(_authorities[namespaceId].tld).length != 0) revert NamespaceAlreadyExists();
        if (
            att.namespaceId != namespaceId || att.controller == address(0) || att.authorizationHash == bytes32(0)
                || att.expectedRevision != 0
        ) {
            revert InvalidAttestation();
        }
        if (msg.sender != att.controller) revert Unauthorized();
        _verifyAttestation(att, AttestationAction.Open, checkerSigs);
        _validateObservationWindow(att.observedAt, att.validUntil, MAX_AUTHORITY_LIFETIME);

        _applyOpenConfig(namespaceId, tld, att, config);
    }

    function _applyOpenConfig(
        bytes32 namespaceId,
        string calldata tld,
        NamespaceAttestation calldata att,
        OpenConfig calldata config
    ) private {
        uint16 feeBps = defaultPirateFeeBps;
        if (feeBps > config.maxPirateFeeBps) revert FeeAboveMax(feeBps, config.maxPirateFeeBps);
        if (
            config.payee == address(0) || config.payee == address(this) || config.royaltyBps > BPS_DENOMINATOR
                || config.minFreeLabelLength == 0 || config.minFreeLabelLength > 63
                || (!config.issuanceEnabled && (config.salesEnabled || config.enableScope))
        ) {
            revert InvalidConfiguration();
        }

        Authority storage a = _authorities[namespaceId];
        a.tld = tld;
        a.controller = att.controller;
        a.authorizationHash = att.authorizationHash;
        a.evidenceHash = att.evidenceHash;
        a.observedAt = att.observedAt;
        a.validUntil = att.validUntil;
        a.revision = 1;
        a.bindingRevision = 1;
        a.freshnessVersion = 1;
        a.paused = false;

        SaleConfig storage sc = _saleConfigs[namespaceId];
        sc.operator = config.operator;
        sc.payee = config.payee;
        sc.pirateFeeBps = feeBps;
        sc.royaltyBps = config.royaltyBps;

        Policy storage p = _policies[namespaceId];
        p.totalClaimLimit = config.totalClaimLimit;
        p.minFreeLabelLength = config.minFreeLabelLength;
        p.configured = true;
        p.revision = 1;

        emit NamespaceOpened(namespaceId, tld, att.controller, config.operator, config.payee, feeBps, config.royaltyBps);
        emit PolicyConfigured(namespaceId, config.totalClaimLimit, config.minFreeLabelLength, 1);
        _writeLengthPrices(namespaceId, config.lengthPrices, 1);
        if (config.premiumPrices.length != 0) {
            _writePremiumPrices(namespaceId, config.premiumPrices, 1);
        }
        if (config.reservations.length != 0) {
            _writeInitialReservations(namespaceId, config.reservations, 1);
        }
        if (config.royaltyBps != 0) {
            emit RoyaltyBpsSet(namespaceId, config.royaltyBps, 1);
        }

        if (config.issuanceEnabled) {
            a.issuanceEnabled = true;
            a.opened = true;
            if (config.enableScope) {
                if (config.initialScope.authorization.namespaceId != namespaceId) {
                    revert InvalidConfiguration();
                }
                _authorizeScope(
                    config.initialScope.authorization,
                    config.initialScope.submitter,
                    config.initialScope.grantSigner,
                    config.initialScope.totalClaimLimit,
                    0
                );
            }
            if (config.salesEnabled) {
                sc.salesEnabled = true;
                emit SalesEnabledSet(namespaceId, true, 1);
            }
        }
        _emitAuthority(namespaceId, a);
    }

    /// @notice Permissionless freshness refresh on the same non-paused binding
    /// (including while local issuance is off or after a 30-day lapse). Changes
    /// only freshness; never switches issuance on, never bumps `revision` or
    /// `bindingRevision`, and never blocks a newer rebind.
    function refreshNamespace(NamespaceAttestation calldata att, bytes[] calldata checkerSigs) external {
        Authority storage a = _authority(att.namespaceId);
        if (att.expectedRevision != a.bindingRevision) revert RevisionMismatch();
        if (a.paused) revert AuthorityUnavailable();
        if (
            att.controller != a.controller || att.authorizationHash != a.authorizationHash
                || att.observedAt <= a.observedAt || att.validUntil < a.validUntil
        ) {
            revert InvalidAttestation();
        }
        _verifyAttestation(att, AttestationAction.Refresh, checkerSigs);
        _validateObservationWindow(att.observedAt, att.validUntil, MAX_AUTHORITY_LIFETIME);

        a.evidenceHash = att.evidenceHash;
        a.observedAt = att.observedAt;
        a.validUntil = att.validUntil;
        a.freshnessVersion++;
        _emitAuthority(att.namespaceId, a);
    }

    /// @notice Permissionless pause when checkers attest that Handshake control
    /// or the TXT binding was lost. Stops new issuance, refreshes and privileged
    /// TLD writes immediately; never affects existing holders or withdrawals.
    function pauseNamespace(NamespaceAttestation calldata att, bytes[] calldata checkerSigs) external {
        Authority storage a = _authority(att.namespaceId);
        if (att.expectedRevision != a.bindingRevision) revert RevisionMismatch();
        if (
            att.controller != address(0) || att.authorizationHash != a.authorizationHash || att.validUntil != 0
                || att.observedAt <= a.observedAt
        ) {
            revert InvalidAttestation();
        }
        _verifyAttestation(att, AttestationAction.Pause, checkerSigs);

        a.evidenceHash = att.evidenceHash;
        a.observedAt = att.observedAt;
        a.validUntil = att.observedAt;
        a.issuanceEnabled = false;
        a.paused = true;
        a.revision++;
        a.bindingRevision++;
        a.freshnessVersion++;
        emit NamespacePaused(att.namespaceId, att.evidenceHash, att.observedAt, a.revision);
        _emitAuthority(att.namespaceId, a);
    }

    /// @notice Transfers TLD control to a checker-attested controller directly.
    /// Retires every setting of the prior owner (prices, own prices,
    /// reservations, sellers, operator, pending handover, pending successor,
    /// scopes, royalty, sales and issuance) while preserving existing holders,
    /// active successors, lifetime claim counts and earned balances.
    function rebindNamespace(
        NamespaceAttestation calldata att,
        bytes[] calldata checkerSigs,
        address newOperator,
        address newPayee,
        uint256 resetAnnualRenewalPrice
    ) external {
        Authority storage a = _authority(att.namespaceId);
        if (att.expectedRevision != a.bindingRevision) revert RevisionMismatch();
        if (att.controller == address(0) || att.authorizationHash == bytes32(0) || att.observedAt <= a.observedAt) {
            revert InvalidAttestation();
        }
        if (msg.sender != att.controller) revert Unauthorized();
        if (newPayee == address(0) || newPayee == address(this) || resetAnnualRenewalPrice > type(uint128).max) {
            revert InvalidConfiguration();
        }
        _verifyAttestation(att, AttestationAction.Rebind, checkerSigs);
        _validateObservationWindow(att.observedAt, att.validUntil, MAX_AUTHORITY_LIFETIME);

        _clearPendingSuccessor(att.namespaceId);
        (, uint64 policyRev) = _retireOperatorPolicy(att.namespaceId, newOperator, newPayee, resetAnnualRenewalPrice);
        Policy storage p = _policies[att.namespaceId];
        p.totalClaimLimit = p.totalClaims;
        p.minFreeLabelLength = 0;
        p.configured = false;
        emit PolicyConfigured(att.namespaceId, p.totalClaims, 0, policyRev);

        a.controller = att.controller;
        a.authorizationHash = att.authorizationHash;
        a.evidenceHash = att.evidenceHash;
        a.observedAt = att.observedAt;
        a.validUntil = att.validUntil;
        a.issuanceEnabled = false;
        a.paused = false;
        a.revision++;
        a.bindingRevision++;
        a.freshnessVersion++;
        emit NamespaceRebound(att.namespaceId, att.controller, att.authorizationHash, a.revision);
        _emitAuthority(att.namespaceId, a);
    }

    // ---------------------------------------------------------------------
    // TLD controller administration
    // ---------------------------------------------------------------------

    function setNamespaceIssuance(bytes32 namespaceId, bool enabled) external onlyController(namespaceId) {
        Authority storage a = _authorities[namespaceId];
        if (enabled && block.timestamp >= a.validUntil) revert AuthorityUnavailable();
        if (enabled && !a.opened) a.opened = true;
        if (enabled != a.issuanceEnabled) {
            a.issuanceEnabled = enabled;
            a.revision++;
        }
        _emitAuthority(namespaceId, a);
    }

    /// @notice Controller replaces (or clears) the namespace operator.
    /// Always clears any pending voluntary handover, switches sales off, sets
    /// the payee to `newPayee` and bumps the policy revision.
    /// When `retireOperatorPolicy` is true, length tiers return to
    /// `[(NOT_FOR_SALE, resetAnnualRenewalPrice)]`, royalty resets to 0, and
    /// prior per-label prices, reservations and sellers stop applying.
    /// When false, the existing price book, royalty, reservations and sellers
    /// stay live and `resetAnnualRenewalPrice` must be 0.
    function setNamespaceOperator(
        bytes32 namespaceId,
        address newOperator,
        address newPayee,
        uint256 resetAnnualRenewalPrice,
        bool retireOperatorPolicy
    ) external onlyLiveController(namespaceId) {
        if (
            newPayee == address(0) || newPayee == address(this) || resetAnnualRenewalPrice > type(uint128).max
                || (!retireOperatorPolicy && resetAnnualRenewalPrice != 0)
        ) {
            revert InvalidConfiguration();
        }
        uint64 epoch;
        uint64 revision;
        if (retireOperatorPolicy) {
            (epoch, revision) = _retireOperatorPolicy(namespaceId, newOperator, newPayee, resetAnnualRenewalPrice);
        } else {
            SaleConfig storage sc = _saleConfigs[namespaceId];
            _clearPendingOperator(namespaceId);
            sc.operator = newOperator;
            sc.salesEnabled = false;
            sc.payee = newPayee;
            epoch = _overrideEpochs[namespaceId];
            revision = ++_policies[namespaceId].revision;
            emit NamespaceOperatorSet(namespaceId, newOperator);
            emit SalesEnabledSet(namespaceId, false, revision);
            emit NamespacePayeeSet(namespaceId, newPayee);
        }
        emit NamespaceOperatorReplaced(
            namespaceId, newOperator, newPayee, resetAnnualRenewalPrice, retireOperatorPolicy, epoch, revision
        );
    }

    function _retireOperatorPolicy(
        bytes32 namespaceId,
        address newOperator,
        address newPayee,
        uint256 resetAnnualRenewalPrice
    ) private returns (uint64 epoch, uint64 revision) {
        SaleConfig storage sc = _saleConfigs[namespaceId];
        _clearPendingOperator(namespaceId);
        sc.operator = newOperator;
        sc.salesEnabled = false;
        sc.payee = newPayee;
        uint16 oldRoyalty = sc.royaltyBps;
        sc.royaltyBps = 0;

        revision = ++_policies[namespaceId].revision;
        epoch = ++_overrideEpochs[namespaceId];
        delete _lengthPrices[namespaceId];
        PriceTier memory resetTier = PriceTier(NOT_FOR_SALE, resetAnnualRenewalPrice);
        _lengthPrices[namespaceId].push(resetTier);

        PriceTier[] memory resetTiers = new PriceTier[](1);
        resetTiers[0] = resetTier;
        emit LengthPricesChanged(namespaceId, resetTiers, revision);
        if (oldRoyalty != 0) {
            emit RoyaltyBpsSet(namespaceId, 0, revision);
        }
        emit NamespaceOperatorSet(namespaceId, newOperator);
        emit SalesEnabledSet(namespaceId, false, revision);
        emit NamespacePayeeSet(namespaceId, newPayee);
    }

    /// @notice The current operator starts a two-step handover to a new key.
    function proposeNamespaceOperator(bytes32 namespaceId, address newOperator) external onlyLiveOperator(namespaceId) {
        if (newOperator == address(0) || newOperator == msg.sender) revert InvalidConfiguration();
        _pendingOperators[namespaceId] = newOperator;
        emit NamespaceOperatorProposed(namespaceId, msg.sender, newOperator);
    }

    /// @notice The proposed address takes over the operator role while authority is fresh.
    function acceptNamespaceOperator(bytes32 namespaceId) external {
        Authority storage a = _authority(namespaceId);
        address pending = _pendingOperators[namespaceId];
        if (pending == address(0) || msg.sender != pending) revert Unauthorized();
        if (block.timestamp >= a.validUntil) revert AuthorityUnavailable();
        delete _pendingOperators[namespaceId];
        address previous = _saleConfigs[namespaceId].operator;
        _saleConfigs[namespaceId].operator = pending;
        emit NamespaceOperatorSet(namespaceId, pending);
        emit NamespaceOperatorHandoverAccepted(namespaceId, previous, pending);
    }

    /// @notice The current operator or TLD controller withdraws a pending handover.
    function cancelNamespaceOperatorProposal(bytes32 namespaceId) external {
        Authority storage a = _authority(namespaceId);
        address op = _saleConfigs[namespaceId].operator;
        if (msg.sender != a.controller && (op == address(0) || msg.sender != op)) revert Unauthorized();
        if (_pendingOperators[namespaceId] == address(0)) revert InvalidConfiguration();
        _clearPendingOperator(namespaceId);
    }

    function pendingNamespaceOperator(bytes32 namespaceId) external view returns (address) {
        _authority(namespaceId);
        return _pendingOperators[namespaceId];
    }

    function _clearPendingOperator(bytes32 namespaceId) private {
        address pending = _pendingOperators[namespaceId];
        if (pending != address(0)) {
            delete _pendingOperators[namespaceId];
            emit NamespaceOperatorProposalCleared(namespaceId, pending);
        }
    }

    function configurePolicy(bytes32 namespaceId, uint64 totalClaimLimit, uint8 minFreeLabelLength)
        external
        onlyLiveController(namespaceId)
    {
        Policy storage p = _policies[namespaceId];
        if (totalClaimLimit < p.totalClaims || minFreeLabelLength == 0 || minFreeLabelLength > 63) {
            revert InvalidConfiguration();
        }
        p.totalClaimLimit = totalClaimLimit;
        p.minFreeLabelLength = minFreeLabelLength;
        p.configured = true;
        p.revision++;
        emit PolicyConfigured(namespaceId, totalClaimLimit, minFreeLabelLength, p.revision);
    }

    function scopeAuthorizationHash(ScopeAuthorization calldata authorization) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(SCOPE_AUTHORIZATION_TYPEHASH, authorization)));
    }

    function authorizeScope(
        ScopeAuthorization calldata authorization,
        address submitter,
        address grantSigner,
        uint64 totalClaimLimit,
        uint64 expectedRevision
    ) external onlyLiveController(authorization.namespaceId) {
        _authorizeScope(authorization, submitter, grantSigner, totalClaimLimit, expectedRevision);
    }

    function _authorizeScope(
        ScopeAuthorization calldata authorization,
        address submitter,
        address grantSigner,
        uint64 totalClaimLimit,
        uint64 expectedRevision
    ) private {
        Authority storage a = _authorities[authorization.namespaceId];
        if (!a.issuanceEnabled || block.timestamp >= a.validUntil) revert AuthorityUnavailable();
        if (
            authorization.communityId == bytes32(0) || authorization.installationId == bytes32(0)
                || authorization.controller == address(0) || authorization.evidenceHash == bytes32(0)
                || authorization.namespaceAuthorizationHash == bytes32(0)
                || authorization.namespaceAuthorizationHash != a.authorizationHash
                || authorization.namespaceAuthorizationRevision != a.revision
                || !_policies[authorization.namespaceId].configured
        ) revert InvalidConfiguration();

        Scope storage s = _scopes[authorization.namespaceId][authorization.communityId];
        if (s.revision != expectedRevision) revert RevisionMismatch();
        if (
            submitter == address(0) || grantSigner == address(0) || submitter == grantSigner || totalClaimLimit == 0
                || totalClaimLimit < s.totalClaims
        ) revert InvalidConfiguration();

        s.submitter = submitter;
        s.grantSigner = grantSigner;
        s.totalClaimLimit = totalClaimLimit;
        s.enabled = true;
        s.authorizationHash = scopeAuthorizationHash(authorization);
        s.namespaceAuthorizationHash = authorization.namespaceAuthorizationHash;
        s.namespaceAuthorizationRevision = authorization.namespaceAuthorizationRevision;
        s.revision++;
        emit ScopeAuthorized(
            authorization.namespaceId,
            authorization.communityId,
            s.authorizationHash,
            authorization,
            submitter,
            grantSigner,
            totalClaimLimit,
            s.revision
        );
    }

    function revokeScope(bytes32 namespaceId, bytes32 communityId, uint64 expectedRevision)
        external
        onlyController(namespaceId)
    {
        Scope storage s = _scopes[namespaceId][communityId];
        if (s.revision != expectedRevision) revert RevisionMismatch();
        if (!s.enabled) revert ScopeUnavailable();
        s.enabled = false;
        s.revision++;
        emit ScopeRevoked(namespaceId, communityId, s.authorizationHash, s.revision);
    }

    // ---------------------------------------------------------------------
    // Per-TLD successor cutover and holder-only voluntary token export
    // ---------------------------------------------------------------------

    function proposeSuccessor(bytes32 namespaceId, address successor_) external onlyLiveController(namespaceId) {
        SuccessorState storage s = _successors[namespaceId];
        if (s.active != address(0)) revert SuccessorAlreadyActive();
        if (successor_ == address(0) || successor_ == address(this) || successor_.code.length == 0) {
            revert InvalidConfiguration();
        }
        uint64 activateAfter = uint64(block.timestamp + TIMELOCK_DELAY);
        s.pending = successor_;
        s.activateAfter = activateAfter;
        emit SuccessorProposed(namespaceId, successor_, activateAfter);
    }

    function cancelSuccessor(bytes32 namespaceId) external onlyController(namespaceId) {
        if (_successors[namespaceId].pending == address(0)) revert InvalidConfiguration();
        _clearPendingSuccessor(namespaceId);
    }

    /// @notice Permanently activates the proposed successor for this TLD after
    /// the 7-day notice period. Stops new issuance on this contract only; never
    /// freezes renewals, transfers, records or withdrawals.
    function activateSuccessor(bytes32 namespaceId) external onlyLiveController(namespaceId) {
        SuccessorState storage s = _successors[namespaceId];
        if (s.active != address(0)) revert SuccessorAlreadyActive();
        address dest = s.pending;
        if (dest == address(0) || dest.code.length == 0) revert InvalidConfiguration();
        if (block.timestamp < s.activateAfter) revert TimelockActive(s.activateAfter);
        s.active = dest;
        s.pending = address(0);
        s.activateAfter = 0;
        emit SuccessorActivated(namespaceId, dest);
    }

    function _clearPendingSuccessor(bytes32 namespaceId) private {
        SuccessorState storage s = _successors[namespaceId];
        address pending = s.pending;
        if (pending != address(0)) {
            s.pending = address(0);
            s.activateAfter = 0;
            emit SuccessorProposalCleared(namespaceId, pending);
        }
    }

    /// @notice Voluntary holder-only export of an Active or Grace token to the
    /// TLD's active successor. Reverts completely if the successor does not
    /// return `ISharedNameSuccessor.onExported.selector`. Records stay readable.
    function exportToken(uint256 tokenId) external nonReentrant {
        Status state = _status(tokenId);
        if (state != Status.Active && state != Status.Grace) revert NotExportable(state);
        address holder = _ownerOf(tokenId);
        if (msg.sender != holder) revert Unauthorized();
        TokenState storage t = _tokens[tokenId];
        address dest = _successors[t.namespaceId].active;
        if (dest == address(0) || dest.code.length == 0) revert SuccessorUnavailable();

        t.exported = true;
        uint64 recVer = _recordVersions[tokenId];
        _burn(tokenId);
        emit TokenExported(tokenId, t.namespaceId, dest, holder, recVer);

        bytes4 magic = ISharedNameSuccessor(dest)
            .onExported(
                tokenId,
                holder,
                t.namespaceId,
                _labels[tokenId],
                t.generation,
                t.expiry,
                t.annualRenewalPrice,
                t.royaltyBps,
                recVer
            );
        if (magic != ISharedNameSuccessor.onExported.selector) revert ExportFailed();
    }

    // ---------------------------------------------------------------------
    // Namespace operator sale-policy powers
    // ---------------------------------------------------------------------

    function setLengthPrices(bytes32 namespaceId, PriceTier[] calldata prices) external onlyLiveOperator(namespaceId) {
        uint64 revision = ++_policies[namespaceId].revision;
        _writeLengthPrices(namespaceId, prices, revision);
    }

    function setPremiumPrices(bytes32 namespaceId, LabelPrice[] calldata entries)
        external
        onlyLiveOperator(namespaceId)
    {
        if (entries.length == 0) revert LengthMismatch();
        uint64 revision = ++_policies[namespaceId].revision;
        _writePremiumPrices(namespaceId, entries, revision);
    }

    function clearPremiumPrices(bytes32 namespaceId, string[] calldata labels) external onlyLiveOperator(namespaceId) {
        uint256 count = labels.length;
        if (count == 0) revert LengthMismatch();
        uint64 revision = ++_policies[namespaceId].revision;
        for (uint256 i; i < count; ++i) {
            bytes32 key = nameKeyFor(namespaceId, labels[i]);
            delete _premiumPrices[_overrideSlot(namespaceId, key)];
            emit PremiumPriceCleared(namespaceId, key, labels[i], revision);
        }
    }

    function setReservations(bytes32 namespaceId, string[] calldata labels, address[] calldata claimants)
        external
        onlyLiveOperator(namespaceId)
    {
        uint256 count = labels.length;
        if (count == 0 || count != claimants.length) revert LengthMismatch();
        uint64 revision = ++_policies[namespaceId].revision;
        for (uint256 i; i < count; ++i) {
            bytes32 key = nameKeyFor(namespaceId, labels[i]);
            _reservations[_overrideSlot(namespaceId, key)] = claimants[i];
            emit ReservationSet(namespaceId, key, labels[i], claimants[i], revision);
        }
    }

    function setRoyaltyBps(bytes32 namespaceId, uint16 royaltyBps) external onlyLiveOperator(namespaceId) {
        if (royaltyBps > BPS_DENOMINATOR) revert InvalidConfiguration();
        _saleConfigs[namespaceId].royaltyBps = royaltyBps;
        uint64 revision = ++_policies[namespaceId].revision;
        emit RoyaltyBpsSet(namespaceId, royaltyBps, revision);
    }

    function setSalesEnabled(bytes32 namespaceId, bool enabled) external onlyOperator(namespaceId) {
        if (enabled && block.timestamp >= _authorities[namespaceId].validUntil) revert AuthorityUnavailable();
        _saleConfigs[namespaceId].salesEnabled = enabled;
        uint64 revision = ++_policies[namespaceId].revision;
        emit SalesEnabledSet(namespaceId, enabled, revision);
    }

    function setSeller(bytes32 namespaceId, address seller, bool allowed) external onlyOperator(namespaceId) {
        if (seller == address(0)) revert InvalidConfiguration();
        if (allowed && block.timestamp >= _authorities[namespaceId].validUntil) revert AuthorityUnavailable();
        _sellers[namespaceId][_overrideEpochs[namespaceId]][seller] = allowed;
        emit SellerSet(namespaceId, seller, allowed);
    }

    function setNamespacePayee(bytes32 namespaceId, address newPayee) external onlyLiveOperator(namespaceId) {
        if (newPayee == address(0) || newPayee == address(this)) revert InvalidConfiguration();
        _saleConfigs[namespaceId].payee = newPayee;
        emit NamespacePayeeSet(namespaceId, newPayee);
    }

    // ---------------------------------------------------------------------
    // Issuance (scoped free claim, public paid registration, seller door, gift)
    // ---------------------------------------------------------------------

    function requestHash(FreeClaim calldata c) public view returns (bytes32) {
        return _hashTypedDataV4(_claimStructHash(c));
    }

    function _claimStructHash(FreeClaim calldata c) private pure returns (bytes32 digest) {
        bytes32[15] memory words;
        words[0] = CLAIM_TYPEHASH;
        words[1] = c.requestId;
        words[2] = c.communityId;
        words[3] = c.namespaceId;
        words[4] = keccak256(bytes(c.label));
        words[5] = bytes32(uint256(uint160(c.recipient)));
        words[6] = bytes32(uint256(c.generation));
        words[7] = bytes32(uint256(c.authorityRevision));
        words[8] = bytes32(uint256(c.policyRevision));
        words[9] = bytes32(uint256(c.scopeRevision));
        words[10] = c.scopeAuthorizationHash;
        words[11] = bytes32(uint256(c.issuedAt));
        words[12] = bytes32(uint256(c.deadline));
        words[13] = bytes32(uint256(c.years_));
        words[14] = bytes32(c.maxCost);
        assembly ("memory-safe") {
            digest := keccak256(words, 0x1e0)
        }
    }

    function claimFreeName(FreeClaim calldata c, bytes calldata grantSignature)
        external
        nonReentrant
        returns (uint256 tokenId)
    {
        bytes32 digest = requestHash(c);
        ClaimReceipt storage oldReceipt = _receipts[c.namespaceId][c.communityId][c.requestId];
        if (oldReceipt.requestHash != bytes32(0)) {
            if (oldReceipt.requestHash != digest) revert RequestConflict();
            revert RequestAlreadyUsed(digest, oldReceipt.tokenId);
        }
        (bytes32 key, uint256 visLen) = _validateClaim(c, digest, grantSignature);

        uint64 previous = _generations[key];
        if (previous == type(uint64).max || c.generation != previous + 1) revert RevisionMismatch();
        if (previous != 0 && _status(tokenIdFor(key, previous)) != Status.Released) revert Unavailable();
        uint256 annualRenewalPrice;
        {
            uint256 primaryPrice;
            bool isPremium;
            (primaryPrice, annualRenewalPrice, isPremium) = _pricePairFor(c.namespaceId, key, visLen);
            if (_freeInitialPrice(primaryPrice, isPremium) != 0) revert NotFree();
            address claimant = _reservations[_overrideSlot(c.namespaceId, key)];
            if (claimant != address(0) && claimant != c.recipient) revert Reserved(claimant);
        }

        Policy storage p = _policies[c.namespaceId];
        Scope storage s = _scopes[c.namespaceId][c.communityId];
        if (p.totalClaims >= p.totalClaimLimit || s.totalClaims >= s.totalClaimLimit) revert IssuanceLimit();
        p.totalClaims++;
        s.totalClaims++;

        tokenId = tokenIdFor(key, c.generation);
        _generations[key] = c.generation;
        {
            TokenState storage t = _tokens[tokenId];
            t.namespaceId = c.namespaceId;
            t.nameKey = key;
            t.generation = c.generation;
            t.expiry = uint64(block.timestamp + YEAR);
            t.royaltyBps = _saleConfigs[c.namespaceId].royaltyBps;
            t.annualRenewalPrice = annualRenewalPrice;
        }
        _labels[tokenId] = c.label;
        oldReceipt.requestHash = digest;
        oldReceipt.tokenId = tokenId;
        oldReceipt.blockNumber = uint64(block.number);
        if (previous != 0) _burn(tokenIdFor(key, previous));
        _emitClaim(c, digest, key, tokenId);
        _safeMint(c.recipient, tokenId);
    }

    struct PaidRegistration {
        bytes32 namespaceId;
        bytes32 key;
        uint64 previous;
        uint64 generation;
        uint64 expiry;
        uint8 years_;
        uint16 royaltyBps;
        address recipient;
        uint256 tokenId;
        uint256 primaryPrice;
        uint256 annualRenewal;
        uint256 cost;
    }

    /// @notice Public paid registration for an unregistered or Released label.
    /// Requires a strictly positive one-time primary price; year 1 is included
    /// at the primary price, extra prepaid years charge the label's annual
    /// renewal rate, and both that renewal rate and the current resale royalty
    /// lock for this generation.
    function register(
        bytes32 namespaceId,
        string calldata label,
        uint8 years_,
        address recipient,
        uint256 maxCost,
        uint256 maxAnnualRenewalPrice,
        uint16 maxRoyaltyBps,
        uint256 deadline
    ) external nonReentrant returns (uint256 tokenId) {
        if (block.timestamp > deadline) revert DeadlinePassed();
        if (years_ == 0 || years_ > MAX_PURCHASE_YEARS) revert InvalidYears();
        if (recipient == address(0)) revert InvalidClaim();

        _requireIssuanceOpen(namespaceId);
        SaleConfig storage sc = _saleConfigs[namespaceId];
        if (!sc.salesEnabled) revert SalesDisabled();
        if (sc.royaltyBps > maxRoyaltyBps) revert RoyaltyAboveMax(sc.royaltyBps, maxRoyaltyBps);

        PaidRegistration memory p;
        p.namespaceId = namespaceId;
        p.years_ = years_;
        p.royaltyBps = sc.royaltyBps;
        p.recipient = recipient;
        {
            uint256 visLen;
            (p.key, visLen) = SharedNameKeysV5.nameKeyAndVisibleLength(namespaceId, label);
            (p.primaryPrice, p.annualRenewal,) = _pricePairFor(namespaceId, p.key, visLen);
        }
        p.previous = _generations[p.key];
        if (p.previous == type(uint64).max) revert Unavailable();
        if (p.previous != 0 && _status(tokenIdFor(p.key, p.previous)) != Status.Released) revert Unavailable();

        address claimant = _reservations[_overrideSlot(namespaceId, p.key)];
        if (claimant != address(0) && claimant != recipient) revert Reserved(claimant);

        if (p.primaryPrice == 0 || p.primaryPrice == NOT_FOR_SALE) revert NotForSale();

        if (p.annualRenewal > maxAnnualRenewalPrice) {
            revert RenewalPriceAboveMax(p.annualRenewal, maxAnnualRenewalPrice);
        }

        p.cost = p.primaryPrice + uint256(years_ - 1) * p.annualRenewal;
        if (p.cost > maxCost) revert CostAboveMax(p.cost, maxCost);

        _recordPaidRegistration(p, label);
        tokenId = p.tokenId;
        IERC20(paymentToken).safeTransferFrom(msg.sender, address(this), p.cost);
        _safeMint(recipient, tokenId);
    }

    /// @notice Delegated sale door for operator-approved seller contracts (such
    /// as auctions or alternate-currency stores). Never touches active or grace
    /// names; respects per-label reservations and `NOT_FOR_SALE` locks.
    function sell(bytes32 namespaceId, string calldata label, uint8 years_, address recipient, uint256 price)
        external
        nonReentrant
        returns (uint256 tokenId)
    {
        if (years_ == 0 || years_ > MAX_PURCHASE_YEARS) revert InvalidYears();
        if (recipient == address(0)) revert InvalidClaim();
        if (price > MAX_SELL_PRICE) revert InvalidPrices();

        _requireIssuanceOpen(namespaceId);
        SaleConfig storage sc = _saleConfigs[namespaceId];
        if (!sc.salesEnabled) revert SalesDisabled();
        if (!_sellers[namespaceId][_overrideEpochs[namespaceId]][msg.sender]) revert Unauthorized();

        PaidRegistration memory p;
        p.namespaceId = namespaceId;
        p.years_ = years_;
        p.royaltyBps = sc.royaltyBps;
        p.recipient = recipient;
        uint256 listedPrimary;
        bool isPremium;
        {
            uint256 visLen;
            (p.key, visLen) = SharedNameKeysV5.nameKeyAndVisibleLength(namespaceId, label);
            (listedPrimary, p.annualRenewal, isPremium) = _pricePairFor(namespaceId, p.key, visLen);
        }
        p.previous = _generations[p.key];
        if (p.previous == type(uint64).max) revert Unavailable();
        if (p.previous != 0 && _status(tokenIdFor(p.key, p.previous)) != Status.Released) revert Unavailable();

        address claimant = _reservations[_overrideSlot(namespaceId, p.key)];
        if (claimant != address(0) && claimant != recipient && claimant != msg.sender) revert Reserved(claimant);
        if (isPremium && listedPrimary == NOT_FOR_SALE && claimant != msg.sender) revert NotForSale();

        if (price == 0) {
            Policy storage pol = _policies[namespaceId];
            if (pol.totalClaims >= pol.totalClaimLimit) revert IssuanceLimit();
            pol.totalClaims++;
        }

        p.primaryPrice = price;
        p.cost = price;

        _recordPaidRegistration(p, label);
        tokenId = p.tokenId;
        if (p.cost != 0) IERC20(paymentToken).safeTransferFrom(msg.sender, address(this), p.cost);
        _safeMint(recipient, tokenId);
    }

    /// @notice Direct one-year gift by the namespace operator, callable even
    /// while public sales are off. May gift labels marked `NOT_FOR_SALE`
    /// without clearing them first; still refuses labels reserved for another
    /// beneficiary and never touches Active or Grace names.
    function gift(bytes32 namespaceId, string calldata label, address recipient)
        external
        onlyLiveOperator(namespaceId)
        nonReentrant
        returns (uint256 tokenId)
    {
        if (recipient == address(0)) revert InvalidClaim();
        _requireIssuanceOpen(namespaceId);

        PaidRegistration memory p;
        p.namespaceId = namespaceId;
        p.years_ = 1;
        p.royaltyBps = _saleConfigs[namespaceId].royaltyBps;
        p.recipient = recipient;
        {
            uint256 visLen;
            (p.key, visLen) = SharedNameKeysV5.nameKeyAndVisibleLength(namespaceId, label);
            (, p.annualRenewal,) = _pricePairFor(namespaceId, p.key, visLen);
        }
        p.previous = _generations[p.key];
        if (p.previous == type(uint64).max) revert Unavailable();
        if (p.previous != 0 && _status(tokenIdFor(p.key, p.previous)) != Status.Released) revert Unavailable();

        address claimant = _reservations[_overrideSlot(namespaceId, p.key)];
        if (claimant != address(0) && claimant != recipient && claimant != msg.sender) revert Reserved(claimant);

        Policy storage pol = _policies[namespaceId];
        if (pol.totalClaims >= pol.totalClaimLimit) revert IssuanceLimit();
        pol.totalClaims++;

        _recordPaidRegistration(p, label);
        tokenId = p.tokenId;
        emit NameGifted(namespaceId, tokenId, recipient, msg.sender);
        _safeMint(recipient, tokenId);
    }

    function _recordPaidRegistration(PaidRegistration memory p, string calldata label) private {
        p.generation = p.previous + 1;
        p.tokenId = tokenIdFor(p.key, p.generation);
        p.expiry = uint64(block.timestamp + uint256(p.years_) * YEAR);
        _generations[p.key] = p.generation;
        TokenState storage t = _tokens[p.tokenId];
        t.namespaceId = p.namespaceId;
        t.nameKey = p.key;
        t.generation = p.generation;
        t.expiry = p.expiry;
        t.royaltyBps = p.royaltyBps;
        t.annualRenewalPrice = p.annualRenewal;
        _labels[p.tokenId] = label;
        if (p.cost != 0) _creditRevenue(p.namespaceId, p.cost);
        if (p.previous != 0) _burn(tokenIdFor(p.key, p.previous));
        _emitRegistered(p, label);
    }

    function _emitRegistered(PaidRegistration memory p, string calldata label) private {
        emit NameRegistered(
            p.namespaceId,
            p.key,
            label,
            p.tokenId,
            p.generation,
            p.recipient,
            msg.sender,
            p.expiry,
            p.primaryPrice,
            p.annualRenewal,
            p.royaltyBps,
            p.cost
        );
    }

    function renew(uint256 tokenId, uint8 years_, uint64 expectedExpiry, uint256 maxCost, uint256 deadline)
        external
        nonReentrant
    {
        if (block.timestamp > deadline) revert DeadlinePassed();
        if (years_ == 0 || years_ > MAX_RENEWAL_YEARS) revert InvalidYears();
        Status state = _status(tokenId);
        if (state != Status.Active && state != Status.Grace) revert NotRenewable(state);
        TokenState storage t = _tokens[tokenId];
        _requireHolderMutationsOpen(t.namespaceId);
        if (t.expiry != expectedExpiry) revert ExpiryMismatch(t.expiry, expectedExpiry);
        uint256 expiry = uint256(t.expiry) + uint256(years_) * YEAR;
        if (expiry > block.timestamp + MAX_REMAINING || expiry > type(uint64).max) revert TermTooLong();
        uint256 cost = t.annualRenewalPrice * years_;
        if (cost > maxCost) revert CostAboveMax(cost, maxCost);
        t.expiry = uint64(expiry);
        if (cost != 0) _creditRevenue(t.namespaceId, cost);
        emit Renewed(tokenId, uint64(expiry), msg.sender, cost);
        emit MetadataUpdate(tokenId);
        if (cost != 0) IERC20(paymentToken).safeTransferFrom(msg.sender, address(this), cost);
    }

    // ---------------------------------------------------------------------
    // Holder record controls
    // ---------------------------------------------------------------------

    function setRecord(uint256 tokenId, bytes32 key, bytes calldata value) external {
        if (_status(tokenId) != Status.Active) revert NotActive(tokenId);
        _requireHolderMutationsOpen(_tokens[tokenId].namespaceId);
        if (msg.sender != _ownerOf(tokenId) && msg.sender != _managers[tokenId]) revert Unauthorized();
        if (value.length > MAX_RECORD_BYTES) revert RecordTooLarge();
        uint64 version = _recordVersions[tokenId];
        if (value.length == 0) {
            delete _records[tokenId][version][key];
        } else {
            _records[tokenId][version][key] = value;
        }
        emit RecordSet(tokenId, key, value);
    }

    function setRecordManager(uint256 tokenId, address manager) external {
        if (_status(tokenId) != Status.Active) revert NotActive(tokenId);
        _requireHolderMutationsOpen(_tokens[tokenId].namespaceId);
        if (msg.sender != _ownerOf(tokenId)) revert Unauthorized();
        _managers[tokenId] = manager;
        emit RecordManagerSet(tokenId, manager);
    }

    // ---------------------------------------------------------------------
    // Pull withdrawals
    // ---------------------------------------------------------------------

    /// @notice Permissionless withdrawal of already-earned credits to `payee`.
    function withdraw(address payee) external nonReentrant returns (uint256 amount) {
        amount = _owed[payee];
        if (amount != 0) {
            _owed[payee] = 0;
            _totalPayeeOwed -= amount;
        }
        emit Withdrawn(payee, amount);
        if (amount != 0) IERC20(paymentToken).safeTransfer(payee, amount);
    }

    /// @notice Permissionless sweep of Pirate's owed share plus any unattributed
    /// surplus to `treasury`. Never touches `_totalPayeeOwed`.
    function sweep() external nonReentrant {
        _sweep();
    }

    function _sweep() private {
        uint256 balance = IERC20(paymentToken).balanceOf(address(this));
        uint256 accounted = _totalPayeeOwed + _pirateOwed;
        uint256 surplus = balance > accounted ? balance - accounted : 0;
        uint256 amount = _pirateOwed + surplus;
        if (amount > balance) amount = balance;
        _pirateOwed = 0;
        address destination = treasury;
        emit Swept(destination, amount);
        if (amount != 0) IERC20(paymentToken).safeTransfer(destination, amount);
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    function authority(bytes32 namespaceId) external view returns (Authority memory) {
        return _authority(namespaceId);
    }

    function successor(bytes32 namespaceId) external view returns (SuccessorState memory) {
        _authority(namespaceId);
        return _successors[namespaceId];
    }

    function saleConfig(bytes32 namespaceId) external view returns (SaleConfig memory) {
        _authority(namespaceId);
        return _saleConfigs[namespaceId];
    }

    function isSeller(bytes32 namespaceId, address seller) external view returns (bool) {
        _authority(namespaceId);
        return _sellers[namespaceId][_overrideEpochs[namespaceId]][seller];
    }

    function lengthPrices(bytes32 namespaceId) external view returns (PriceTier[] memory) {
        _authority(namespaceId);
        return _lengthPrices[namespaceId];
    }

    function priceOf(bytes32 namespaceId, string calldata label)
        external
        view
        returns (uint256 primaryPrice, uint256 annualRenewalPrice)
    {
        _authority(namespaceId);
        (bytes32 key, uint256 visLen) = SharedNameKeysV5.nameKeyAndVisibleLength(namespaceId, label);
        (primaryPrice, annualRenewalPrice,) = _pricePairFor(namespaceId, key, visLen);
    }

    function premiumPriceOf(bytes32 namespaceId, string calldata label)
        external
        view
        returns (bool set, uint256 primaryPrice, uint256 annualRenewalPrice)
    {
        _authority(namespaceId);
        bytes32 key = nameKeyFor(namespaceId, label);
        PremiumPrice storage prem = _premiumPrices[_overrideSlot(namespaceId, key)];
        return (prem.set, prem.primaryPrice, prem.annualRenewalPrice);
    }

    function reservedFor(bytes32 namespaceId, string calldata label) external view returns (address) {
        _authority(namespaceId);
        return _reservations[_overrideSlot(namespaceId, nameKeyFor(namespaceId, label))];
    }

    function available(bytes32 namespaceId, string calldata label) external view returns (bool) {
        _authority(namespaceId);
        if (_successors[namespaceId].active != address(0)) return false;
        bytes32 key = nameKeyFor(namespaceId, label);
        uint64 generation = _generations[key];
        return generation == 0 || _status(tokenIdFor(key, generation)) == Status.Released;
    }

    function policy(bytes32 namespaceId) external view returns (Policy memory) {
        _authority(namespaceId);
        return _policies[namespaceId];
    }

    function scope(bytes32 namespaceId, bytes32 communityId) external view returns (Scope memory) {
        _authority(namespaceId);
        return _scopes[namespaceId][communityId];
    }

    function quote(bytes32 namespaceId, bytes32 communityId, string calldata label)
        external
        view
        returns (NameQuote memory q)
    {
        Authority storage a = _authority(namespaceId);
        Policy storage p = _policies[namespaceId];
        Scope storage s = _scopes[namespaceId][communityId];
        SaleConfig storage sc = _saleConfigs[namespaceId];
        uint256 len;
        uint64 previous;
        {
            bytes32 key;
            (key, len) = SharedNameKeysV5.nameKeyAndVisibleLength(namespaceId, label);
            previous = _generations[key];
            q.status = previous == 0 ? Status.Unknown : _status(tokenIdFor(key, previous));
            q.generation = previous == type(uint64).max ? previous : previous + 1;
            q.reservedFor = _reservations[_overrideSlot(namespaceId, key)];
            (uint256 primaryPrice, uint256 annualRenewalPrice, bool isPremium) = _pricePairFor(namespaceId, key, len);
            q.initialPrice = _freeInitialPrice(primaryPrice, isPremium);
            q.paidPrice = primaryPrice;
            q.annualRenewalPrice = annualRenewalPrice;
        }
        q.authorityRevision = a.revision;
        q.policyRevision = p.revision;
        q.scopeRevision = s.revision;
        q.scopeAuthorizationHash = s.authorizationHash;
        q.authorityValidUntil = a.validUntil;
        q.renewalToken = paymentToken;
        q.royaltyBps = sc.royaltyBps;
        q.namespaceClaimsRemaining = p.totalClaimLimit - p.totalClaims;
        q.scopeClaimsRemaining = s.totalClaimLimit - s.totalClaims;
        q.minFreeLabelLength = p.minFreeLabelLength;
        bool openAuthority =
            _successors[namespaceId].active == address(0) && a.issuanceEnabled && block.timestamp < a.validUntil;
        bool nameAvailable = previous != type(uint64).max && (q.status == Status.Unknown || q.status == Status.Released);
        q.issuanceEnabled = openAuthority && p.configured && _scopeCurrent(s, a) && s.submitter != s.grantSigner
            && len >= p.minFreeLabelLength && q.initialPrice == 0 && q.namespaceClaimsRemaining != 0
            && q.scopeClaimsRemaining != 0 && nameAvailable;
        q.salesEnabled =
            openAuthority && sc.salesEnabled && q.paidPrice != 0 && q.paidPrice != NOT_FOR_SALE && nameAvailable;
    }

    function quotePaid(bytes32 namespaceId, string calldata label, uint8 years_)
        external
        view
        returns (PaidQuote memory q)
    {
        Authority storage a = _authority(namespaceId);
        SaleConfig storage sc = _saleConfigs[namespaceId];
        (bytes32 key, uint256 visLen) = SharedNameKeysV5.nameKeyAndVisibleLength(namespaceId, label);
        uint64 previous = _generations[key];
        q.status = previous == 0 ? Status.Unknown : _status(tokenIdFor(key, previous));
        q.generation = previous == type(uint64).max ? previous : previous + 1;
        q.reservedFor = _reservations[_overrideSlot(namespaceId, key)];
        q.paymentToken = paymentToken;
        (q.primaryPrice, q.annualRenewalPrice,) = _pricePairFor(namespaceId, key, visLen);
        q.pirateFeeBps = sc.pirateFeeBps;
        q.royaltyBps = sc.royaltyBps;
        q.payee = sc.payee;
        q.authorityValidUntil = a.validUntil;
        bool validYears = years_ != 0 && years_ <= MAX_PURCHASE_YEARS;
        if (validYears && q.primaryPrice != 0 && q.primaryPrice != NOT_FOR_SALE) {
            q.totalCost = q.primaryPrice + uint256(years_ - 1) * q.annualRenewalPrice;
        }
        q.purchasable = validYears && _successors[namespaceId].active == address(0) && a.issuanceEnabled
            && block.timestamp < a.validUntil && sc.salesEnabled && q.primaryPrice != 0
            && q.primaryPrice != NOT_FOR_SALE && previous != type(uint64).max
            && (q.status == Status.Unknown || q.status == Status.Released);
    }

    function claimReceipt(bytes32 namespaceId, bytes32 communityId, bytes32 requestId)
        external
        view
        returns (ClaimReceipt memory)
    {
        return _receipts[namespaceId][communityId][requestId];
    }

    function currentToken(bytes32 namespaceId, string calldata label)
        external
        view
        returns (uint256 tokenId, uint64 generation, Status status_)
    {
        bytes32 key = nameKeyFor(namespaceId, label);
        generation = _generations[key];
        if (generation == 0) return (0, 0, Status.Unknown);
        tokenId = tokenIdFor(key, generation);
        status_ = _status(tokenId);
    }

    function status(uint256 tokenId) external view returns (Status) {
        return _status(tokenId);
    }

    function namespaceOf(uint256 tokenId) external view returns (bytes32) {
        return _tokens[tokenId].namespaceId;
    }

    function nameKeyOf(uint256 tokenId) external view returns (bytes32) {
        return _tokens[tokenId].nameKey;
    }

    function generationOf(uint256 tokenId) external view returns (uint64) {
        return _tokens[tokenId].generation;
    }

    function labelOf(uint256 tokenId) external view returns (string memory) {
        return _labels[tokenId];
    }

    function expiresAt(uint256 tokenId) external view returns (uint64) {
        return _tokens[tokenId].expiry;
    }

    function lockedRenewalPrice(uint256 tokenId) external view returns (uint256) {
        return _tokens[tokenId].annualRenewalPrice;
    }

    function lockedRoyaltyBps(uint256 tokenId) external view returns (uint16) {
        return _tokens[tokenId].royaltyBps;
    }

    function record(uint256 tokenId, bytes32 key) external view returns (bytes memory) {
        return _records[tokenId][_recordVersions[tokenId]][key];
    }

    function recordVersion(uint256 tokenId) external view returns (uint64) {
        return _recordVersions[tokenId];
    }

    function recordManager(uint256 tokenId) external view returns (address) {
        return _managers[tokenId];
    }

    function effectiveOwner(uint256 tokenId) external view returns (address) {
        return _status(tokenId) == Status.Active ? _ownerOf(tokenId) : address(0);
    }

    function registrant(uint256 tokenId) external view returns (address) {
        Status s = _status(tokenId);
        return s == Status.Active || s == Status.Grace ? _ownerOf(tokenId) : address(0);
    }

    function owedBalance(address payee) external view returns (uint256) {
        return _owed[payee];
    }

    function pirateOwed() external view returns (uint256) {
        return _pirateOwed;
    }

    function totalPayeeOwed() external view returns (uint256) {
        return _totalPayeeOwed;
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------

    function _verifyAttestation(
        NamespaceAttestation calldata att,
        AttestationAction expectedAction,
        bytes[] calldata checkerSigs
    ) private view {
        if (att.action != expectedAction) revert InvalidAttestation();
        if (att.checkerEpoch != checkerEpoch) revert CheckerEpochMismatch();
        if (block.timestamp > att.submitBy) revert AttestationExpired();
        if (
            att.evidenceHash == bytes32(0) || att.observedAt == 0 || att.observedAt > block.timestamp
                || uint256(att.submitBy) - att.observedAt > MAX_ATTESTATION_SUBMIT_WINDOW
        ) {
            revert InvalidAttestation();
        }
        uint256 count = checkerSigs.length;
        if (count < checkerThreshold) revert InsufficientCheckerSignatures();
        bytes32 digest = attestationHash(att);
        address lastSigner = address(0);
        for (uint256 i; i < count; ++i) {
            address signer = ECDSA.recover(digest, checkerSigs[i]);
            if (signer <= lastSigner) revert InvalidSignature();
            if (!_isChecker[signer]) revert Unauthorized();
            lastSigner = signer;
        }
    }

    function _requireIssuanceOpen(bytes32 namespaceId) private view {
        Authority storage a = _authority(namespaceId);
        address dest = _successors[namespaceId].active;
        if (dest != address(0)) revert NamespaceMoved(dest);
        if (!a.issuanceEnabled || block.timestamp >= a.validUntil) revert AuthorityUnavailable();
    }

    function _validateClaim(FreeClaim calldata c, bytes32 digest, bytes calldata grantSignature)
        private
        view
        returns (bytes32 key, uint256 visLen)
    {
        _requireIssuanceOpen(c.namespaceId);
        Authority storage a = _authorities[c.namespaceId];
        Policy storage p = _policies[c.namespaceId];
        Scope storage s = _scopes[c.namespaceId][c.communityId];
        if (!_scopeCurrent(s, a)) revert ScopeUnavailable();
        if (!p.configured || msg.sender != s.submitter || msg.sender == s.grantSigner) revert Unauthorized();
        if (
            c.authorityRevision != a.revision || c.policyRevision != p.revision || c.scopeRevision != s.revision
                || c.scopeAuthorizationHash != s.authorizationHash
        ) revert RevisionMismatch();
        if (
            c.requestId == bytes32(0) || c.communityId == bytes32(0) || c.recipient == address(0) || c.years_ != 1
                || c.maxCost != 0
        ) revert InvalidClaim();
        if (
            c.issuedAt > block.timestamp || c.deadline < block.timestamp || c.deadline < c.issuedAt
                || uint256(c.deadline) - c.issuedAt > MAX_GRANT_LIFETIME || c.deadline > a.validUntil
        ) revert GrantExpired();
        // Validate canonical label and visible length once before external signature callbacks.
        (key, visLen) = SharedNameKeysV5.nameKeyAndVisibleLength(c.namespaceId, c.label);
        if (visLen < p.minFreeLabelLength) revert InvalidClaim();
        if (!SignatureChecker.isValidSignatureNow(s.grantSigner, digest, grantSignature)) {
            revert InvalidSignature();
        }
    }

    function _validateObservationWindow(uint64 observedAt, uint64 validUntil, uint256 maxLifetime) private view {
        if (
            observedAt > block.timestamp || validUntil <= block.timestamp || validUntil <= observedAt
                || uint256(validUntil) - observedAt > maxLifetime
        ) revert InvalidAttestation();
    }

    function _scopeCurrent(Scope storage s, Authority storage a) private view returns (bool) {
        return s.enabled && s.authorizationHash != bytes32(0) && s.namespaceAuthorizationHash == a.authorizationHash
            && s.namespaceAuthorizationRevision == a.revision;
    }

    function _writeLengthPrices(bytes32 namespaceId, PriceTier[] calldata prices, uint64 revision) private {
        uint256 tiers = prices.length;
        if (tiers == 0 || tiers > MAX_LENGTH_TIERS) revert InvalidPrices();
        uint256 lastFinite = type(uint256).max;
        for (uint256 i; i < tiers; ++i) {
            uint256 primary = prices[i].primaryPrice;
            uint256 renewal = prices[i].annualRenewalPrice;
            if (renewal > type(uint128).max) revert InvalidPrices();
            if (primary == NOT_FOR_SALE) continue;
            if (primary == 0 || primary > type(uint128).max || primary > lastFinite) revert InvalidPrices();
            lastFinite = primary;
        }
        PriceTier[] storage dst = _lengthPrices[namespaceId];
        uint256 oldLen = dst.length;
        for (uint256 i; i < tiers; ++i) {
            if (i < oldLen) dst[i] = prices[i];
            else dst.push(prices[i]);
        }
        while (dst.length > tiers) {
            dst.pop();
        }
        emit LengthPricesChanged(namespaceId, prices, revision);
    }

    function _writePremiumPrices(bytes32 namespaceId, LabelPrice[] calldata entries, uint64 revision) private {
        uint256 count = entries.length;
        for (uint256 i; i < count; ++i) {
            LabelPrice calldata entry = entries[i];
            uint256 primary = entry.primaryPrice;
            uint256 renewal = entry.annualRenewalPrice;
            if ((primary != NOT_FOR_SALE && primary > type(uint128).max) || renewal > type(uint128).max) {
                revert InvalidPrices();
            }
            bytes32 key = nameKeyFor(namespaceId, entry.label);
            bytes32 slot = _overrideSlot(namespaceId, key);
            _premiumPrices[slot] =
                PremiumPrice({primaryPrice: primary, annualRenewalPrice: uint128(renewal), set: true});
            emit PremiumPriceSet(namespaceId, key, entry.label, primary, renewal, revision);
        }
    }

    function _writeInitialReservations(bytes32 namespaceId, InitialReservation[] calldata entries, uint64 revision)
        private
    {
        uint256 count = entries.length;
        for (uint256 i; i < count; ++i) {
            bytes32 key = nameKeyFor(namespaceId, entries[i].label);
            _reservations[_overrideSlot(namespaceId, key)] = entries[i].claimant;
            emit ReservationSet(namespaceId, key, entries[i].label, entries[i].claimant, revision);
        }
    }

    /// @dev Storage slot for per-label premium prices and reservations. It is
    /// the plain name key until rebind or retiring operator replacement bumps the epoch.
    function _overrideSlot(bytes32 namespaceId, bytes32 key) private view returns (bytes32) {
        uint64 epoch = _overrideEpochs[namespaceId];
        return epoch == 0 ? key : keccak256(abi.encode(key, epoch));
    }

    function _pricePairFor(bytes32 namespaceId, bytes32 key, uint256 length)
        private
        view
        returns (uint256 primaryPrice, uint256 annualRenewalPrice, bool isPremium)
    {
        PremiumPrice storage prem = _premiumPrices[_overrideSlot(namespaceId, key)];
        if (prem.set) {
            return (prem.primaryPrice, prem.annualRenewalPrice, true);
        }
        PriceTier[] storage tiers = _lengthPrices[namespaceId];
        uint256 count = tiers.length;
        if (count == 0) return (NOT_FOR_SALE, 0, false);
        PriceTier storage tier = tiers[length < count ? length - 1 : count - 1];
        return (tier.primaryPrice, tier.annualRenewalPrice, false);
    }

    /// @dev Effective initial price for free-claim eligibility. Distinguishes
    /// the default closed length tier (NOT_FOR_SALE without a per-label
    /// override -> 0, free-eligible) from an explicit per-label block or a
    /// configured positive length tier (nonzero -> ineligible even when
    /// `salesEnabled` is false).
    function _freeInitialPrice(uint256 primaryPrice, bool isPremium) private pure returns (uint256) {
        if (isPremium) return primaryPrice;
        return primaryPrice == NOT_FOR_SALE ? 0 : primaryPrice;
    }

    function _creditRevenue(bytes32 namespaceId, uint256 cost) private {
        SaleConfig storage sc = _saleConfigs[namespaceId];
        uint256 pirateShare = (cost * sc.pirateFeeBps) / BPS_DENOMINATOR;
        uint256 payeeShare = cost - pirateShare;
        if (pirateShare != 0) _pirateOwed += pirateShare;
        if (payeeShare != 0) {
            _owed[sc.payee] += payeeShare;
            _totalPayeeOwed += payeeShare;
        }
        emit RevenueCredited(namespaceId, sc.payee, payeeShare, pirateShare);
    }

    function _setTreasury(address destination) private {
        if (destination == address(0) || destination == address(this)) revert InvalidConfiguration();
        treasury = destination;
        emit TreasuryChanged(destination);
    }

    function _authority(bytes32 namespaceId) private view returns (Authority storage a) {
        a = _authorities[namespaceId];
        if (bytes(a.tld).length == 0) revert NamespaceUnknown();
    }

    function _status(uint256 tokenId) private view returns (Status) {
        TokenState storage t = _tokens[tokenId];
        if (t.generation == 0) return Status.Unknown;
        if (t.exported) return Status.Exported;
        if (_generations[t.nameKey] != t.generation) return Status.Superseded;
        if (block.timestamp < t.expiry) return Status.Active;
        if (block.timestamp < uint256(t.expiry) + GRACE) return Status.Grace;
        return Status.Released;
    }

    function _emitAuthority(bytes32 namespaceId, Authority storage a) private {
        emit AuthorityAttested(
            namespaceId,
            a.authorizationHash,
            a.evidenceHash,
            a.observedAt,
            a.validUntil,
            a.revision,
            a.freshnessVersion,
            a.issuanceEnabled
        );
    }

    function _emitClaim(FreeClaim calldata c, bytes32 digest, bytes32 key, uint256 tokenId) private {
        TokenState storage t = _tokens[tokenId];
        emit FreeNameClaimed(
            c.namespaceId,
            c.communityId,
            c.requestId,
            digest,
            key,
            c.label,
            tokenId,
            c.generation,
            c.recipient,
            t.expiry,
            t.annualRenewalPrice,
            t.royaltyBps
        );
    }

    function _requireHolderMutationsOpen(bytes32 namespaceId) private view {
        if (!_authorities[namespaceId].opened) revert AuthorityUnavailable();
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address) {
        address from = _ownerOf(tokenId);
        if (from != address(0) && to != address(0)) {
            if (_status(tokenId) != Status.Active) revert NotActive(tokenId);
            _requireHolderMutationsOpen(_tokens[tokenId].namespaceId);
        }
        bool ownerChanged = from != address(0) && from != to;
        if (ownerChanged && _managers[tokenId] != address(0)) {
            delete _managers[tokenId];
            emit RecordManagerSet(tokenId, address(0));
        }
        if (ownerChanged && to != address(0)) {
            uint64 version = ++_recordVersions[tokenId];
            emit RecordsCleared(tokenId, version);
        }
        return super._update(to, tokenId, auth);
    }
}
