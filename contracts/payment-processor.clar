;; payment-processor
;; Automated subscription payment processing system
;; Handles recurring billing, payment validation, and subscription lifecycle

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u300))
(define-constant ERR-SUBSCRIPTION-NOT-FOUND (err u301))
(define-constant ERR-INVALID-AMOUNT (err u302))
(define-constant ERR-PAYMENT-FAILED (err u303))
(define-constant ERR-SUBSCRIPTION-EXPIRED (err u304))
(define-constant ERR-INSUFFICIENT-BALANCE (err u305))
(define-constant ERR-INVALID-PLAN (err u306))
(define-constant ERR-ALREADY-SUBSCRIBED (err u307))
(define-constant ERR-INVALID-CYCLE (err u308))
(define-constant ERR-SERVICE-NOT-FOUND (err u309))

(define-constant MIN-PAYMENT-AMOUNT u1000000) ;; 1 STX minimum
(define-constant PLATFORM-FEE-BASIS-POINTS u50) ;; 0.5%
(define-constant MAX-RETRY-ATTEMPTS u3)
(define-constant GRACE-PERIOD u144) ;; ~24 hours in blocks

;; Billing cycle constants
(define-constant CYCLE-DAILY u1)
(define-constant CYCLE-WEEKLY u7)
(define-constant CYCLE-MONTHLY u30)
(define-constant CYCLE-YEARLY u365)

;; data vars
(define-data-var next-subscription-id uint u1)
(define-data-var next-service-id uint u1)
(define-data-var total-revenue uint u0)
(define-data-var platform-fees uint u0)
(define-data-var failed-payments uint u0)

;; data maps
(define-map subscription-services
  uint
  {
    service-id: uint,
    provider: principal,
    name: (string-ascii 100),
    description: (string-ascii 500),
    is-active: bool,
    created-at: uint,
    total-subscribers: uint,
    total-revenue: uint
  }
)

(define-map subscription-plans
  { service-id: uint, plan-id: uint }
  {
    plan-name: (string-ascii 50),
    price: uint,
    billing-cycle: uint,
    features: (string-ascii 300),
    max-users: uint,
    is-active: bool
  }
)

(define-map user-subscriptions
  uint
  {
    subscription-id: uint,
    user: principal,
    service-id: uint,
    plan-id: uint,
    amount: uint,
    billing-cycle: uint,
    next-payment-due: uint,
    last-payment: uint,
    status: (string-ascii 20),
    auto-renew: bool,
    created-at: uint,
    expires-at: uint,
    retry-count: uint
  }
)

(define-map payment-history
  { subscription-id: uint, payment-id: uint }
  {
    amount: uint,
    payment-date: uint,
    status: (string-ascii 20),
    transaction-fee: uint,
    retry-attempt: uint
  }
)

(define-map service-revenue
  uint
  {
    total-revenue: uint,
    total-subscribers: uint,
    active-subscribers: uint,
    monthly-revenue: uint,
    platform-fees-paid: uint
  }
)

(define-map user-payment-methods
  principal
  {
    default-payment: (string-ascii 20),
    backup-payment: (string-ascii 20),
    payment-failures: uint,
    last-payment-date: uint
  }
)

;; public functions

;; Register a new subscription service
(define-public (register-service (name (string-ascii 100)) (description (string-ascii 500)))
  (let (
    (service-id (var-get next-service-id))
    (caller tx-sender)
  )
    (map-set subscription-services service-id {
      service-id: service-id,
      provider: caller,
      name: name,
      description: description,
      is-active: true,
      created-at: u1000,
      total-subscribers: u0,
      total-revenue: u0
    })
    
    (map-set service-revenue service-id {
      total-revenue: u0,
      total-subscribers: u0,
      active-subscribers: u0,
      monthly-revenue: u0,
      platform-fees-paid: u0
    })
    
    (var-set next-service-id (+ service-id u1))
    (ok service-id)
  )
)

