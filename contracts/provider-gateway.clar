;; Provider Gateway Contract
;; Manages healthcare provider credentials and access requests

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-authorized (err u201))
(define-constant err-provider-not-found (err u202))
(define-constant err-invalid-credentials (err u203))
(define-constant err-request-expired (err u204))
(define-constant err-already-verified (err u205))
(define-constant err-emergency-expired (err u206))

;; Data Variables
(define-data-var request-nonce uint u0)
(define-data-var emergency-access-nonce uint u0)
(define-data-var prescription-nonce uint u0)

;; Provider Types
(define-constant provider-type-physician u1)
(define-constant provider-type-nurse u2)
(define-constant provider-type-pharmacy u3)
(define-constant provider-type-laboratory u4)
(define-constant provider-type-emergency u5)

;; Request Status
(define-constant status-pending u1)
(define-constant status-approved u2)
(define-constant status-denied u3)
(define-constant status-expired u4)

;; Emergency Access Duration (blocks)
(define-constant emergency-access-duration u144) ;; ~24 hours

;; Data Maps
(define-map healthcare-providers
  { provider: principal }
  {
    provider-type: uint,
    license-number: (string-ascii 64),
    institution: (string-utf8 128),
    verified-at: uint,
    is-verified: bool,
    verified-by: (optional principal),
    specialization: (optional (string-utf8 64))
  }
)

(define-map access-requests
  { request-id: uint }
  {
    provider: principal,
    patient: principal,
    purpose: (string-utf8 256),
    requested-at: uint,
    status: uint,
    reviewed-at: (optional uint),
    reviewed-by: (optional principal),
    expires-at: uint
  }
)

(define-map emergency-access-records
  { access-id: uint }
  {
    provider: principal,
    patient: principal,
    granted-at: uint,
    expires-at: uint,
    is-active: bool,
    reviewed: bool,
    review-notes: (optional (string-utf8 256)),
    incident-id: (string-ascii 64)
  }
)

(define-map prescriptions
  { prescription-id: uint }
  {
    provider: principal,
    patient: principal,
    pharmacy: (optional principal),
    medication: (string-utf8 128),
    dosage: (string-utf8 64),
    issued-at: uint,
    expires-at: uint,
    filled: bool,
    filled-at: (optional uint)
  }
)

(define-map lab-orders
  { order-id: uint, patient: principal }
  {
    provider: principal,
    laboratory: principal,
    test-type: (string-utf8 128),
    ordered-at: uint,
    status: uint,
    result-hash: (optional (string-ascii 64)),
    completed-at: (optional uint)
  }
)

(define-map ehr-integrations
  { provider: principal, ehr-system-id: (string-ascii 64) }
  {
    system-name: (string-utf8 64),
    api-endpoint: (string-utf8 256),
    integrated-at: uint,
    is-active: bool,
    last-sync: uint
  }
)

(define-map provider-statistics
  { provider: principal }
  {
    total-requests: uint,
    approved-requests: uint,
    denied-requests: uint,
    total-prescriptions: uint,
    total-lab-orders: uint
  }
)

;; Private Functions
(define-private (is-verified-provider (provider principal))
  (match (map-get? healthcare-providers { provider: provider })
    provider-data (get is-verified provider-data)
    false
  )
)

(define-private (is-valid-provider-type (provider-type uint))
  (or (is-eq provider-type provider-type-physician)
      (is-eq provider-type provider-type-nurse)
      (is-eq provider-type provider-type-pharmacy)
      (is-eq provider-type provider-type-laboratory)
      (is-eq provider-type provider-type-emergency))
)

(define-private (update-provider-stats (provider principal) (request-approved bool))
  (begin
    (match (map-get? provider-statistics { provider: provider })
      stats (map-set provider-statistics
        { provider: provider }
        (merge stats {
          total-requests: (+ (get total-requests stats) u1),
          approved-requests: (if request-approved (+ (get approved-requests stats) u1) (get approved-requests stats)),
          denied-requests: (if request-approved (get denied-requests stats) (+ (get denied-requests stats) u1))
        })
      )
      (map-set provider-statistics
        { provider: provider }
        {
          total-requests: u1,
          approved-requests: (if request-approved u1 u0),
          denied-requests: (if request-approved u0 u1),
          total-prescriptions: u0,
          total-lab-orders: u0
        }
      )
    )
    (ok true)
  )
)

;; Public Functions

