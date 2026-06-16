# Multi-Signer VPA Integration Specifications

## Executive Summary

This document defines the architecture and specifications for integrating multi-signer support into the Validator Priority Assigner (VPA) system. The design enables high-throughput data markets while maintaining the sophisticated priority-based coordination system.

## Multi-Signer Architecture Overview

### Design Principles

1. **Non-Custodial**: Each signer uses their own private key
2. **Flexible Authorization**: Support for multiple authorized addresses per validator
3. **Backward Compatibility**: Single-signer setups continue unchanged
4. **High Throughput**: Parallel submissions from multiple signers
5. **Security First**: Granular access control and auditability

### Architecture Components

```mermaid
graph TD
    Validator[Validator Node] --> AS[Authorized Signers]
    AS --> S1[Signer 1]
    AS --> S2[Signer 2]
    AS --> SN[Signer N]

    S1 -->|submitSubmissionBatch| PS[ProtocolState]
    S2 -->|submitSubmissionBatch| PS
    SN -->|submitSubmissionBatch| PS

    PS -->|canValidatorSubmit| VPA[ValidatorPriorityAssigner]
    VPA -->|getValidatorIdFromSigner| VS[ValidatorState]
    VS -->|signerToNodeId| VPA
    VS -->|authorizedSigners| VPA
```

## ValidatorState Contract Enhancements

### 1. Data Structures

#### Authorized Signer Mappings
```solidity
// Core mappings for multi-signer support
mapping(uint256 nodeId => address[]) public authorizedSigners;
mapping(address => uint256) public signerToNodeId;
mapping(address => bool) public isAuthorizedSigner;
mapping(address => address[]) public signersByValidator;

// Enhanced NodeInfo structure
struct NodeInfo {
    address validatorAddress;        // Primary address (backward compatibility)
    address[] authorizedSigners;     // All authorized signers
    uint256 signerCount;           // Number of authorized signers
    mapping(address => bool) isSignerAuthorized; // Fast lookup
    // ... existing fields preserved
}
```

#### Signer Management Events
```solidity
event AuthorizedSignerAdded(uint256 indexed nodeId, address indexed signerAddress, uint256 timestamp);
event AuthorizedSignerRemoved(uint256 indexed nodeId, address indexed signerAddress, uint256 timestamp);
event SignerAuthorizationUpdated(uint256 indexed nodeId, uint256 signerCount, uint256 timestamp);
```

### 2. Core Functions

