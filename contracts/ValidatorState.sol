// SPDX-License-Identifier: MIT

/**
 * @title PowerloomValidatorNodes
 * @notice Manages minting, assignment, and burning of Powerloom Validator Nodes as non-transferable (SBT) ERC1155 tokens.
 * @dev
 * ## Roles and Identity (delegated operation model)
 *
 * **Owner** - Token holder who owns one or more nodes (userTokenIds, nodeIdToOwner).
 *   Controls mint, burn, and who may operate each node. Receives claimable tokens after burn.
 *
 * **Validator** - Identity (address) that operates one or more nodes. Assigned by owner via assignValidatorToNode.
 *   One validator can operate N nodes (delegated operation). The validator manages signers and libP2p address
 *   for their nodes. Unassigning from a node does not "disable" the validator identity.
 *
 * **Signer** - Address authorized to submit on-chain transactions on behalf of a single node. One signer maps
 *   to one node (signerToNodeId). Used by VPA/ProtocolState for canValidatorSubmit(msg.sender) — the signer
 *   signs and sends; the contract resolves nodeId via signerToNodeId. Add/remove via addAuthorizedSigner,
 *   removeAuthorizedSigner.
 *
 * ## Features
 * - Minting and supply tracking of validator nodes
 * - Pausable and upgradable via UUPS proxy
 * - Admin/owner access control
 * - Node assignment, disabling, and burning
 * - Claiming of node value after burn with cooldown
 * - SBT: disables all transfers
 */

pragma solidity 0.8.24;

// OpenZeppelin upgradeable contracts for ERC1155, access control, pausing, supply, proxy, and reentrancy protection
import "@openzeppelin/contracts-upgradeable/token/ERC1155/ERC1155Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC1155/extensions/ERC1155PausableUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/token/ERC1155/extensions/ERC1155SupplyUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

/**
 * @title PowerloomValidatorNodes
 * @notice Main contract for Powerloom Validator Node minting, assignment, and management.
 */
