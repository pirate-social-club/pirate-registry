// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC2981} from "@openzeppelin/contracts/interfaces/IERC2981.sol";

/// @notice Normative core interface; generated implementation ABI also includes ERC-721.
interface ISharedNameRegistryV5 is IERC2981 {
    enum Status {
        Unknown,
        Active,
        Grace,
        Released,
        Superseded,
        Exported
    }

    enum AttestationAction {
        None,
        Open,
        Refresh,
        Rebind,
        Pause
    }

    struct Authority {
        string tld;
        address controller;
        bytes32 authorizationHash;
        bytes32 evidenceHash;
        uint64 observedAt;
        uint64 validUntil;
        uint64 revision;
        uint64 bindingRevision;
        uint64 freshnessVersion;
        bool issuanceEnabled;
        bool paused;
        bool opened;
    }

    struct SuccessorState {
        address active;
        address pending;
        uint64 activateAfter;
    }

    struct SaleConfig {
        address operator;
        address payee;
        uint16 pirateFeeBps;
        bool salesEnabled;
        uint16 royaltyBps;
    }

    struct PriceTier {
        uint256 primaryPrice;
        uint256 annualRenewalPrice;
    }

    struct LabelPrice {
        string label;
        uint256 primaryPrice;
        uint256 annualRenewalPrice;
    }

    struct InitialReservation {
        string label;
        address claimant;
    }

    struct Policy {
        uint64 totalClaimLimit;
        uint64 totalClaims;
        uint64 revision;
        uint8 minFreeLabelLength;
        bool configured;
    }

    struct ScopeAuthorization {
        bytes32 namespaceId;
        bytes32 communityId;
        bytes32 installationId;
        address controller;
        bytes32 namespaceAuthorizationHash;
        uint64 namespaceAuthorizationRevision;
        bytes32 evidenceHash;
    }

    struct InitialScope {
        ScopeAuthorization authorization;
        address submitter;
        address grantSigner;
        uint64 totalClaimLimit;
    }

    struct OpenConfig {
        address operator;
        address payee;
        uint16 maxPirateFeeBps;
        uint16 royaltyBps;
        uint64 totalClaimLimit;
        uint8 minFreeLabelLength;
        PriceTier[] lengthPrices;
        LabelPrice[] premiumPrices;
        InitialReservation[] reservations;
        bool enableScope;
        InitialScope initialScope;
        bool issuanceEnabled;
        bool salesEnabled;
    }

    /// @notice Checker-signed ownership statement. `expectedRevision` must be
    /// `0` for `Open` and equal to `Authority.bindingRevision` for `Refresh`,
    /// `Rebind`, and `Pause`. `submitBy` may be at most
    /// `MAX_ATTESTATION_SUBMIT_WINDOW` (1 day) after `observedAt`.
    struct NamespaceAttestation {
        AttestationAction action;
        bytes32 namespaceId;
        address controller;
        bytes32 authorizationHash;
        bytes32 evidenceHash;
        uint64 observedAt;
        uint64 validUntil;
        uint64 submitBy;
        uint64 checkerEpoch;
        uint64 expectedRevision;
    }

    struct Scope {
        address submitter;
        address grantSigner;
        uint64 totalClaimLimit;
        uint64 totalClaims;
        uint64 revision;
        bool enabled;
        bytes32 authorizationHash;
        bytes32 namespaceAuthorizationHash;
        uint64 namespaceAuthorizationRevision;
    }

    struct FreeClaim {
        bytes32 requestId;
        bytes32 communityId;
        bytes32 namespaceId;
        string label;
        address recipient;
        uint64 generation;
        uint64 authorityRevision;
        uint64 policyRevision;
        uint64 scopeRevision;
        bytes32 scopeAuthorizationHash;
        uint64 issuedAt;
        uint64 deadline;
        uint8 years_;
        uint256 maxCost;
    }

    struct NameQuote {
        uint64 authorityRevision;
        uint64 policyRevision;
        uint64 scopeRevision;
        uint64 generation;
        Status status;
        address reservedFor;
        uint256 initialPrice;
        uint256 paidPrice;
        address renewalToken;
        uint256 annualRenewalPrice;
        uint16 royaltyBps;
        uint64 namespaceClaimsRemaining;
        uint64 scopeClaimsRemaining;
        uint8 minFreeLabelLength;
        bool issuanceEnabled;
        bool salesEnabled;
        bytes32 scopeAuthorizationHash;
        uint64 authorityValidUntil;
    }