#### Signer Authorization Management
```solidity
/**
 * @dev Add an authorized signer for a validator node
 * @param nodeId The validator node ID
 * @param signerAddress The address to authorize
 * @notice Only contract owner can authorize signers
 * @notice Emits AuthorizedSignerAdded event
 */
function addAuthorizedSigner(uint256 nodeId, address signerAddress) external onlyOwner {
    require(nodeId > 0 && nodeId <= totalNodeCount, "Invalid node ID");
    require(signerAddress != address(0), "Invalid signer address");
    require(!isAuthorizedSigner[signerAddress], "Signer already authorized");

    // Add to authorized signers array
    authorizedSigners[nodeId].push(signerAddress);
    signerToNodeId[signerAddress] = nodeId;
    isAuthorizedSigner[signerAddress] = true;

    // Update NodeInfo
    nodeInfo[nodeId].authorizedSigners.push(signerAddress);
    nodeInfo[nodeId].isSignerAuthorized[signerAddress] = true;
    nodeInfo[nodeId].signerCount++;

    // Update reverse lookup
    signersByValidator[nodeInfo[nodeId].validatorAddress].push(signerAddress);

    emit AuthorizedSignerAdded(nodeId, signerAddress, block.timestamp);
    emit SignerAuthorizationUpdated(nodeId, nodeInfo[nodeId].signerCount, block.timestamp);
}

/**
 * @dev Remove an authorized signer
 * @param signerAddress The signer address to remove
 * @notice Only contract owner can remove signers
 * @notice Emits AuthorizedSignerRemoved event
 */
function removeAuthorizedSigner(address signerAddress) external onlyOwner {
    require(isAuthorizedSigner[signerAddress], "Signer not authorized");

    uint256 nodeId = signerToNodeId[signerAddress];
    address validatorAddress = nodeInfo[nodeId].validatorAddress;

    // Remove from authorizedSigners array
    _removeFromArray(authorizedSigners[nodeId], signerAddress);
    _removeFromArray(signersByValidator[validatorAddress], signerAddress);

    // Clear mappings
    delete isAuthorizedSigner[signerAddress];
    delete signerToNodeId[signerAddress];

    // Update NodeInfo
    nodeInfo[nodeId].isSignerAuthorized[signerAddress] = false;
    nodeInfo[nodeId].signerCount--;

    emit AuthorizedSignerRemoved(nodeId, signerAddress, block.timestamp);
    emit SignerAuthorizationUpdated(nodeId, nodeInfo[nodeId].signerCount, block.timestamp);
}

/**
 * @dev Get validator ID from any authorized signer address
 * @param signerAddress The signer address to lookup
 * @return validatorId The validator node ID, 0 if not authorized
 */
function getValidatorIdFromSigner(address signerAddress) external view returns (uint256) {
    // Fast path: check if authorized signer
    if (isAuthorizedSigner[signerAddress]) {
        return signerToNodeId[signerAddress];
    }

    // Backward compatibility: check primary validator addresses
    for (uint256 i = 1; i <= totalNodeCount; i++) {
        if (nodeInfo[i].validatorAddress == signerAddress) {
            return i;
        }
    }

    return 0; // Not found
}

/**
 * @dev Get all authorized signers for a validator
 * @param nodeId The validator node ID
 * @return Array of authorized signer addresses
 */
function getAuthorizedSigners(uint256 nodeId) external view returns (address[] memory) {
    if (nodeId == 0 || nodeId > totalNodeCount) {
        return new address[](0);
    }
    return authorizedSigners[nodeId];
}

/**
 * @dev Check if an address is authorized to submit for a validator
 * @param nodeId The validator node ID
 * @param signerAddress The address to check
 * @return True if authorized, false otherwise
 */
function isSignerAuthorizedForNode(uint256 nodeId, address signerAddress) external view returns (bool) {
    if (nodeId == 0 || nodeId > totalNodeCount) {
        return false;
    }

    return nodeInfo[nodeId].validatorAddress == signerAddress ||
           nodeInfo[nodeId].isSignerAuthorized[signerAddress];
}
```

### 3. Utility Functions

```solidity
/**
 * @dev Internal function to remove address from array
 * @param array The address array to modify
 * @param toRemove The address to remove
 */
function _removeFromArray(address[] storage array, address toRemove) internal {
    uint256 length = array.length;
    for (uint256 i = 0; i < length; i++) {
        if (array[i] == toRemove) {
            array[i] = array[length - 1];
            array.pop();
            break;
        }
    }
}

/**
 * @dev Batch add multiple authorized signers
 * @param nodeId The validator node ID
 * @param signerAddresses Array of signer addresses to add
 */
function batchAddAuthorizedSigners(uint256 nodeId, address[] memory signerAddresses) external onlyOwner {
    for (uint256 i = 0; i < signerAddresses.length; i++) {
        addAuthorizedSigner(nodeId, signerAddresses[i]);
    }
}

/**
 * @dev Batch remove multiple authorized signers
 * @param signerAddresses Array of signer addresses to remove
 */
function batchRemoveAuthorizedSigners(address[] memory signerAddresses) external onlyOwner {
    for (uint256 i = 0; i < signerAddresses.length; i++) {
        removeAuthorizedSigner(signerAddresses[i]);
    }
}
```

## ValidatorPriorityAssigner Contract Enhancements

### 1. Enhanced Constructor

