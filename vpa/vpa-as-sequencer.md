# VPA Interface Preserving Refactoring Design

## Executive Summary

This document outlines the refactoring strategy for enhancing the VPA (Validator Priority Assigner) system to support multi-signer operations while preserving all existing interfaces. The refactoring focuses on internal logic enhancement without breaking external contracts.

## Current State Analysis

### Existing Interface Pattern

```mermaid
graph TD
    External[External Caller] -->|Interface: submitSubmissionBatch| PS[ProtocolState]
    PS -->|Internal: canValidatorSubmit| VPA[ValidatorPriorityAssigner]
    PS -->|Interface: submitSubmissionBatch| DM[DataMarket]
    DM -->|Modifier: onlyProtocolState| PS
```

**Key Insight**: There is **no `isSequencer()` function** in the current implementation. The authorization is handled by:
- `ProtocolState.submitSubmissionBatch()` → VPA.canValidatorSubmit()
- `DataMarket.submitSubmissionBatch()` → `onlyProtocolState` modifier

## Refactoring Strategy: Interface Preservation

### 1. Zero-Breaking Changes Principle

All existing function signatures, routing patterns, and external interfaces will remain **exactly unchanged**:

```solidity
// These interfaces will NOT change:
function submitSubmissionBatch(
    PowerloomDataMarket dataMarket,
    string memory batchCid,
    uint256 epochId,
    string[] memory projectIds,
    string[] memory snapshotCids,
    bytes32 finalizedCidsRootHash
) external; // ProtocolState.sol - Interface preserved

function submitSubmissionBatch(
    string memory batchCid,
    uint256 epochId,
    string[] memory projectIds,
    string[] memory snapshotCids,
    bytes32 finalizedCidsRootHash
) public onlyProtocolState; // DataMarket.sol - Interface preserved
```

### 2. Internal Logic Enhancement

The refactoring will enhance **internal authorization logic** only:

#### Current Logic (ValidatorPriorityAssigner.sol:256-324)
```solidity
function canValidatorSubmit(address dataMarket, uint256 epochId, address validatorAddress) external view returns (bool) {
    // Current: Direct address check
    uint256 validatorId = validatorState.validatorToNodeId(validatorAddress);
    uint256 priority = getHistoricalPriority(dataMarket, epochId, validatorId);
    // ... window timing logic
}
```

#### Enhanced Logic (Planned)
```solidity
function canValidatorSubmit(address dataMarket, uint256 epochId, address submitterAddress) external view returns (bool) {
    // Enhanced: Support multiple authorized signers per validator
    uint256 validatorId = getValidatorIdFromSigner(submitterAddress);
    if (validatorId == 0) return false; // Not an authorized signer

    uint256 priority = getHistoricalPriority(dataMarket, epochId, validatorId);
    // ... existing window timing logic unchanged
}
```

## Multi-Signer Architecture Design

### 1. Authorized Signer Mapping

**New State in ValidatorState.sol**:
```solidity
mapping(uint256 nodeId => address[]) public authorizedSigners;
mapping(address => uint256) public signerToNodeId;
mapping(address => bool) public isAuthorizedSigner;

struct NodeInfo {
    address validatorAddress;        // Primary address (backward compatibility)
    address[] authorizedSigners;     // Additional authorized signers
    // ... existing fields
}
```

### 2. Authorization Enhancement Functions

**ValidatorState.sol Additions**:
```solidity
/**
 * @dev Add an authorized signer for a validator node
 * @param nodeId The validator node ID
 * @param signerAddress The address to authorize
 */
function addAuthorizedSigner(uint256 nodeId, address signerAddress) external onlyOwner {
    require(!isAuthorizedSigner[signerAddress], "Already authorized");
    authorizedSigners[nodeId].push(signerAddress);
    signerToNodeId[signerAddress] = nodeId;
    isAuthorizedSigner[signerAddress] = true;
}

/**
 * @dev Remove an authorized signer
 * @param signerAddress The signer address to remove
 */
function removeAuthorizedSigner(address signerAddress) external onlyOwner {
    uint256 nodeId = signerToNodeId[signerAddress];
    require(nodeId != 0, "Not an authorized signer");

    // Remove from authorizedSigners array
    // Clear mappings
    delete isAuthorizedSigner[signerAddress];
    delete signerToNodeId[signerAddress];
}

/**
 * @dev Get validator ID from any authorized signer address
 * @param signerAddress The signer address to lookup
 * @return validatorId The validator node ID, 0 if not authorized
 */
function getValidatorIdFromSigner(address signerAddress) external view returns (uint256) {
    // Check primary validator address first (backward compatibility)
    if (signerAddress == nodeInfo[nodeId].validatorAddress) {
        return nodeId;
    }

    // Check authorized signers
    return signerToNodeId[signerAddress];
}
```

### 3. VPA Contract Enhancement

**ValidatorPriorityAssigner.sol Modifications**:

