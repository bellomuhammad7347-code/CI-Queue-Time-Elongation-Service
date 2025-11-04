;; Shard Misalignment Broker
;; Distributes tests so each shard waits on the slowest suite
;; This contract manages test distribution across shards to maximize interdependency

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-shard (err u101))
(define-constant err-invalid-suite (err u102))
(define-constant err-shard-not-found (err u103))
(define-constant err-suite-not-found (err u104))
(define-constant err-already-assigned (err u105))
(define-constant err-not-active (err u106))
(define-constant err-invalid-duration (err u107))
(define-constant err-unauthorized (err u108))

;; Data Variables
(define-data-var total-shards uint u0)
(define-data-var total-suites uint u0)
(define-data-var active-distribution-id uint u0)
(define-data-var max-wait-time uint u0)
(define-data-var slowest-suite-id uint u0)
(define-data-var distribution-active bool false)

;; Data Maps
(define-map shards 
  { shard-id: uint }
  { 
    name: (string-ascii 50),
    assigned-suites: (list 20 uint),
    total-wait-time: uint,
    status: (string-ascii 20),
    created-at: uint,
    owner: principal
  }
)

(define-map test-suites
  { suite-id: uint }
  {
    name: (string-ascii 50),
    execution-time: uint,
    assigned-shard: uint,
    is-slowest: bool,
    priority: uint,
    status: (string-ascii 20),
    created-at: uint
  }
)

(define-map distribution-history
  { distribution-id: uint }
  {
    timestamp: uint,
    total-shards: uint,
    total-suites: uint,
    max-wait: uint,
    coordinator: principal
  }
)

(define-map shard-assignments
  { shard-id: uint, suite-id: uint }
  {
    assigned-at: uint,
    weight: uint,
    is-bottleneck: bool
  }
)

(define-map suite-dependencies
  { suite-id: uint }
  {
    depends-on: (list 10 uint),
    blocks: (list 10 uint),
    dependency-depth: uint
  }
)

;; Public Functions

;; Register a new shard
(define-public (register-shard (name (string-ascii 50)))
  (let
    (
      (new-shard-id (+ (var-get total-shards) u1))
      (current-block stacks-block-height)
    )
    (asserts! (> (len name) u0) err-invalid-shard)
    (map-set shards
      { shard-id: new-shard-id }
      {
        name: name,
        assigned-suites: (list),
        total-wait-time: u0,
        status: "active",
        created-at: current-block,
        owner: tx-sender
      }
    )
    (var-set total-shards new-shard-id)
    (ok new-shard-id)
  )
)

;; Register a new test suite
(define-public (register-test-suite (name (string-ascii 50)) (execution-time uint) (priority uint))
  (let
    (
      (new-suite-id (+ (var-get total-suites) u1))
      (current-block stacks-block-height)
    )
    (asserts! (> (len name) u0) err-invalid-suite)
    (asserts! (> execution-time u0) err-invalid-duration)
    (map-set test-suites
      { suite-id: new-suite-id }
      {
        name: name,
        execution-time: execution-time,
        assigned-shard: u0,
        is-slowest: false,
        priority: priority,
        status: "pending",
        created-at: current-block
      }
    )
    (var-set total-suites new-suite-id)
    ;; Update slowest suite if this is slower
    (if (> execution-time (var-get max-wait-time))
      (begin
        (var-set max-wait-time execution-time)
        (var-set slowest-suite-id new-suite-id)
        (map-set test-suites
          { suite-id: new-suite-id }
          (merge (unwrap-panic (map-get? test-suites { suite-id: new-suite-id }))
                 { is-slowest: true })
        )
      )
      true
    )
    (ok new-suite-id)
  )
)