```solidity
function initialize(
    address initialOwner,
    address _validatorState
) initializer public {
    __Ownable_init(initialOwner);
    __UUPSUpgradeable_init();

    require(_validatorState != address(0), "Invalid ValidatorState address");
    require(initialOwner != address(0), "Invalid owner address");

    validatorState = PowerloomValidatorNodes(payable(_validatorState));
    owner = initialOwner;
    validatorPriorityCount = 10; // Default to 10 validators
}
```

### 2. Enhanced Authorization Logic

```solidity
/**
 * @dev Enhanced canValidatorSubmit with multi-signer support
 * @param dataMarket The data market contract address
 * @param epochId The epoch ID to check submission eligibility for
 * @param submitterAddress The submitter address (any authorized signer)
 * @return canSubmit True if validator can submit
 */
function canValidatorSubmit(address dataMarket, uint256 epochId, address submitterAddress) external view returns (bool) {
    // Input validation
    if (dataMarket == address(0)) {
        revert("Invalid data market address");
    }
    if (submitterAddress == address(0)) {
        revert("Submitter not initialized");
    }

    // Get data market interface
    PowerloomDataMarket market = PowerloomDataMarket(dataMarket);

    // Check if epoch has been released
    (, , uint256 currentEpoch) = market.currentEpoch();
    if (currentEpoch == 0) {
        revert("No epoch available in data market");
    }
    if (epochId > currentEpoch) {
        revert("Epoch not released");
    }

    // Check if priorities have been assigned for this epoch
    if (historicalPriorities[dataMarket][epochId].length == 0) {
        revert("Priorities not assigned");
    }

    // ENHANCED: Get validator ID from any authorized signer
    uint256 validatorId = validatorState.getValidatorIdFromSigner(submitterAddress);
    if (validatorId == 0) {
        revert("Submitter not authorized for any validator");
    }

    // Get priority for this validator
    uint256 priority = getHistoricalPriority(dataMarket, epochId, validatorId);
    if (priority == 0) {
        revert("Validator not allowed to submit for epoch");
    }

    // Existing window timing logic (PRESERVED)
    (uint256 epochReleaseTime, ,) = market.epochInfo(epochId);
    (uint256 preSubmissionWindow, uint256 p1SubmissionWindow, uint256 pNSubmissionWindow) = market.getSubmissionWindows();

    uint256 submissionStartTime;
    uint256 submissionEndTime;

    if (priority == 1) {
        // Priority 1 validators: immediate access after pre-submission
        submissionStartTime = epochReleaseTime + preSubmissionWindow;
        submissionEndTime = epochReleaseTime + preSubmissionWindow + p1SubmissionWindow;
    } else {
        // Priority N validators: staggered access
        uint256 priorityDelay = pNSubmissionWindow * (priority - 1);
        submissionStartTime = epochReleaseTime + preSubmissionWindow + p1SubmissionWindow + priorityDelay;
        submissionEndTime = epochReleaseTime + preSubmissionWindow + p1SubmissionWindow + (pNSubmissionWindow * priority);
    }

    // Check submission window timing
    uint256 currentTime = block.timestamp;

    if (currentTime < submissionStartTime) {
        revert("Submission window not open");
    }

    if (currentTime > submissionEndTime) {
        revert("Submission window closed");
    }

    return true;
}
```

### 3. Multi-Signer Query Functions

