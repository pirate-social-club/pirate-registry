// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Normative core interface; generated implementation ABI also includes ERC-721.
interface ISharedNameRegistryV5 {
    enum Status {
        Unknown,
        Active,
        Grace,
        Released,
        Superseded
    }

    struct Authority {
        string tld;
        bytes32 authorizationHash;
        bytes32 evidenceHash;
        uint64 observedAt;
        uint64 validUntil;
        uint64 maxAuthorityLifetime;
        uint64 revision;
        uint64 freshnessVersion;
        bool migrationRequired;
        bool issuanceEnabled;
        bool opened;
        bytes32 migrationManifestHash;
    }

    struct SaleConfig {
        address operator;
        address payee;
        uint16 pirateFeeBps;
        bool salesEnabled;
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

    struct Policy {
        uint64 totalClaimLimit;
        uint64 totalClaims;
        uint64 revision;
        uint8 minFreeLabelLength;
        bool configured;
    }

    /// @notice External evidence is attested by the registry admin; the hash is not an HNS proof.
    struct ScopeAuthorization {
        bytes32 namespaceId;
        bytes32 communityId;
        bytes32 installationId;
        address controller;
        bytes32 namespaceAuthorizationHash;
        uint64 namespaceAuthorizationRevision;
        bytes32 evidenceHash;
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
        address payee;
        uint64 authorityValidUntil;
        bool purchasable;
    }

    struct ClaimReceipt {
        bytes32 requestHash;
        uint256 tokenId;
        uint64 blockNumber;
    }

    struct ImportedRecord {
        bytes32 key;
        bytes value;
    }

    struct ImportedName {
        string label;
        address holder;
        uint64 expiry;
        uint256 annualRenewalPrice;
        ImportedRecord[] records;
    }

    event NamespaceRegistered(
        bytes32 indexed namespaceId,
        string tld,
        bool migrationRequired,
        address operator,
        address payee,
        uint16 pirateFeeBps,
        uint64 maxAuthorityLifetime,
        uint256 annualRenewalPrice
    );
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
    event MigrationCompleted(bytes32 indexed namespaceId, bytes32 indexed migrationManifestHash);
    event MaxAuthorityLifetimeSet(bytes32 indexed namespaceId, uint64 maxAuthorityLifetime);
    event NamespaceOperatorSet(bytes32 indexed namespaceId, address indexed operator);
    event NamespaceOperatorProposed(
        bytes32 indexed namespaceId, address indexed operator, address indexed pendingOperator
    );
    event NamespaceOperatorHandoverAccepted(
        bytes32 indexed namespaceId, address indexed previousOperator, address indexed newOperator
    );
    event NamespaceOperatorProposalCleared(bytes32 indexed namespaceId, address indexed pendingOperator);
    event NamespaceOperatorReplaced(
        bytes32 indexed namespaceId,
        address indexed newOperator,
        address indexed newPayee,
        uint256 annualRenewalPrice,
        bool retiredOperatorPolicy,
        uint64 overrideEpoch,
        uint64 policyRevision
    );
    event NamespacePayeeSet(bytes32 indexed namespaceId, address indexed payee);
    event PirateFeeBpsChanged(bytes32 indexed namespaceId, uint16 pirateFeeBps);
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
        uint256 annualRenewalPrice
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
        uint256 cost
    );
    event NameImported(
        bytes32 indexed namespaceId,
        bytes32 indexed nameKey,
        string label,
        uint256 indexed tokenId,
        uint64 generation,
        address holder,
        uint64 expiry,
        uint256 annualRenewalPrice
    );
    event Renewed(uint256 indexed tokenId, uint64 expiry, address indexed payer, uint256 cost);
    event RevenueCredited(bytes32 indexed namespaceId, address indexed payee, uint256 payeeShare, uint256 pirateShare);
    event Withdrawn(address indexed payee, uint256 amount);
    event RecordSet(uint256 indexed tokenId, bytes32 indexed key, bytes value);
    event RecordsCleared(uint256 indexed tokenId, uint64 recordVersion);
    event RecordManagerSet(uint256 indexed tokenId, address indexed manager);
    event AdminTransferStarted(address indexed pendingAdmin);
    event AdminTransferred(address indexed previousAdmin, address indexed newAdmin);
    event RefresherChanged(address indexed refresher);
    event TreasuryChanged(address indexed treasury);
    event Swept(address indexed treasury, uint256 amount);

    error Unauthorized();
    error InvalidConfiguration();
    error InvalidPrices();
    error LengthMismatch();
    error UnsupportedChain();
    error NamespaceUnknown();
    error NamespaceAlreadyOpened();
    error AuthorityUnavailable();
    error ScopeUnavailable();
    error SalesDisabled();
    error NotForSale();
    error MigrationRequired();
    error RevisionMismatch();
    error InvalidClaim();
    error GrantExpired();
    error InvalidSignature();
    error IssuanceLimit();
    error Unavailable();
    error NotFree();
    error Reserved(address recipient);
    error RequestAlreadyUsed(bytes32 requestHash, uint256 tokenId);
    error RequestConflict();
    error NotActive(uint256 tokenId);
    error NotRenewable(Status status);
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