;; Create subscription plan for a service
(define-public (create-plan (service-id uint) (plan-id uint) (plan-name (string-ascii 50)) (price uint) (cycle uint) (features (string-ascii 300)) (max-users uint))
  (let (
    (service (unwrap! (map-get? subscription-services service-id) ERR-SERVICE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get provider service)) ERR-UNAUTHORIZED)
    (asserts! (>= price MIN-PAYMENT-AMOUNT) ERR-INVALID-AMOUNT)
    (asserts! (or (is-eq cycle CYCLE-DAILY) (or (is-eq cycle CYCLE-WEEKLY) (or (is-eq cycle CYCLE-MONTHLY) (is-eq cycle CYCLE-YEARLY)))) ERR-INVALID-CYCLE)
    
    (map-set subscription-plans { service-id: service-id, plan-id: plan-id } {
      plan-name: plan-name,
      price: price,
      billing-cycle: cycle,
      features: features,
      max-users: max-users,
      is-active: true
    })
    (ok true)
  )
)

;; Subscribe to a service plan
(define-public (subscribe (service-id uint) (plan-id uint) (auto-renew bool))
  (let (
    (subscription-id (var-get next-subscription-id))
    (caller tx-sender)
    (plan (unwrap! (map-get? subscription-plans { service-id: service-id, plan-id: plan-id }) ERR-INVALID-PLAN))
    (service (unwrap! (map-get? subscription-services service-id) ERR-SERVICE-NOT-FOUND))
    (amount (get price plan))
    (cycle (get billing-cycle plan))
    (next-payment (+ u1000 cycle))
    (expires-at (+ u1000 cycle))
  )
    (asserts! (get is-active service) ERR-SERVICE-NOT-FOUND)
    (asserts! (get is-active plan) ERR-INVALID-PLAN)
    (asserts! (>= (stx-get-balance caller) amount) ERR-INSUFFICIENT-BALANCE)
    
    ;; Process initial payment
    (try! (stx-transfer? amount caller (as-contract tx-sender)))
    
    ;; Create subscription record
    (map-set user-subscriptions subscription-id {
      subscription-id: subscription-id,
      user: caller,
      service-id: service-id,
      plan-id: plan-id,
      amount: amount,
      billing-cycle: cycle,
      next-payment-due: next-payment,
      last-payment: u1000,
      status: "active",
      auto-renew: auto-renew,
      created-at: u1000,
      expires-at: expires-at,
      retry-count: u0
    })
    
    ;; Record payment
    (record-payment subscription-id amount u1000 "success" u0 u0)
    
    ;; Update service statistics
    (update-service-revenue service-id amount true)
    
    (var-set next-subscription-id (+ subscription-id u1))
    (var-set total-revenue (+ (var-get total-revenue) amount))
    
    (ok subscription-id)
  )
)

;; Process recurring payment
(define-public (process-payment (subscription-id uint))
  (let (
    (subscription (unwrap! (map-get? user-subscriptions subscription-id) ERR-SUBSCRIPTION-NOT-FOUND))
    (amount (get amount subscription))
    (user (get user subscription))
    (current-time u1000)
    (platform-fee (calculate-platform-fee amount))
    (service-amount (- amount platform-fee))
  )
    (asserts! (>= current-time (get next-payment-due subscription)) ERR-PAYMENT-FAILED)
    (asserts! (is-eq (get status subscription) "active") ERR-SUBSCRIPTION-EXPIRED)
    (asserts! (>= (stx-get-balance user) amount) ERR-INSUFFICIENT-BALANCE)
    
    ;; Process payment
    (try! (as-contract (stx-transfer? service-amount tx-sender user)))
    
    ;; Update subscription
    (let (
      (next-payment (+ current-time (get billing-cycle subscription)))
      (new-expires-at (+ current-time (get billing-cycle subscription)))
    )
      (map-set user-subscriptions subscription-id (merge subscription {
        next-payment-due: next-payment,
        last-payment: current-time,
        expires-at: new-expires-at,
        retry-count: u0,
        status: "active"
      }))
    )
    
    ;; Record payment
    (record-payment subscription-id amount current-time "success" platform-fee u0)
    
    ;; Update revenue tracking
    (update-service-revenue (get service-id subscription) amount false)
    (var-set total-revenue (+ (var-get total-revenue) amount))
    (var-set platform-fees (+ (var-get platform-fees) platform-fee))
    
    (ok true)
  )
)