contract PowerloomValidatorNodes is Initializable, ERC1155Upgradeable, Ownable2StepUpgradeable, ERC1155PausableUpgradeable, ERC1155SupplyUpgradeable, UUPSUpgradeable, ReentrancyGuardUpgradeable {
    using EnumerableSet for EnumerableSet.UintSet;
    using EnumerableSet for EnumerableSet.AddressSet;

    /// @custom:oz-upgrades-unsafe-allow constructor
    /// @dev Disables initializers for the implementation contract.
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Stores all relevant data for a validator node.
     * @dev
     * - validatorAddress: Validator (operator) assigned to operate this node (or 0 if none)
     * - nodePrice: Price paid to mint this node
     * - mintedOn: Timestamp when node was minted
     * - burnedOn: Timestamp when node was burned (0 if not burned)
     * - lastUpdated: Last time node assignment or status changed
     * - active: True if node is currently enabled
     * - claimedTokens: True if node's claimable tokens have been withdrawn after burn
     */
    struct NodeInfo {
        address validatorAddress;
        string libP2pAddress;
        uint256 nodePrice;
        uint256 mintedOn;
        uint256 burnedOn;
        uint256 lastUpdated;
        bool active;
        bool claimedTokens;
    }

    // --- State variables ---

    // Ownership: token holder owns nodes
    /// @notice Current price to mint a new validator node
    uint256 public nodePrice;
    /// @notice Total number of nodes ever minted (including burned)
    uint256 public nodeCount;
    /// @notice Number of currently enabled (active) nodes
    uint256 public enabledNodeCount;
    /// @notice Timestamp after which minting is allowed
    uint256 public mintStartTime;
    /// @notice Cooldown (in seconds) between validator address changes for a node
    uint256 public validatorAddressChangeCooldown;
    /// @notice Cooldown (in seconds) after burning before tokens can be claimed
    uint256 public validatorTokenClaimCooldown;
    /// @notice Maximum allowed supply of validator nodes
    uint256 public MAX_SUPPLY;
    /// @dev Set of node IDs that are currently enabled (active).
    EnumerableSet.UintSet private activeValidatorNodes;

    /// @dev Owner: user address -> set of owned node IDs
    mapping(address => EnumerableSet.UintSet) private userTokenIds;
    /// @dev Owner: node ID -> owner address
    mapping(uint256 => address) public nodeIdToOwner;
    /// @dev True if node has been burned
    mapping(uint256 => bool) public isNodeBurned;
    /// @dev Owner: user address -> set of burned node IDs they previously owned
    mapping(address => EnumerableSet.UintSet) private burnedUserTokenIds;

    /// @dev Validator: operator address -> set of node IDs they operate (one validator, many nodes)
    mapping(address => EnumerableSet.UintSet) private _validatorToNodeIds;
    /// @dev Last time validator address was changed for a node
    mapping(uint256 => uint256) public lastValidatorChange;

    /// @dev Signer: node ID -> set of addresses authorized to submit txs for that node
    mapping(uint256 => EnumerableSet.AddressSet) private _nodeIdToSigners;
    /// @dev Signer: address -> node ID (reverse lookup; one signer per node for VPA/submission auth)
    mapping(address => uint256) public signerToNodeId;

    /// @notice Maps node ID to its NodeInfo struct
    mapping(uint256 => NodeInfo) public nodeInfo;

    /// @notice Human-readable name for the token collection
    string public name;
    
    /// @dev Set of admin addresses (in addition to owner)
    EnumerableSet.AddressSet private adminSet;

    // --- Events ---

    /// @notice Emitted when a node is minted
    event NodeMinted(address indexed to, uint256 nodeId);
    /// @notice Emitted when a node is burned
    event NodeBurned(address indexed from, uint256 nodeId);
    /// @notice Emitted when validator tokens are claimed after burn
    event ValidatorTokensClaimed(address indexed claimer, uint256 nodeId, uint256 amount);
    /// @notice Emitted when a configuration parameter is updated
    event ConfigurationUpdated(string paramName, uint256 newValue);
    /// @notice Emitted when the base URI is updated
    event URIUpdated(string newUri);
    /// @notice Emitted when the collection name is updated
    event NameUpdated(string newName);
    /// @notice Emitted when the contract owner withdraws all funds
    event EmergencyWithdraw(address indexed owner, uint256 amount);
    /// @notice Emitted when ETH is deposited to the contract
    event Deposit(address indexed from, uint256 amount);
    /// @notice Emitted when validator state contract is updated (not used in this contract)
    event ValidatorStateUpdated(address indexed newValidatorState);
    /// @notice Emitted when an admin is added or removed
    event AdminsUpdated(address adminAddress, bool allowed);
    /// @notice Emitted when a node's validator address is changed
    event ValidatorAddressChanged(uint256 nodeId, address oldValidator, address newValidator);
    /// @notice Emitted when an authorized signer is added to a node
    event AuthorizedSignerAdded(uint256 indexed nodeId, address indexed signer);
    /// @notice Emitted when an authorized signer is removed from a node
    event AuthorizedSignerRemoved(uint256 indexed nodeId, address indexed signer);

    /// @dev Accepts direct ETH transfers
    receive() external payable {}

    // --- Modifiers ---

    /**
     * @notice Restricts function to contract owner or admin addresses.
     */
    modifier onlyOwnerOrAdmin {
        require(owner() == msg.sender || adminSet.contains(msg.sender), "Only owner or admin can call this function!");
        _;
    }

    /**
     * @notice Restricts function to the validator address assigned to the given node.
     * @param nodeId The node ID (caller must be nodeInfo[nodeId].validatorAddress).
     */
    modifier onlyValidatorOfNode(uint256 nodeId) {
        require(nodeId > 0 && nodeId <= nodeCount, "Node ID is out of bounds");
        require(!isNodeBurned[nodeId], "Node is burned");
        require(nodeInfo[nodeId].validatorAddress == msg.sender, "Only validator of this node");
        _;
    }

    // --- Admin/Owner Functions ---

    /**
     * @notice Add or remove multiple admin addresses.
     * @param _admins Array of addresses to update.
     * @param _status Array of booleans: true to add, false to remove.
     */
    function updateAdmins(address[] calldata _admins, bool[] calldata _status) external onlyOwner {
        require(_admins.length == _status.length, "Input lengths do not match");
        for (uint256 i = 0; i < _admins.length; i++) {
            if (_status[i]) {
                adminSet.add(_admins[i]);
            } else {
                adminSet.remove(_admins[i]);
            }
            emit AdminsUpdated(_admins[i], _status[i]);
        }
    }

    /**
     * @notice Returns all current admin addresses.
     * @return Array of admin addresses.
     */
    function getAdmins() public view returns(address[] memory) {
        return adminSet.values();
    }

    function setLibP2pAddress(uint256 _nodeId, string memory _libP2pAddress) public {
        bool isValidatorAddress = nodeInfo[_nodeId].validatorAddress == msg.sender;
        bool isOwner = nodeIdToOwner[_nodeId] == msg.sender;
        require(isValidatorAddress || isOwner, "Only the validator address or the owner can set the libP2p address");
        nodeInfo[_nodeId].libP2pAddress = _libP2pAddress;
    }

    /**
     * @notice Update the maximum allowed supply of validator nodes.
     * @param _maxSupply New maximum supply value.
     */
    function updateMaxSupply(uint256 _maxSupply) public onlyOwner {
        require(_maxSupply != 0, "E45");
        require(_maxSupply > nodeCount, "E46");
        MAX_SUPPLY = _maxSupply;
        emit ConfigurationUpdated("MaxSupply", _maxSupply);
    }

    /**
     * @notice Initialize contract state. Only callable once.
     * @param initialOwner Address to set as contract owner.
     * @param initialNodePrice Initial price for minting a node.
     * @param initialName Initial collection name.
     */
    function initialize(address initialOwner, uint256 initialNodePrice, string memory initialName) initializer public {
        __ERC1155_init("");
        __Ownable_init(initialOwner);
        __ERC1155Pausable_init();
        __ERC1155Supply_init();
        __UUPSUpgradeable_init();
        __ReentrancyGuard_init();
        require(initialNodePrice > 0, "Node price must be greater than 0");
        nodePrice = initialNodePrice;
        name = initialName;
        MAX_SUPPLY = 100;
    }

    /**
     * @notice Set the base URI for all token metadata.
     * @param newuri New URI string.
     */
    function setURI(string memory newuri) public onlyOwner {
        _setURI(newuri);
        emit URIUpdated(newuri);
    }

    /**
     * @notice Set the timestamp after which minting is enabled.
     * @param _mintStartTime Unix timestamp for mint start.
     */
    function setMintStartTime(uint256 _mintStartTime) public onlyOwner {
        require(_mintStartTime != 0, "E45");
        mintStartTime = _mintStartTime;
        emit ConfigurationUpdated("MintStartTime", _mintStartTime);
    }

    /**
     * @notice Set the cooldown period for changing validator address on a node.
     * @param _validatorAddressChangeCooldown Cooldown in seconds.
     */
    function setValidatorAddressChangeCooldown(uint256 _validatorAddressChangeCooldown) public onlyOwner {
        validatorAddressChangeCooldown = _validatorAddressChangeCooldown;
        emit ConfigurationUpdated("ValidatorAddressChangeCooldown", _validatorAddressChangeCooldown);
    }

    /**
     * @notice Returns true if the node exists and is not burned.
     * @param _nodeId Node ID to check.
     * @return True if node is available.
     */
    function isNodeAvailable(uint256 _nodeId) public view returns (bool) {
        return !isNodeBurned[_nodeId] && _nodeId <= nodeCount;
    }

    /**
     * @notice Set the human-readable collection name.
     * @param _name New name string.
     */
    function setName(string memory _name) public onlyOwner {
        name = _name;
        emit NameUpdated(_name);
    }

    /**
     * @notice Pause all minting and burning operations.
     */
    function pause() public onlyOwner {
        _pause();
    }

    /**
     * @notice Unpause contract operations.
     */
    function unpause() public onlyOwner {
        _unpause();
    }

    /**
     * @notice Update the price to mint a new validator node.
     * @param _nodePrice New price in wei.
     */
    function updateNodePrice(uint256 _nodePrice) public onlyOwner {
        require(_nodePrice > 0, "E45");
        nodePrice = _nodePrice;
        emit ConfigurationUpdated("NodePrice", _nodePrice);
    }

    /**
     * @notice Set the cooldown period after burning before tokens can be claimed.
     * @param _validatorTokenClaimCooldown Cooldown in seconds.
     */
    function setValidatorTokenClaimCooldown(uint256 _validatorTokenClaimCooldown) public onlyOwner {
        validatorTokenClaimCooldown = _validatorTokenClaimCooldown;
        emit ConfigurationUpdated("ValidatorTokenClaimCooldown", _validatorTokenClaimCooldown);
    }

    /**
     * @dev Required by UUPSUpgradeable. Restricts upgrades to owner.
     * @param newImplementation Address of new implementation contract.
     */
    function _authorizeUpgrade(address newImplementation)
        internal
        onlyOwner
        override
    {}

    // --- ERC1155 Internal Overrides ---

    /**
     * @dev Internal: Updates token balances and supply. Required for multiple inheritance.
     */
    function _update(address from, address to, uint256[] memory ids, uint256[] memory values)
        internal
        override(ERC1155Upgradeable, ERC1155PausableUpgradeable, ERC1155SupplyUpgradeable)
    {
        super._update(from, to, ids, values);
    }

    // --- View Functions ---

    /**
     * @notice Returns the number of validator nodes owned by an address.
     * @param _address Address to query.
     * @return Number of nodes owned.
     */
    function getValidatorsOwned(address _address) public view returns (uint256) {
        return userTokenIds[_address].length();
    }

    /**
     * @notice Returns all node IDs currently owned by an address.
     * @param _address Address to query.
     * @return Array of owned node IDs.
     */
    function getUserOwnedValidatorIds(address _address) public view returns (uint256[] memory) {
        return userTokenIds[_address].values();
    }

    /**
     * @notice Returns all validator node IDs ever associated with an address (active + burned).
     * Use when you need full history; for current holdings only use getUserOwnedValidatorIds.
     * @param _address Address to query.
     * @return Array of all node IDs (currently owned and previously burned).
     */
    function getAllUserValidatorIds(address _address) public view returns (uint256[] memory) {
        uint256[] memory allValidatorIds = new uint256[](userTokenIds[_address].length() + burnedUserTokenIds[_address].length());
        uint256 index = 0;
        for (uint256 i = 0; i < userTokenIds[_address].length(); i++) {
            allValidatorIds[index++] = userTokenIds[_address].at(i);
        }
        for (uint256 i = 0; i < burnedUserTokenIds[_address].length(); i++) {
            allValidatorIds[index++] = burnedUserTokenIds[_address].at(i);
        }
        return allValidatorIds;
    }

    /**
     * @notice Returns all burned node IDs for an address.
     * @param _address Address to query.
     * @return Array of burned node IDs.
     */
    function getUserBurnedValidatorIds(address _address) public view returns (uint256[] memory) {
        return burnedUserTokenIds[_address].values();
    }

    // --- SBT (Soulbound) Transfer Disabling ---

    /**
     * @notice Disables single token transfers (SBT enforcement).
     */
    function safeTransferFrom(address, address, uint256, uint256, bytes memory) public virtual override {
        revert("Transfers are not allowed on SBTs");
    }

    /**
     * @notice Disables batch token transfers (SBT enforcement).
     */
    function safeBatchTransferFrom(address, address, uint256[] memory, uint256[] memory, bytes memory) public virtual override {
        revert("Transfers are not allowed on SBTs");
    }

    // --- Minting and Assignment ---

    /**
     * @dev Internal: Mint one or more validator nodes to a recipient.
     * @param amount Number of nodes to mint.
     * @param _to Recipient address.
     */
    function _mintValidator(uint256 amount, address _to) internal {
        for (uint256 i = 0; i < amount; i++) {
            nodeCount++;
            _mint(_to, nodeCount, 1, "");
            userTokenIds[_to].add(nodeCount);
            nodeIdToOwner[nodeCount] = _to;
            nodeInfo[nodeCount] = NodeInfo(address(0), "", nodePrice, block.timestamp, 0, block.timestamp, false, false);
            emit NodeMinted(_to, nodeCount);
        }
    }

    /**
     * @notice Mint new validator nodes by paying the required price.
     * @param amount Number of nodes to mint.
     */
    function mintValidator(uint256 amount) public payable nonReentrant whenNotPaused {
        require(amount > 0, "Amount must be greater than 0");
        require(block.timestamp >= mintStartTime, "Mint is not open yet");
        require(mintStartTime > 0, "Mint start time is not set");
        uint256 cost = amount * nodePrice;
        require(msg.value >= cost, "Not enough Power!");
        require (totalSupply()+amount <= MAX_SUPPLY, "Max supply reached");

        uint256 excessETH = msg.value - cost;
        if (excessETH > 0) {
            (bool success, ) = payable(msg.sender).call{value: excessETH}("");
            require(success, "Failed to send excess ETH");
        }
        _mintValidator(amount, msg.sender);
    }

    // --- Node Disabling and Assignment ---

    /**
     * @dev Internal: Disable a node, marking it inactive and unassigning its validator.
     * @param _nodeId Node ID to disable.
     */
    function _disableValidator(uint256 _nodeId) internal{
        NodeInfo storage node = nodeInfo[_nodeId];

        if (node.active){
            node.active = false;
            enabledNodeCount -= 1;
        }

        activeValidatorNodes.remove(_nodeId);

        if (node.validatorAddress != address(0)) {
            address oldValidator = node.validatorAddress;
            _validatorToNodeIds[oldValidator].remove(_nodeId);
            node.validatorAddress = address(0);
        }

        node.lastUpdated = block.timestamp;
    }

    /**
     * @notice Returns the number of currently enabled validator nodes.
     * @return Number of enabled nodes.
     */
    function getTotalValidatorCount() public view returns(uint256) {
        return enabledNodeCount;
    }

    /**
     * @notice Returns all currently enabled (active) validator node IDs.
     * @return Array of active validator node IDs.
     */
    function getActiveValidatorNodes() external view returns (uint256[] memory) {
        return activeValidatorNodes.values();
    }

    /**
     * @notice Returns the validator address assigned to a node.
     * @param nodeId Node ID to query.
     * @return Validator address (or 0 if none).
     */
    function nodeValidatorMapping(uint256 nodeId) external view returns(address) {
        return nodeInfo[nodeId].validatorAddress;
    }

    /**
     * @notice Returns all node IDs operated by a validator address.
     * @param validatorAddress Validator address to query.
     * @return Array of node IDs.
     */
    function getNodeIdsForValidator(address validatorAddress) external view returns (uint256[] memory) {
        return _validatorToNodeIds[validatorAddress].values();
    }

    /**
     * @dev Internal: Assign a validator address to a node, enforcing uniqueness and cooldown.
     * @param nodeId Node ID to assign.
     * @param validatorAddress Validator address to assign.
     */
    function _assignValidatorToNode(uint256 nodeId, address validatorAddress) internal {
        require(validatorAddress != address(0), "Validator address cannot be 0");
        require(nodeInfo[nodeId].burnedOn == 0, "Node is burned");
        NodeInfo storage node = nodeInfo[nodeId];
        require(validatorAddress != node.validatorAddress, "Same address already assigned");
        address oldValidatorAddress = node.validatorAddress;

        if (oldValidatorAddress != address(0)) {
            _validatorToNodeIds[oldValidatorAddress].remove(nodeId);
            node.validatorAddress = address(0);
        }

        if (!node.active) {
            // If node was inactive, enable it
            node.active = true;
            enabledNodeCount += 1;
            activeValidatorNodes.add(nodeId);
        }
        
        // Assign new validator
        node.validatorAddress = validatorAddress;
        _validatorToNodeIds[validatorAddress].add(nodeId);
        node.lastUpdated = block.timestamp;
        lastValidatorChange[nodeId] = block.timestamp;
        emit ValidatorAddressChanged(nodeId, oldValidatorAddress, validatorAddress);
    }

    /**
     * @notice Assign a validator address to a node you own, enforcing cooldown.
     * @param nodeId Node ID to assign.
     * @param validatorAddress Validator address to assign.
     */
    function assignValidatorToNode(uint256 nodeId, address validatorAddress) public {
        NodeInfo memory node = nodeInfo[nodeId];
        require(nodeIdToOwner[nodeId] == msg.sender, "Only the owner can assign a validator");
        if (validatorAddressChangeCooldown > 0 && lastValidatorChange[nodeId] > 0) {
            require(block.timestamp >= lastValidatorChange[nodeId] + validatorAddressChangeCooldown, "Validator address change cooldown not yet met");
        }
        _assignValidatorToNode(nodeId, validatorAddress);
    }

    /**
     * @notice Assign a validator address to any node (admin/owner only).
     * @param nodeId Node ID to assign.
     * @param validatorAddress Validator address to assign.
     */
    function assignValidatorToNodeAdmin(uint256 nodeId, address validatorAddress) public onlyOwnerOrAdmin {
        require(nodeId > 0 && nodeId <= nodeCount, "Node ID is out of bounds");
        _assignValidatorToNode(nodeId, validatorAddress);
    }

    /**
     * @notice Assign validator addresses to multiple nodes you own (bulk).
     * @param nodeIds Array of node IDs.
     * @param validatorAddresses Array of validator addresses.
     */
    function assignValidatorToNodeBulk(uint256[] calldata nodeIds, address[] calldata validatorAddresses) public {
        require(nodeIds.length == validatorAddresses.length, "Input lengths do not match");
        for (uint256 i = 0; i < nodeIds.length; i++) {
            assignValidatorToNode(nodeIds[i], validatorAddresses[i]);
        }
    }

    /**
     * @notice Assign validator addresses to multiple nodes (admin/owner bulk).
     * @param nodeIds Array of node IDs.
     * @param validatorAddresses Array of validator addresses.
     */
    function assignValidatorToNodeBulkAdmin(uint256[] calldata nodeIds, address[] calldata validatorAddresses) public onlyOwnerOrAdmin {
        require(nodeIds.length == validatorAddresses.length, "Input lengths do not match");
        for (uint256 i = 0; i < nodeIds.length; i++) {
            assignValidatorToNodeAdmin(nodeIds[i], validatorAddresses[i]);
        }
    }

    /**
     * @dev Internal: add an authorized signer to a node (no access check).
     * @param nodeId The validator node ID
     * @param signer The signer address to authorize
     */
    function _addAuthorizedSigner(uint256 nodeId, address signer) internal {
        require(signer != address(0), "Signer address cannot be 0");
        uint256 previousNodeId = signerToNodeId[signer];
        require(previousNodeId == 0 || previousNodeId == nodeId, "Signer already authorized for another node; remove first");

        if (previousNodeId == nodeId) return;

        _nodeIdToSigners[nodeId].add(signer);
        signerToNodeId[signer] = nodeId;
        emit AuthorizedSignerAdded(nodeId, signer);
    }

    /**
     * @notice Add an authorized signer for a validator node (owner/admin only).
     * @param nodeId The validator node ID
     * @param signer The signer address to authorize
     */
    function addAuthorizedSigner(uint256 nodeId, address signer) public onlyOwnerOrAdmin {
        require(nodeId > 0 && nodeId <= nodeCount, "Node ID is out of bounds");
        _addAuthorizedSigner(nodeId, signer);
    }

    /**
     * @notice Add an authorized signer for the caller's node. Callable by the validator address assigned to the node.
     * @param nodeId The validator node ID (caller must be the validator of this node).
     * @param signer The signer address to authorize
     */
    function addAuthorizedSignerAsValidator(uint256 nodeId, address signer) public onlyValidatorOfNode(nodeId) {
        _addAuthorizedSigner(nodeId, signer);
    }

    /**
     * @dev Internal function to remove signer from a node
     * @param nodeId The node ID
     * @param signer The signer address to remove
     */
    function _removeSignerFromNode(uint256 nodeId, address signer) internal {
        _nodeIdToSigners[nodeId].remove(signer);
        signerToNodeId[signer] = 0;
        emit AuthorizedSignerRemoved(nodeId, signer);
    }

    /**
     * @notice Remove an authorized signer from a node (owner/admin only).
     * @param signer The signer address to remove
     */
    function removeAuthorizedSigner(address signer) public onlyOwnerOrAdmin {
        require(signerToNodeId[signer] != 0, "Signer not authorized");

        uint256 nodeId = signerToNodeId[signer];
        _removeSignerFromNode(nodeId, signer);
    }

    /**
     * @notice Remove an authorized signer from the caller's node. Callable by the validator address assigned to the node.
     * @param nodeId The validator node ID (caller must be the validator of this node).
     * @param signer The signer address to remove (must be authorized for this node).
     */
    function removeAuthorizedSignerAsValidator(uint256 nodeId, address signer) public onlyValidatorOfNode(nodeId) {
        require(signerToNodeId[signer] != 0, "Signer not authorized");
        require(signerToNodeId[signer] == nodeId, "Signer not on this node");
        _removeSignerFromNode(nodeId, signer);
    }

    /**
     * @notice Get all authorized signers for a node
     * @param nodeId The node ID
     * @return Array of authorized signer addresses
     */
    function getAuthorizedSigners(uint256 nodeId) public view returns (address[] memory) {
        return _nodeIdToSigners[nodeId].values();
    }

    // --- Burning and Claiming ---

    /**
     * @dev Shared burn path: destroys the SBT for `tokenOwner`, updates burn bookkeeping, disables validator state.
     * @param _nodeId Node ID to burn.
     * @param tokenOwner Current holder (`nodeIdToOwner[_nodeId]`).
     */
    function _finalizeBurn(uint256 _nodeId, address tokenOwner) internal {
        require(!isNodeBurned[_nodeId], "Node already burned");
        _burn(tokenOwner, _nodeId, 1);
        userTokenIds[tokenOwner].remove(_nodeId);
        isNodeBurned[_nodeId] = true;
        burnedUserTokenIds[tokenOwner].add(_nodeId);
        emit NodeBurned(tokenOwner, _nodeId);
        _disableValidator(_nodeId);
        nodeInfo[_nodeId].burnedOn = block.timestamp;
    }

    /**
     * @notice Burn a node you own, disabling it and making it claimable after cooldown.
     * @param _nodeId Node ID to burn.
     */
    function burnNode(uint256 _nodeId) public nonReentrant whenNotPaused {
        require(_nodeId > 0 && _nodeId <= nodeCount, "Node ID is out of bounds");
        require(nodeIdToOwner[_nodeId] == msg.sender, "Only the owner can burn their own node");
        _finalizeBurn(_nodeId, msg.sender);
    }

    /**
     * @notice Burn a validator node on behalf of its token owner (contract owner or admin only).
     * @param _nodeId Node ID to burn.
     */
    function adminBurnNode(uint256 _nodeId) public onlyOwnerOrAdmin nonReentrant whenNotPaused {
        require(_nodeId > 0 && _nodeId <= nodeCount, "Node ID is out of bounds");
        address tokenOwner = nodeIdToOwner[_nodeId];
        require(tokenOwner != address(0), "No owner for node");
        _finalizeBurn(_nodeId, tokenOwner);
    }

    /**
     * @notice Mint validator nodes to any address (admin/owner only).
     * @param _to Recipient address.
     * @param _amount Number of nodes to mint.
     */
    function adminMintValidator(address _to, uint256 _amount) public onlyOwnerOrAdmin {
        require(_amount > 0, "Amount must be greater than 0");
        _mintValidator(_amount, _to);
    }

    /**
     * @notice Returns the amount of tokens claimable for a burned node (after cooldown).
     * @param _nodeId Node ID to check.
     * @return _claimableNodeTokens Amount of claimable tokens (node price).
     */
    function claimableNodeTokens(uint256 _nodeId) public view returns (uint256 _claimableNodeTokens) {
        NodeInfo memory node = nodeInfo[_nodeId];
        require(node.burnedOn > 0, "Need to Burn the Node First");
        require(nodeIdToOwner[_nodeId] == msg.sender, "Only the owner can claim their own tokens");       
        require(block.timestamp >= node.burnedOn + validatorTokenClaimCooldown, "Validator token claim cooldown not yet met");
        require(node.claimedTokens == false, "Tokens already claimed");

        _claimableNodeTokens = node.nodePrice;
        return _claimableNodeTokens;
    }

    /**
     * @notice Claim the node price for a burned node after cooldown.
     * @param _nodeId Node ID to claim for.
     */
    function claimNodeTokens(uint256 _nodeId) public nonReentrant whenNotPaused {
        NodeInfo storage node = nodeInfo[_nodeId];
        uint256 _claimableNodeTokens = claimableNodeTokens(_nodeId);

        require(_claimableNodeTokens > 0, "No tokens to claim");
                
        node.claimedTokens = true;
        (bool success, ) = payable(msg.sender).call{value: _claimableNodeTokens}("");
        require(success, "Failed to send validator tokens");
        emit ValidatorTokensClaimed(msg.sender, _nodeId, _claimableNodeTokens);
    }

    // --- Emergency ---

    /**
     * @notice Withdraw all ETH from the contract (owner only, emergency use).
     */
    function emergencyWithdraw() public onlyOwner {
        uint256 balance = address(this).balance;
        (bool success, ) = payable(msg.sender).call{value: balance}("");
        require(success, "Failed to send funds");
        emit EmergencyWithdraw(msg.sender, balance);
    }

}