#### Update Constructor
```solidity
constructor() {
    _disableInitializers();
}

function initialize(
    address initialOwner,
    address _validatorState
) initializer public {
    __Ownable_init(initialOwner);
    __UUPSUpgradeable_init();

    require(_validatorState != address(0), "Invalid ValidatorState address");

    validatorState = PowerloomValidatorNodes(payable(_validatorState));
    validatorPriorityCount = 10; // Default to 10 validators
}
```

#### Enhanced canValidatorSubmit Function
```solidity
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

    // ENHANCED: Get validator ID from any authorized signer (including primary)
    uint256 validatorId = validatorState.getValidatorIdFromSigner(submitterAddress);
    if (validatorId == 0) {
        revert("Submitter not authorized for validator");
    }

    // Get priority for this validator
    uint256 priority = this.getHistoricalPriority(dataMarket, epochId, validatorId);
    if (priority == 0) {
        revert("Validator not allowed to submit for epoch");
    }

    // Existing window timing logic (UNCHANGED)
    (uint256 epochReleaseTime, ,) = market.epochInfo(epochId);

    (uint256 preSubmissionWindow, uint256 p1SubmissionWindow, uint256 pNSubmissionWindow) = market.getSubmissionWindows();

    uint256 submissionStartTime;
    uint256 submissionEndTime;

    if (priority == 1) {
        // Priority 1 validators start immediately after pre-submission phases
        submissionStartTime = epochReleaseTime + preSubmissionWindow;
        submissionEndTime = epochReleaseTime + preSubmissionWindow + p1SubmissionWindow;
    } else {
        // Priority N validators start after priority 1 window + their delay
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

## ProtocolState Contract Integration

### No Changes Required

The ProtocolState contract requires **zero changes** because:

1. **Interface Preservation**: All function signatures remain unchanged
2. **VPA Integration**: Existing `validatorPriorityAssigner.canValidatorSubmit()` calls will automatically use enhanced logic
3. **Routing Pattern**: ProtocolState → VPA → DataMarket flow preserved

### Current ProtocolState Calls (No Changes Needed)

```solidity
// Line 712: submitSubmissionBatch - NO CHANGE
require(validatorPriorityAssigner.canValidatorSubmit(address(dataMarket), epochId, msg.sender), "E49");

// Line 594: updateRewards - NO CHANGE
require(validatorPriorityAssigner.canValidatorSubmit(address(dataMarket), currentDataMarketEpoch, msg.sender), "E49");

// Line 725: endBatchSubmissions - NO CHANGE
require(validatorPriorityAssigner.canValidatorSubmit(address(dataMarket), epochId, msg.sender), "E49");
```

## DataMarket Contract Integration

### No Changes Required

The DataMarket contract also requires **zero changes**:

1. **onlyProtocolState Modifier**: Unchanged, continues to work with ProtocolState
2. **Function Signatures**: All submitSubmissionBatch signatures preserved
3. **Business Logic**: Batch processing logic unchanged

## Implementation Plan

### Phase 1: ValidatorState Enhancement
1. Add authorized signer mappings
2. Implement signer management functions
3. Add getValidatorIdFromSigner function
4. Maintain backward compatibility

### Phase 2: VPA Contract Enhancement
1. Update canValidatorSubmit to use getValidatorIdFromSigner
2. Preserve all existing window timing logic
3. Add enhanced error messages for better debugging
4. Maintain all existing function signatures

### Phase 3: Integration Testing
1. Test multi-signer authorization
2. Verify backward compatibility with single signer
3. Test priority window behavior with multiple signers
4. Validate ProtocolState integration unchanged

### Phase 4: DSV Client Enhancement
1. Update DSV aggregator to support multiple signer addresses
2. Enhance priority checking logic
3. Add multi-signer key management
4. Maintain existing monitoring interfaces

## Backward Compatibility Guarantee

### Existing Single Signer Support

All existing single-signer configurations will continue to work unchanged:

```solidity
// Existing validator setup continues to work:
// 1. Primary validator address registered in NodeInfo.validatorAddress
// 2. No authorized signers added
// 3. getValidatorIdFromSigner falls back to primary address check
```

### Interface Compatibility

All existing integrations remain compatible:
- External DSV clients: No changes required
- ProtocolState contract: No changes required
- DataMarket contract: No changes required
- Monitoring systems: No changes required

## Security Considerations

### Enhanced Authorization Model

1. **Signer Authorization**: Only owner can add/remove authorized signers
2. **Non-custodial**: Signers use their own private keys, no key sharing
3. **Fallback Protection**: Primary validator address always available
4. **Access Control**: Granular control over who can submit for each validator

### Gas Optimization

1. **Efficient Lookups**: Direct mapping for signer-to-validator lookup
2. **Cached Results**: Priority assignments cached per epoch
3. **Batch Operations**: Multiple submissions per epoch from same validator

## Conclusion

This refactoring design provides a **zero-breaking-change** approach to enhancing the VPA system with multi-signer support. The architecture maintains all existing interfaces while adding powerful new capabilities for high-throughput data markets.

The design leverages the sophisticated existing VPA priority system and extends it to support modern validator operations without compromising the proven authorization and coordination mechanisms.