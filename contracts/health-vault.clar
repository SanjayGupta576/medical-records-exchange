;; Health Vault Contract
;; Stores encrypted medical records with patient-controlled access

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-record-not-found (err u102))
(define-constant err-invalid-permission (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-access-revoked (err u105))

;; Data Variables
(define-data-var record-nonce uint u0)
(define-data-var access-log-nonce uint u0)

;; Record Types
(define-constant record-type-lab-result u1)
(define-constant record-type-imaging u2)
(define-constant record-type-prescription u3)
(define-constant record-type-clinical-note u4)
(define-constant record-type-wearable-data u5)

;; Permission Levels
(define-constant permission-read u1)
(define-constant permission-read-write u2)
(define-constant permission-emergency u3)

;; Data Maps
(define-map medical-records
  { record-id: uint }
  {
    patient: principal,
    record-type: uint,
    encrypted-data-hash: (string-ascii 64),
    metadata: (string-utf8 256),
    created-at: uint,
    updated-at: uint,
    is-active: bool
  }
)

(define-map access-permissions
  { patient: principal, provider: principal }
  {
    permission-level: uint,
    granted-at: uint,
    expires-at: (optional uint),
    is-active: bool,
    conditions: (optional (string-utf8 256))
  }
)

(define-map record-access-control
  { record-id: uint, accessor: principal }
  {
    can-access: bool,
    access-type: uint,
    granted-by: principal,
    granted-at: uint
  }
)

(define-map audit-logs
  { log-id: uint }
  {
    record-id: uint,
    accessor: principal,
    action: (string-ascii 32),
    timestamp: uint,
    ip-hash: (optional (string-ascii 64)),
    purpose: (string-utf8 256)
  }
)

(define-map patient-records
  { patient: principal }
  {
    total-records: uint,
    last-updated: uint,
    wearable-connected: bool
  }
)

(define-map wearable-devices
  { patient: principal, device-id: (string-ascii 64) }
  {
    device-type: (string-ascii 32),
    connected-at: uint,
    last-sync: uint,
    is-active: bool
  }
)

;; Private Functions
(define-private (is-patient-or-authorized (record-id uint) (accessor principal))
  (let (
    (record (unwrap! (map-get? medical-records { record-id: record-id }) false))
    (patient (get patient record))
  )
    (or 
      (is-eq accessor patient)
      (match (map-get? access-permissions { patient: patient, provider: accessor })
        permission (and (get is-active permission) (is-valid-permission (get permission-level permission)))
        false
      )
    )
  )
)

(define-private (is-valid-permission (level uint))
  (or (is-eq level permission-read)
      (is-eq level permission-read-write)
      (is-eq level permission-emergency))
)

(define-private (log-access (record-id uint) (accessor principal) (action (string-ascii 32)) (purpose (string-utf8 256)))
  (let (
    (log-id (var-get access-log-nonce))
    (current-block stacks-block-height)
  )
    (map-set audit-logs
      { log-id: log-id }
      {
        record-id: record-id,
        accessor: accessor,
        action: action,
        timestamp: current-block,
        ip-hash: none,
        purpose: purpose
      }
    )
    (var-set access-log-nonce (+ log-id u1))
    (ok true)
  )
)

;; Public Functions

;; Create a new medical record
(define-public (create-record (record-type uint) (encrypted-data-hash (string-ascii 64)) (metadata (string-utf8 256)))
  (let (
    (record-id (var-get record-nonce))
    (patient tx-sender)
    (current-height stacks-block-height)
  )
    (asserts! (is-valid-record-type record-type) err-invalid-permission)
    (map-set medical-records
      { record-id: record-id }
      {
        patient: patient,
        record-type: record-type,
        encrypted-data-hash: encrypted-data-hash,
        metadata: metadata,
        created-at: current-height,
        updated-at: current-height,
        is-active: true
      }
    )
    (match (map-get? patient-records { patient: patient })
      existing-data (map-set patient-records
        { patient: patient }
        (merge existing-data { total-records: (+ (get total-records existing-data) u1), last-updated: current-height })
      )
      (map-set patient-records
        { patient: patient }
        { total-records: u1, last-updated: current-height, wearable-connected: false }
      )
    )
    (var-set record-nonce (+ record-id u1))
    (unwrap-panic (log-access record-id patient "CREATE" u"New medical record created"))
    (ok record-id)
  )
)

;; Grant access to a healthcare provider
(define-public (grant-access (provider principal) (permission-level uint) (expires-at (optional uint)) (conditions (optional (string-utf8 256))))
  (let (
    (patient tx-sender)
    (current-height stacks-block-height)
  )
    (asserts! (is-valid-permission permission-level) err-invalid-permission)
    (asserts! (not (is-eq patient provider)) err-invalid-permission)
    (map-set access-permissions
      { patient: patient, provider: provider }
      {
        permission-level: permission-level,
        granted-at: current-height,
        expires-at: expires-at,
        is-active: true,
        conditions: conditions
      }
    )
    (ok true)
  )
)

;; Revoke access from a provider
(define-public (revoke-access (provider principal))
  (let (
    (patient tx-sender)
  )
    (match (map-get? access-permissions { patient: patient, provider: provider })
      permission (begin
        (map-set access-permissions
          { patient: patient, provider: provider }
          (merge permission { is-active: false })
        )
        (ok true)
      )
      err-not-authorized
    )
  )
)

;; Access a medical record
(define-public (access-record (record-id uint) (purpose (string-utf8 256)))
  (let (
    (accessor tx-sender)
    (record (unwrap! (map-get? medical-records { record-id: record-id }) err-record-not-found))
  )
    (asserts! (get is-active record) err-access-revoked)
    (asserts! (is-patient-or-authorized record-id accessor) err-not-authorized)
    (unwrap-panic (log-access record-id accessor "ACCESS" purpose))
    (ok record)
  )
)

;; Update medical record (patient or authorized provider with write permission)
(define-public (update-record (record-id uint) (encrypted-data-hash (string-ascii 64)) (metadata (string-utf8 256)))
  (let (
    (accessor tx-sender)
    (record (unwrap! (map-get? medical-records { record-id: record-id }) err-record-not-found))
    (patient (get patient record))
    (current-height stacks-block-height)
  )
    (asserts! (get is-active record) err-access-revoked)
    (asserts! 
      (or 
        (is-eq accessor patient)
        (match (map-get? access-permissions { patient: patient, provider: accessor })
          permission (and (get is-active permission) (is-eq (get permission-level permission) permission-read-write))
          false
        )
      )
      err-not-authorized
    )
    (map-set medical-records
      { record-id: record-id }
      (merge record {
        encrypted-data-hash: encrypted-data-hash,
        metadata: metadata,
        updated-at: current-height
      })
    )
    (unwrap-panic (log-access record-id accessor "UPDATE" u"Record updated"))
    (ok true)
  )
)

;; Connect wearable device
(define-public (connect-wearable (device-id (string-ascii 64)) (device-type (string-ascii 32)))
  (let (
    (patient tx-sender)
    (current-height stacks-block-height)
  )
    (map-set wearable-devices
      { patient: patient, device-id: device-id }
      {
        device-type: device-type,
        connected-at: current-height,
        last-sync: current-height,
        is-active: true
      }
    )
    (match (map-get? patient-records { patient: patient })
      existing-data (map-set patient-records
        { patient: patient }
        (merge existing-data { wearable-connected: true })
      )
      (map-set patient-records
        { patient: patient }
        { total-records: u0, last-updated: current-height, wearable-connected: true }
      )
    )
    (ok true)
  )
)

;; Sync wearable data
(define-public (sync-wearable-data (device-id (string-ascii 64)) (encrypted-data-hash (string-ascii 64)))
  (let (
    (patient tx-sender)
    (device (unwrap! (map-get? wearable-devices { patient: patient, device-id: device-id }) err-record-not-found))
    (current-height stacks-block-height)
  )
    (asserts! (get is-active device) err-access-revoked)
    (map-set wearable-devices
      { patient: patient, device-id: device-id }
      (merge device { last-sync: current-height })
    )
    (try! (create-record record-type-wearable-data encrypted-data-hash u"Wearable device sync data"))
    (ok true)
  )
)

;; Archive a record (soft delete)
(define-public (archive-record (record-id uint))
  (let (
    (patient tx-sender)
    (record (unwrap! (map-get? medical-records { record-id: record-id }) err-record-not-found))
  )
    (asserts! (is-eq patient (get patient record)) err-not-authorized)
    (map-set medical-records
      { record-id: record-id }
      (merge record { is-active: false })
    )
    (unwrap-panic (log-access record-id patient "ARCHIVE" u"Record archived by patient"))
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-record (record-id uint))
  (map-get? medical-records { record-id: record-id })
)

(define-read-only (get-access-permission (patient principal) (provider principal))
  (map-get? access-permissions { patient: patient, provider: provider })
)

(define-read-only (get-audit-log (log-id uint))
  (map-get? audit-logs { log-id: log-id })
)

(define-read-only (get-patient-summary (patient principal))
  (map-get? patient-records { patient: patient })
)

(define-read-only (get-wearable-device (patient principal) (device-id (string-ascii 64)))
  (map-get? wearable-devices { patient: patient, device-id: device-id })
)

(define-read-only (is-valid-record-type (record-type uint))
  (or (is-eq record-type record-type-lab-result)
      (is-eq record-type record-type-imaging)
      (is-eq record-type record-type-prescription)
      (is-eq record-type record-type-clinical-note)
      (is-eq record-type record-type-wearable-data))
)

(define-read-only (has-access (patient principal) (provider principal))
  (match (map-get? access-permissions { patient: patient, provider: provider })
    permission (get is-active permission)
    false
  )
)

;; title: health-vault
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

