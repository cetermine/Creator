# Creator

A Stacks smart contract that serves as a social media content ownership engine. Creator timestamps posts on-chain, tracks reposts across platforms, and enforces configurable monetization rights — giving content creators verifiable proof of authorship and automated revenue distribution.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
  - [Monetization Modes](#monetization-modes)
  - [Fee Structure](#fee-structure)
  - [Data Model](#data-model)
- [Contract Functions](#contract-functions)
  - [Platform Management](#platform-management)
  - [Post Management](#post-management)
  - [Whitelist Management](#whitelist-management)
  - [Reposting](#reposting)
  - [License Management](#license-management)
  - [Read-Only Functions](#read-only-functions)
- [Error Reference](#error-reference)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)

---

## Overview

Creator gives social media content a permanent, tamper-proof identity on the Stacks blockchain. When a post is registered, its SHA-256 content hash, authorship, platform of origin, and Stacks block height are written to chain — establishing an immutable timestamp that cannot be disputed. From that point forward, the contract governs who can repost the content, under what terms, and how revenue flows to the creator, the hosting platform, and the protocol.

---

## Features

- **On-chain content timestamping** — Records both the Stacks block height and the Bitcoin burn-block height for every post, giving creators dual-layer proof of existence.
- **Duplicate prevention** — Content hashes are indexed globally; the same hash cannot be registered twice.
- **Four monetization modes** — Free, paid one-time, subscription-licensed, and restricted (whitelist-only).
- **Automated payment distribution** — A single repost or license purchase splits the payment between the protocol, the originating platform, and the creator in one atomic transaction.
- **Platform registry** — Any party can register a platform and earn a configurable revenue share on monetized reposts originating from their platform.
- **Subscription licenses** — Post owners can issue time-limited or perpetual licenses that grant repost rights without per-action payments.
- **Whitelist control** — In restricted mode, the post owner explicitly approves each reposter.
- **Post lifecycle management** — Posts can be deactivated, reactivated, and transferred to new owners.
- **Earnings ledger** — The contract maintains a running total of creator earnings for off-chain accounting and indexing.
- **Protocol statistics** — Aggregate counters for posts, reposts, licenses, and protocol revenue are always accessible on-chain.

---

## Architecture

### Monetization Modes

| Mode | Value | Description |
|---|---|---|
| FREE | 0 | Anyone can repost at no cost. |
| PAID | 1 | Reposter must submit a one-time payment at or above the post price. |
| SUBSCRIPTION | 2 | Reposter must hold a valid, unexpired license for the post. |
| RESTRICTED | 3 | Only principals explicitly whitelisted by the post owner may repost. No public access. |

### Fee Structure

Every monetized action distributes the payment across three parties in a single atomic sequence:

1. **Protocol fee** — 2.5% (250 basis points) sent to the contract deployer.
2. **Platform fee** — A configurable percentage (0–50%) sent to the platform owner of the post's originating platform.
3. **Creator cut** — The remainder sent directly to the post owner.

All percentages are calculated in basis points with integer arithmetic. The denominator is 10,000.

### Data Model

| Map | Key | Purpose |
|---|---|---|
| `posts` | `post-id` | Core post record including owner, hash, mode, price, and counters. |
| `content-hash-index` | `content-hash` | Prevents duplicate registrations; maps hash to post ID. |
| `creator-post-count` | `creator` | Running count of posts per creator principal. |
| `reposts` | `post-id, reposter` | Repost record including block, platform, amount paid, and license reference. |
| `post-repost-index` | `post-id, index` | Ordered index of reposters for enumeration. |
| `licenses` | `license-id` | Subscription license record with expiry and payment details. |
| `license-index` | `post-id, licensee` | Fast lookup of whether a principal holds a license for a post. |
| `repost-whitelist` | `post-id, principal` | Allowed/denied flags for restricted-mode posts. |
| `platforms` | `platform-id` | Platform name, owner, fee rate, and post count. |
| `platform-name-index` | `name` | Lookup platform ID by name. |
| `creator-earnings` | `creator` | Total earned and pending balances per creator. |

---

## Contract Functions

### Platform Management

---

#### `register-platform`

Registers a new platform in the protocol registry. Each platform can set a revenue-share fee that it earns on all monetized reposts of content originating on that platform.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `name` | `(string-ascii 32)` | Unique human-readable platform name. |
| `fee-bps` | `uint` | Platform revenue share in basis points. Maximum 5000 (50%). |

**Returns** `(ok uint)` — The assigned platform ID.

**Errors** `ERR-PLATFORM-EXISTS`, `ERR-INVALID-PARAMS`

---

#### `update-platform-fee`

Updates the revenue-share fee for an existing platform. Only the platform owner may call this function.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `platform-id` | `uint` | ID of the platform to update. |
| `new-fee-bps` | `uint` | New fee in basis points. Maximum 5000 (50%). |

**Returns** `(ok true)`

**Errors** `ERR-PLATFORM-NOT-FOUND`, `ERR-UNAUTHORIZED`, `ERR-INVALID-PARAMS`

---

#### `deactivate-platform`

Marks a platform as inactive. Can be called by the platform owner or the contract owner.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `platform-id` | `uint` | ID of the platform to deactivate. |

**Returns** `(ok true)`

**Errors** `ERR-PLATFORM-NOT-FOUND`, `ERR-UNAUTHORIZED`

---

### Post Management

---

#### `register-post`

Timestamps a new piece of content on-chain and establishes the creator's ownership record. The content hash must be globally unique. The post's Stacks block height and Bitcoin burn-block height are both recorded at registration time.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `content-hash` | `(string-ascii 64)` | SHA-256 hex digest of the content being registered. |
| `platform-id` | `uint` | ID of the platform where the content originated. |
| `monetization-mode` | `uint` | One of: 0 (FREE), 1 (PAID), 2 (SUBSCRIPTION), 3 (RESTRICTED). |
| `price` | `uint` | Price in uSTX. Must be 0 for FREE and RESTRICTED modes. |
| `metadata` | `(string-ascii 256)` | Optional JSON string for off-chain metadata (title, tags, URI, etc.). |

**Returns** `(ok uint)` — The assigned post ID.

**Errors** `ERR-ALREADY-EXISTS`, `ERR-INVALID-PARAMS`, `ERR-PLATFORM-NOT-FOUND`

---

#### `update-monetization`

Changes the monetization mode and price of an existing post. Only the post owner may call this. Switching modes takes effect immediately for all future reposts.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the post to update. |
| `monetization-mode` | `uint` | New monetization mode (0–3). |
| `price` | `uint` | New price in uSTX. Must be 0 for FREE and RESTRICTED modes. |

**Returns** `(ok true)`

**Errors** `ERR-POST-NOT-FOUND`, `ERR-NOT-POST-OWNER`, `ERR-INVALID-PARAMS`

---

#### `deactivate-post`

Prevents any new reposts of the post. Existing reposts and licenses are unaffected. Only the post owner may call this.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the post to deactivate. |

**Returns** `(ok true)`

**Errors** `ERR-POST-NOT-FOUND`, `ERR-NOT-POST-OWNER`

---

#### `reactivate-post`

Re-enables reposting on a previously deactivated post. Only the post owner may call this.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the post to reactivate. |

**Returns** `(ok true)`

**Errors** `ERR-POST-NOT-FOUND`, `ERR-NOT-POST-OWNER`

---

#### `transfer-post`

Transfers ownership of a post to a new principal. Creator post counts are updated for both parties. The caller cannot transfer to themselves.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the post to transfer. |
| `new-owner` | `principal` | Principal that will receive ownership. |

**Returns** `(ok true)`

**Errors** `ERR-POST-NOT-FOUND`, `ERR-NOT-POST-OWNER`, `ERR-INVALID-PARAMS`

---

### Whitelist Management

---

#### `whitelist-add`

Grants repost permission to a specific principal for a post in RESTRICTED monetization mode. Only the post owner may call this, and the post must already be in RESTRICTED mode.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the restricted post. |
| `allowed-principal` | `principal` | Principal to grant repost rights to. |

**Returns** `(ok true)`

**Errors** `ERR-POST-NOT-FOUND`, `ERR-NOT-POST-OWNER`, `ERR-INVALID-PARAMS`

---

#### `whitelist-remove`

Revokes repost permission from a specific principal. Only the post owner may call this.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the post. |
| `removed-principal` | `principal` | Principal to revoke repost rights from. |

**Returns** `(ok true)`

**Errors** `ERR-POST-NOT-FOUND`, `ERR-NOT-POST-OWNER`

---

### Reposting

---

#### `repost`

Records a repost for FREE mode content or SUBSCRIPTION mode content when the caller holds a valid license. For RESTRICTED mode, the caller must be whitelisted. No payment is required by this function.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the post to repost. |
| `repost-platform` | `uint` | ID of the platform where the repost is being published. |
| `metadata` | `(string-ascii 256)` | Optional metadata for this repost instance. |

**Returns** `(ok true)`

**Errors** `ERR-POST-NOT-FOUND`, `ERR-SELF-REPOST`, `ERR-ALREADY-REPOSTED`, `ERR-PLATFORM-NOT-FOUND`, `ERR-MONETIZATION-DISABLED`

---

#### `repost-paid`

Records a repost for PAID mode content and distributes the payment to the protocol, platform, and creator in a single atomic call. The submitted payment must meet or exceed the post's listed price.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the post to repost. |
| `repost-platform` | `uint` | ID of the platform where the repost is being published. |
| `payment` | `uint` | Amount in uSTX to send. Must be >= the post's `price`. |
| `metadata` | `(string-ascii 256)` | Optional metadata for this repost instance. |

**Returns** `(ok true)`

**Errors** `ERR-POST-NOT-FOUND`, `ERR-SELF-REPOST`, `ERR-ALREADY-REPOSTED`, `ERR-PLATFORM-NOT-FOUND`, `ERR-INVALID-PARAMS`, `ERR-INSUFFICIENT-PAYMENT`, `ERR-TRANSFER-FAILED`

---

### License Management

---

#### `grant-license`

Allows the post owner to issue a subscription license directly to a specific principal, optionally at a price. The post must be in SUBSCRIPTION mode. Duration of zero grants a perpetual license.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the SUBSCRIPTION mode post. |
| `licensee` | `principal` | Principal receiving the license. |
| `duration-blocks` | `uint` | Number of Stacks blocks until expiry. 0 = perpetual. |
| `price` | `uint` | Amount in uSTX to collect from the licensee. 0 = free grant. |

**Returns** `(ok uint)` — The assigned license ID.

**Errors** `ERR-POST-NOT-FOUND`, `ERR-NOT-POST-OWNER`, `ERR-INVALID-PARAMS`, `ERR-ALREADY-EXISTS`, `ERR-TRANSFER-FAILED`

---

#### `purchase-license`

Allows any principal to self-serve purchase a subscription license for a SUBSCRIPTION mode post. Payment is distributed immediately. The caller cannot purchase a license for their own post.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `post-id` | `uint` | ID of the SUBSCRIPTION mode post. |
| `duration-blocks` | `uint` | Number of Stacks blocks until expiry. 0 = perpetual. |
| `payment` | `uint` | Amount in uSTX. Must be >= the post's `price`. |

**Returns** `(ok uint)` — The assigned license ID.

**Errors** `ERR-POST-NOT-FOUND`, `ERR-INVALID-PARAMS`, `ERR-SELF-REPOST`, `ERR-INSUFFICIENT-PAYMENT`, `ERR-ALREADY-EXISTS`, `ERR-TRANSFER-FAILED`

---

#### `revoke-license`

Deactivates an existing license. Only the post owner may revoke a license. Revoked licenses immediately invalidate the licensee's repost rights.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `license-id` | `uint` | ID of the license to revoke. |

**Returns** `(ok true)`

**Errors** `ERR-LICENSE-NOT-FOUND`, `ERR-NOT-POST-OWNER`

---

### Read-Only Functions

---

#### `get-post`

Returns the full post record for a given post ID, or `none` if not found.

**Parameters** `post-id: uint`

---

#### `get-post-by-hash`

Looks up a post by its content hash. Returns the full post record or `none`.

**Parameters** `content-hash: (string-ascii 64)`

---

#### `get-repost`

Returns the repost record for a specific reposter and post combination, or `none`.

**Parameters** `post-id: uint`, `reposter: principal`

---

#### `get-reposter-at-index`

Returns the principal that reposted a given post at a specific enumeration index. Useful for paginating through a post's full repost history off-chain.

**Parameters** `post-id: uint`, `index: uint`

---

#### `get-license`

Returns the full license record for a given license ID, or `none`.

**Parameters** `license-id: uint`

---

#### `get-license-for-principal`

Returns the license record held by a specific principal for a specific post, or `none`.

**Parameters** `post-id: uint`, `licensee: principal`

---

#### `has-valid-license`

Returns `true` if the given principal currently holds an active, unexpired license for the post.

**Parameters** `post-id: uint`, `licensee: principal`

---

#### `is-whitelisted-for-post`

Returns `true` if the given principal is whitelisted to repost the specified restricted post.

**Parameters** `post-id: uint`, `principal: principal`

---

#### `get-platform`

Returns the full platform record for a given platform ID, or `none`.

**Parameters** `platform-id: uint`

---

#### `get-platform-by-name`

Looks up a platform by its registered name. Returns the full platform record or `none`.

**Parameters** `name: (string-ascii 32)`

---

#### `get-creator-post-count`

Returns the number of posts currently owned by a given principal.

**Parameters** `creator: principal`

---

#### `get-creator-earnings`

Returns the lifetime total earned and current pending balance for a given creator principal.

**Parameters** `creator: principal`

---

#### `can-repost`

Returns a boolean indicating whether a given principal is currently eligible to call `repost` or `repost-paid` for a given post. Checks activity status, self-repost prevention, duplicate prevention, and mode-specific access control in a single call. Useful for pre-flight checks in client applications.

**Parameters** `post-id: uint`, `reposter: principal`

---

#### `get-protocol-stats`

Returns an aggregate statistics tuple for the entire protocol.

```
{
  total-posts:      uint,
  total-reposts:    uint,
  total-licenses:   uint,
  protocol-revenue: uint,
  next-post-id:     uint,
  next-platform-id: uint
}
```

---

#### `get-current-block-info`

Returns the current Stacks block height and Bitcoin burn-block height. Useful for off-chain indexers correlating timestamps.

```
{
  stacks-block: uint,
  burn-block:   uint
}
```

---

## Error Reference

| Code | Constant | Description |
|---|---|---|
| u100 | `ERR-NOT-OWNER` | Caller is not the contract owner. |
| u101 | `ERR-POST-NOT-FOUND` | No post exists for the given ID, or the post is inactive. |
| u102 | `ERR-ALREADY-EXISTS` | Content hash already registered, or license already exists. |
| u103 | `ERR-NOT-POST-OWNER` | Caller does not own the post. |
| u104 | `ERR-REPOST-NOT-FOUND` | No repost record found for the given post and reposter. |
| u105 | `ERR-ALREADY-REPOSTED` | Caller has already reposted this post. |
| u106 | `ERR-LICENSE-NOT-FOUND` | No license found for the given license ID. |
| u107 | `ERR-LICENSE-EXPIRED` | The referenced license has expired. |
| u108 | `ERR-INSUFFICIENT-PAYMENT` | Payment is below the post's required price. |
| u109 | `ERR-UNAUTHORIZED` | Caller lacks permission for this platform operation. |
| u110 | `ERR-INVALID-PARAMS` | One or more parameters are out of range or logically inconsistent. |
| u111 | `ERR-PLATFORM-NOT-FOUND` | No platform registered for the given ID. |
| u112 | `ERR-PLATFORM-EXISTS` | A platform with that name is already registered. |
| u113 | `ERR-TRANSFER-FAILED` | An STX transfer within the payment distribution failed. |
| u114 | `ERR-SELF-REPOST` | Post owner cannot repost their own content. |
| u115 | `ERR-MONETIZATION-DISABLED` | Caller does not meet the access requirements for the post's monetization mode. |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (optional, for off-chain scripts)
- [Git](https://git-scm.com/)

### Clone and Initialize

```bash
git clone <repository-url>
cd creator
clarinet check
```

`clarinet check` parses and type-checks all Clarity contracts in the project without deploying them. A clean output with no errors confirms the contract is syntactically valid.

### Project Structure

```
creator/
  contracts/
    creator.clar         # Main contract
  tests/
    creator.test.ts      # Clarinet test suite
  Clarinet.toml          # Project manifest
  settings/
    Devnet.toml          # Local devnet configuration
    Testnet.toml         # Testnet deployment configuration
    Mainnet.toml         # Mainnet deployment configuration
```

---

## Testing

Run the full test suite against a local simulated chain:

```bash
clarinet test
```

Run a specific test file:

```bash
clarinet test tests/creator.test.ts
```

Launch an interactive console with the contract pre-deployed to a local simulated chain for manual exploration:

```bash
clarinet console
```

Example console session:

```clarity
;; Register a platform
(contract-call? .creator register-platform "my-platform" u500)

;; Register a post in FREE mode
(contract-call? .creator register-post
  "abc123def456abc123def456abc123def456abc123def456abc123def456ab12"
  u1
  u0
  u0
  "{\"title\":\"My First Post\"}")

;; Check protocol stats
(contract-call? .creator get-protocol-stats)
```

---

## Deployment

### Devnet (Local)

Start a local Stacks devnet and deploy all contracts:

```bash
clarinet devnet start
```

Clarinet automatically deploys contracts in the order specified in `Clarinet.toml`. The devnet provides funded test accounts and a block explorer at `http://localhost:8000`.

### Testnet

1. Ensure `settings/Testnet.toml` contains your deployer account mnemonic and the correct testnet node URL.

2. Deploy using the Clarinet deployment plan:

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

3. The deployment command outputs the contract identifier in the form:

```
ST<address>.creator
```

Save this identifier. All subsequent contract calls reference it.

4. Verify deployment by querying protocol stats:

```bash
clarinet deployments check --testnet
```

Or query via the Hiro API:

```
GET https://api.testnet.hiro.so/v2/contracts/interface/ST<address>.creator
```

### Mainnet

1. Ensure `settings/Mainnet.toml` contains your production deployer mnemonic. Use a hardware wallet or secure key management solution for mainnet keys.

2. Generate and review the deployment plan before applying:

```bash
clarinet deployments generate --mainnet
```

Review the generated plan file under `deployments/` to confirm contract names, deployment order, and estimated fees.

3. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

4. After deployment, register the initial platforms by calling `register-platform` from the appropriate platform owner accounts. Post owners can then begin registering content immediately.

### Post-Deployment Configuration

Once the contract is live, the following setup steps are recommended:

1. **Register platforms** — Call `register-platform` for each platform that will participate in the protocol. Choose platform fees carefully; they are visible on-chain to all users.

2. **Index the contract** — Point an off-chain indexer at the contract's events or use `get-protocol-stats` and `get-post` polling to build a queryable off-chain database of posts, reposts, and licenses.

3. **Monitor protocol revenue** — The `protocol-revenue` field in `get-protocol-stats` tracks cumulative protocol fee income accrued to the contract owner's address.

---

## Security Considerations

- **Payment atomicity** — The `distribute-payment` private function uses `unwrap!` on every `stx-transfer?` call. If any leg of a three-way split fails, the entire transaction is reverted and no partial payments occur.

- **Integer arithmetic** — All fee calculations use integer division. Rounding always favors the creator (remainders go to the creator cut, not the protocol or platform).

- **Self-repost prevention** — Post owners are blocked from reposting their own content at the contract level on both `repost` and `repost-paid`, preventing fee laundering.

- **Duplicate repost prevention** — The `reposts` map is keyed by `(post-id, reposter)`. A principal cannot repost the same post twice, ensuring the repost index is append-only and enumerable.

- **License validity** — `is-license-valid` checks both the `is-active` flag and the `expires-block` value. Revoking a license sets `is-active: false` and takes effect immediately for all future `repost` calls.

- **Platform fee cap** — Platform fees are capped at 5,000 basis points (50%) by the contract. Combined with the 2.5% protocol fee, creators always receive at least 47.5% of any monetized action.

- **Contract owner immutability** — `CONTRACT-OWNER` is set to `tx-sender` at deploy time using `define-constant`. It cannot be changed after deployment. Choose the deployer address carefully.