;; Cache Invalidator Sometimes
;; Invalidates caches when you most believe in them
;; Strategic cache invalidation based on confidence metrics

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-cache (err u201))
(define-constant err-cache-not-found (err u202))
(define-constant err-already-exists (err u203))
(define-constant err-invalid-confidence (err u204))
(define-constant err-unauthorized (err u205))
(define-constant err-invalid-threshold (err u206))
(define-constant err-cache-locked (err u207))

;; Confidence threshold for invalidation (higher confidence = more likely to invalidate)
(define-constant high-confidence-threshold u80)
(define-constant medium-confidence-threshold u50)
(define-constant low-confidence-threshold u20)

;; Data Variables
(define-data-var total-caches uint u0)
(define-data-var total-invalidations uint u0)
(define-data-var global-confidence-score uint u0)
(define-data-var invalidation-rate uint u50)
(define-data-var auto-invalidate-enabled bool true)
(define-data-var last-invalidation-block uint u0)

;; Data Maps
(define-map caches
  { cache-id: uint }
  {
    name: (string-ascii 50),
    data-hash: (buff 32),
    confidence-level: uint,
    hit-count: uint,
    miss-count: uint,
    last-access: uint,
    is-valid: bool,
    owner: principal,
    created-at: uint,
    invalidated-count: uint
  }
)

(define-map cache-metadata
  { cache-id: uint }
  {
    size-bytes: uint,
    ttl: uint,
    priority: uint,
    category: (string-ascii 30),
    tags: (list 5 (string-ascii 20))
  }
)

(define-map invalidation-history
  { invalidation-id: uint }
  {
    cache-id: uint,
    timestamp: uint,
    confidence-at-invalidation: uint,
    reason: (string-ascii 50),
    triggered-by: principal
  }
)

(define-map confidence-tracking
  { cache-id: uint, block: uint }
  {
    confidence: uint,
    access-count: uint,
    reliability-score: uint
  }
)

(define-map user-cache-trust
  { user: principal, cache-id: uint }
  {
    trust-level: uint,
    access-frequency: uint,
    last-disappointed: uint
  }
)

(define-map cache-dependencies
  { cache-id: uint }
  {
    depends-on: (list 10 uint),
    invalidates: (list 10 uint),
    cascade-enabled: bool
  }
)

;; Public Functions

;; Create a new cache entry
(define-public (create-cache (name (string-ascii 50)) (data-hash (buff 32)) (initial-confidence uint))
  (let
    (
      (new-cache-id (+ (var-get total-caches) u1))
      (current-block stacks-block-height)
    )
    (asserts! (> (len name) u0) err-invalid-cache)
    (asserts! (<= initial-confidence u100) err-invalid-confidence)
    
    (map-set caches
      { cache-id: new-cache-id }
      {
        name: name,
        data-hash: data-hash,
        confidence-level: initial-confidence,
        hit-count: u0,
        miss-count: u0,
        last-access: current-block,
        is-valid: true,
        owner: tx-sender,
        created-at: current-block,
        invalidated-count: u0
      }
    )
    
    (var-set total-caches new-cache-id)
    (ok new-cache-id)
  )
)

;; Set cache metadata
(define-public (set-cache-metadata (cache-id uint) (size uint) (ttl uint) (priority uint) (category (string-ascii 30)))
  (let
    (
      (cache (unwrap! (map-get? caches { cache-id: cache-id }) err-cache-not-found))
    )
    (asserts! (is-eq tx-sender (get owner cache)) err-unauthorized)
    
    (map-set cache-metadata
      { cache-id: cache-id }
      {
        size-bytes: size,
        ttl: ttl,
        priority: priority,
        category: category,
        tags: (list)
      }
    )
    (ok true)
  )
)

;; Access cache (increases confidence)
(define-public (access-cache (cache-id uint))
  (let
    (
      (cache (unwrap! (map-get? caches { cache-id: cache-id }) err-cache-not-found))
      (current-block stacks-block-height)
      (new-confidence (if (< (get confidence-level cache) u95)
                         (+ (get confidence-level cache) u5)
                         u100))
    )
    (asserts! (get is-valid cache) err-invalid-cache)
    
    ;; Update cache with increased confidence and hit count
    (map-set caches
      { cache-id: cache-id }
      (merge cache {
        confidence-level: new-confidence,
        hit-count: (+ (get hit-count cache) u1),
        last-access: current-block
      })
    )
    
    ;; Track confidence for this block
    (map-set confidence-tracking
      { cache-id: cache-id, block: current-block }
      {
        confidence: new-confidence,
        access-count: u1,
        reliability-score: (calculate-reliability (get hit-count cache) (get miss-count cache))
      }
    )
    
    ;; Check if we should invalidate due to high confidence
    (if (and 
          (>= new-confidence high-confidence-threshold)
          (var-get auto-invalidate-enabled))
      (try! (invalidate-cache-internal cache-id "high-confidence-trigger"))
      true
    )
    
    (ok new-confidence)
  )
)

;; Manually invalidate a cache
(define-public (invalidate-cache (cache-id uint) (reason (string-ascii 50)))
  (let
    (
      (cache (unwrap! (map-get? caches { cache-id: cache-id }) err-cache-not-found))
    )
    (asserts! (or 
                (is-eq tx-sender (get owner cache))
                (is-eq tx-sender contract-owner))
              err-unauthorized)
    
    (invalidate-cache-internal cache-id reason)
  )
)