```solidity
/**
 * @dev Get validator priority for any authorized signer
 * @param dataMarket The data market address
 * @param epochId The epoch ID
 * @param signerAddress Any authorized signer address
 * @return priority The validator's priority, 0 if not authorized
 */
function getPriorityForSigner(address dataMarket, uint256 epochId, address signerAddress) external view returns (uint256) {
    uint256 validatorId = validatorState.getValidatorIdFromSigner(signerAddress);
    if (validatorId == 0) {
        return 0; // Not authorized
    }
    return getHistoricalPriority(dataMarket, epochId, validatorId);
}

/**
 * @dev Check if multiple signers can submit for the same validator
 * @param dataMarket The data market address
 * @param epochId The epoch ID
 * @param signerAddresses Array of signer addresses
 * @return canSubmit Array indicating which signers can submit
 * @return validatorId The validator ID for all signers (0 if mixed)
 */
function checkMultiSignerEligibility(
    address dataMarket,
    uint256 epochId,
    address[] memory signerAddresses
) external view returns (bool[] memory canSubmit, uint256 validatorId) {
    canSubmit = new bool[](signerAddresses.length);
    uint256 foundValidatorId = 0;

    for (uint256 i = 0; i < signerAddresses.length; i++) {
        try this.canValidatorSubmit(dataMarket, epochId, signerAddresses[i]) returns (bool allowed) {
            canSubmit[i] = allowed;

            if (allowed) {
                uint256 currentValidatorId = validatorState.getValidatorIdFromSigner(signerAddresses[i]);
                if (foundValidatorId == 0) {
                    foundValidatorId = currentValidatorId;
                } else if (foundValidatorId != currentValidatorId) {
                    // Mixed validator IDs - return 0 to indicate inconsistency
                    validatorId = 0;
                    return (canSubmit, 0);
                }
            }
        } catch {
            canSubmit[i] = false;
        }
    }

    validatorId = foundValidatorId;
    return (canSubmit, validatorId);
}
```

## High-Throughput Data Market Support

### 1. Parallel Submission Architecture

#### Submission Coordination
```mermaid
sequenceDiagram
    participant S1 as Signer 1
    participant S2 as Signer 2
    participant S3 as Signer 3
    participant VPA as VPA
    participant PS as ProtocolState
    participant DM as DataMarket

    Note over S1,S3: Same validator, different signers
    S1->>VPA: canValidatorSubmit(dataMarket, epoch, S1.address)
    VPA-->>S1: true (priority 1)
    S1->>PS: submitSubmissionBatch(...)
    PS->>DM: submitSubmissionBatch(...)

    S2->>VPA: canValidatorSubmit(dataMarket, epoch, S2.address)
    VPA-->>S2: true (priority 1)
    S2->>PS: submitSubmissionBatch(...)
    PS->>DM: submitSubmissionBatch(...)

    S3->>VPA: canValidatorSubmit(dataMarket, epoch, S3.address)
    VPA-->>S3: false (priority 2, window not open)
    S3->>VPA: canValidatorSubmit(dataMarket, epoch, S3.address)
    VPA-->>S3: true (priority 2, window open)
    S3->>PS: submitSubmissionBatch(...)
    PS->>DM: submitSubmissionBatch(...)
```

### 2. Load Balancing Strategies

#### Priority-Based Load Distribution
- **Priority 1**: Primary submission signers, immediate access
- **Priority 2-N**: Secondary signers for redundancy and load distribution
- **Fallback Mechanism**: Lower priority signers if higher ones miss windows

#### Gas Optimization Patterns
```solidity
// Batch submission optimization
function batchSubmitForValidator(
    address dataMarket,
    uint256 epochId,
    BatchSubmission[] memory submissions
) external {
    // Single authorization check for multiple submissions
    require(canValidatorSubmit(dataMarket, epochId, msg.sender), "Not authorized");

    for (uint256 i = 0; i < submissions.length; i++) {
        // Submit each batch without repeated authorization checks
        _submitSingleBatch(submissions[i]);
    }
}
```

### 3. Relayer Support Architecture

#### Non-Custodial Delegation Pattern
```solidity
// EIP-712 based delegation signature
struct DelegationSignature {
    address validator;
    address delegatedSigner;
    uint256 nonce;
    uint256 deadline;
    bytes signature;
}

/**
 * @dev Allow delegated submission with EIP-712 signature
 * @param delegation The delegation information
 * @param batchSubmission The batch to submit
 */
function submitWithDelegation(
    DelegationSignature memory delegation,
    BatchSubmission memory batchSubmission
) external {
    // Verify delegation signature
    require(verifyDelegation(delegation), "Invalid delegation");
    require(block.timestamp <= delegation.deadline, "Delegation expired");

    // Proceed with submission as delegated signer
    require(canValidatorSubmit(batchSubmission.dataMarket, batchSubmission.epochId, delegation.delegatedSigner), "Not authorized");
    // ... submission logic
}
```

