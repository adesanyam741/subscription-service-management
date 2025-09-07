;; subscription-token
;; Token-based subscription access control system
;; Manages subscription tokens, access validation, and service entitlements

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u400))
(define-constant ERR-TOKEN-NOT-FOUND (err u401))
(define-constant ERR-INVALID-SUBSCRIPTION (err u402))
(define-constant ERR-TOKEN-EXPIRED (err u403))
(define-constant ERR-TRANSFER-RESTRICTED (err u404))
(define-constant ERR-INSUFFICIENT-PRIVILEGES (err u405))
(define-constant ERR-INVALID-SERVICE (err u406))
(define-constant ERR-TOKEN-ALREADY-EXISTS (err u407))
(define-constant ERR-SERVICE-SUSPENDED (err u408))

(define-constant MAX-TOKEN-SUPPLY u1000000)
(define-constant TOKEN-EXPIRY-BUFFER u144) ;; Grace period in blocks

;; Token status constants
(define-constant STATUS-ACTIVE "active")
(define-constant STATUS-EXPIRED "expired")
(define-constant STATUS-SUSPENDED "suspended")
(define-constant STATUS-CANCELLED "cancelled")

;; data vars
(define-data-var next-token-id uint u1)
(define-data-var total-tokens-minted uint u0)
(define-data-var total-active-tokens uint u0)
(define-data-var contract-uri (optional (string-ascii 256)) none)

;; data maps
(define-map subscription-tokens
  uint
  {
    token-id: uint,
    owner: principal,
    subscription-id: uint,
    service-id: uint,
    plan-id: uint,
    issued-at: uint,
    expires-at: uint,
    status: (string-ascii 20),
    access-level: uint,
    transfer-restricted: bool,
    last-used: uint,
    usage-count: uint
  }
)

(define-map token-metadata
  uint
  {
    name: (string-ascii 50),
    description: (string-ascii 200),
    image: (string-ascii 200),
    service-name: (string-ascii 100),
    plan-features: (string-ascii 300)
  }
)

(define-map service-access-control
  { service-id: uint, token-id: uint }
  {
    can-access: bool,
    access-granted-at: uint,
    access-level: uint,
    feature-flags: uint
  }
)

(define-map token-usage-logs
  { token-id: uint, usage-id: uint }
  {
    service-id: uint,
    access-time: uint,
    ip-hash: (string-ascii 64),
    feature-accessed: (string-ascii 50),
    success: bool
  }
)

(define-map service-configurations
  uint
  {
    service-id: uint,
    requires-active-subscription: bool,
    max-concurrent-users: uint,
    feature-permissions: uint,
    transfer-restrictions: bool
  }
)

(define-map token-permissions
  uint
  {
    can-transfer: bool,
    can-delegate: bool,
    admin-managed: bool,
    auto-renew: bool
  }
)

;; public functions

;; Mint subscription token
(define-public (mint-token (owner principal) (subscription-id uint) (service-id uint) (plan-id uint) (expires-at uint) (access-level uint))
  (let (
    (token-id (var-get next-token-id))
    (current-time u1000)
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (> expires-at current-time) ERR-INVALID-SUBSCRIPTION)
    (asserts! (< (var-get total-tokens-minted) MAX-TOKEN-SUPPLY) ERR-UNAUTHORIZED)
    
    ;; Create token record
    (map-set subscription-tokens token-id {
      token-id: token-id,
      owner: owner,
      subscription-id: subscription-id,
      service-id: service-id,
      plan-id: plan-id,
      issued-at: current-time,
      expires-at: expires-at,
      status: STATUS-ACTIVE,
      access-level: access-level,
      transfer-restricted: true,
      last-used: u0,
      usage-count: u0
    })
    
    ;; Set up service access
    (map-set service-access-control { service-id: service-id, token-id: token-id } {
      can-access: true,
      access-granted-at: current-time,
      access-level: access-level,
      feature-flags: u0
    })
    
    ;; Set token permissions
    (map-set token-permissions token-id {
      can-transfer: false,
      can-delegate: false,
      admin-managed: true,
      auto-renew: true
    })
    
    ;; Update counters
    (var-set next-token-id (+ token-id u1))
    (var-set total-tokens-minted (+ (var-get total-tokens-minted) u1))
    (var-set total-active-tokens (+ (var-get total-active-tokens) u1))
    
    (ok token-id)
  )
)

;; Validate service access with token
(define-public (validate-access (token-id uint) (service-id uint) (feature (string-ascii 50)))
  (let (
    (token (unwrap! (map-get? subscription-tokens token-id) ERR-TOKEN-NOT-FOUND))
    (access-control (unwrap! (map-get? service-access-control { service-id: service-id, token-id: token-id }) ERR-INVALID-SERVICE))
    (current-time u1000)
  )
    ;; Validate token and access
    (asserts! (is-eq (get service-id token) service-id) ERR-INVALID-SERVICE)
    (asserts! (is-eq (get status token) STATUS-ACTIVE) ERR-TOKEN-EXPIRED)
    (asserts! (> (get expires-at token) current-time) ERR-TOKEN-EXPIRED)
    (asserts! (get can-access access-control) ERR-INSUFFICIENT-PRIVILEGES)
    
    ;; Log usage
    (log-token-usage token-id service-id feature current-time true)
    
    ;; Update token usage stats
    (map-set subscription-tokens token-id (merge token {
      last-used: current-time,
      usage-count: (+ (get usage-count token) u1)
    }))
    
    (ok {
      access-granted: true,
      access-level: (get access-level token),
      expires-at: (get expires-at token),
      owner: (get owner token)
    })
  )
)