;; Cancel subscription
(define-public (cancel-subscription (subscription-id uint))
  (let (
    (subscription (unwrap! (map-get? user-subscriptions subscription-id) ERR-SUBSCRIPTION-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get user subscription)) ERR-UNAUTHORIZED)
    
    (map-set user-subscriptions subscription-id (merge subscription {
      status: "cancelled",
      auto-renew: false
    }))
    
    ;; Update service statistics
    (update-service-revenue (get service-id subscription) u0 false)
    
    (ok true)
  )
)

;; Upgrade/downgrade subscription
(define-public (change-plan (subscription-id uint) (new-plan-id uint))
  (let (
    (subscription (unwrap! (map-get? user-subscriptions subscription-id) ERR-SUBSCRIPTION-NOT-FOUND))
    (new-plan (unwrap! (map-get? subscription-plans { service-id: (get service-id subscription), plan-id: new-plan-id }) ERR-INVALID-PLAN))
    (price-difference (- (get price new-plan) (get amount subscription)))
  )
    (asserts! (is-eq tx-sender (get user subscription)) ERR-UNAUTHORIZED)
    (asserts! (get is-active new-plan) ERR-INVALID-PLAN)
    
    ;; Handle price difference
    (if (> price-difference u0)
      (begin
        (asserts! (>= (stx-get-balance tx-sender) price-difference) ERR-INSUFFICIENT-BALANCE)
        (try! (stx-transfer? price-difference tx-sender (as-contract tx-sender)))
      )
      true
    )
    
    ;; Update subscription
    (map-set user-subscriptions subscription-id (merge subscription {
      plan-id: new-plan-id,
      amount: (get price new-plan),
      billing-cycle: (get billing-cycle new-plan)
    }))
    
    (ok true)
  )
)

;; read only functions

;; Get subscription details
(define-read-only (get-subscription (subscription-id uint))
  (map-get? user-subscriptions subscription-id)
)

;; Get service details
(define-read-only (get-service (service-id uint))
  (map-get? subscription-services service-id)
)

;; Get plan details
(define-read-only (get-plan (service-id uint) (plan-id uint))
  (map-get? subscription-plans { service-id: service-id, plan-id: plan-id })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  (ok {
    total-revenue: (var-get total-revenue),
    platform-fees: (var-get platform-fees),
    failed-payments: (var-get failed-payments),
    total-services: (var-get next-service-id),
    total-subscriptions: (var-get next-subscription-id)
  })
)

;; Check if subscription is active
(define-read-only (is-subscription-active (subscription-id uint))
  (match (map-get? user-subscriptions subscription-id)
    subscription (and 
                  (is-eq (get status subscription) "active")
                  (>= (get expires-at subscription) u1000)
                )
    false
  )
)

;; private functions

;; Record payment in history
(define-private (record-payment (subscription-id uint) (amount uint) (payment-date uint) (status (string-ascii 20)) (fee uint) (retry uint))
  (let (
    (payment-id (+ subscription-id u1000)) ;; Simple payment ID generation
  )
    (map-set payment-history { subscription-id: subscription-id, payment-id: payment-id } {
      amount: amount,
      payment-date: payment-date,
      status: status,
      transaction-fee: fee,
      retry-attempt: retry
    })
  )
)

;; Update service revenue statistics
(define-private (update-service-revenue (service-id uint) (amount uint) (new-subscriber bool))
  (let (
    (current-revenue (default-to { total-revenue: u0, total-subscribers: u0, active-subscribers: u0, monthly-revenue: u0, platform-fees-paid: u0 }
                                 (map-get? service-revenue service-id)))
    (platform-fee (calculate-platform-fee amount))
    (net-amount (- amount platform-fee))
  )
    (map-set service-revenue service-id {
      total-revenue: (+ (get total-revenue current-revenue) net-amount),
      total-subscribers: (+ (get total-subscribers current-revenue) (if new-subscriber u1 u0)),
      active-subscribers: (get active-subscribers current-revenue),
      monthly-revenue: (+ (get monthly-revenue current-revenue) net-amount),
      platform-fees-paid: (+ (get platform-fees-paid current-revenue) platform-fee)
    })
  )
)

;; Calculate platform fee
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount PLATFORM-FEE-BASIS-POINTS) u10000)
)