## Integration with DSV System

### 1. DSV Aggregator Enhancements

#### Multi-Signer Configuration
```go
// Enhanced configuration structure
type ValidatorSignerConfig struct {
    ValidatorID      uint64
    PrimaryAddress   string
    SignerAddresses  []string
    PrivateKeys      []string // Secure key management
}

// Multi-signer submission pool
type SignerPool struct {
    signers        []*SignerClient
    activeSigners  map[string]bool
    loadBalancer   *LoadBalancer
}

// Enhanced priority checking
func (sp *SignerPool) CheckSubmitterEligibility(
    dataMarket string,
    epochID uint64,
    submitterAddress string
) (*PriorityInfo, error) {
    // Check if submitter is authorized for any validator
    validatorID, err := sp.vpaClient.GetValidatorIdFromSigner(submitterAddress)
    if err != nil {
        return nil, fmt.Errorf("not authorized signer: %w", err)
    }

    // Get priority for the validator
    return sp.vpaClient.GetPriorityInfo(dataMarket, epochID, validatorID)
}
```

#### Parallel Submission Strategy
```go
func (sp *SignerPool) SubmitBatchParallel(
    epochID uint64,
    batch *FinalizedBatch,
    concurrency int
) ([]*SubmissionResult, error) {
    results := make([]*SubmissionResult, 0)
    resultChan := make(chan *SubmissionResult, concurrency)

    // Submit with multiple signers in parallel
    for i := 0; i < concurrency && i < len(sp.signers); i++ {
        go func(signerIndex int) {
            signer := sp.signers[signerIndex]
            result, err := signer.SubmitBatch(epochID, batch)
            if err != nil {
                resultChan <- &SubmissionResult{
                    SignerIndex: signerIndex,
                    Success:     false,
                    Error:       err,
                }
                return
            }
            resultChan <- result
        }(i)
    }

    // Collect results
    for i := 0; i < concurrency; i++ {
        result := <-resultChan
        results = append(results, result)

        // Return first successful submission
        if result.Success {
            return []*SubmissionResult{result}, nil
        }
    }

    return results, fmt.Errorf("all submissions failed")
}
```

### 2. Monitoring and Observability

#### Multi-Signer Metrics
```go
type MultiSignerMetrics struct {
    ActiveSigners     int
    SubmissionCount   map[string]int64 // signer -> count
    SuccessRate       map[string]float64 // signer -> success rate
    PriorityDistribution map[int]int64 // priority -> validator count
    LoadDistribution  map[string]float64 // signer -> submission percentage
}

func (m *MultiSignerMetrics) UpdateSubmissionMetrics(
    signerAddress string,
    priority int,
    success bool
) {
    m.SubmissionCount[signerAddress]++
    if success {
        m.SuccessRate[signerAddress] = calculateSuccessRate(signerAddress)
    }
    m.PriorityDistribution[priority]++
    m.LoadDistribution[signerAddress] = calculateLoadPercentage(signerAddress)
}
```

## Security Considerations

### 1. Access Control

#### Granular Authorization
- **Owner-only Management**: Only contract owner can add/remove signers
- **Validator Isolation**: Each validator's signers are isolated
- **Audit Trail**: Complete event log of all authorization changes
- **Revocation**: Immediate signer revocation capability

#### Non-Custodial Security
- **Private Key Control**: Each signer controls their own private key
- **No Key Sharing**: Validators never share private keys with signers
- **Delegation Support**: Optional EIP-712 based delegation for relayers
- **Replay Protection**: Nonce-based protection for delegated submissions

### 2. Economic Security

#### Gas Cost Management
- **Efficient Lookups**: Direct mapping for signer-to-validator resolution
- **Batch Operations**: Support for multiple submissions per transaction
- **Cost Distribution**: Gas costs distributed across multiple signers
- **Spending Limits**: Optional per-signer spending limits

