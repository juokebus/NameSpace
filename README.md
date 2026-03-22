# NameSpace

A Clarity smart contract deployed on the Stacks blockchain that links domain name ownership to trademark filings and surfaces naming collisions early. NameSpace creates an on-chain registry where domain registrants and trademark holders can record their claims, detect conflicts automatically, and resolve disputes through a structured arbitration workflow.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
- [Constants and Fees](#constants-and-fees)
- [Status Codes](#status-codes)
- [Contract Functions](#contract-functions)
  - [Domain Registration](#domain-registration)
  - [Trademark Registration](#trademark-registration)
  - [Collision Detection](#collision-detection)
  - [Dispute Filing and Resolution](#dispute-filing-and-resolution)
  - [Arbitrator Management](#arbitrator-management)
  - [Fee Withdrawal](#fee-withdrawal)
  - [Read-Only Queries](#read-only-queries)
- [Error Codes](#error-codes)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

NameSpace provides a decentralized registry that bridges two historically siloed systems: internet domain names and trademark filings. By anchoring both on the Stacks blockchain, the contract enables any party to:

- Register a domain name or trademark filing with a verifiable on-chain timestamp.
- Detect exact-name collisions between domains and trademarks at registration time or on demand.
- Escalate conflicts through a structured dispute pipeline with assigned arbitrators.
- Resolve disputes with enforceable on-chain outcomes that automatically update record statuses.

Off-chain indexers can extend the on-chain exact-match collision detection with fuzzy, phonetic, or similarity-based matching and submit those findings back to the contract via `flag-collision`.

---

## Features

- **Domain registration and lifecycle management** - Register, renew, transfer, expire, and annotate domain names with configurable lease durations.
- **Trademark filing anchoring** - Record trademark filings with jurisdiction codes, Nice classification classes, and off-chain registry references.
- **Automatic name-index lookups** - Reverse-lookup maps allow instant resolution of a name string to its numeric record ID without enumeration.
- **Collision flagging** - Any party can flag a domain-trademark name collision. The contract enforces that both records exist, are non-revoked, and share an exact base name.
- **Amicable resolution path** - Colliding parties can acknowledge and resolve a collision without a formal dispute, avoiding fee overhead.
- **Formal dispute pipeline** - A claimant pays a dispute-filing fee to open a formal dispute. The contract owner assigns a whitelisted arbitrator who renders a binding outcome.
- **Four dispute outcomes** - Domain wins, trademark wins, coexistence, or dismissed. Each outcome automatically updates the status of both underlying records.
- **Arbitrator whitelist** - Only principals explicitly approved by the contract owner may be assigned to and resolve disputes.
- **Fee accumulation and withdrawal** - All registration, renewal, and dispute fees accumulate in the contract and are withdrawable by the contract owner to any recipient address.
- **Validity checks** - Read-only functions confirm whether a domain or trademark is currently active and unexpired.
- **Collision pre-check** - Callers can query whether a prospective domain name already matches a trademark in a given jurisdiction before registering.

---

## Architecture

```
                    +------------------+
                    |   CONTRACT OWNER |
                    +--------+---------+
                             |
              +--------------+--------------+
              |                             |
     Manage arbitrators             Withdraw fees
              |
    +--------------------+
    |     ARBITRATORS    |
    +--------------------+
              |
          Resolve disputes
              |
    +---------+----------+
    |                    |
+--------+          +----------+
| Domain |          | Trademark|
| Record |          | Record   |
+--------+          +----------+
    |                    |
    +--------+  +--------+
             |  |
         +---+--+---+
         | Collision |
         |  Record   |
         +-----+-----+
               |
         +-----+------+
         |   Dispute   |
         |   Record    |
         +------------+
```

Data is stored in five primary maps:

| Map | Key | Purpose |
|---|---|---|
| `domains` | `domain-id (uint)` | Full domain record |
| `domain-name-index` | `full-name (string-ascii 81)` | Name-to-ID reverse lookup |
| `trademarks` | `trademark-id (uint)` | Full trademark record |
| `trademark-name-index` | `{name, jurisdiction}` | Name+jurisdiction-to-ID lookup |
| `collisions` | `{domain-id, trademark-id}` | Collision record keyed by pair |
| `disputes` | `dispute-id (uint)` | Formal dispute record |
| `arbitrators` | `principal` | Whitelisted arbitrator registry |

---

## Constants and Fees

All fees are denominated in microSTX (1 STX = 1,000,000 microSTX).

| Constant | Value | Description |
|---|---|---|
| `DOMAIN-REGISTRATION-FEE` | 1,000,000 uSTX (1 STX) | Fee to register a new domain |
| `TRADEMARK-REGISTRATION-FEE` | 5,000,000 uSTX (5 STX) | Fee to register a new trademark |
| `DISPUTE-FILING-FEE` | 2,000,000 uSTX (2 STX) | Fee to open a formal dispute |
| `RENEWAL-FEE` | 500,000 uSTX (0.5 STX) | Fee to renew a domain or trademark |
| `BLOCKS-PER-YEAR` | 52,560 blocks | Approximate block count for one year (~10 min/block) |

---

## Status Codes

### Domain and Trademark Status

| Code | Constant | Meaning |
|---|---|---|
| `u1` | `STATUS-ACTIVE` | Record is active and valid |
| `u2` | `STATUS-EXPIRED` | Record has passed its expiry block |
| `u3` | `STATUS-DISPUTED` | Record is locked pending dispute resolution |
| `u4` | `STATUS-REVOKED` | Record was revoked by a dispute outcome |

### Dispute Outcome Codes

| Code | Constant | Meaning |
|---|---|---|
| `u0` | `OUTCOME-PENDING` | Dispute is open and awaiting resolution |
| `u1` | `OUTCOME-DOMAIN-WINS` | Domain holder prevails; domain remains active |
| `u2` | `OUTCOME-TRADEMARK-WINS` | Trademark holder prevails; domain is revoked |
| `u3` | `OUTCOME-COEXISTENCE` | Both records revert to active; coexistence allowed |
| `u4` | `OUTCOME-DISMISSED` | Dispute dismissed; both records revert to active |

---

## Contract Functions

### Domain Registration

---

#### `register-domain`

Registers a new domain name. The caller pays `DOMAIN-REGISTRATION-FEE` in STX. The domain is stored with a computed expiry block based on the requested lease duration.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `name` | `string-ascii 64` | The base domain label (e.g., `example`) |
| `tld` | `string-ascii 16` | Top-level domain suffix (e.g., `btc`) |
| `metadata-uri` | `string-ascii 256` | Optional URI pointing to off-chain metadata |
| `lease-years` | `uint` | Number of years to lease; minimum 1 year applied if `0` is passed |

**Returns** `(ok uint)` - The newly assigned domain ID, or an error code.

**Errors** `ERR-INVALID-INPUT`, `ERR-ALREADY-REGISTERED`

---

#### `renew-domain`

Extends the expiry of an existing domain. Only the domain owner may call this function. The domain must currently have `STATUS-ACTIVE`.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `domain-id` | `uint` | The numeric ID of the domain to renew |
| `additional-years` | `uint` | Number of years to add; minimum 1 year applied if `0` is passed |

**Returns** `(ok uint)` - The new expiry block height.

**Errors** `ERR-NOT-FOUND`, `ERR-NOT-OWNER`, `ERR-EXPIRED`

---

#### `transfer-domain`

Transfers ownership of a domain to a new principal. Only the current owner may call this. The domain must be active and unexpired.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `domain-id` | `uint` | The numeric ID of the domain to transfer |
| `new-owner` | `principal` | The recipient principal |

**Returns** `(ok true)`

**Errors** `ERR-NOT-FOUND`, `ERR-NOT-OWNER`, `ERR-EXPIRED`

---

#### `expire-domain`

Marks an active domain as expired. Callable by any principal once the expiry block has passed. This is a permissionless cleanup function.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `domain-id` | `uint` | The numeric ID of the domain to expire |

**Returns** `(ok true)`

**Errors** `ERR-NOT-FOUND`, `ERR-INVALID-INPUT` (expiry not yet reached), `ERR-ALREADY-RESOLVED` (not active)

---

#### `update-domain-metadata`

Updates the off-chain metadata URI for a domain. Only the domain owner may call this.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `domain-id` | `uint` | The numeric ID of the domain |
| `new-uri` | `string-ascii 256` | The new metadata URI |

**Returns** `(ok true)`

**Errors** `ERR-NOT-FOUND`, `ERR-NOT-OWNER`

---

### Trademark Registration

---

#### `register-trademark`

Anchors a trademark filing on-chain. The caller pays `TRADEMARK-REGISTRATION-FEE`. The combination of `name` and `jurisdiction` must be unique in the registry.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `name` | `string-ascii 64` | The trademarked term |
| `jurisdiction` | `string-ascii 8` | ISO or WIPO jurisdiction code (e.g., `US`, `EU`, `WO`) |
| `classes` | `(list 10 uint)` | Nice classification class numbers (1-45), up to 10 |
| `registry-ref` | `string-ascii 64` | Off-chain filing reference number or identifier |
| `metadata-uri` | `string-ascii 256` | Optional URI pointing to off-chain metadata |
| `lease-years` | `uint` | Number of years to register; defaults to 10 if `0` is passed |

**Returns** `(ok uint)` - The newly assigned trademark ID.

**Errors** `ERR-INVALID-INPUT`, `ERR-ALREADY-REGISTERED`

---

#### `renew-trademark`

Extends the expiry of a trademark registration. Only the trademark owner may call this. The trademark must have `STATUS-ACTIVE`.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `trademark-id` | `uint` | The numeric ID of the trademark to renew |
| `additional-years` | `uint` | Number of years to add; minimum 1 year applied if `0` is passed |

**Returns** `(ok uint)` - The new expiry block height.

**Errors** `ERR-NOT-FOUND`, `ERR-NOT-OWNER`, `ERR-EXPIRED`

---

#### `transfer-trademark`

Transfers ownership of a trademark to a new principal. Only the current owner may call this. The trademark must be active.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `trademark-id` | `uint` | The numeric ID of the trademark to transfer |
| `new-owner` | `principal` | The recipient principal |

**Returns** `(ok true)`

**Errors** `ERR-NOT-FOUND`, `ERR-NOT-OWNER`, `ERR-EXPIRED`

---

#### `update-trademark-metadata`

Updates the off-chain metadata URI for a trademark. Only the trademark owner may call this.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `trademark-id` | `uint` | The numeric ID of the trademark |
| `new-uri` | `string-ascii 256` | The new metadata URI |

**Returns** `(ok true)`

**Errors** `ERR-NOT-FOUND`, `ERR-NOT-OWNER`

---

### Collision Detection

---

#### `flag-collision`

Records a collision between a domain and a trademark. Any principal may call this. The contract verifies that both records exist, neither is revoked, and their base names match exactly (case-sensitive ASCII). Off-chain indexers should use this function to submit fuzzy or similarity-based matches they detect externally.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `domain-id` | `uint` | The numeric ID of the domain |
| `trademark-id` | `uint` | The numeric ID of the trademark |

**Returns** `(ok true)`

**Errors** `ERR-NOT-FOUND`, `ERR-INVALID-INPUT` (names do not match or a record is revoked), `ERR-ALREADY-REGISTERED` (collision already recorded)

---

#### `acknowledge-collision`

Marks a collision record as acknowledged. Either the domain owner or the trademark owner may call this. Acknowledgment is a prerequisite for amicable resolution.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `domain-id` | `uint` | The numeric ID of the domain in the collision |
| `trademark-id` | `uint` | The numeric ID of the trademark in the collision |

**Returns** `(ok true)`

**Errors** `ERR-NOT-FOUND`, `ERR-NOT-AUTHORIZED`

---

#### `resolve-collision-amicably`

Marks a collision as resolved without opening a formal dispute. The collision must already be acknowledged. Either party (domain owner or trademark owner) may call this to signal that both sides have reached an agreement off-chain.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `domain-id` | `uint` | The numeric ID of the domain in the collision |
| `trademark-id` | `uint` | The numeric ID of the trademark in the collision |

**Returns** `(ok true)`

**Errors** `ERR-NOT-FOUND`, `ERR-INVALID-INPUT` (not yet acknowledged), `ERR-ALREADY-RESOLVED`, `ERR-NOT-AUTHORIZED`

---

### Dispute Filing and Resolution

---

#### `file-dispute`

Opens a formal dispute against the opposing party. A collision record for the domain-trademark pair must already exist and be unresolved. The claimant pays `DISPUTE-FILING-FEE`. Both the domain and trademark are set to `STATUS-DISPUTED`, locking them until the dispute is resolved.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `domain-id` | `uint` | The numeric ID of the disputed domain |
| `trademark-id` | `uint` | The numeric ID of the disputed trademark |
| `evidence-uri` | `string-ascii 256` | URI pointing to off-chain evidence submitted by the claimant |

**Returns** `(ok uint)` - The newly assigned dispute ID.

**Errors** `ERR-NOT-FOUND`, `ERR-ALREADY-RESOLVED`, `ERR-NOT-AUTHORIZED`

---

#### `assign-arbitrator`

Assigns a whitelisted arbitrator to an open dispute. Only the contract owner may call this. The arbitrator must be registered in the arbitrators whitelist.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `dispute-id` | `uint` | The numeric ID of the dispute |
| `arbitrator` | `principal` | The principal of the arbitrator to assign |

**Returns** `(ok true)`

**Errors** `ERR-DISPUTE-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-ALREADY-RESOLVED`

---

#### `resolve-dispute`

Renders a binding outcome on a dispute. Only the assigned arbitrator or the contract owner may call this. The outcome automatically updates the status of both the domain and trademark records and marks the associated collision as resolved.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `dispute-id` | `uint` | The numeric ID of the dispute to resolve |
| `outcome` | `uint` | One of: `1` (domain wins), `2` (trademark wins), `3` (coexistence), `4` (dismissed) |

**Outcome effects on record status**

| Outcome | Domain status | Trademark status |
|---|---|---|
| `OUTCOME-DOMAIN-WINS` (1) | Active | Active |
| `OUTCOME-TRADEMARK-WINS` (2) | Revoked | Active |
| `OUTCOME-COEXISTENCE` (3) | Active | Active |
| `OUTCOME-DISMISSED` (4) | Active | Active |

**Returns** `(ok uint)` - The outcome code that was applied.

**Errors** `ERR-DISPUTE-NOT-FOUND`, `ERR-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-ALREADY-RESOLVED`, `ERR-INVALID-INPUT`

---

### Arbitrator Management

---

#### `add-arbitrator`

Adds a principal to the arbitrator whitelist. Only the contract owner may call this.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `arbitrator` | `principal` | The principal to whitelist as an arbitrator |

**Returns** `(ok true)`

**Errors** `ERR-NOT-AUTHORIZED`

---

#### `remove-arbitrator`

Removes a principal from the arbitrator whitelist. Only the contract owner may call this.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `arbitrator` | `principal` | The principal to remove from the whitelist |

**Returns** `(ok true)`

**Errors** `ERR-NOT-AUTHORIZED`

---

### Fee Withdrawal

---

#### `withdraw-fees`

Withdraws accumulated contract fees to a specified recipient. Only the contract owner may call this.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Amount of microSTX to withdraw |
| `recipient` | `principal` | Address to receive the withdrawn fees |

**Returns** `(ok uint)` - The amount withdrawn.

**Errors** `ERR-NOT-AUTHORIZED`, `ERR-INSUFFICIENT-FEE` (amount exceeds accumulated balance)

---

### Read-Only Queries

All read-only functions are free to call and do not require a transaction.

---

#### `get-domain`

Returns the full domain record for a given ID, or `none` if not found.

**Parameters:** `domain-id (uint)`

**Returns** `(optional { name, tld, owner, registered-at, expires-at, status, metadata-uri })`

---

#### `get-domain-id-by-name`

Looks up a domain ID by its full name string (e.g., `"example.btc"`).

**Parameters:** `full-name (string-ascii 81)`

**Returns** `(optional uint)`

---

#### `get-trademark`

Returns the full trademark record for a given ID, or `none` if not found.

**Parameters:** `trademark-id (uint)`

**Returns** `(optional { name, owner, jurisdiction, classes, filed-at, expires-at, status, registry-ref, metadata-uri })`

---

#### `get-trademark-id-by-name`

Looks up a trademark ID by name and jurisdiction.

**Parameters:** `name (string-ascii 64)`, `jurisdiction (string-ascii 8)`

**Returns** `(optional uint)`

---

#### `get-collision`

Returns the collision record for a domain-trademark pair, or `none` if no collision has been recorded.

**Parameters:** `domain-id (uint)`, `trademark-id (uint)`

**Returns** `(optional { detected-at, auto-flagged, acknowledged, resolved })`

---

#### `get-dispute`

Returns the full dispute record for a given dispute ID.

**Parameters:** `dispute-id (uint)`

**Returns** `(optional { domain-id, trademark-id, claimant, respondent, filed-at, resolved-at, outcome, evidence-uri, arbitrator })`

---

#### `is-registered-arbitrator`

Checks whether a given principal is on the arbitrator whitelist.

**Parameters:** `addr (principal)`

**Returns** `bool`

---

#### `get-current-block-height`

Returns the current Stacks block height. Useful for client-side expiry calculations.

**Parameters:** none

**Returns** `uint`

---

#### `get-accumulated-fees`

Returns the total microSTX balance accumulated in the contract from all fees.

**Parameters:** none

**Returns** `uint`

---

#### `get-counters`

Returns the next available IDs for domains, trademarks, and disputes. Useful for off-chain indexers.

**Parameters:** none

**Returns** `{ next-domain-id: uint, next-trademark-id: uint, next-dispute-id: uint }`

---

#### `is-domain-valid`

Returns `true` if the domain exists, has `STATUS-ACTIVE`, and has not yet reached its expiry block.

**Parameters:** `domain-id (uint)`

**Returns** `bool`

---

#### `is-trademark-valid`

Returns `true` if the trademark exists, has `STATUS-ACTIVE`, and has not yet reached its expiry block.

**Parameters:** `trademark-id (uint)`

**Returns** `bool`

---

#### `check-name-collision`

Performs a prospective collision check before domain registration. Returns the trademark ID if the given name exactly matches a registered trademark in the specified jurisdiction.

**Parameters:** `domain-name (string-ascii 64)`, `jurisdiction (string-ascii 8)`

**Returns** `(optional uint)` - The matching trademark ID, or `none` if no collision exists.

---

## Error Codes

| Code | Constant | Trigger condition |
|---|---|---|
| `u100` | `ERR-NOT-AUTHORIZED` | Caller does not have permission for the action |
| `u101` | `ERR-ALREADY-REGISTERED` | Domain, trademark, or collision already exists |
| `u102` | `ERR-NOT-FOUND` | Requested record does not exist |
| `u103` | `ERR-INVALID-INPUT` | A parameter value failed validation |
| `u104` | `ERR-EXPIRED` | Record has expired or is not in an active state |
| `u105` | `ERR-COLLISION-EXISTS` | Reserved; collision already present |
| `u106` | `ERR-DISPUTE-NOT-FOUND` | Dispute record does not exist |
| `u107` | `ERR-ALREADY-RESOLVED` | Record or dispute has already been resolved |
| `u108` | `ERR-INSUFFICIENT-FEE` | Withdrawal amount exceeds accumulated balance |
| `u109` | `ERR-NOT-OWNER` | Caller is not the record owner |
| `u110` | `ERR-TRANSFER-FAILED` | STX transfer failed |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for test scripts, optional)
- [Stacks CLI](https://docs.hiro.so/stacks-cli) (for mainnet/testnet deployment)

### Install Clarinet

**macOS (Homebrew)**

```bash
brew install clarinet
```

**Linux / WSL**

```bash
curl --proto '=https' --tlsv1.2 -sLO https://github.com/hirosystems/clarinet/releases/latest/download/clarinet-linux-x64-glibc.tar.gz
tar -xf clarinet-linux-x64-glibc.tar.gz
chmod +x clarinet
mv clarinet /usr/local/bin/
```

**Verify installation**

```bash
clarinet --version
```

### Clone and Initialise the Project

```bash
git clone https://github.com/your-org/namespace.git
cd namespace
```

If starting from scratch, initialise a new Clarinet project and add the contract:

```bash
clarinet new namespace
cd namespace
clarinet contract new namespace
```

Copy the contract source into `contracts/namespace.clar`.

### Project Structure

```
namespace/
├── contracts/
│   └── namespace.clar
├── tests/
│   └── namespace_test.ts
├── settings/
│   ├── Devnet.toml
│   ├── Testnet.toml
│   └── Mainnet.toml
└── Clarinet.toml
```

---

## Testing

Clarinet ships with a built-in test harness powered by Deno. Unit tests can be written in TypeScript using the `@hirosystems/clarinet-sdk` package.

### Run All Tests

```bash
clarinet test
```

### Run the REPL for Interactive Exploration

```bash
clarinet console
```

Once inside the REPL you can call any public or read-only function directly:

```clarity
;; Register a domain
(contract-call? .namespace register-domain "example" "btc" "" u1)

;; Register a trademark
(contract-call? .namespace register-trademark "example" "US" (list u9 u42) "US-12345678" "" u10)

;; Flag the collision
(contract-call? .namespace flag-collision u0 u0)

;; Check collision status
(contract-call? .namespace get-collision u0 u0)
```

### Check Contract Syntax

```bash
clarinet check
```

---

## Deployment

### Deploy to Devnet (Local)

Start a local Stacks devnet with a single command. Clarinet spins up a Bitcoin node, a Stacks node, and the Stacks API in Docker.

```bash
clarinet integrate
```

The contract will be automatically deployed to devnet using the configuration in `settings/Devnet.toml`.

### Deploy to Testnet

1. Obtain testnet STX from the [Stacks Testnet Faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

2. Add your deployer account to `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase here ..."
```

3. Deploy using the Stacks CLI:

```bash
stx deploy_contract contracts/namespace.clar namespace \
  --testnet \
  --fee 10000 \
  --privateKey <your-private-key>
```

Or using Clarinet's deployment planner:

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

4. Verify the deployment on the [Hiro Explorer (Testnet)](https://explorer.hiro.so/?chain=testnet).

### Deploy to Mainnet

> Before deploying to mainnet, ensure the contract has been audited and all tests pass against a testnet deployment.

1. Fund your deployer wallet with mainnet STX.

2. Generate a mainnet deployment plan:

```bash
clarinet deployments generate --mainnet
```

3. Review the generated plan in `deployments/` and apply it:

```bash
clarinet deployments apply --mainnet
```

4. After deployment, perform the following initial setup transactions:

```clarity
;; Add at least one arbitrator before any disputes can be resolved
(contract-call? .namespace add-arbitrator 'SP...<arbitrator-principal>)
```

5. Confirm the contract on the [Hiro Explorer (Mainnet)](https://explorer.hiro.so/).

---

## Security Considerations

**Contract owner authority** - The deploying principal (`tx-sender` at deployment time) is permanently set as `CONTRACT-OWNER`. This address controls arbitrator management and fee withdrawal. Use a multisig principal or hardware-wallet-backed address for mainnet deployments.

**Exact-match collision detection only** - On-chain collision detection uses case-sensitive ASCII exact matching. Similar-looking names (e.g., `examp1e` vs `example`) will not be caught on-chain. Off-chain indexers must handle fuzzy matching and submit results via `flag-collision`.

**No refunds on dispute fees** - The `DISPUTE-FILING-FEE` is non-refundable regardless of outcome. Callers should confirm a valid collision record exists before filing.

**Disputed records are locked** - Once `file-dispute` is called, both the domain and trademark are set to `STATUS-DISPUTED`. They cannot be transferred or renewed until the dispute is resolved. Ensure arbitrators are available before accepting dispute filings on a live deployment.

**Block-height expiry** - Expiry is calculated in Stacks block heights, not wall-clock time. Block times on Stacks average approximately 10 minutes but can vary. Build client-side expiry displays with an appropriate buffer.

**Name length limits** - Domain base names are limited to 64 ASCII characters and the full name (including TLD and dot separator) to 81 characters. Trademark names are limited to 64 ASCII characters. Inputs exceeding these limits will be rejected at the Clarity type level before reaching function logic.

---

## License

This project is released under the MIT License. See `LICENSE` for full terms.