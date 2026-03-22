;; NameSpace - Domain and Trademark Conflict Resolver
;; Links domain ownership to trademark filings and surfaces collisions early.
;; Deployed on the Stacks blockchain using Clarity 2+.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-ALREADY-REGISTERED   (err u101))
(define-constant ERR-NOT-FOUND            (err u102))
(define-constant ERR-INVALID-INPUT        (err u103))
(define-constant ERR-EXPIRED              (err u104))
(define-constant ERR-COLLISION-EXISTS     (err u105))
(define-constant ERR-DISPUTE-NOT-FOUND    (err u106))
(define-constant ERR-ALREADY-RESOLVED     (err u107))
(define-constant ERR-INSUFFICIENT-FEE     (err u108))
(define-constant ERR-NOT-OWNER            (err u109))
(define-constant ERR-TRANSFER-FAILED      (err u110))

;; Domain / trademark status codes
(define-constant STATUS-ACTIVE     u1)
(define-constant STATUS-EXPIRED    u2)
(define-constant STATUS-DISPUTED   u3)
(define-constant STATUS-REVOKED    u4)

;; Dispute resolution outcomes
(define-constant OUTCOME-PENDING          u0)
(define-constant OUTCOME-DOMAIN-WINS      u1)
(define-constant OUTCOME-TRADEMARK-WINS   u2)
(define-constant OUTCOME-COEXISTENCE      u3)
(define-constant OUTCOME-DISMISSED        u4)

;; Lease / registration periods (in blocks, ~10 min per block on Stacks)
;; ~52560 blocks ~ 1 year
(define-constant BLOCKS-PER-YEAR u52560)

;; Registration fees (in microSTX)
(define-constant DOMAIN-REGISTRATION-FEE     u1000000)   ;; 1 STX
(define-constant TRADEMARK-REGISTRATION-FEE  u5000000)   ;; 5 STX
(define-constant DISPUTE-FILING-FEE          u2000000)   ;; 2 STX
(define-constant RENEWAL-FEE                 u500000)    ;; 0.5 STX

;; ---------------------------------------------------------------------------
;; Data maps and variables
;; ---------------------------------------------------------------------------

;; Global counters
(define-data-var domain-id-nonce     uint u0)
(define-data-var trademark-id-nonce  uint u0)
(define-data-var dispute-id-nonce    uint u0)

;; Accumulated fees held by the contract (claimable by CONTRACT-OWNER)
(define-data-var accumulated-fees uint u0)

;; Domain records
;; Key: domain-id (uint)
(define-map domains
  uint
  {
    name:          (string-ascii 81),   ;; e.g. "example.btc" (64 + 1 + 16)
    tld:           (string-ascii 16),   ;; e.g. "btc"
    owner:         principal,
    registered-at: uint,                ;; block height
    expires-at:    uint,                ;; block height
    status:        uint,
    metadata-uri:  (string-ascii 256)   ;; optional off-chain metadata
  }
)

;; Reverse lookup: name -> domain-id
(define-map domain-name-index
  (string-ascii 81)
  uint
)

;; Trademark records
;; Key: trademark-id (uint)
(define-map trademarks
  uint
  {
    name:          (string-ascii 64),   ;; the trademarked term
    owner:         principal,
    jurisdiction:  (string-ascii 8),    ;; e.g. "US", "EU", "WO" (WIPO)
    classes:       (list 10 uint),      ;; Nice classification classes (1-45)
    filed-at:      uint,                ;; block height
    expires-at:    uint,
    status:        uint,
    registry-ref:  (string-ascii 64),   ;; off-chain filing reference
    metadata-uri:  (string-ascii 256)
  }
)

;; Reverse lookup: (name, jurisdiction) -> trademark-id
(define-map trademark-name-index
  { name: (string-ascii 64), jurisdiction: (string-ascii 8) }
  uint
)

;; Collision records: flagged when a domain name matches a trademark name
;; Key: collision-id built as (domain-id, trademark-id) tuple
(define-map collisions
  { domain-id: uint, trademark-id: uint }
  {
    detected-at:   uint,
    auto-flagged:  bool,
    acknowledged:  bool,
    resolved:      bool
  }
)