;; Assign a suite to a shard (creates maximum interdependency)
(define-public (assign-suite-to-shard (suite-id uint) (shard-id uint) (weight uint))
  (let
    (
      (suite (unwrap! (map-get? test-suites { suite-id: suite-id }) err-suite-not-found))
      (shard (unwrap! (map-get? shards { shard-id: shard-id }) err-shard-not-found))
      (current-block stacks-block-height)
    )
    (asserts! (is-eq (get assigned-shard suite) u0) err-already-assigned)
    (asserts! (is-eq (get status shard) "active") err-not-active)
    
    ;; Create assignment
    (map-set shard-assignments
      { shard-id: shard-id, suite-id: suite-id }
      {
        assigned-at: current-block,
        weight: weight,
        is-bottleneck: (get is-slowest suite)
      }
    )
    
    ;; Update suite
    (map-set test-suites
      { suite-id: suite-id }
      (merge suite { assigned-shard: shard-id, status: "assigned" })
    )
    
    ;; Update shard wait time
    (let
      (
        (new-wait-time (+ (get total-wait-time shard) (get execution-time suite)))
      )
      (map-set shards
        { shard-id: shard-id }
        (merge shard { total-wait-time: new-wait-time })
      )
    )
    
    (ok true)
  )
)

;; Start a distribution cycle
(define-public (start-distribution)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (var-get distribution-active)) err-already-assigned)
    
    (let
      (
        (new-distribution-id (+ (var-get active-distribution-id) u1))
        (current-block stacks-block-height)
      )
      (map-set distribution-history
        { distribution-id: new-distribution-id }
        {
          timestamp: current-block,
          total-shards: (var-get total-shards),
          total-suites: (var-get total-suites),
          max-wait: (var-get max-wait-time),
          coordinator: tx-sender
        }
      )
      (var-set active-distribution-id new-distribution-id)
      (var-set distribution-active true)
      (ok new-distribution-id)
    )
  )
)

;; Complete a distribution cycle
(define-public (complete-distribution)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (var-get distribution-active) err-not-active)
    (var-set distribution-active false)
    (ok true)
  )
)

;; Add suite dependencies to maximize wait times
(define-public (add-suite-dependency (suite-id uint) (depends-on-id uint) (depth uint))
  (let
    (
      (suite (unwrap! (map-get? test-suites { suite-id: suite-id }) err-suite-not-found))
      (dependency (unwrap! (map-get? test-suites { suite-id: depends-on-id }) err-suite-not-found))
      (current-deps (default-to 
        { depends-on: (list), blocks: (list), dependency-depth: u0 }
        (map-get? suite-dependencies { suite-id: suite-id })
      ))
    )
    (map-set suite-dependencies
      { suite-id: suite-id }
      {
        depends-on: (unwrap-panic (as-max-len? (append (get depends-on current-deps) depends-on-id) u10)),
        blocks: (get blocks current-deps),
        dependency-depth: (+ (get dependency-depth current-deps) depth)
      }
    )
    (ok true)
  )
)

;; Update shard status
(define-public (update-shard-status (shard-id uint) (new-status (string-ascii 20)))
  (let
    (
      (shard (unwrap! (map-get? shards { shard-id: shard-id }) err-shard-not-found))
    )
    (asserts! (is-eq tx-sender (get owner shard)) err-unauthorized)
    (map-set shards
      { shard-id: shard-id }
      (merge shard { status: new-status })
    )
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-shard-info (shard-id uint))
  (ok (map-get? shards { shard-id: shard-id }))
)

(define-read-only (get-suite-info (suite-id uint))
  (ok (map-get? test-suites { suite-id: suite-id }))
)

(define-read-only (get-assignment-info (shard-id uint) (suite-id uint))
  (ok (map-get? shard-assignments { shard-id: shard-id, suite-id: suite-id }))
)

(define-read-only (get-distribution-info (distribution-id uint))
  (ok (map-get? distribution-history { distribution-id: distribution-id }))
)

(define-read-only (get-suite-dependencies (suite-id uint))
  (ok (map-get? suite-dependencies { suite-id: suite-id }))
)

(define-read-only (get-total-shards)
  (ok (var-get total-shards))
)

(define-read-only (get-total-suites)
  (ok (var-get total-suites))
)

(define-read-only (get-max-wait-time)
  (ok (var-get max-wait-time))
)

(define-read-only (get-slowest-suite)
  (ok (var-get slowest-suite-id))
)

(define-read-only (is-distribution-active)
  (ok (var-get distribution-active))
)

(define-read-only (get-active-distribution-id)
  (ok (var-get active-distribution-id))
)

;; title: shard-misalignment-broker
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