    struct PaidQuote {
        uint64 generation;
        Status status;
        address reservedFor;
        address paymentToken;
        uint256 primaryPrice;
        uint256 annualRenewalPrice;
        uint256 totalCost;
        uint16 pirateFeeBps;
        uint16 royaltyBps;
        address payee;
        uint64 authorityValidUntil;
        bool purchasable;
    }

    struct ClaimReceipt {
        bytes32 requestHash;
        uint256 tokenId;
        uint64 blockNumber;
    }

    event CheckerAddProposed(address indexed checker, uint64 readyAt);
    event CheckerAddCancelled(address indexed checker);
    event CheckerAdded(address indexed checker, uint64 checkerEpoch);
    event CheckerRemoved(address indexed checker, uint64 checkerEpoch);
    event CheckerThresholdLowerProposed(uint8 newThreshold, uint64 readyAt);
    event CheckerThresholdLowerCancelled(uint8 cancelledThreshold);
    event CheckerThresholdChanged(uint8 newThreshold, uint64 checkerEpoch);
    event DefaultPirateFeeBpsChanged(uint16 newDefaultFeeBps);

    event NamespaceOpened(
        bytes32 indexed namespaceId,
        string tld,
        address indexed controller,
        address operator,
        address payee,
        uint16 pirateFeeBps,
        uint16 royaltyBps
    );
    event NamespaceRebound(
        bytes32 indexed namespaceId, address indexed newController, bytes32 authorizationHash, uint64 revision
    );
    event NamespacePaused(bytes32 indexed namespaceId, bytes32 evidenceHash, uint64 observedAt, uint64 revision);
    event AuthorityAttested(
        bytes32 indexed namespaceId,
        bytes32 authorizationHash,
        bytes32 evidenceHash,
        uint64 observedAt,
        uint64 validUntil,
        uint64 revision,
        uint64 freshnessVersion,
        bool issuanceEnabled
    );
    event SuccessorProposed(bytes32 indexed namespaceId, address indexed successor, uint64 activateAfter);
    event SuccessorProposalCleared(bytes32 indexed namespaceId, address indexed successor);
    event SuccessorActivated(bytes32 indexed namespaceId, address indexed successor);
    event TokenExported(
        uint256 indexed tokenId,
        bytes32 indexed namespaceId,
        address indexed successor,
        address holder,
        uint64 recordVersion
    );