;; Renew token expiration
(define-public (renew-token (token-id uint) (new-expires-at uint))
  (let (
    (token (unwrap! (map-get? subscription-tokens token-id) ERR-TOKEN-NOT-FOUND))
    (current-time u1000)
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (> new-expires-at current-time) ERR-INVALID-SUBSCRIPTION)
    
    (map-set subscription-tokens token-id (merge token {
      expires-at: new-expires-at,
      status: STATUS-ACTIVE
    }))
    
    (ok true)
  )
)

;; Suspend token
(define-public (suspend-token (token-id uint) (reason (string-ascii 100)))
  (let (
    (token (unwrap! (map-get? subscription-tokens token-id) ERR-TOKEN-NOT-FOUND))
  )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-eq tx-sender (get owner token))) ERR-UNAUTHORIZED)
    
    (map-set subscription-tokens token-id (merge token {
      status: STATUS-SUSPENDED
    }))
    
    ;; Disable service access
    (map-set service-access-control { service-id: (get service-id token), token-id: token-id }
      (merge (unwrap-panic (map-get? service-access-control { service-id: (get service-id token), token-id: token-id }))
             { can-access: false }))
    
    (ok true)
  )
)

;; Reactivate suspended token
(define-public (reactivate-token (token-id uint))
  (let (
    (token (unwrap! (map-get? subscription-tokens token-id) ERR-TOKEN-NOT-FOUND))
    (current-time u1000)
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status token) STATUS-SUSPENDED) ERR-INVALID-SUBSCRIPTION)
    (asserts! (> (get expires-at token) current-time) ERR-TOKEN-EXPIRED)
    
    (map-set subscription-tokens token-id (merge token {
      status: STATUS-ACTIVE
    }))
    
    ;; Re-enable service access
    (map-set service-access-control { service-id: (get service-id token), token-id: token-id }
      (merge (unwrap-panic (map-get? service-access-control { service-id: (get service-id token), token-id: token-id }))
             { can-access: true }))
    
    (ok true)
  )
)

;; Burn expired or cancelled tokens
(define-public (burn-token (token-id uint))
  (let (
    (token (unwrap! (map-get? subscription-tokens token-id) ERR-TOKEN-NOT-FOUND))
    (current-time u1000)
  )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-eq tx-sender (get owner token))) ERR-UNAUTHORIZED)
    (asserts! (or (< (get expires-at token) current-time) (is-eq (get status token) STATUS-CANCELLED)) ERR-UNAUTHORIZED)
    
    ;; Remove token and associated data
    (map-delete subscription-tokens token-id)
    (map-delete service-access-control { service-id: (get service-id token), token-id: token-id })
    (map-delete token-permissions token-id)
    (map-delete token-metadata token-id)
    
    ;; Update counters
    (var-set total-active-tokens (- (var-get total-active-tokens) u1))
    
    (ok true)
  )
)

;; Update token metadata
(define-public (set-token-metadata (token-id uint) (name (string-ascii 50)) (description (string-ascii 200)) (image (string-ascii 200)))
  (let (
    (token (unwrap! (map-get? subscription-tokens token-id) ERR-TOKEN-NOT-FOUND))
  )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-eq tx-sender (get owner token))) ERR-UNAUTHORIZED)
    
    (map-set token-metadata token-id {
      name: name,
      description: description,
      image: image,
      service-name: "",
      plan-features: ""
    })
    
    (ok true)
  )
)

;; read only functions

;; Get token details
(define-read-only (get-token (token-id uint))
  (map-get? subscription-tokens token-id)
)

;; Get token metadata
(define-read-only (get-token-metadata (token-id uint))
  (map-get? token-metadata token-id)
)

;; Check if token is valid and active
(define-read-only (is-token-valid (token-id uint))
  (match (map-get? subscription-tokens token-id)
    token (and 
            (is-eq (get status token) STATUS-ACTIVE)
            (> (get expires-at token) u1000)
          )
    false
  )
)

;; Get service access status
(define-read-only (get-access-status (service-id uint) (token-id uint))
  (map-get? service-access-control { service-id: service-id, token-id: token-id })
)

;; Get token statistics
(define-read-only (get-token-stats)
  (ok {
    total-minted: (var-get total-tokens-minted),
    total-active: (var-get total-active-tokens),
    next-token-id: (var-get next-token-id)
  })
)

;; Check token ownership
(define-read-only (get-owner (token-id uint))
  (match (map-get? subscription-tokens token-id)
    token (ok (get owner token))
    ERR-TOKEN-NOT-FOUND
  )
)

;; private functions

;; Log token usage for analytics
(define-private (log-token-usage (token-id uint) (service-id uint) (feature (string-ascii 50)) (access-time uint) (success bool))
  (let (
    (usage-id (+ token-id access-time)) ;; Simple usage ID generation
  )
    (map-set token-usage-logs { token-id: token-id, usage-id: usage-id } {
      service-id: service-id,
      access-time: access-time,
      ip-hash: "",
      feature-accessed: feature,
      success: success
    })
  )
)

;; Check if token has expired with grace period
(define-private (is-token-expired-with-grace (expires-at uint))
  (let (
    (current-time u1000)
    (grace-expiry (+ expires-at TOKEN-EXPIRY-BUFFER))
  )
    (>= current-time grace-expiry)
  )
)

;; Validate service permissions
(define-private (validate-service-permissions (service-id uint) (required-level uint))
  (match (map-get? service-configurations service-id)
    config (>= (get feature-permissions config) required-level)
    false
  )
)
