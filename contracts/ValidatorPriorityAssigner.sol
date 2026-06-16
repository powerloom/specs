// SPDX-License-Identifier: MIT
/* Copyright (c) 2023 PowerLoom, Inc. */

pragma solidity 0.8.24;

import "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";
import {PowerloomDataMarket} from "./DataMarket.sol";
import {PowerloomValidatorNodes} from "./ValidatorState.sol";

/**
 * @title ValidatorPriorityAssigner
 * @dev A contract for managing validator priorities in a pseudo-random manner
 * across epochs to ensure fair distribution of responsibilities
 */
contract ValidatorPriorityAssigner is Initializable, Ownable2StepUpgradeable, UUPSUpgradeable {
    using Math for uint256;

    uint256 public constant HISTORY_SIZE = 100;
    uint256 public validatorPriorityCount; // Number of validators to assign priorities to

    PowerloomValidatorNodes public validatorState; // Reference to ValidatorState contract
    address public protocolState; // Reference to ProtocolState contract
    // Per-data-market storage
    mapping(address dataMarket => mapping(uint256 validatorIndex => uint256 priority)) public currentPriorities;
    mapping(address dataMarket => mapping(uint256 epochId => ValidatorIndexPriority[] priorities)) public historicalPriorities;
    mapping(address dataMarket => mapping(uint256 epochId => uint256 validatorCount)) public historicalValidatorCounts;
    mapping(address dataMarket => mapping(uint256 epochId => uint256[] activeValidators)) public historicalActiveValidators;
    mapping(address dataMarket => uint256 epoch) public oldestEpoch;
    mapping(address dataMarket => uint256 epoch) public latestEpoch;

    /**
     * @dev Struct to store validator priority information
     * @param validatorIndex The validator index in activeValidators array
     * @param priority The assigned priority value
     */
    struct ValidatorIndexPriority {
        uint256 validatorIndex;
        uint256 priority;
    }

    /**
     * @dev Struct for sorting items
     * @param index The index of the item
     * @param hashVal The hash value for comparison
     */
    struct SortItem {
        uint256 index;
        bytes32 hashVal;
    }

    // Events
    event PrioritiesAssigned(address indexed dataMarket, uint256 indexed epochId, uint256 seed, uint256 timestamp, uint256 validatorCount);
    event HistoricalDataPruned(address indexed dataMarket, uint256 indexed prunedEpoch);
    event ValidatorPriorityCountUpdated(uint256 indexed newCount, uint256 indexed oldCount);
    event ValidatorStateUpdated(address indexed oldValidatorState, address indexed newValidatorState);

/// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /**
     * @dev Initialize the contract
     * @param initialOwner The address of the initial owner
     * @param _validatorState The address of the ValidatorState contract
     */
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

    function updateProtocolState(address _protocolState) external onlyOwner {
        require(_protocolState != address(0), "Invalid ProtocolState address");
        protocolState = _protocolState;
    }

    modifier onlyProtocolStateOrOwner() {
        require(protocolState != address(0), "ProtocolState not initialized");
        require(
            msg.sender == address(owner()) ||
            msg.sender == address(protocolState),
            "E44"
        );
        _;
    }


    /**
     * @dev Update ValidatorState contract address (only owner)
     * @param _validatorState The new ValidatorState contract address
     */
    function updateValidatorState(address _validatorState) external onlyOwner {
        require(_validatorState != address(0), "Invalid ValidatorState address");
        address oldValidatorState = address(validatorState);
        validatorState = PowerloomValidatorNodes(payable(_validatorState));
        emit ValidatorStateUpdated(oldValidatorState, _validatorState);
    }

    /**
     * @dev Set validator priority count (only owner)
     * @param newCount The new number of validators to assign priorities to
     */
    function setValidatorPriorityCount(uint256 newCount) external onlyOwner {
        require(newCount > 0, "Validator priority count must be greater than 0");
        uint256 oldCount = validatorPriorityCount;
        validatorPriorityCount = newCount;
        emit ValidatorPriorityCountUpdated(newCount, oldCount);
    }



    /**
     * @dev Authorizes an upgrade to a new implementation
     * @param newImplementation Address of the new implementation
     */
    function _authorizeUpgrade(address newImplementation)
        internal
        onlyOwner
        override
    {}


    /**
     * @dev Assign priorities for a specific epoch and data market
     * @param dataMarket The address of the data market
     * @param epochId The epoch identifier (optional - will be read from data market if 0)
     * @param seed The seed for priority assignment (optional - will be generated if 0)
     */
    function assignPriorities(address dataMarket, uint256 epochId, uint256 seed) external onlyOwner {
        require(dataMarket != address(0), "Invalid data market address");
        uint256 validatorCount = validatorState.enabledNodeCount();
        require(validatorCount > 0, "No active validators available");
        
        // Initialize oldestEpoch if this is the first time for this data market
        if (oldestEpoch[dataMarket] == 0) {
            oldestEpoch[dataMarket] = epochId; // Use the actual epoch ID, not hardcoded 1
        }
        
        // Get current epoch from data market if not provided
        if (epochId == 0) {
            PowerloomDataMarket market = PowerloomDataMarket(dataMarket);
            (, , epochId) = market.currentEpoch();
            require(epochId > 0, "No current epoch available in data market");
        }
        
        // Generate seed if not provided
        if (seed == 0) {
            seed = generateSeed();
        }
        
        _assignPriorities(dataMarket, epochId, seed);
        _pruneHistoricalData(dataMarket, epochId);
        emit PrioritiesAssigned(dataMarket, epochId, seed, block.timestamp, validatorCount);
    }

    /**
     * @dev Assign priorities for a specific epoch with auto-detection from data market
     * @param dataMarket The address of the data market
     */
    function assignPrioritiesAuto(address dataMarket) public onlyProtocolStateOrOwner {
        require(dataMarket != address(0), "Invalid data market address");
        uint256 validatorCount = validatorState.enabledNodeCount();
        require(validatorCount > 0, "No active validators available");
        
        // Get current epoch from data market
        PowerloomDataMarket market = PowerloomDataMarket(dataMarket);
        (, , uint256 epochId) = market.currentEpoch();
        require(epochId > 0, "No current epoch available in data market");
        
        // Initialize oldestEpoch if this is the first time for this data market
        if (oldestEpoch[dataMarket] == 0) {
            oldestEpoch[dataMarket] = epochId; // Use the actual epoch ID, not hardcoded 1
        }
        
        // Generate seed
        uint256 seed = generateSeed();
        
        _assignPriorities(dataMarket, epochId, seed);
        _pruneHistoricalData(dataMarket, epochId);
        emit PrioritiesAssigned(dataMarket, epochId, seed, block.timestamp, validatorCount);
    }

    /**
     * @dev Generate pseudo-random seed using native block info, adapted for Arbitrum
     * @return A pseudo-random seed value
     */
    function generateSeed() internal view returns (uint256) {
        return uint256(
            keccak256(
                abi.encodePacked(
                    block.number,
                    block.timestamp,
                    blockhash(block.number - 1), // Use previous block hash for pseudo-randomness (insecure but assumed honest)
                    block.coinbase,
                    msg.sender // Adds variability from caller
                )
            )
        );
    }

    /**
     * @dev Internal function to assign priorities based on seed
     * @param dataMarket The address of the data market
     * @param epochId The epoch identifier
     * @param seed The pseudo-random seed for priority assignment
     */
    function _assignPriorities(address dataMarket, uint256 epochId, uint256 seed) private {
        uint256 N = validatorState.enabledNodeCount();
        if (N == 0) return;

        // Store validator count for this epoch
        historicalValidatorCounts[dataMarket][epochId] = N;

        // Store complete snapshot of active validator nodes for this epoch
        delete historicalActiveValidators[dataMarket][epochId]; // Clear any existing data
        uint256[] memory activeNodes = validatorState.getActiveValidatorNodes();
        for (uint256 i = 0; i < activeNodes.length; i++) {
            historicalActiveValidators[dataMarket][epochId].push(activeNodes[i]);
        }

        // Update latest epoch tracker
        latestEpoch[dataMarket] = epochId;

        // Reset priorities and prepare data
        _resetPriorities(dataMarket, N);

        // Determine how many validators to assign priorities to
        uint256 priorityCount = validatorPriorityCount > N ? N : validatorPriorityCount;
        if (priorityCount == 0) return;

        // Sort validators by hash
        SortItem[] memory items = _prepareSortItems(N, seed);
        
        // Assign priorities
        _performPriorityAssignment(dataMarket, epochId, items, priorityCount, N);
    }

    /**
     * @dev Check if a validator can submit for a specific epoch in a data market
     * @param dataMarket The address of the data market contract
     * @param epochId The epoch ID to check submission eligibility for
     * @param validatorAddress The validator address to check
     * @return canSubmit True if validator can submit
     */
    function canValidatorSubmit(address dataMarket, uint256 epochId, address validatorAddress) external view returns (bool canSubmit) {
        // Input validation
        if (dataMarket == address(0)) {
            revert("Invalid data market address");
        }
        if (validatorAddress == address(0)) {
            revert("Validator not initialized");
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

        // Validate validator and get priority (supports multi-signer)
        uint256 validatorId = validatorState.signerToNodeId(validatorAddress);
        if (validatorId == 0) {
            revert("Validator not initialized");
        }
        
        uint256 priority = this.getHistoricalPriority(dataMarket, epochId, validatorId);
        if (priority == 0) {
            revert("Validator not allowed to submit for epoch");
        }

        // Get epoch and submission window information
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


    /**
     * @dev Reset current priorities for all active validators
     * @param dataMarket The address of the data market
     * @param N Number of active validators
     */
    function _resetPriorities(address dataMarket, uint256 N) private {
        for (uint256 i = 0; i < N; i++) {
            currentPriorities[dataMarket][i] = 0;
        }
    }

    /**
     * @dev Prepare sort items for priority assignment
     * @param N Number of validators
     * @param seed Random seed
     * @return items Array of sort items
     */
    function _prepareSortItems(uint256 N, uint256 seed) private pure returns (SortItem[] memory items) {
        items = new SortItem[](N);
        
        for (uint256 i = 0; i < N; i++) {
            items[i].index = i;
            items[i].hashVal = keccak256(abi.encodePacked(seed, i));
        }

        // Use quick sort for larger arrays, insertion sort for smaller ones
        if (N > 10) {
            _quickSort(items, 0, N - 1);
        } else {
            _insertionSort(items);
        }
    }

    /**
     * @dev Perform the actual priority assignment
     * @param dataMarket The address of the data market
     * @param epochId The epoch identifier
     * @param items Sorted array of items
     * @param priorityCount Number of validators to assign priorities to
     * @param N Total number of validators
     */
    function _performPriorityAssignment(
        address dataMarket,
        uint256 epochId, 
        SortItem[] memory items, 
        uint256 priorityCount, 
        uint256 N
    ) private {
        // Assign simple incrementing priorities: 1, 2, 3, 4, 5, 6, 7, 8...
        for (uint256 i = 0; i < priorityCount && i < N; i++) {
            uint256 validatorIndex = items[i].index;
            uint256 priority = i + 1; // Priority starts from 1
            
            currentPriorities[dataMarket][validatorIndex] = priority;
            historicalPriorities[dataMarket][epochId].push(ValidatorIndexPriority(validatorIndex, priority));
        }
    }

    /**
     * @dev Quick sort implementation for efficient sorting of larger arrays
     * @param items Array of SortItem to sort
     * @param left Left boundary of the partition
     * @param right Right boundary of the partition
     */
    function _quickSort(SortItem[] memory items, uint256 left, uint256 right) private pure {
        if (left < right) {
            uint256 pivotIndex = _partition(items, left, right);
            if (pivotIndex > 0) {
                _quickSort(items, left, pivotIndex - 1);
            }
            _quickSort(items, pivotIndex + 1, right);
        }
    }

    /**
     * @dev Partition function for quick sort
     * @param items Array of SortItem to partition
     * @param left Left boundary
     * @param right Right boundary
     * @return The partition index
     */
    function _partition(SortItem[] memory items, uint256 left, uint256 right) private pure returns (uint256) {
        bytes32 pivotValue = items[right].hashVal;
        uint256 i = left;
        
        for (uint256 j = left; j < right; j++) {
            if (items[j].hashVal <= pivotValue) {
                (items[i], items[j]) = (items[j], items[i]);
                i++;
            }
        }
        
        (items[i], items[right]) = (items[right], items[i]);
        return i;
    }

    /**
     * @dev Insertion sort implementation for efficient sorting of smaller arrays
     * @param items Array of SortItem to sort
     */
    function _insertionSort(SortItem[] memory items) private pure {
        uint256 n = items.length;
        for (uint256 i = 1; i < n; i++) {
            SortItem memory key = items[i];
            uint256 j = i;
            while (j > 0 && items[j - 1].hashVal > key.hashVal) {
                items[j] = items[j - 1];
                j--;
            }
            items[j] = key;
        }
    }

    /**
     * @dev Prune historical data if exceeding HISTORY_SIZE
     * @param dataMarket The address of the data market
     * @param epochId The current epoch ID
     */
    function _pruneHistoricalData(address dataMarket, uint256 epochId) private {
        if (epochId >= oldestEpoch[dataMarket] + HISTORY_SIZE) {
            uint256 pruneEpoch = oldestEpoch[dataMarket];
            
            // Clear historical data for the pruned epoch
            delete historicalPriorities[dataMarket][pruneEpoch];
            delete historicalValidatorCounts[dataMarket][pruneEpoch];
            delete historicalActiveValidators[dataMarket][pruneEpoch];
            
            oldestEpoch[dataMarket]++;
            emit HistoricalDataPruned(dataMarket, pruneEpoch);
        }
    }

    /**
     * @dev Get current priority for a validator by index (internal use)
     * @param dataMarket The address of the data market
     * @param validatorIndex The validator index in activeValidators array
     * @return The current priority value for the validator
     */
    function getCurrentPriorityByIndex(address dataMarket, uint256 validatorIndex) external view returns (uint256) {
        return currentPriorities[dataMarket][validatorIndex];
    }

    /**
     * @dev Internal function to get historical priority for a validator ID in a specific epoch
     * @param dataMarket The address of the data market
     * @param epochId The epoch ID to query
     * @param validatorId The validator node ID to query
     * @return The priority value for the validator in the specified epoch, 0 if not assigned
     */
    function _getHistoricalPriorityForId(address dataMarket, uint256 epochId, uint256 validatorId) internal view returns (uint256) {
        if (epochId < oldestEpoch[dataMarket]) {
            return 0; // Epoch out of range
        }
        
        uint256[] storage epochActiveValidators = historicalActiveValidators[dataMarket][epochId];
        
        // Find the validator index by searching through the stored activeValidators snapshot
        for (uint256 i = 0; i < epochActiveValidators.length; i++) {
            if (epochActiveValidators[i] == validatorId) {
                // Found the validator index, now get its priority from historical data
                ValidatorIndexPriority[] storage hist = historicalPriorities[dataMarket][epochId];
                for (uint256 j = 0; j < hist.length; j++) {
                    if (hist[j].validatorIndex == i) {
                        return hist[j].priority;
                    }
                }
                return 0; // Validator index found but no priority assigned
            }
        }
        
        return 0; // Validator ID not found in this epoch
    }

    /**
     * @dev Get current priority for a validator by ID
     * @param dataMarket The address of the data market
     * @param validatorId The validator node ID
     * @return The current priority value for the validator
     */
    function getCurrentPriority(address dataMarket, uint256 validatorId) external view returns (uint256) {
        // If no epochs have been assigned yet, return 0
        if (latestEpoch[dataMarket] == 0) {
            return 0;
        }
        
        // Use the historical snapshot from the latest epoch
        return _getHistoricalPriorityForId(dataMarket, latestEpoch[dataMarket], validatorId);
    }

    /**
     * @dev Get historical priority for a validator index in a specific epoch (internal use)
     * @param dataMarket The address of the data market
     * @param epochId The epoch ID to query
     * @param validatorIndex The validator index to query
     * @return The historical priority value for the validator in the specified epoch
     */
    function getHistoricalPriorityByIndex(address dataMarket, uint256 epochId, uint256 validatorIndex) external view returns (uint256) {
        require(epochId >= oldestEpoch[dataMarket], "Epoch out of range");
        ValidatorIndexPriority[] storage hist = historicalPriorities[dataMarket][epochId];
        for (uint256 i = 0; i < hist.length; i++) {
            if (hist[i].validatorIndex == validatorIndex) {
                return hist[i].priority;
            }
        }
        return 0; // Not found
    }

    /**
     * @dev Get historical priority for a validator ID in a specific epoch
     * @param dataMarket The address of the data market
     * @param epochId The epoch ID to query
     * @param validatorId The validator node ID to query
     * @return The historical priority value for the validator in the specified epoch
     */
    function getHistoricalPriority(address dataMarket, uint256 epochId, uint256 validatorId) external view returns (uint256) {
        require(epochId >= oldestEpoch[dataMarket], "Epoch out of range");
        return _getHistoricalPriorityForId(dataMarket, epochId, validatorId);
    }

    /**
     * @dev Get current active validator count from latest epoch snapshot
     * @param dataMarket The address of the data market
     * @return The number of active validators
     */
    function getActiveValidatorCount(address dataMarket) external view returns (uint256) {
        if (latestEpoch[dataMarket] == 0) {
            return 0; // No epochs assigned yet
        }
        return historicalValidatorCounts[dataMarket][latestEpoch[dataMarket]];
    }

    /**
     * @dev Get historical priorities for an epoch
     * @param dataMarket The address of the data market
     * @param epochId The epoch ID to query
     * @return An array of ValidatorIndexPriority structs for the specified epoch
     */
    function getHistoricalPriorities(address dataMarket, uint256 epochId) external view returns (ValidatorIndexPriority[] memory) {
        require(epochId >= oldestEpoch[dataMarket], "Epoch out of range");
        return historicalPriorities[dataMarket][epochId];
    }

    /**
     * @dev Get historical validator count for an epoch
     * @param dataMarket The address of the data market
     * @param epochId The epoch ID to query
     * @return The number of validators that were active during the specified epoch
     */
    function getHistoricalValidatorCount(address dataMarket, uint256 epochId) external view returns (uint256) {
        require(epochId >= oldestEpoch[dataMarket], "Epoch out of range");
        return historicalValidatorCounts[dataMarket][epochId];
    }

    /**
     * @dev Get historical active validators array for an epoch
     * @param dataMarket The address of the data market
     * @param epochId The epoch ID to query
     * @return Array of validator IDs that were active during the specified epoch
     */
    function getHistoricalActiveValidators(address dataMarket, uint256 epochId) external view returns (uint256[] memory) {
        require(epochId >= oldestEpoch[dataMarket], "Epoch out of range");
        return historicalActiveValidators[dataMarket][epochId];
    }

    /**
     * @dev Get the latest epoch for a data market
     * @param dataMarket The address of the data market
     * @return The latest epoch ID for the data market
     */
    function getLatestEpoch(address dataMarket) external view returns (uint256) {
        return latestEpoch[dataMarket];
    }

    /**
     * @dev Get the oldest tracked epoch for a data market
     * @param dataMarket The address of the data market
     * @return The oldest epoch ID for the data market
     */
    function getOldestEpoch(address dataMarket) external view returns (uint256) {
        return oldestEpoch[dataMarket];
    }

}