    event NamespaceOperatorSet(bytes32 indexed namespaceId, address indexed operator);
    event NamespaceOperatorProposed(
        bytes32 indexed namespaceId, address indexed operator, address indexed pendingOperator
    );
    event NamespaceOperatorHandoverAccepted(
        bytes32 indexed namespaceId, address indexed previousOperator, address indexed newOperator
    );
    event NamespaceOperatorProposalCleared(bytes32 indexed namespaceId, address indexed pendingOperator);
    /// @notice `resetAnnualRenewalPrice` is the fallback tier-0 renewal price applied
    /// only when `retiredOperatorPolicy` is true; it is 0 and unused when false.
    event NamespaceOperatorReplaced(
        bytes32 indexed namespaceId,
        address indexed newOperator,
        address indexed newPayee,
        uint256 resetAnnualRenewalPrice,
        bool retiredOperatorPolicy,
        uint64 overrideEpoch,
        uint64 policyRevision
    );
    event NamespacePayeeSet(bytes32 indexed namespaceId, address indexed payee);
    event PirateFeeBpsChanged(bytes32 indexed namespaceId, uint16 pirateFeeBps);
    event RoyaltyBpsSet(bytes32 indexed namespaceId, uint16 royaltyBps, uint64 policyRevision);
    event SalesEnabledSet(bytes32 indexed namespaceId, bool enabled, uint64 policyRevision);
    event SellerSet(bytes32 indexed namespaceId, address indexed seller, bool allowed);
    event LengthPricesChanged(bytes32 indexed namespaceId, PriceTier[] prices, uint64 policyRevision);
    event PremiumPriceSet(
        bytes32 indexed namespaceId,
        bytes32 indexed nameKey,
        string label,
        uint256 price,
        uint256 annualRenewalPrice,
        uint64 policyRevision
    );
    event PremiumPriceCleared(
        bytes32 indexed namespaceId, bytes32 indexed nameKey, string label, uint64 policyRevision
    );
    event ReservationSet(
        bytes32 indexed namespaceId,
        bytes32 indexed nameKey,
        string label,
        address indexed claimant,
        uint64 policyRevision
    );
    event PolicyConfigured(
        bytes32 indexed namespaceId, uint64 totalClaimLimit, uint8 minFreeLabelLength, uint64 revision
    );
    event ScopeAuthorized(
        bytes32 indexed namespaceId,
        bytes32 indexed communityId,
        bytes32 indexed authorizationHash,
        ScopeAuthorization authorization,
        address submitter,
        address grantSigner,
        uint64 totalClaimLimit,
        uint64 revision
    );
    event ScopeRevoked(
        bytes32 indexed namespaceId, bytes32 indexed communityId, bytes32 indexed authorizationHash, uint64 revision
    );
    event FreeNameClaimed(
        bytes32 indexed namespaceId,
        bytes32 indexed communityId,
        bytes32 indexed requestId,
        bytes32 requestHash,
        bytes32 nameKey,
        string label,
        uint256 tokenId,
        uint64 generation,
        address recipient,
        uint64 expiry,
        uint256 annualRenewalPrice,
        uint16 royaltyBps
    );
    event NameRegistered(
        bytes32 indexed namespaceId,
        bytes32 indexed nameKey,
        string label,
        uint256 indexed tokenId,
        uint64 generation,
        address recipient,
        address payer,
        uint64 expiry,
        uint256 primaryPrice,
        uint256 annualRenewalPrice,
        uint16 royaltyBps,
        uint256 cost
    );
    event NameGifted(bytes32 indexed namespaceId, uint256 indexed tokenId, address indexed recipient, address operator);
    event Renewed(uint256 indexed tokenId, uint64 expiry, address indexed payer, uint256 cost);
    event RevenueCredited(bytes32 indexed namespaceId, address indexed payee, uint256 payeeShare, uint256 pirateShare);
    event Withdrawn(address indexed payee, uint256 amount);
    event RecordSet(uint256 indexed tokenId, bytes32 indexed key, bytes value);
    event RecordsCleared(uint256 indexed tokenId, uint64 recordVersion);
    event RecordManagerSet(uint256 indexed tokenId, address indexed manager);
    event AdminTransferStarted(address indexed pendingAdmin);
    event AdminTransferred(address indexed previousAdmin, address indexed newAdmin);
    event TreasuryChanged(address indexed treasury);
    event Swept(address indexed treasury, uint256 amount);

    error Unauthorized();
    error InvalidConfiguration();
    error InvalidPrices();
    error LengthMismatch();
    error UnsupportedChain();
    error NamespaceUnknown();
    error NamespaceAlreadyExists();
    error AuthorityUnavailable();
    error ScopeUnavailable();
    error SalesDisabled();
    error NotForSale();
    error RevisionMismatch();
    error InvalidClaim();
    error GrantExpired();
    error InvalidSignature();
    error InvalidAttestation();
    error AttestationExpired();
    error CheckerEpochMismatch();
    error InsufficientCheckerSignatures();
    error TimelockActive(uint64 readyAt);
    error FeeAboveMax(uint16 feeBps, uint16 maxFeeBps);
    error RoyaltyAboveMax(uint16 royaltyBps, uint16 maxRoyaltyBps);
    error SuccessorAlreadyActive();
    error SuccessorUnavailable();
    error NamespaceMoved(address successor);
    error NotExportable(Status status);
    error ExportFailed();
    error IssuanceLimit();
    error Unavailable();
    error NotFree();
    error Reserved(address recipient);
    error RequestAlreadyUsed(bytes32 requestHash, uint256 tokenId);
    error RequestConflict();
    error NotActive(uint256 tokenId);
    error NotRenewable(Status status);
    error ExpiryMismatch(uint64 current, uint64 expected);
    error InvalidYears();
    error TermTooLong();
    error DeadlinePassed();
    error CostAboveMax(uint256 cost, uint256 maxCost);
    error RenewalPriceAboveMax(uint256 annualRenewalPrice, uint256 maxAnnualRenewalPrice);
    error RecordTooLarge();