    function registerNamespace(
        string calldata tld,
        bool migrationRequired,
        address operator_,
        address payee_,
        uint16 pirateFeeBps_,
        uint64 maxAuthorityLifetime_,
        uint256 initialAnnualRenewalPrice_
    ) external returns (bytes32);
    function attestNamespace(
        bytes32 namespaceId,
        bytes32 authorizationHash,
        bytes32 evidenceHash,
        uint64 observedAt,
        uint64 validUntil,
        bool issuanceEnabled,
        bytes32 migrationManifestHash
    ) external;
    function rebindNamespace(
        bytes32 namespaceId,
        bytes32 authorizationHash,
        bytes32 evidenceHash,
        uint64 observedAt,
        uint64 validUntil,
        bool issuanceEnabled,
        address newPayee
    ) external;
    function refreshNamespace(
        bytes32 namespaceId,
        bytes32 authorizationHash,
        bytes32 evidenceHash,
        uint64 observedAt,
        uint64 validUntil,
        uint64 expectedRevision,
        uint64 expectedFreshnessVersion
    ) external;
    function setNamespaceIssuance(bytes32 namespaceId, bool enabled) external;
    function setMaxAuthorityLifetime(bytes32 namespaceId, uint64 maxLifetime) external;
    function setNamespaceOperator(
        bytes32 namespaceId,
        address newOperator,
        address newPayee,
        uint256 newAnnualRenewalPrice,
        bool retireOperatorPolicy
    ) external;
    function proposeNamespaceOperator(bytes32 namespaceId, address newOperator) external;
    function acceptNamespaceOperator(bytes32 namespaceId) external;
    function cancelNamespaceOperatorProposal(bytes32 namespaceId) external;
    function pendingNamespaceOperator(bytes32 namespaceId) external view returns (address);
    function setPirateFeeBps(bytes32 namespaceId, uint16 newFeeBps) external;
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
    function importNames(bytes32 namespaceId, ImportedName[] calldata entries) external;

    function setLengthPrices(bytes32 namespaceId, PriceTier[] calldata prices) external;
    function setPremiumPrices(bytes32 namespaceId, LabelPrice[] calldata entries) external;
    function clearPremiumPrices(bytes32 namespaceId, string[] calldata labels) external;
    function setReservations(bytes32 namespaceId, string[] calldata labels, address[] calldata claimants) external;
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
    function requestHash(FreeClaim calldata claim) external view returns (bytes32);
    function claimFreeName(FreeClaim calldata claim, bytes calldata grantSignature) external returns (uint256);
    function register(
        bytes32 namespaceId,
        string calldata label,
        uint8 years_,
        address recipient,
        uint256 maxCost,
        uint256 maxAnnualRenewalPrice,
        uint256 deadline
    ) external returns (uint256);
    function sell(bytes32 namespaceId, string calldata label, uint8 years_, address recipient, uint256 price)
        external
        returns (uint256);
    function claimReceipt(bytes32 communityId, bytes32 requestId) external view returns (ClaimReceipt memory);
    function currentToken(bytes32 namespaceId, string calldata label)
        external
        view
        returns (uint256 tokenId, uint64 generation, Status status_);
    function status(uint256 tokenId) external view returns (Status);
    function namespaceOf(uint256 tokenId) external view returns (bytes32);
    function nameKeyOf(uint256 tokenId) external view returns (bytes32);
    function generationOf(uint256 tokenId) external view returns (uint64);
    function labelOf(uint256 tokenId) external view returns (string memory);
    function effectiveOwner(uint256 tokenId) external view returns (address);
    function registrant(uint256 tokenId) external view returns (address);
    function expiresAt(uint256 tokenId) external view returns (uint64);
    function lockedRenewalPrice(uint256 tokenId) external view returns (uint256);
    function paymentToken() external view returns (address);
    function renew(uint256 tokenId, uint8 years_, uint256 maxCost, uint256 deadline) external;
    function setRecord(uint256 tokenId, bytes32 key, bytes calldata value) external;
    function setRecordManager(uint256 tokenId, address manager) external;
    function record(uint256 tokenId, bytes32 key) external view returns (bytes memory);
    function recordVersion(uint256 tokenId) external view returns (uint64);
    function recordManager(uint256 tokenId) external view returns (address);
    function owedBalance(address payee) external view returns (uint256);
    function pirateOwed() external view returns (uint256);
    function totalPayeeOwed() external view returns (uint256);
    function withdraw(address payee) external returns (uint256);
    function sweep() external;

    function refresher() external view returns (address);
    function setRefresher(address newRefresher) external;
    function transferAdmin(address newAdmin) external;
    function acceptAdmin() external;
    function setTreasury(address treasury_) external;
}
