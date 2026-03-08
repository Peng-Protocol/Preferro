// SPDX-License-Identifier: BSL 1.1 - Peng Protocol 2026
pragma solidity ^0.8.20;

// File Version: 0.0.5
// - 0.0.5: Pull based model for refunds.
// - 0.0.4: Added view functions and clearer auctions.
// - 0.0.3: Added Time Extensions. 
// - 0.0.2: Clarified fund lock and one time subname setting.
// - 0.0.1: Initial Implementation 

import "./imports/ERC721.sol";
import "./imports/ReentrancyGuard.sol";

// --- 0.0.2: Extend existing IENSRegistry and add IResolver ---

interface IENSRegistry {
    function owner(bytes32 node) external view returns (address);
    function setSubnodeOwner(bytes32 node, bytes32 label, address owner) external;
    function setResolver(bytes32 node, address resolver) external; // NEW
}

interface IResolver {
    function setContenthash(bytes32 node, bytes calldata hash) external; // NEW
}

contract Preferro is ERC721, ReentrancyGuard {
    IENSRegistry public immutable ens;
    
    uint256 public nextNameID = 1;
    uint256 public nextKeyID = 1; // Doubles as both the Auction ID and the ERC721 Token ID
    
    // --- 0.0.5: Withdrawal State Variables ---

// Tracks ETH owed to outbid users
mapping(address => uint256) public pendingReturns;

    // --- 0.0.4 ---
struct LockedName {
    address preferrer;
    bytes32 node;
    uint256 keyInterval;
    uint256 lastKeyPush;
    uint256 latestKeyID; // NEW: Pointer to the most recent auction/key
}

    struct Auction {
        uint256 nameID;
        uint256 endTime;
        address highestBidder;
        uint256 highestBid;
        bool resolved;
    }
    // --- 0.0.2: Add State Variables ---

struct LockedFund {
    address bidder;
    uint256 amount;
    uint256 unlockTime;
}

// Maps a Key ID to its locked fund data
mapping(uint256 => LockedFund) public lockedFunds;

    mapping(uint256 => LockedName) public lockedNames;
    mapping(bytes32 => uint256) public nodeToNameID;
    
    // Maps a Key/Auction ID to its Auction details
    mapping(uint256 => Auction) public auctions;

    event NameLocked(uint256 indexed nameID, bytes32 indexed node, address indexed preferrer);
    event AuctionStarted(uint256 indexed keyID, uint256 indexed nameID, uint256 endTime);
    event BidPlaced(uint256 indexed keyID, address indexed bidder, uint256 amount);
    event AuctionResolved(uint256 indexed keyID, address indexed winner, uint256 amount);
    event SubnameCreated(uint256 indexed keyID, bytes32 indexed node, bytes32 label, address owner);
// -- 0.0.2 --
event FundsLocked(uint256 indexed keyID, address indexed bidder, uint256 amount, uint256 unlockTime);
event FundsClaimed(uint256 indexed keyID, address indexed bidder, uint256 amount);
// -- 0.0.5 -- Event for when a user withdraws their outbid funds
event ReturnsWithdrawn(address indexed user, uint256 amount);

// --- 0.0.3 ---
event AuctionExtended(uint256 indexed keyID, uint256 newEndTime);

    constructor(address _ensRegistry) ERC721("Preferro Access Key", "PAK") {
        ens = IENSRegistry(_ensRegistry);
    }

    /**
     * @dev Locks the name. Caller MUST have already transferred the ENS node to this contract.
     */
    function lockName(bytes32 node, uint256 keyInterval) external {
    require(nodeToNameID[node] == 0, "Name already locked");
    require(keyInterval > 0, "Interval must be > 0");
    require(ens.owner(node) == address(this), "Preferro is not registry owner");

    uint256 currentID = nextNameID;
    
    lockedNames[currentID] = LockedName({
        preferrer: msg.sender,
        node: node,
        keyInterval: keyInterval,
        lastKeyPush: 0,
        latestKeyID: 0 // <--- 0.0.5 -- 5th argument
    });

    nodeToNameID[node] = currentID;
    nextNameID++;

    emit NameLocked(currentID, node, msg.sender);
}

    /**
     * @dev Initiates a 24-hour auction for a new Access Key.
     */
    // --- 0.0.4: Update pushKeyCreation logic ---
function pushKeyCreation(uint256 nameID) external {
    LockedName storage locked = lockedNames[nameID];
    require(locked.preferrer != address(0), "Name does not exist");
    require(block.timestamp >= locked.lastKeyPush + locked.keyInterval, "Interval not elapsed");

    locked.lastKeyPush = block.timestamp;

    uint256 keyID = nextKeyID;
    
    // Update the pointer for easy navigation
    locked.latestKeyID = keyID; 

    auctions[keyID] = Auction({
        nameID: nameID,
        endTime: block.timestamp + 24 hours,
        highestBidder: address(0),
        highestBid: 0,
        resolved: false
    });

    nextKeyID++;
    emit AuctionStarted(keyID, nameID, auctions[keyID].endTime);
}

// --- 0.0.5 ---

/**
 * @dev Place a bid on an active Access Key auction. Includes anti-sniping and pull-refunds.
 */
function placeBid(uint256 keyID) external payable nonReentrant {
    Auction storage auction = auctions[keyID];
    require(auction.endTime > 0, "Auction does not exist");
    require(block.timestamp < auction.endTime, "Auction has ended");
    
    // Inherently ensures only *new top bids* can trigger the extension
    require(msg.value > auction.highestBid, "Bid too low");

    address previousBidder = auction.highestBidder;
    uint256 previousBid = auction.highestBid;

    auction.highestBidder = msg.sender;
    auction.highestBid = msg.value;

    // --- Anti-Sniping Time Extension ---
    if (auction.endTime - block.timestamp < 15 minutes) {
        auction.endTime = block.timestamp + 15 minutes;
        emit AuctionExtended(keyID, auction.endTime);
    }

    // --- Pull-Based Refund Logic ---
    // Instead of sending ETH, we credit the previous bidder
    if (previousBidder != address(0)) {
        pendingReturns[previousBidder] += previousBid;
    }

    emit BidPlaced(keyID, msg.sender, msg.value);
}

    /**
     * @dev Resolves the auction, mints the ERC721, and pays the preferrer.
     */
    // --- 0.0.2: Do not send auction funds to preferrer  ---

function resolveAuction(uint256 keyID) external nonReentrant {
    Auction storage auction = auctions[keyID];
    require(auction.endTime > 0, "Auction does not exist");
    require(block.timestamp >= auction.endTime, "Auction still ongoing");
    require(!auction.resolved, "Auction already resolved");

    auction.resolved = true;

    if (auction.highestBidder != address(0)) {
        // Mint the Access Key (ERC721) to the winner
        _mint(auction.highestBidder, keyID);
        
        // Lock the funds for 2 years (approx 730 days)
        uint256 unlockTime = block.timestamp + 730 days;
        lockedFunds[keyID] = LockedFund({
            bidder: auction.highestBidder,
            amount: auction.highestBid,
            unlockTime: unlockTime
        });
        
        emit FundsLocked(keyID, auction.highestBidder, auction.highestBid, unlockTime);
        emit AuctionResolved(keyID, auction.highestBidder, auction.highestBid);
    } else {
        // No one bid. The key is effectively voided.
        emit AuctionResolved(keyID, address(0), 0);
    }
}

// --- 0.0.5: Add new function ---

/**
 * @dev Allows outbid users to withdraw their trapped funds.
 * Can be called at any time, even while the auction is still active.
 */
function withdrawReturns() external nonReentrant {
    uint256 amount = pendingReturns[msg.sender];
    require(amount > 0, "No funds to withdraw");

    // Zero out the balance BEFORE the transfer
    pendingReturns[msg.sender] = 0;

    (bool success, ) = payable(msg.sender).call{value: amount}("");
    require(success, "Withdrawal failed");

    emit ReturnsWithdrawn(msg.sender, amount);
}

// --- 0.0.2: Add new function ---

/**
 * @dev Allows the winning bidder to reclaim their locked funds after 2 years.
 */
function claimFunds(uint256 keyID) external nonReentrant {
    LockedFund storage fund = lockedFunds[keyID];
    require(msg.sender == fund.bidder, "Not the winning bidder");
    require(block.timestamp >= fund.unlockTime, "Funds are still locked");
    require(fund.amount > 0, "No funds to claim");

    uint256 amountToTransfer = fund.amount;
    
    // Zero out the balance BEFORE transferring to prevent reentrancy attacks
    fund.amount = 0; 

    (bool success, ) = payable(msg.sender).call{value: amountToTransfer}("");
    require(success, "Transfer failed");

    emit FundsClaimed(keyID, msg.sender, amountToTransfer);
}

// --- 0.0.2: Subnames can only set content once ---

/**
 * @dev Burns the key to create an immutable subname with a content hash.
 * @param keyID The ID of the ERC721 Access Key.
 * @param label The keccak256 hash of the subname string.
 * @param resolver The address of the ENS Public Resolver.
 * @param content The content hash (e.g., IPFS CID) to attach to the subname.
 */
function createSubname(
    uint256 keyID, 
    bytes32 label, 
    address resolver, 
    bytes calldata content
) external {
    require(ownerOf(keyID) == msg.sender, "You do not own this Access Key");
    _burn(keyID);

    uint256 nameID = auctions[keyID].nameID;
    bytes32 baseNode = lockedNames[nameID].node;
    
    // Calculate the actual subnode namehash
    bytes32 subnode = keccak256(abi.encodePacked(baseNode, label));

    // 1. Preferro takes temporary ownership of the subnode
    ens.setSubnodeOwner(baseNode, label, address(this));

    // 2. Set the resolver for the subnode in the ENS Registry
    ens.setResolver(subnode, resolver);

    // 3. Call the resolver to set the immutable content hash
    IResolver(resolver).setContenthash(subnode, content);

    // 4. Burn the subnode by passing ownership to the zero address
    ens.setSubnodeOwner(baseNode, label, address(0));

    // Note: We emitted the label hash, but may consider adding the content in the event log.
}

// --- NEW - 0.0.4: Navigation View Functions ---

/**
 * @dev Returns the details for the most recent auction of a name.
 */
function getLatestAuction(bytes32 node) external view returns (uint256 keyID, Auction memory auction) {
    uint256 nameID = nodeToNameID[node];
    require(nameID != 0, "Node not registered");
    
    keyID = lockedNames[nameID].latestKeyID;
    auction = auctions[keyID];
}

/**
 * @dev Tells a user exactly when they can trigger the next auction.
 * Returns 0 if an auction can be triggered right now.
 */
function timeUntilNextPush(bytes32 node) external view returns (uint256) {
    uint256 nameID = nodeToNameID[node];
    require(nameID != 0, "Node not registered");
    
    uint256 nextPossible = lockedNames[nameID].lastKeyPush + lockedNames[nameID].keyInterval;
    
    if (block.timestamp >= nextPossible) {
        return 0;
    } else {
        return nextPossible - block.timestamp;
    }
}
}