;; Register healthcare provider
(define-public (register-provider (provider-type uint) (license-number (string-ascii 64)) (institution (string-utf8 128)) (specialization (optional (string-utf8 64))))
  (let (
    (provider tx-sender)
  )
    (asserts! (is-valid-provider-type provider-type) err-invalid-credentials)
    (asserts! (not (is-some (map-get? healthcare-providers { provider: provider }))) err-already-verified)
    (map-set healthcare-providers
      { provider: provider }
      {
        provider-type: provider-type,
        license-number: license-number,
        institution: institution,
        verified-at: u0,
        is-verified: false,
        verified-by: none,
        specialization: specialization
      }
    )
    (ok true)
  )
)

;; Verify provider credentials (admin function)
(define-public (verify-provider (provider principal))
  (let (
    (verifier tx-sender)
    (provider-data (unwrap! (map-get? healthcare-providers { provider: provider }) err-provider-not-found))
    (current-height stacks-block-height)
  )
    (asserts! (is-eq verifier contract-owner) err-owner-only)
    (asserts! (not (get is-verified provider-data)) err-already-verified)
    (map-set healthcare-providers
      { provider: provider }
      (merge provider-data {
        is-verified: true,
        verified-at: current-height,
        verified-by: (some verifier)
      })
    )
    (ok true)
  )
)

;; Request access to patient records
(define-public (request-access (patient principal) (purpose (string-utf8 256)) (duration uint))
  (let (
    (provider tx-sender)
    (request-id (var-get request-nonce))
    (current-height stacks-block-height)
  )
    (asserts! (is-verified-provider provider) err-invalid-credentials)
    (asserts! (not (is-eq provider patient)) err-not-authorized)
    (map-set access-requests
      { request-id: request-id }
      {
        provider: provider,
        patient: patient,
        purpose: purpose,
        requested-at: current-height,
        status: status-pending,
        reviewed-at: none,
        reviewed-by: none,
        expires-at: (+ current-height duration)
      }
    )
    (var-set request-nonce (+ request-id u1))
    (ok request-id)
  )
)

;; Patient approves access request
(define-public (approve-request (request-id uint))
  (let (
    (patient tx-sender)
    (request (unwrap! (map-get? access-requests { request-id: request-id }) err-provider-not-found))
    (current-height stacks-block-height)
  )
    (asserts! (is-eq patient (get patient request)) err-not-authorized)
    (asserts! (is-eq (get status request) status-pending) err-not-authorized)
    (asserts! (< current-height (get expires-at request)) err-request-expired)
    (map-set access-requests
      { request-id: request-id }
      (merge request {
        status: status-approved,
        reviewed-at: (some current-height),
        reviewed-by: (some patient)
      })
    )
    (unwrap-panic (update-provider-stats (get provider request) true))
    (ok true)
  )
)

;; Patient denies access request
(define-public (deny-request (request-id uint))
  (let (
    (patient tx-sender)
    (request (unwrap! (map-get? access-requests { request-id: request-id }) err-provider-not-found))
    (current-height stacks-block-height)
  )
    (asserts! (is-eq patient (get patient request)) err-not-authorized)
    (asserts! (is-eq (get status request) status-pending) err-not-authorized)
    (map-set access-requests
      { request-id: request-id }
      (merge request {
        status: status-denied,
        reviewed-at: (some current-height),
        reviewed-by: (some patient)
      })
    )
    (unwrap-panic (update-provider-stats (get provider request) false))
    (ok true)
  )
)

;; Grant emergency access
(define-public (grant-emergency-access (patient principal) (incident-id (string-ascii 64)))
  (let (
    (provider tx-sender)
    (access-id (var-get emergency-access-nonce))
    (provider-data (unwrap! (map-get? healthcare-providers { provider: provider }) err-provider-not-found))
    (current-height stacks-block-height)
  )
    (asserts! (get is-verified provider-data) err-invalid-credentials)
    (asserts! (is-eq (get provider-type provider-data) provider-type-emergency) err-not-authorized)
    (map-set emergency-access-records
      { access-id: access-id }
      {
        provider: provider,
        patient: patient,
        granted-at: current-height,
        expires-at: (+ current-height emergency-access-duration),
        is-active: true,
        reviewed: false,
        review-notes: none,
        incident-id: incident-id
      }
    )
    (var-set emergency-access-nonce (+ access-id u1))
    (ok access-id)
  )
)

;; Review emergency access (post-access)
(define-public (review-emergency-access (access-id uint) (review-notes (string-utf8 256)))
  (let (
    (reviewer tx-sender)
    (access-record (unwrap! (map-get? emergency-access-records { access-id: access-id }) err-provider-not-found))
  )
    (asserts! (or (is-eq reviewer contract-owner) (is-eq reviewer (get patient access-record))) err-not-authorized)
    (map-set emergency-access-records
      { access-id: access-id }
      (merge access-record {
        reviewed: true,
        review-notes: (some review-notes)
      })
    )
    (ok true)
  )
)

