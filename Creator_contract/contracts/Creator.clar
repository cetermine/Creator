;; Creator - Social media content ownership engine
;; Timestamps posts, tracks reposts, and enforces monetization rights across platforms

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-POST-NOT-FOUND        (err u101))
(define-constant ERR-ALREADY-EXISTS        (err u102))
(define-constant ERR-NOT-POST-OWNER        (err u103))
(define-constant ERR-REPOST-NOT-FOUND      (err u104))
(define-constant ERR-ALREADY-REPOSTED      (err u105))
(define-constant ERR-LICENSE-NOT-FOUND     (err u106))
(define-constant ERR-LICENSE-EXPIRED       (err u107))
(define-constant ERR-INSUFFICIENT-PAYMENT  (err u108))
(define-constant ERR-UNAUTHORIZED          (err u109))
(define-constant ERR-INVALID-PARAMS        (err u110))
(define-constant ERR-PLATFORM-NOT-FOUND    (err u111))
(define-constant ERR-PLATFORM-EXISTS       (err u112))
(define-constant ERR-TRANSFER-FAILED       (err u113))
(define-constant ERR-SELF-REPOST           (err u114))
(define-constant ERR-MONETIZATION-DISABLED (err u115))

;; Monetization modes
(define-constant MONETIZATION-FREE         u0)  ;; anyone can repost freely
(define-constant MONETIZATION-PAID         u1)  ;; one-time payment required
(define-constant MONETIZATION-SUBSCRIPTION u2)  ;; active license required
(define-constant MONETIZATION-RESTRICTED   u3)  ;; whitelist only, no public repost