;; Dispute records
;; Key: dispute-id (uint)
(define-map disputes
  uint
  {
    domain-id:      uint,
    trademark-id:   uint,
    claimant:       principal,   ;; party filing the dispute
    respondent:     principal,   ;; opposing party
    filed-at:       uint,
    resolved-at:    uint,        ;; 0 if pending
    outcome:        uint,
    evidence-uri:   (string-ascii 256),
    arbitrator:     (optional principal)
  }
)

;; Arbitrator whitelist (only arbitrators can resolve disputes)
(define-map arbitrators
  principal
  bool
)

;; ---------------------------------------------------------------------------
;; Private helpers
;; ---------------------------------------------------------------------------

(define-private (next-domain-id)
  (let ((id (var-get domain-id-nonce)))
    (var-set domain-id-nonce (+ id u1))
    id
  )
)

(define-private (next-trademark-id)
  (let ((id (var-get trademark-id-nonce)))
    (var-set trademark-id-nonce (+ id u1))
    id
  )
)

(define-private (next-dispute-id)
  (let ((id (var-get dispute-id-nonce)))
    (var-set dispute-id-nonce (+ id u1))
    id
  )
)

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-arbitrator (addr principal))
  (default-to false (map-get? arbitrators addr))
)

;; Check whether a domain name string is non-empty
(define-private (name-non-empty (name (string-ascii 64)))
  (> (len name) u0)
)

;; Determine if a domain name "matches" a trademark name.
;; Simple exact-match (case-sensitive ASCII) for on-chain collision detection.
;; Off-chain indexers can apply fuzzy / similarity matching.
(define-private (names-match (domain-name (string-ascii 81))
                              (tm-name     (string-ascii 64)))
  (is-eq domain-name tm-name)
)

;; Record a fee payment into the contract's accumulated balance
(define-private (record-fee (amount uint))
  (var-set accumulated-fees (+ (var-get accumulated-fees) amount))
)

;; ---------------------------------------------------------------------------
;; Domain Registration
;; ---------------------------------------------------------------------------

;; Register a new domain name.
;; Caller pays DOMAIN-REGISTRATION-FEE in STX.
(define-public (register-domain
    (name         (string-ascii 64))
    (tld          (string-ascii 16))
    (metadata-uri (string-ascii 256))
    (lease-years  uint))
  (let (
    (full-name (concat name (concat "." tld)))
    (fee DOMAIN-REGISTRATION-FEE)
    (duration (* BLOCKS-PER-YEAR (if (> lease-years u0) lease-years u1)))
    (expires-at (+ stacks-block-height duration))
  )
    ;; Validate inputs
    (asserts! (name-non-empty name) ERR-INVALID-INPUT)
    (asserts! (> (len tld) u0) ERR-INVALID-INPUT)
    (asserts! (is-none (map-get? domain-name-index full-name)) ERR-ALREADY-REGISTERED)

    ;; Collect fee
    (try! (stx-transfer? fee tx-sender (as-contract tx-sender)))
    (record-fee fee)

    (let ((new-id (next-domain-id)))
      ;; Store domain record
      (map-set domains new-id {
        name:          full-name,
        tld:           tld,
        owner:         tx-sender,
        registered-at: stacks-block-height,
        expires-at:    expires-at,
        status:        STATUS-ACTIVE,
        metadata-uri:  metadata-uri
      })
      ;; Index by name
      (map-set domain-name-index full-name new-id)
      (ok new-id)
    )
  )
)

;; Renew an existing domain before it expires.
(define-public (renew-domain (domain-id uint) (additional-years uint))
  (let (
    (domain (unwrap! (map-get? domains domain-id) ERR-NOT-FOUND))
    (fee RENEWAL-FEE)
    (extra-blocks (* BLOCKS-PER-YEAR (if (> additional-years u0) additional-years u1)))
    (new-expiry (+ (get expires-at domain) extra-blocks))
  )
    (asserts! (is-eq tx-sender (get owner domain)) ERR-NOT-OWNER)
    (asserts! (is-eq (get status domain) STATUS-ACTIVE) ERR-EXPIRED)

    (try! (stx-transfer? fee tx-sender (as-contract tx-sender)))
    (record-fee fee)

    (map-set domains domain-id (merge domain { expires-at: new-expiry }))
    (ok new-expiry)
  )
)