    function PROTOCOL_VERSION() external view returns (uint16);
    function visibleLength(string calldata label) external pure returns (uint256);
    function namespaceIdFor(string memory tld) external pure returns (bytes32);
    function nameKeyFor(bytes32 namespaceId, string memory label) external pure returns (bytes32);
    function tokenIdFor(bytes32 nameKey, uint64 generation) external pure returns (uint256);

    function attestationHash(NamespaceAttestation calldata att) external view returns (bytes32);
    function checkers() external view returns (address[] memory);
    function isChecker(address checker) external view returns (bool);
    function checkerThreshold() external view returns (uint8);
    function checkerEpoch() external view returns (uint64);
    function pendingCheckerAdd(address checker) external view returns (uint64);
    function pendingLowerThreshold() external view returns (uint8 threshold, uint64 readyAt);
    function defaultPirateFeeBps() external view returns (uint16);

    function removeChecker(address checker) external;
    function raiseCheckerThreshold(uint8 newThreshold) external;
    function proposeAddChecker(address checker) external;
    function cancelAddChecker(address checker) external;
    function executeAddChecker(address checker) external;
    function proposeLowerThreshold(uint8 newThreshold) external;
    function cancelLowerThreshold() external;
    function executeLowerThreshold() external;
    function setDefaultPirateFeeBps(uint16 newDefaultFeeBps) external;
    function setPirateFeeBps(bytes32 namespaceId, uint16 newFeeBps) external;

    function openNamespace(
        string calldata tld,
        NamespaceAttestation calldata att,
        bytes[] calldata checkerSigs,
        OpenConfig calldata config
    ) external returns (bytes32 namespaceId);
    function refreshNamespace(NamespaceAttestation calldata att, bytes[] calldata checkerSigs) external;
    function pauseNamespace(NamespaceAttestation calldata att, bytes[] calldata checkerSigs) external;
    function rebindNamespace(
        NamespaceAttestation calldata att,
        bytes[] calldata checkerSigs,
        address newOperator,
        address newPayee,
        uint256 resetAnnualRenewalPrice
    ) external;

    function setNamespaceIssuance(bytes32 namespaceId, bool enabled) external;
    function setNamespaceOperator(
        bytes32 namespaceId,
        address newOperator,
        address newPayee,
        uint256 resetAnnualRenewalPrice,
        bool retireOperatorPolicy
    ) external;
    function proposeNamespaceOperator(bytes32 namespaceId, address newOperator) external;
    function acceptNamespaceOperator(bytes32 namespaceId) external;
    function cancelNamespaceOperatorProposal(bytes32 namespaceId) external;
    function pendingNamespaceOperator(bytes32 namespaceId) external view returns (address);
    function configurePolicy(bytes32 namespaceId, uint64 totalClaimLimit, uint8 minFreeLabelLength) external;
    function scopeAuthorizationHash(ScopeAuthorization calldata authorization) external view returns (bytes32);
    function authorizeScope(
        ScopeAuthorization calldata authorization,
        address submitter,
        address grantSigner,
        uint64 totalClaimLimit,
        uint64 expectedRevision
    ) external;
    function revokeScope(bytes32 namespaceId, bytes32 communityId, uint64 expectedRevision) external;

    function proposeSuccessor(bytes32 namespaceId, address successor) external;
    function cancelSuccessor(bytes32 namespaceId) external;
    function activateSuccessor(bytes32 namespaceId) external;
    function successor(bytes32 namespaceId) external view returns (SuccessorState memory);
    function exportToken(uint256 tokenId) external;