;; Protocol fee in basis points (250 = 2.5%)
(define-constant PROTOCOL-FEE-BPS u250)
(define-constant BPS-DENOMINATOR  u10000)

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var next-post-id      uint u1)
(define-data-var next-platform-id  uint u1)
(define-data-var total-posts       uint u0)
(define-data-var total-reposts     uint u0)
(define-data-var total-licenses    uint u0)
(define-data-var protocol-revenue  uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Core post record
(define-map posts
  { post-id: uint }
  {
    owner:             principal,
    content-hash:      (string-ascii 64),   ;; SHA-256 hash of the content
    platform-id:       uint,                ;; originating platform
    timestamp:         uint,                ;; stacks-block-height at creation
    block-time:        uint,                ;; burn-block-height for wall-clock reference
    monetization-mode: uint,               ;; 0-3 as defined above
    price:             uint,                ;; price in uSTX (used for PAID/SUBSCRIPTION)
    repost-count:      uint,
    license-count:     uint,
    is-active:         bool,
    metadata:          (string-ascii 256)   ;; optional JSON metadata string
  }
)

;; Prevent duplicate content registration - lookup post-id by hash
(define-map content-hash-index
  { content-hash: (string-ascii 64) }
  { post-id: uint }
)

;; Track how many posts each creator has registered
(define-map creator-post-count
  { creator: principal }
  { count: uint }
)

;; Repost record - who reposted what, when, and where
(define-map reposts
  { post-id: uint, reposter: principal }
  {
    repost-block:    uint,
    repost-platform: uint,   ;; platform the repost was published on
    paid-amount:     uint,   ;; uSTX paid (0 if free)
    license-id:      uint,   ;; 0 if not subscription-based
    metadata:        (string-ascii 256)
  }
)

;; Index reposters per post for enumeration
(define-map post-repost-index
  { post-id: uint, index: uint }
  { reposter: principal }
)

;; Subscription license record
(define-map licenses
  { license-id: uint }
  {
    post-id:       uint,
    licensee:      principal,
    granted-by:    principal,
    granted-block: uint,
    expires-block: uint,     ;; 0 = perpetual
    price-paid:    uint,
    is-active:     bool
  }
)

;; Quick lookup: does a principal hold an active license for a post?
(define-map license-index
  { post-id: uint, licensee: principal }
  { license-id: uint }
)

;; Whitelist for RESTRICTED monetization mode
(define-map repost-whitelist
  { post-id: uint, principal: principal }
  { allowed: bool }
)

;; Platform registry
(define-map platforms
  { platform-id: uint }
  {
    name:       (string-ascii 32),
    owner:      principal,
    fee-bps:    uint,        ;; platform cut in basis points
    is-active:  bool,
    post-count: uint
  }
)

;; Lookup platform by name
(define-map platform-name-index
  { name: (string-ascii 32) }
  { platform-id: uint }
)

;; Earnings ledger per creator
(define-map creator-earnings
  { creator: principal }
  { total-earned: uint, pending: uint }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (assert-post-owner (post-id uint) (caller principal))
  (let ((post (unwrap! (map-get? posts { post-id: post-id }) ERR-POST-NOT-FOUND)))
    (asserts! (is-eq (get owner post) caller) ERR-NOT-POST-OWNER)
    (ok post)
  )
)

(define-private (calc-protocol-fee (amount uint))
  (/ (* amount PROTOCOL-FEE-BPS) BPS-DENOMINATOR)
)

(define-private (calc-platform-fee (amount uint) (fee-bps uint))
  (/ (* amount fee-bps) BPS-DENOMINATOR)
)

(define-private (add-creator-earnings (creator principal) (amount uint))
  (let (
    (current (default-to { total-earned: u0, pending: u0 }
               (map-get? creator-earnings { creator: creator })))
  )
    (map-set creator-earnings
      { creator: creator }
      {
        total-earned: (+ (get total-earned current) amount),
        pending:      (+ (get pending current) amount)
      }
    )
  )
)

(define-private (is-license-valid (post-id uint) (licensee principal))
  (match (map-get? license-index { post-id: post-id, licensee: licensee })
    license-ref
      (match (map-get? licenses { license-id: (get license-id license-ref) })
        lic
          (and
            (get is-active lic)
            (or
              (is-eq (get expires-block lic) u0)
              (< stacks-block-height (get expires-block lic))
            )
          )
        false
      )
    false
  )
)

(define-private (is-whitelisted (post-id uint) (caller principal))
  (match (map-get? repost-whitelist { post-id: post-id, principal: caller })
    entry (get allowed entry)
    false
  )
)

;; Distribute a payment: protocol fee to contract owner, platform fee to platform owner,
;; remainder to the content creator.
(define-private (distribute-payment
    (amount      uint)
    (creator     principal)
    (platform-id uint)
  )
  (let (
    (proto-fee   (calc-protocol-fee amount))
    (platform    (default-to
                   { name: "", owner: CONTRACT-OWNER, fee-bps: u0, is-active: false, post-count: u0 }
                   (map-get? platforms { platform-id: platform-id })))
    (plat-fee    (calc-platform-fee amount (get fee-bps platform)))
    (creator-cut (- (- amount proto-fee) plat-fee))
  )
    (if (> proto-fee u0)
      (begin
        (unwrap! (stx-transfer? proto-fee tx-sender CONTRACT-OWNER) ERR-TRANSFER-FAILED)
        (var-set protocol-revenue (+ (var-get protocol-revenue) proto-fee))
        true
      )
      true
    )
    (if (and (> plat-fee u0) (get is-active platform))
      (begin
        (unwrap! (stx-transfer? plat-fee tx-sender (get owner platform)) ERR-TRANSFER-FAILED)
        true
      )
      true
    )
    (if (> creator-cut u0)
      (begin
        (unwrap! (stx-transfer? creator-cut tx-sender creator) ERR-TRANSFER-FAILED)
        (add-creator-earnings creator creator-cut)
        true
      )
      true
    )
    (ok true)
  )
)

;; ============================================================
;; PLATFORM MANAGEMENT
;; ============================================================

;; Register a new platform with an optional revenue-share fee
(define-public (register-platform
    (name    (string-ascii 32))
    (fee-bps uint)
  )
  (let ((platform-id (var-get next-platform-id)))
    (asserts! (is-none (map-get? platform-name-index { name: name })) ERR-PLATFORM-EXISTS)
    (asserts! (<= fee-bps u5000) ERR-INVALID-PARAMS)  ;; max 50% platform fee
    (map-set platforms
      { platform-id: platform-id }
      {
        name:       name,
        owner:      tx-sender,
        fee-bps:    fee-bps,
        is-active:  true,
        post-count: u0
      }
    )
    (map-set platform-name-index { name: name } { platform-id: platform-id })
    (var-set next-platform-id (+ platform-id u1))
    (ok platform-id)
  )
)

;; Update platform revenue-share fee (platform owner only)
(define-public (update-platform-fee (platform-id uint) (new-fee-bps uint))
  (let ((platform (unwrap! (map-get? platforms { platform-id: platform-id }) ERR-PLATFORM-NOT-FOUND)))
    (asserts! (is-eq (get owner platform) tx-sender) ERR-UNAUTHORIZED)
    (asserts! (<= new-fee-bps u5000) ERR-INVALID-PARAMS)
    (map-set platforms
      { platform-id: platform-id }
      (merge platform { fee-bps: new-fee-bps })
    )
    (ok true)
  )
)

;; Deactivate a platform (platform owner or contract owner)
(define-public (deactivate-platform (platform-id uint))
  (let ((platform (unwrap! (map-get? platforms { platform-id: platform-id }) ERR-PLATFORM-NOT-FOUND)))
    (asserts!
      (or (is-eq (get owner platform) tx-sender) (is-contract-owner))
      ERR-UNAUTHORIZED
    )
    (map-set platforms { platform-id: platform-id } (merge platform { is-active: false }))
    (ok true)
  )
)

;; ============================================================
;; POST MANAGEMENT
;; ============================================================

;; Register a new post and permanently timestamp it on-chain
(define-public (register-post
    (content-hash      (string-ascii 64))
    (platform-id       uint)
    (monetization-mode uint)
    (price             uint)
    (metadata          (string-ascii 256))
  )
  (let ((post-id (var-get next-post-id)))
    ;; Prevent duplicate content registration
    (asserts! (is-none (map-get? content-hash-index { content-hash: content-hash })) ERR-ALREADY-EXISTS)
    ;; Validate monetization mode is in range
    (asserts! (<= monetization-mode MONETIZATION-RESTRICTED) ERR-INVALID-PARAMS)
    ;; Price is only meaningful for PAID and SUBSCRIPTION modes
    (asserts!
      (or
        (is-eq monetization-mode MONETIZATION-PAID)
        (is-eq monetization-mode MONETIZATION-SUBSCRIPTION)
        (is-eq price u0)
      )
      ERR-INVALID-PARAMS
    )
    ;; Platform must be registered
    (asserts! (is-some (map-get? platforms { platform-id: platform-id })) ERR-PLATFORM-NOT-FOUND)

    (map-set posts
      { post-id: post-id }
      {
        owner:             tx-sender,
        content-hash:      content-hash,
        platform-id:       platform-id,
        timestamp:         stacks-block-height,
        block-time:        burn-block-height,
        monetization-mode: monetization-mode,
        price:             price,
        repost-count:      u0,
        license-count:     u0,
        is-active:         true,
        metadata:          metadata
      }
    )
    (map-set content-hash-index { content-hash: content-hash } { post-id: post-id })

    ;; Increment creator post count
    (let ((cnt (default-to { count: u0 } (map-get? creator-post-count { creator: tx-sender }))))
      (map-set creator-post-count { creator: tx-sender } { count: (+ (get count cnt) u1) })
    )

    ;; Increment platform post count
    (match (map-get? platforms { platform-id: platform-id })
      platform
        (map-set platforms
          { platform-id: platform-id }
          (merge platform { post-count: (+ (get post-count platform) u1) })
        )
      false
    )

    (var-set next-post-id (+ post-id u1))
    (var-set total-posts  (+ (var-get total-posts) u1))
    (ok post-id)
  )
)

;; Update monetization settings for a post (owner only)
(define-public (update-monetization
    (post-id           uint)
    (monetization-mode uint)
    (price             uint)
  )
  (let ((post (unwrap! (assert-post-owner post-id tx-sender) ERR-NOT-POST-OWNER)))
    (asserts! (<= monetization-mode MONETIZATION-RESTRICTED) ERR-INVALID-PARAMS)
    (asserts!
      (or
        (is-eq monetization-mode MONETIZATION-PAID)
        (is-eq monetization-mode MONETIZATION-SUBSCRIPTION)
        (is-eq price u0)
      )
      ERR-INVALID-PARAMS
    )
    (map-set posts
      { post-id: post-id }
      (merge post { monetization-mode: monetization-mode, price: price })
    )
    (ok true)
  )
)

;; Deactivate a post - prevents future reposts (owner only)
(define-public (deactivate-post (post-id uint))
  (let ((post (unwrap! (assert-post-owner post-id tx-sender) ERR-NOT-POST-OWNER)))
    (map-set posts { post-id: post-id } (merge post { is-active: false }))
    (ok true)
  )
)

;; Reactivate a deactivated post (owner only)
(define-public (reactivate-post (post-id uint))
  (let ((post (unwrap! (assert-post-owner post-id tx-sender) ERR-NOT-POST-OWNER)))
    (map-set posts { post-id: post-id } (merge post { is-active: true }))
    (ok true)
  )
)

;; Transfer post ownership to another principal (owner only)
(define-public (transfer-post (post-id uint) (new-owner principal))
  (let ((post (unwrap! (assert-post-owner post-id tx-sender) ERR-NOT-POST-OWNER)))
    (asserts! (not (is-eq new-owner tx-sender)) ERR-INVALID-PARAMS)
    ;; Decrement old owner count
    (match (map-get? creator-post-count { creator: tx-sender })
      cnt (map-set creator-post-count { creator: tx-sender } { count: (- (get count cnt) u1) })
      false
    )
    ;; Increment new owner count
    (let ((new-cnt (default-to { count: u0 } (map-get? creator-post-count { creator: new-owner }))))
      (map-set creator-post-count { creator: new-owner } { count: (+ (get count new-cnt) u1) })
    )
    (map-set posts { post-id: post-id } (merge post { owner: new-owner }))
    (ok true)
  )
)

;; ============================================================
;; WHITELIST MANAGEMENT
;; ============================================================

;; Grant repost permission to a specific principal (RESTRICTED mode, owner only)
(define-public (whitelist-add (post-id uint) (allowed-principal principal))
  (let ((post (unwrap! (assert-post-owner post-id tx-sender) ERR-NOT-POST-OWNER)))
    (asserts! (is-eq (get monetization-mode post) MONETIZATION-RESTRICTED) ERR-INVALID-PARAMS)
    (map-set repost-whitelist
      { post-id: post-id, principal: allowed-principal }
      { allowed: true }
    )
    (ok true)
  )
)

;; Revoke repost permission from a specific principal (owner only)
(define-public (whitelist-remove (post-id uint) (removed-principal principal))
  (let ((post (unwrap! (assert-post-owner post-id tx-sender) ERR-NOT-POST-OWNER)))
    (map-set repost-whitelist
      { post-id: post-id, principal: removed-principal }
      { allowed: false }
    )
    (ok true)
  )
)

;; ============================================================
;; REPOSTING
;; ============================================================

;; Repost free or subscription-licensed content
(define-public (repost
    (post-id         uint)
    (repost-platform uint)
    (metadata        (string-ascii 256))
  )
  (let (
    (post (unwrap! (map-get? posts { post-id: post-id }) ERR-POST-NOT-FOUND))
    (mode (get monetization-mode post))
  )
    (asserts! (not (is-eq (get owner post) tx-sender)) ERR-SELF-REPOST)
    (asserts! (get is-active post) ERR-POST-NOT-FOUND)
    (asserts! (is-none (map-get? reposts { post-id: post-id, reposter: tx-sender })) ERR-ALREADY-REPOSTED)
    (asserts! (is-some (map-get? platforms { platform-id: repost-platform })) ERR-PLATFORM-NOT-FOUND)
    ;; Enforce monetization access control
    (asserts!
      (or
        (is-eq mode MONETIZATION-FREE)
        (and (is-eq mode MONETIZATION-SUBSCRIPTION) (is-license-valid post-id tx-sender))
        (and (is-eq mode MONETIZATION-RESTRICTED) (is-whitelisted post-id tx-sender))
      )
      ERR-MONETIZATION-DISABLED
    )

    (let ((repost-index (get repost-count post)))
      (map-set reposts
        { post-id: post-id, reposter: tx-sender }
        {
          repost-block:    stacks-block-height,
          repost-platform: repost-platform,
          paid-amount:     u0,
          license-id:      u0,
          metadata:        metadata
        }
      )
      (map-set post-repost-index
        { post-id: post-id, index: repost-index }
        { reposter: tx-sender }
      )
      (map-set posts
        { post-id: post-id }
        (merge post { repost-count: (+ repost-index u1) })
      )
      (var-set total-reposts (+ (var-get total-reposts) u1))
    )
    (ok true)
  )
)

;; Repost with inline payment (PAID monetization mode)
(define-public (repost-paid
    (post-id         uint)
    (repost-platform uint)
    (payment         uint)
    (metadata        (string-ascii 256))
  )
  (let (
    (post (unwrap! (map-get? posts { post-id: post-id }) ERR-POST-NOT-FOUND))
    (mode (get monetization-mode post))
  )
    (asserts! (not (is-eq (get owner post) tx-sender)) ERR-SELF-REPOST)
    (asserts! (get is-active post) ERR-POST-NOT-FOUND)
    (asserts! (is-none (map-get? reposts { post-id: post-id, reposter: tx-sender })) ERR-ALREADY-REPOSTED)
    (asserts! (is-some (map-get? platforms { platform-id: repost-platform })) ERR-PLATFORM-NOT-FOUND)
    (asserts! (is-eq mode MONETIZATION-PAID) ERR-INVALID-PARAMS)
    (asserts! (>= payment (get price post)) ERR-INSUFFICIENT-PAYMENT)

    (unwrap! (distribute-payment payment (get owner post) (get platform-id post)) ERR-TRANSFER-FAILED)

    (let ((repost-index (get repost-count post)))
      (map-set reposts
        { post-id: post-id, reposter: tx-sender }
        {
          repost-block:    stacks-block-height,
          repost-platform: repost-platform,
          paid-amount:     payment,
          license-id:      u0,
          metadata:        metadata
        }
      )
      (map-set post-repost-index
        { post-id: post-id, index: repost-index }
        { reposter: tx-sender }
      )
      (map-set posts
        { post-id: post-id }
        (merge post { repost-count: (+ repost-index u1) })
      )
      (var-set total-reposts (+ (var-get total-reposts) u1))
    )
    (ok true)
  )
)

;; ============================================================
;; LICENSE MANAGEMENT
;; ============================================================

;; Post owner grants a subscription license to a specific licensee
(define-public (grant-license
    (post-id         uint)
    (licensee        principal)
    (duration-blocks uint)  ;; 0 = perpetual
    (price           uint)
  )
  (let (
    (post       (unwrap! (assert-post-owner post-id tx-sender) ERR-NOT-POST-OWNER))
    (license-id (+ (var-get total-licenses) u1))
    (expires    (if (is-eq duration-blocks u0) u0 (+ stacks-block-height duration-blocks)))
  )
    (asserts! (is-eq (get monetization-mode post) MONETIZATION-SUBSCRIPTION) ERR-INVALID-PARAMS)
    (asserts! (is-none (map-get? license-index { post-id: post-id, licensee: licensee })) ERR-ALREADY-EXISTS)
    ;; Collect payment if applicable
    (if (> price u0)
      (begin
        (unwrap!
          (distribute-payment price (get owner post) (get platform-id post))
          ERR-TRANSFER-FAILED
        )
        true
      )
      true
    )
    (map-set licenses
      { license-id: license-id }
      {
        post-id:       post-id,
        licensee:      licensee,
        granted-by:    tx-sender,
        granted-block: stacks-block-height,
        expires-block: expires,
        price-paid:    price,
        is-active:     true
      }
    )
    (map-set license-index
      { post-id: post-id, licensee: licensee }
      { license-id: license-id }
    )
    (map-set posts
      { post-id: post-id }
      (merge post { license-count: (+ (get license-count post) u1) })
    )
    (var-set total-licenses license-id)
    (ok license-id)
  )
)

;; Self-serve license purchase (SUBSCRIPTION mode)
(define-public (purchase-license
    (post-id         uint)
    (duration-blocks uint)
    (payment         uint)
  )
  (let (
    (post       (unwrap! (map-get? posts { post-id: post-id }) ERR-POST-NOT-FOUND))
    (license-id (+ (var-get total-licenses) u1))
    (expires    (if (is-eq duration-blocks u0) u0 (+ stacks-block-height duration-blocks)))
  )
    (asserts! (is-eq (get monetization-mode post) MONETIZATION-SUBSCRIPTION) ERR-INVALID-PARAMS)
    (asserts! (get is-active post) ERR-POST-NOT-FOUND)
    (asserts! (not (is-eq (get owner post) tx-sender)) ERR-SELF-REPOST)
    (asserts! (>= payment (get price post)) ERR-INSUFFICIENT-PAYMENT)
    (asserts! (is-none (map-get? license-index { post-id: post-id, licensee: tx-sender })) ERR-ALREADY-EXISTS)

    (unwrap! (distribute-payment payment (get owner post) (get platform-id post)) ERR-TRANSFER-FAILED)

    (map-set licenses
      { license-id: license-id }
      {
        post-id:       post-id,
        licensee:      tx-sender,
        granted-by:    (get owner post),
        granted-block: stacks-block-height,
        expires-block: expires,
        price-paid:    payment,
        is-active:     true
      }
    )
    (map-set license-index
      { post-id: post-id, licensee: tx-sender }
      { license-id: license-id }
    )
    (map-set posts
      { post-id: post-id }
      (merge post { license-count: (+ (get license-count post) u1) })
    )
    (var-set total-licenses license-id)
    (ok license-id)
  )
)

;; Revoke a license (post owner only)
(define-public (revoke-license (license-id uint))
  (let ((lic (unwrap! (map-get? licenses { license-id: license-id }) ERR-LICENSE-NOT-FOUND)))
    (unwrap! (assert-post-owner (get post-id lic) tx-sender) ERR-NOT-POST-OWNER)
    (map-set licenses { license-id: license-id } (merge lic { is-active: false }))
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-post (post-id uint))
  (map-get? posts { post-id: post-id })
)

(define-read-only (get-post-by-hash (content-hash (string-ascii 64)))
  (match (map-get? content-hash-index { content-hash: content-hash })
    ref (map-get? posts { post-id: (get post-id ref) })
    none
  )
)

(define-read-only (get-repost (post-id uint) (reposter principal))
  (map-get? reposts { post-id: post-id, reposter: reposter })
)

(define-read-only (get-reposter-at-index (post-id uint) (index uint))
  (map-get? post-repost-index { post-id: post-id, index: index })
)

(define-read-only (get-license (license-id uint))
  (map-get? licenses { license-id: license-id })
)

(define-read-only (get-license-for-principal (post-id uint) (licensee principal))
  (match (map-get? license-index { post-id: post-id, licensee: licensee })
    ref (map-get? licenses { license-id: (get license-id ref) })
    none
  )
)

(define-read-only (has-valid-license (post-id uint) (licensee principal))
  (is-license-valid post-id licensee)
)

(define-read-only (is-whitelisted-for-post (post-id uint) (principal principal))
  (is-whitelisted post-id principal)
)

(define-read-only (get-platform (platform-id uint))
  (map-get? platforms { platform-id: platform-id })
)

(define-read-only (get-platform-by-name (name (string-ascii 32)))
  (match (map-get? platform-name-index { name: name })
    ref (map-get? platforms { platform-id: (get platform-id ref) })
    none
  )
)

(define-read-only (get-creator-post-count (creator principal))
  (default-to { count: u0 } (map-get? creator-post-count { creator: creator }))
)

(define-read-only (get-creator-earnings (creator principal))
  (default-to { total-earned: u0, pending: u0 } (map-get? creator-earnings { creator: creator }))
)

;; Check whether a given principal is currently allowed to repost a post
(define-read-only (can-repost (post-id uint) (reposter principal))
  (match (map-get? posts { post-id: post-id })
    post
      (let ((mode (get monetization-mode post)))
        (and
          (get is-active post)
          (not (is-eq (get owner post) reposter))
          (is-none (map-get? reposts { post-id: post-id, reposter: reposter }))
          (or
            (is-eq mode MONETIZATION-FREE)
            (is-eq mode MONETIZATION-PAID)
            (and (is-eq mode MONETIZATION-SUBSCRIPTION) (is-license-valid post-id reposter))
            (and (is-eq mode MONETIZATION-RESTRICTED)   (is-whitelisted post-id reposter))
          )
        )
      )
    false
  )
)

;; Protocol-level aggregate statistics
(define-read-only (get-protocol-stats)
  {
    total-posts:      (var-get total-posts),
    total-reposts:    (var-get total-reposts),
    total-licenses:   (var-get total-licenses),
    protocol-revenue: (var-get protocol-revenue),
    next-post-id:     (var-get next-post-id),
    next-platform-id: (var-get next-platform-id)
  }
)

;; Useful for off-chain indexers to correlate Stacks blocks with Bitcoin blocks
(define-read-only (get-current-block-info)
  {
    stacks-block: stacks-block-height,
    burn-block:   burn-block-height
  }
)