#### Slashing and Penalties
```solidity
// Optional slashing for malicious signers
mapping(address => uint256) public signerSlashBalance;
mapping(address => uint256) public violationCount;

function slashSigner(address signerAddress, uint256 amount) external onlyOwner {
    require(isAuthorizedSigner[signerAddress], "Not authorized signer");
    require(signerSlashBalance[signerAddress] >= amount, "Insufficient balance");

    signerSlashBalance[signerAddress] -= amount;
    violationCount[signerAddress]++;

    emit SignerSlashed(signerAddress, amount, block.timestamp);
}
```

## Implementation Phases

### Phase 1: Core Multi-Signer Support (Week 1-2)
1. Implement ValidatorState authorized signer mappings
2. Add signer management functions
3. Enhance VPA canValidatorSubmit logic
4. Maintain backward compatibility

### Phase 2: High-Throughput Optimizations (Week 3-4)
1. Implement parallel submission support
2. Add batch operation capabilities
3. Optimize gas usage and load distribution
4. Enhanced monitoring and metrics

### Phase 3: Relayer Integration (Week 5-6)
1. Implement EIP-712 delegation system
2. Add non-custodial relayer support
3. Implement slashing and penalty mechanisms
4. Comprehensive testing and security audit

### Phase 4: Production Deployment (Week 7-8)
1. Deployment to testnet
2. Stress testing with high throughput scenarios
3. Performance optimization and tuning
4. Documentation and operator training

## Implementation Status - ✅ COMPLETED (November 20, 2025)

### ✅ Successfully Implemented & Deployed to BDS DevNet

**Production Deployment Results:**
- **Contracts Deployed**: ValidatorState, ValidatorPriorityAssigner, and supporting contracts live on BDS devnet
- **Multi-Signer Configuration**: Multiple authorized signers successfully configured per validator
- **Security Verified**: Signer isolation enforced between validators
- **High Throughput Enabled**: Parallel batch submissions operational via relayer-py
- **End-to-End Working**: ✅ Complete integration validated with successful on-chain submissions

### ✅ Key Features Delivered:
1. **Multi-Signer Mappings**: `nodeAuthorizedSigners`, `signerToNodeId`, `isAuthorizedSigner`
2. **Signer Management**: `addAuthorizedSigner()`, `removeAuthorizedSigner()` functions
3. **VPA Enhancement**: `canValidatorSubmit()` supports any authorized signer
4. **Deployment Integration**: Environment-based multi-signer configuration
5. **relayer-py Integration**: Multi-signer load balancing via PM2 workers
6. **End-to-End Flow**: Aggregator → relayer-py → ProtocolState → DataMarket → On-chain ✅

### ✅ End-to-End Validation (November 20, 2025)
- **On-Chain Submissions**: Verified on BDS devnet (tx `0x95fce642f47c4c84a4905b53ba56ba28c6cd834ade9ab4f1c1b468e65276a22c`)
- **Multi-Signer Load Balancing**: ✅ Operational via relayer-py
- **Priority-Based Submission**: ✅ Working correctly with window timing
- **Configuration Management**: ✅ All settings via environment variables

## Conclusion

The multi-signer VPA integration has been **successfully implemented and deployed** to BDS devnet, providing a robust foundation for high-throughput data markets while maintaining the sophisticated priority-based coordination system.

### ✅ Production-Ready Achievement:
The architecture now supports both current single-signer operations and advanced multi-signer scenarios without breaking changes, enabling validators to scale their submission capacity while maintaining security, auditability, and economic incentives.

**Deployment Status**: 🚀 **LIVE ON BDS DEVNET** - November 17, 2025
**End-to-End Status**: ✅ **FULLY OPERATIONAL** - November 20, 2025

### End-to-End Integration Complete
- ✅ DSV aggregator integrated with relayer-py
- ✅ Multi-signer load balancing operational
- ✅ Priority-based submission windows working correctly
- ✅ Successful on-chain submissions verified
- ✅ All critical configuration issues resolved