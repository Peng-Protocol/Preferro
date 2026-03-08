## Overview

`Preferro` is a decentralized, time-gated ENS subdomain factory. It allows ENS name owners (**Preferrers**) to lock their base names into a non-upgradeable vault. Once locked, the contract periodically auctions **Access Keys** (ERC-721). Winners can use these keys to create immutable subnames by locking liquidity for two years, effectively turning the cost of a subdomain into a temporary "bond" rather than a fee.

**Version**: 0.0.5 (2026-03-08)

**License**: BSL 1.1

**Solidity**: ^0.8.20

---

## Preferro Contract

### Purpose

Acts as a secure intermediary for ENS names, managing competitive access through auctions while ensuring that once a subname is "preferred," its content can never be altered by the base name owner or the contract itself.

### Key Parameters

* **LockedName struct**: `preferrer`, `node` (namehash), `keyInterval`, `lastKeyPush`, `latestKeyID`.
* **Auction struct**: `nameID`, `endTime`, `highestBidder`, `highestBid`, `resolved`.
* **LockedFund struct**: `bidder`, `amount`, `unlockTime` (2-year duration).
* **ensRegistry**: The legacy ENS registry address.
* **nextNameID / nextKeyID**: Global incremental counters for scannability.
* **nodeToNameID**: O(1) reverse lookup for locked ENS nodes.
* **pendingReturns**: Mapping for the **Pull-based refund model**.

### External Functions

#### Governance & Lifecycle

* **lockName(node, keyInterval)**: Transfers a pre-owned ENS node into Preferro. Sets the heartbeat for key generation.
* **pushKeyCreation(nameID)**: Triggers a new 24-hour auction. Respects `keyInterval` to prevent name dilution.
* **resolveAuction(keyID)**: Ends an auction. Mints a **Preferro Access Key (PAK)** NFT to the winner and initiates the 2-year liquidity lock.

#### Bidding & Refunds

* **placeBid(keyID)**: Competitive bidding with **Anti-Sniping**. Any bid in the final 15 minutes extends the auction by 15 minutes.
* **withdrawReturns()**: Pull-based mechanism for outbid users to reclaim their ETH safely.
* **claimFunds(keyID)**: Allows winning bidders to reclaim their original bid amount after the 730-day lock period expires.

#### Subname Creation

* **createSubname(keyID, label, resolver, content)**: The "Secret Sauce."
* Consumes (burns) the PAK NFT.
* Sets subnode ownership, resolver, and IPFS/Contenthash.
* **Ownership Burn**: Immediately sets subnode owner to `address(0)`, making the record permanent and immutable.



### Internal Logic & Security

* **Anti-Sniping**: `placeBid` checks `endTime - block.timestamp < 15 minutes` to trigger extensions.
* **Pull-over-Push**: Decouples refunds from bidding to prevent gas-griefing or DoS attacks from malicious contracts.
* **Checks-Effects-Interactions**: Used in `withdrawReturns` and `claimFunds` to neutralize reentrancy.
* **Non-Upgradeable**: The contract logic is final upon deployment; the "Base Name Context" is protected from future modification.

### Navigation & Views

* **getLatestAuction(node)**: Returns current auction status for any given ENS name.
* **timeUntilNextPush(node)**: Returns seconds remaining until a new key can be generated.
* **nodeToNameID**: Allows users to verify if an ENS name is managed by Preferro.

---

### Insights

* **Economic Model**: Instead of a "pay-to-own" model, Preferro uses "lock-to-use." The 2-year lock ensures that subname creators are committed stakeholders.
* **Censorship Resistance**: By burning the subnode owner to `address(0)` inside `createSubname`, even the contract owner cannot "rug" a subname creator by changing their content later.
* **Gas Efficiency**: Uses global counters for easy indexing while maintaining per-name state for discovery.