    function setLengthPrices(bytes32 namespaceId, PriceTier[] calldata prices) external;
    function setPremiumPrices(bytes32 namespaceId, LabelPrice[] calldata entries) external;
    function clearPremiumPrices(bytes32 namespaceId, string[] calldata labels) external;
    function setReservations(bytes32 namespaceId, string[] calldata labels, address[] calldata claimants) external;
    function setRoyaltyBps(bytes32 namespaceId, uint16 royaltyBps) external;
    function setSalesEnabled(bytes32 namespaceId, bool enabled) external;
    function setSeller(bytes32 namespaceId, address seller, bool allowed) external;
    function isSeller(bytes32 namespaceId, address seller) external view returns (bool);
    function setNamespacePayee(bytes32 namespaceId, address newPayee) external;

    function authority(bytes32 namespaceId) external view returns (Authority memory);
    function saleConfig(bytes32 namespaceId) external view returns (SaleConfig memory);
    function lengthPrices(bytes32 namespaceId) external view returns (PriceTier[] memory);
    function priceOf(bytes32 namespaceId, string calldata label)
        external
        view
        returns (uint256 primaryPrice, uint256 annualRenewalPrice);
    function premiumPriceOf(bytes32 namespaceId, string calldata label)
        external
        view
        returns (bool set, uint256 primaryPrice, uint256 annualRenewalPrice);
    function reservedFor(bytes32 namespaceId, string calldata label) external view returns (address);
    function available(bytes32 namespaceId, string calldata label) external view returns (bool);
    function policy(bytes32 namespaceId) external view returns (Policy memory);
    function scope(bytes32 namespaceId, bytes32 communityId) external view returns (Scope memory);
    function quote(bytes32 namespaceId, bytes32 communityId, string calldata label)
        external
        view
        returns (NameQuote memory);
    function quotePaid(bytes32 namespaceId, string calldata label, uint8 years_)
        external
        view
        returns (PaidQuote memory);
    function claimReceipt(bytes32 namespaceId, bytes32 communityId, bytes32 requestId)
        external
        view
        returns (ClaimReceipt memory);
    function requestHash(FreeClaim calldata c) external view returns (bytes32);
    function claimFreeName(FreeClaim calldata c, bytes calldata grantSignature) external returns (uint256 tokenId);
    function register(
        bytes32 namespaceId,
        string calldata label,
        uint8 years_,
        address recipient,
        uint256 maxCost,
        uint256 maxAnnualRenewalPrice,
        uint16 maxRoyaltyBps,
        uint256 deadline
    ) external returns (uint256 tokenId);
    function sell(bytes32 namespaceId, string calldata label, uint8 years_, address recipient, uint256 price)
        external
        returns (uint256 tokenId);
    function gift(bytes32 namespaceId, string calldata label, address recipient) external returns (uint256 tokenId);
    function renew(uint256 tokenId, uint8 years_, uint64 expectedExpiry, uint256 maxCost, uint256 deadline) external;
    function setRecord(uint256 tokenId, bytes32 key, bytes calldata value) external;
    function setRecordManager(uint256 tokenId, address manager) external;
    function withdraw(address payee) external returns (uint256 amount);
    function sweep() external;

    function currentToken(bytes32 namespaceId, string calldata label)
        external
        view
        returns (uint256 tokenId, uint64 generation, Status status_);
    function status(uint256 tokenId) external view returns (Status);
    function namespaceOf(uint256 tokenId) external view returns (bytes32);
    function nameKeyOf(uint256 tokenId) external view returns (bytes32);
    function generationOf(uint256 tokenId) external view returns (uint64);
    function labelOf(uint256 tokenId) external view returns (string memory);
    function expiresAt(uint256 tokenId) external view returns (uint64);
    function lockedRenewalPrice(uint256 tokenId) external view returns (uint256);
    function lockedRoyaltyBps(uint256 tokenId) external view returns (uint16);
    function record(uint256 tokenId, bytes32 key) external view returns (bytes memory);
    function recordVersion(uint256 tokenId) external view returns (uint64);
    function recordManager(uint256 tokenId) external view returns (address);
    function effectiveOwner(uint256 tokenId) external view returns (address);
    function registrant(uint256 tokenId) external view returns (address);
    function paymentToken() external view returns (address);
    function owedBalance(address payee) external view returns (uint256);
    function pirateOwed() external view returns (uint256);
    function totalPayeeOwed() external view returns (uint256);
}