;; Issue prescription
(define-public (issue-prescription (patient principal) (medication (string-utf8 128)) (dosage (string-utf8 64)) (duration uint))
  (let (
    (provider tx-sender)
    (prescription-id (var-get prescription-nonce))
    (current-height stacks-block-height)
  )
    (asserts! (is-verified-provider provider) err-invalid-credentials)
    (map-set prescriptions
      { prescription-id: prescription-id }
      {
        provider: provider,
        patient: patient,
        pharmacy: none,
        medication: medication,
        dosage: dosage,
        issued-at: current-height,
        expires-at: (+ current-height duration),
        filled: false,
        filled-at: none
      }
    )
    (var-set prescription-nonce (+ prescription-id u1))
    (match (map-get? provider-statistics { provider: provider })
      stats (map-set provider-statistics
        { provider: provider }
        (merge stats { total-prescriptions: (+ (get total-prescriptions stats) u1) })
      )
      true
    )
    (ok prescription-id)
  )
)

;; Fill prescription (pharmacy)
(define-public (fill-prescription (prescription-id uint))
  (let (
    (pharmacy tx-sender)
    (prescription (unwrap! (map-get? prescriptions { prescription-id: prescription-id }) err-provider-not-found))
    (pharmacy-data (unwrap! (map-get? healthcare-providers { provider: pharmacy }) err-invalid-credentials))
    (current-height stacks-block-height)
  )
    (asserts! (get is-verified pharmacy-data) err-invalid-credentials)
    (asserts! (is-eq (get provider-type pharmacy-data) provider-type-pharmacy) err-not-authorized)
    (asserts! (not (get filled prescription)) err-not-authorized)
    (asserts! (< current-height (get expires-at prescription)) err-request-expired)
    (map-set prescriptions
      { prescription-id: prescription-id }
      (merge prescription {
        pharmacy: (some pharmacy),
        filled: true,
        filled-at: (some current-height)
      })
    )
    (ok true)
  )
)

;; Integrate EHR system
(define-public (integrate-ehr-system (ehr-system-id (string-ascii 64)) (system-name (string-utf8 64)) (api-endpoint (string-utf8 256)))
  (let (
    (provider tx-sender)
    (current-height stacks-block-height)
  )
    (asserts! (is-verified-provider provider) err-invalid-credentials)
    (map-set ehr-integrations
      { provider: provider, ehr-system-id: ehr-system-id }
      {
        system-name: system-name,
        api-endpoint: api-endpoint,
        integrated-at: current-height,
        is-active: true,
        last-sync: current-height
      }
    )
    (ok true)
  )
)

;; Sync EHR data
(define-public (sync-ehr-data (ehr-system-id (string-ascii 64)))
  (let (
    (provider tx-sender)
    (integration (unwrap! (map-get? ehr-integrations { provider: provider, ehr-system-id: ehr-system-id }) err-provider-not-found))
    (current-height stacks-block-height)
  )
    (asserts! (get is-active integration) err-not-authorized)
    (map-set ehr-integrations
      { provider: provider, ehr-system-id: ehr-system-id }
      (merge integration { last-sync: current-height })
    )
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-provider (provider principal))
  (map-get? healthcare-providers { provider: provider })
)

(define-read-only (get-access-request (request-id uint))
  (map-get? access-requests { request-id: request-id })
)

(define-read-only (get-emergency-access (access-id uint))
  (map-get? emergency-access-records { access-id: access-id })
)

(define-read-only (get-prescription (prescription-id uint))
  (map-get? prescriptions { prescription-id: prescription-id })
)

(define-read-only (get-ehr-integration (provider principal) (ehr-system-id (string-ascii 64)))
  (map-get? ehr-integrations { provider: provider, ehr-system-id: ehr-system-id })
)

(define-read-only (get-provider-stats (provider principal))
  (map-get? provider-statistics { provider: provider })
)

(define-read-only (is-emergency-access-valid (access-id uint))
  (let (
    (current-height stacks-block-height)
  )
    (match (map-get? emergency-access-records { access-id: access-id })
      access-record (and (get is-active access-record) (< current-height (get expires-at access-record)))
      false
    )
  )
)

(define-read-only (is-prescription-valid (prescription-id uint))
  (let (
    (current-height stacks-block-height)
  )
    (match (map-get? prescriptions { prescription-id: prescription-id })
      prescription (and (not (get filled prescription)) (< current-height (get expires-at prescription)))
      false
    )
  )
)

;; title: provider-gateway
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