;; Internal invalidation function
(define-private (invalidate-cache-internal (cache-id uint) (reason (string-ascii 50)))
  (let
    (
      (cache (unwrap! (map-get? caches { cache-id: cache-id }) err-cache-not-found))
      (current-block stacks-block-height)
      (new-invalidation-id (+ (var-get total-invalidations) u1))
    )
    ;; Record invalidation
    (map-set invalidation-history
      { invalidation-id: new-invalidation-id }
      {
        cache-id: cache-id,
        timestamp: current-block,
        confidence-at-invalidation: (get confidence-level cache),
        reason: reason,
        triggered-by: tx-sender
      }
    )
    
    ;; Update cache status
    (map-set caches
      { cache-id: cache-id }
      (merge cache {
        is-valid: false,
        confidence-level: u0,
        invalidated-count: (+ (get invalidated-count cache) u1)
      })
    )
    
    (var-set total-invalidations new-invalidation-id)
    (var-set last-invalidation-block current-block)
    
    ;; Check for cascade invalidation
    (cascade-invalidate cache-id)
    
    (ok true)
  )
)

;; Cascade invalidation to dependent caches
(define-private (cascade-invalidate (cache-id uint))
  (let
    (
      (deps (map-get? cache-dependencies { cache-id: cache-id }))
    )
    (match deps
      dependency-data
        (if (get cascade-enabled dependency-data)
          true ;; In a real implementation, would iterate through invalidates list
          true
        )
      true
    )
  )
)

;; Restore cache validity (rebuild)
(define-public (restore-cache (cache-id uint) (new-data-hash (buff 32)))
  (let
    (
      (cache (unwrap! (map-get? caches { cache-id: cache-id }) err-cache-not-found))
      (current-block stacks-block-height)
    )
    (asserts! (is-eq tx-sender (get owner cache)) err-unauthorized)
    
    (map-set caches
      { cache-id: cache-id }
      (merge cache {
        is-valid: true,
        confidence-level: u10,  ;; Start with low confidence
        data-hash: new-data-hash,
        last-access: current-block
      })
    )
    (ok true)
  )
)

;; Set cache dependencies
(define-public (set-cache-dependencies (cache-id uint) (depends-on (list 10 uint)) (cascade bool))
  (let
    (
      (cache (unwrap! (map-get? caches { cache-id: cache-id }) err-cache-not-found))
    )
    (asserts! (is-eq tx-sender (get owner cache)) err-unauthorized)
    
    (map-set cache-dependencies
      { cache-id: cache-id }
      {
        depends-on: depends-on,
        invalidates: (list),
        cascade-enabled: cascade
      }
    )
    (ok true)
  )
)

;; Update user trust level for a cache
(define-public (update-user-trust (cache-id uint) (trust-level uint))
  (let
    (
      (cache (unwrap! (map-get? caches { cache-id: cache-id }) err-cache-not-found))
      (current-block stacks-block-height)
    )
    (asserts! (<= trust-level u100) err-invalid-confidence)
    
    (map-set user-cache-trust
      { user: tx-sender, cache-id: cache-id }
      {
        trust-level: trust-level,
        access-frequency: u1,
        last-disappointed: (if (not (get is-valid cache)) current-block u0)
      }
    )
    (ok true)
  )
)

;; Toggle auto-invalidation
(define-public (toggle-auto-invalidate)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set auto-invalidate-enabled (not (var-get auto-invalidate-enabled)))
    (ok (var-get auto-invalidate-enabled))
  )
)

;; Update invalidation rate
(define-public (set-invalidation-rate (rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= rate u100) err-invalid-threshold)
    (var-set invalidation-rate rate)
    (ok true)
  )
)

;; Helper function to calculate reliability
(define-private (calculate-reliability (hits uint) (misses uint))
  (if (is-eq (+ hits misses) u0)
    u0
    (/ (* hits u100) (+ hits misses))
  )
)

;; Read-only functions

(define-read-only (get-cache-info (cache-id uint))
  (ok (map-get? caches { cache-id: cache-id }))
)

(define-read-only (get-cache-metadata (cache-id uint))
  (ok (map-get? cache-metadata { cache-id: cache-id }))
)

(define-read-only (get-invalidation-info (invalidation-id uint))
  (ok (map-get? invalidation-history { invalidation-id: invalidation-id }))
)

(define-read-only (get-confidence-tracking (cache-id uint) (block uint))
  (ok (map-get? confidence-tracking { cache-id: cache-id, block: block }))
)

(define-read-only (get-user-trust (user principal) (cache-id uint))
  (ok (map-get? user-cache-trust { user: user, cache-id: cache-id }))
)

(define-read-only (get-cache-dependencies (cache-id uint))
  (ok (map-get? cache-dependencies { cache-id: cache-id }))
)

(define-read-only (get-total-caches)
  (ok (var-get total-caches))
)

(define-read-only (get-total-invalidations)
  (ok (var-get total-invalidations))
)

(define-read-only (get-global-confidence)
  (ok (var-get global-confidence-score))
)

(define-read-only (get-invalidation-rate)
  (ok (var-get invalidation-rate))
)

(define-read-only (is-auto-invalidate-enabled)
  (ok (var-get auto-invalidate-enabled))
)

(define-read-only (get-last-invalidation-block)
  (ok (var-get last-invalidation-block))
)

;; title: cache-invalidator-sometimes
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;