;; Transfer a domain to a new owner.
(define-public (transfer-domain (domain-id uint) (new-owner principal))
  (let (
    (domain (unwrap! (map-get? domains domain-id) ERR-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get owner domain)) ERR-NOT-OWNER)
    (asserts! (is-eq (get status domain) STATUS-ACTIVE) ERR-EXPIRED)
    (asserts! (>= (get expires-at domain) stacks-block-height) ERR-EXPIRED)

    (map-set domains domain-id (merge domain { owner: new-owner }))
    (ok true)
  )
)

;; Mark a domain as expired (callable by anyone once expiry block is passed).
(define-public (expire-domain (domain-id uint))
  (let (
    (domain (unwrap! (map-get? domains domain-id) ERR-NOT-FOUND))
  )
    (asserts! (< (get expires-at domain) stacks-block-height) ERR-INVALID-INPUT)
    (asserts! (is-eq (get status domain) STATUS-ACTIVE) ERR-ALREADY-RESOLVED)

    (map-set domains domain-id (merge domain { status: STATUS-EXPIRED }))
    (ok true)
  )
)

;; Update domain metadata URI (owner only).
(define-public (update-domain-metadata (domain-id uint) (new-uri (string-ascii 256)))
  (let (
    (domain (unwrap! (map-get? domains domain-id) ERR-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get owner domain)) ERR-NOT-OWNER)
    (map-set domains domain-id (merge domain { metadata-uri: new-uri }))
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Trademark Registration
;; ---------------------------------------------------------------------------

;; Register a trademark filing on-chain.
;; jurisdiction: 2-8 char ISO / WIPO code.
;; classes: list of Nice classification integers (1-45).
(define-public (register-trademark
    (name         (string-ascii 64))
    (jurisdiction (string-ascii 8))
    (classes      (list 10 uint))
    (registry-ref (string-ascii 64))
    (metadata-uri (string-ascii 256))
    (lease-years  uint))
  (let (
    (fee TRADEMARK-REGISTRATION-FEE)
    (duration (* BLOCKS-PER-YEAR (if (> lease-years u0) lease-years u10)))
    (expires-at (+ stacks-block-height duration))
    (index-key { name: name, jurisdiction: jurisdiction })
  )
    (asserts! (name-non-empty name) ERR-INVALID-INPUT)
    (asserts! (> (len jurisdiction) u0) ERR-INVALID-INPUT)
    (asserts! (is-none (map-get? trademark-name-index index-key)) ERR-ALREADY-REGISTERED)

    (try! (stx-transfer? fee tx-sender (as-contract tx-sender)))
    (record-fee fee)

    (let ((new-id (next-trademark-id)))
      (map-set trademarks new-id {
        name:         name,
        owner:        tx-sender,
        jurisdiction: jurisdiction,
        classes:      classes,
        filed-at:     stacks-block-height,
        expires-at:   expires-at,
        status:       STATUS-ACTIVE,
        registry-ref: registry-ref,
        metadata-uri: metadata-uri
      })
      (map-set trademark-name-index index-key new-id)
      (ok new-id)
    )
  )
)

;; Renew a trademark registration.
(define-public (renew-trademark (trademark-id uint) (additional-years uint))
  (let (
    (tm (unwrap! (map-get? trademarks trademark-id) ERR-NOT-FOUND))
    (fee RENEWAL-FEE)
    (extra-blocks (* BLOCKS-PER-YEAR (if (> additional-years u0) additional-years u1)))
    (new-expiry (+ (get expires-at tm) extra-blocks))
  )
    (asserts! (is-eq tx-sender (get owner tm)) ERR-NOT-OWNER)
    (asserts! (is-eq (get status tm) STATUS-ACTIVE) ERR-EXPIRED)

    (try! (stx-transfer? fee tx-sender (as-contract tx-sender)))
    (record-fee fee)

    (map-set trademarks trademark-id (merge tm { expires-at: new-expiry }))
    (ok new-expiry)
  )
)

;; Transfer a trademark to a new owner.
(define-public (transfer-trademark (trademark-id uint) (new-owner principal))
  (let (
    (tm (unwrap! (map-get? trademarks trademark-id) ERR-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get owner tm)) ERR-NOT-OWNER)
    (asserts! (is-eq (get status tm) STATUS-ACTIVE) ERR-EXPIRED)

    (map-set trademarks trademark-id (merge tm { owner: new-owner }))
    (ok true)
  )
)

;; Update trademark metadata URI (owner only).
(define-public (update-trademark-metadata (trademark-id uint) (new-uri (string-ascii 256)))
  (let (
    (tm (unwrap! (map-get? trademarks trademark-id) ERR-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get owner tm)) ERR-NOT-OWNER)
    (map-set trademarks trademark-id (merge tm { metadata-uri: new-uri }))
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Collision Detection
;; ---------------------------------------------------------------------------

;; Flag a potential collision between a domain and a trademark.
;; Anyone can call this to surface a conflict. The contract verifies
;; that both records exist and their base names match.
(define-public (flag-collision (domain-id uint) (trademark-id uint))
  (let (
    (domain (unwrap! (map-get? domains domain-id) ERR-NOT-FOUND))
    (tm     (unwrap! (map-get? trademarks trademark-id) ERR-NOT-FOUND))
    (coll-key { domain-id: domain-id, trademark-id: trademark-id })
  )
    ;; Both records must not be revoked
    (asserts! (not (is-eq (get status domain) STATUS-REVOKED)) ERR-INVALID-INPUT)
    (asserts! (not (is-eq (get status tm) STATUS-REVOKED)) ERR-INVALID-INPUT)

    ;; Names must match (exact match on-chain; fuzzy matching is off-chain)
    (asserts! (names-match (get name domain) (get name tm)) ERR-INVALID-INPUT)

    ;; Collision must not already be recorded
    (asserts! (is-none (map-get? collisions coll-key)) ERR-ALREADY-REGISTERED)

    (map-set collisions coll-key {
      detected-at:  stacks-block-height,
      auto-flagged: false,
      acknowledged: false,
      resolved:     false
    })
    (ok true)
  )
)

;; Acknowledge a collision (domain owner or trademark owner).
(define-public (acknowledge-collision (domain-id uint) (trademark-id uint))
  (let (
    (coll-key { domain-id: domain-id, trademark-id: trademark-id })
    (coll (unwrap! (map-get? collisions coll-key) ERR-NOT-FOUND))
    (domain (unwrap! (map-get? domains domain-id) ERR-NOT-FOUND))
    (tm     (unwrap! (map-get? trademarks trademark-id) ERR-NOT-FOUND))
  )
    (asserts!
      (or (is-eq tx-sender (get owner domain))
          (is-eq tx-sender (get owner tm)))
      ERR-NOT-AUTHORIZED)
    (map-set collisions coll-key (merge coll { acknowledged: true }))
    (ok true)
  )
)

;; Resolve a collision without a formal dispute (both parties agree).
;; Requires the collision to already be acknowledged.
(define-public (resolve-collision-amicably (domain-id uint) (trademark-id uint))
  (let (
    (coll-key { domain-id: domain-id, trademark-id: trademark-id })
    (coll (unwrap! (map-get? collisions coll-key) ERR-NOT-FOUND))
    (domain (unwrap! (map-get? domains domain-id) ERR-NOT-FOUND))
    (tm     (unwrap! (map-get? trademarks trademark-id) ERR-NOT-FOUND))
  )
    (asserts! (get acknowledged coll) ERR-INVALID-INPUT)
    (asserts! (not (get resolved coll)) ERR-ALREADY-RESOLVED)
    (asserts!
      (or (is-eq tx-sender (get owner domain))
          (is-eq tx-sender (get owner tm)))
      ERR-NOT-AUTHORIZED)

    (map-set collisions coll-key (merge coll { resolved: true }))
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Dispute Filing and Resolution
;; ---------------------------------------------------------------------------

;; File a formal dispute. The claimant pays DISPUTE-FILING-FEE.
;; A collision record must exist for the domain-trademark pair.
(define-public (file-dispute
    (domain-id    uint)
    (trademark-id uint)
    (evidence-uri (string-ascii 256)))
  (let (
    (coll-key { domain-id: domain-id, trademark-id: trademark-id })
    (coll   (unwrap! (map-get? collisions coll-key) ERR-NOT-FOUND))
    (domain (unwrap! (map-get? domains domain-id) ERR-NOT-FOUND))
    (tm     (unwrap! (map-get? trademarks trademark-id) ERR-NOT-FOUND))
    (fee    DISPUTE-FILING-FEE)
  )
    (asserts! (not (get resolved coll)) ERR-ALREADY-RESOLVED)

    ;; Claimant must be one of the two parties
    (asserts!
      (or (is-eq tx-sender (get owner domain))
          (is-eq tx-sender (get owner tm)))
      ERR-NOT-AUTHORIZED)

    (try! (stx-transfer? fee tx-sender (as-contract tx-sender)))
    (record-fee fee)

    ;; Determine respondent
    (let (
      (respondent (if (is-eq tx-sender (get owner domain))
                    (get owner tm)
                    (get owner domain)))
      (new-id (next-dispute-id))
    )
      (map-set disputes new-id {
        domain-id:    domain-id,
        trademark-id: trademark-id,
        claimant:     tx-sender,
        respondent:   respondent,
        filed-at:     stacks-block-height,
        resolved-at:  u0,
        outcome:      OUTCOME-PENDING,
        evidence-uri: evidence-uri,
        arbitrator:   none
      })

      ;; Mark domain and trademark as disputed
      (map-set domains domain-id (merge domain { status: STATUS-DISPUTED }))
      (map-set trademarks trademark-id (merge tm { status: STATUS-DISPUTED }))

      (ok new-id)
    )
  )
)

;; Assign an arbitrator to an open dispute (contract owner only).
(define-public (assign-arbitrator (dispute-id uint) (arbitrator principal))
  (let (
    (dispute (unwrap! (map-get? disputes dispute-id) ERR-DISPUTE-NOT-FOUND))
  )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get outcome dispute) OUTCOME-PENDING) ERR-ALREADY-RESOLVED)
    (asserts! (is-arbitrator arbitrator) ERR-NOT-AUTHORIZED)

    (map-set disputes dispute-id (merge dispute { arbitrator: (some arbitrator) }))
    (ok true)
  )
)

;; Resolve a dispute. Only the assigned arbitrator (or contract owner) may call.
;; outcome must be one of: OUTCOME-DOMAIN-WINS (1), OUTCOME-TRADEMARK-WINS (2),
;;   OUTCOME-COEXISTENCE (3), OUTCOME-DISMISSED (4).
(define-public (resolve-dispute (dispute-id uint) (outcome uint))
  (let (
    (dispute (unwrap! (map-get? disputes dispute-id) ERR-DISPUTE-NOT-FOUND))
    (domain  (unwrap! (map-get? domains     (get domain-id    dispute)) ERR-NOT-FOUND))
    (tm      (unwrap! (map-get? trademarks  (get trademark-id dispute)) ERR-NOT-FOUND))
    (coll-key { domain-id: (get domain-id dispute), trademark-id: (get trademark-id dispute) })
  )
    ;; Only assigned arbitrator or contract owner may resolve
    (asserts!
      (or (is-contract-owner)
          (is-eq (some tx-sender) (get arbitrator dispute)))
      ERR-NOT-AUTHORIZED)

    (asserts! (is-eq (get outcome dispute) OUTCOME-PENDING) ERR-ALREADY-RESOLVED)
    (asserts!
      (or (is-eq outcome OUTCOME-DOMAIN-WINS)
          (is-eq outcome OUTCOME-TRADEMARK-WINS)
          (is-eq outcome OUTCOME-COEXISTENCE)
          (is-eq outcome OUTCOME-DISMISSED))
      ERR-INVALID-INPUT)

    ;; Update statuses based on outcome
    (if (is-eq outcome OUTCOME-TRADEMARK-WINS)
      (begin
        (map-set domains (get domain-id dispute)
          (merge domain { status: STATUS-REVOKED }))
        (map-set trademarks (get trademark-id dispute)
          (merge tm { status: STATUS-ACTIVE }))
      )
      (if (is-eq outcome OUTCOME-DOMAIN-WINS)
        (begin
          (map-set domains (get domain-id dispute)
            (merge domain { status: STATUS-ACTIVE }))
          (map-set trademarks (get trademark-id dispute)
            (merge tm { status: STATUS-ACTIVE }))
        )
        ;; COEXISTENCE or DISMISSED - both revert to active
        (begin
          (map-set domains (get domain-id dispute)
            (merge domain { status: STATUS-ACTIVE }))
          (map-set trademarks (get trademark-id dispute)
            (merge tm { status: STATUS-ACTIVE }))
        )
      )
    )

    ;; Mark collision as resolved
    (match (map-get? collisions coll-key)
      coll (map-set collisions coll-key (merge coll { resolved: true }))
      true
    )

    ;; Finalise dispute
    (map-set disputes dispute-id (merge dispute {
      outcome:     outcome,
      resolved-at: stacks-block-height
    }))

    (ok outcome)
  )
)

;; ---------------------------------------------------------------------------
;; Arbitrator Management (contract owner only)
;; ---------------------------------------------------------------------------

(define-public (add-arbitrator (arbitrator principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-set arbitrators arbitrator true)
    (ok true)
  )
)

(define-public (remove-arbitrator (arbitrator principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-delete arbitrators arbitrator)
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Fee Withdrawal (contract owner only)
;; ---------------------------------------------------------------------------

(define-public (withdraw-fees (amount uint) (recipient principal))
  (let (
    (balance (var-get accumulated-fees))
  )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (<= amount balance) ERR-INSUFFICIENT-FEE)

    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (var-set accumulated-fees (- balance amount))
    (ok amount)
  )
)

;; ---------------------------------------------------------------------------
;; Read-only Query Functions
;; ---------------------------------------------------------------------------

;; Get a domain record by ID.
(define-read-only (get-domain (domain-id uint))
  (map-get? domains domain-id)
)

;; Get a domain ID by its full name string (e.g. "example.btc").
(define-read-only (get-domain-id-by-name (full-name (string-ascii 81)))
  (map-get? domain-name-index full-name)
)

;; Get a trademark record by ID.
(define-read-only (get-trademark (trademark-id uint))
  (map-get? trademarks trademark-id)
)

;; Get a trademark ID by name and jurisdiction.
(define-read-only (get-trademark-id-by-name
    (name         (string-ascii 64))
    (jurisdiction (string-ascii 8)))
  (map-get? trademark-name-index { name: name, jurisdiction: jurisdiction })
)

;; Get a collision record.
(define-read-only (get-collision (domain-id uint) (trademark-id uint))
  (map-get? collisions { domain-id: domain-id, trademark-id: trademark-id })
)

;; Get a dispute record by ID.
(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes dispute-id)
)

;; Check whether an address is a registered arbitrator.
(define-read-only (is-registered-arbitrator (addr principal))
  (is-arbitrator addr)
)

;; Return the current block height (useful for client expiry calculations).
(define-read-only (get-current-block-height)
  stacks-block-height
)

;; Return total accumulated fees held in the contract.
(define-read-only (get-accumulated-fees)
  (var-get accumulated-fees)
)

;; Return next IDs (useful for off-chain indexers).
(define-read-only (get-counters)
  {
    next-domain-id:    (var-get domain-id-nonce),
    next-trademark-id: (var-get trademark-id-nonce),
    next-dispute-id:   (var-get dispute-id-nonce)
  }
)

;; Check whether a domain is still valid (active and not expired).
(define-read-only (is-domain-valid (domain-id uint))
  (match (map-get? domains domain-id)
    domain (and
              (is-eq (get status domain) STATUS-ACTIVE)
              (>= (get expires-at domain) stacks-block-height))
    false
  )
)

;; Check whether a trademark is still valid.
(define-read-only (is-trademark-valid (trademark-id uint))
  (match (map-get? trademarks trademark-id)
    tm (and
         (is-eq (get status tm) STATUS-ACTIVE)
         (>= (get expires-at tm) stacks-block-height))
    false
  )
)

;; Quick collision check: does a domain-name string match any trademark name?
;; Returns the trademark-id if an exact match is found in the given jurisdiction.
(define-read-only (check-name-collision
    (domain-name  (string-ascii 64))
    (jurisdiction (string-ascii 8)))
  (map-get? trademark-name-index { name: domain-name, jurisdiction: jurisdiction })
)
