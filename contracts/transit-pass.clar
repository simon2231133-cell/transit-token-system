;; Transit Token System - Blockchain-Powered Public Transport Passes
;; A prepaid, transferable transit token system for buses and trains

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-insufficient-balance (err u101))
(define-constant err-invalid-amount (err u102))
(define-constant err-pass-not-found (err u103))
(define-constant err-pass-expired (err u104))
(define-constant err-no-rides-remaining (err u105))
(define-constant err-system-paused (err u106))
(define-constant err-transfer-failed (err u107))
(define-constant err-pass-not-refundable (err u108))
(define-constant err-invalid-pass-type (err u109))
(define-constant err-pass-already-active (err u110))

;; Data Variables
(define-data-var token-price uint u1000000) ;; Price in microSTX per token
(define-data-var system-paused bool false)
(define-data-var total-revenue uint u0)
(define-data-var total-tokens-sold uint u0)
(define-data-var total-rides-taken uint u0)
(define-data-var pass-id-nonce uint u0)

;; Pass type pricing (pass-type-id => price in microSTX)
(define-map pass-pricing uint uint)

;; Pass type configuration (pass-type-id => {rides, validity-days, name})
(define-map pass-types uint {rides: uint, validity-days: uint, name: (string-ascii 50)})

;; Token balances (principal => token count)
(define-map token-balances principal uint)

;; Active passes (pass-id => pass-details)
(define-map active-passes uint {
    owner: principal,
    pass-type: uint,
    rides-remaining: uint,
    expiry-block: uint,
    activated-block: uint,
    total-rides: uint
})

;; User pass mapping (principal => list of pass-ids)
(define-map user-passes principal (list 100 uint))

;; Ride history (user => total rides)
(define-map ride-history principal uint)

;; Zone pricing (zone-id => price-multiplier as percentage, 100 = 1.0x)
(define-map zone-multipliers uint uint)

;; Initialize default pass types
(map-set pass-types u1 {rides: u1, validity-days: u1, name: "single-ride"})
(map-set pass-types u2 {rides: u10, validity-days: u7, name: "weekly-pass"})
(map-set pass-types u3 {rides: u50, validity-days: u30, name: "monthly-pass"})
(map-set pass-types u4 {rides: u600, validity-days: u365, name: "annual-pass"})

;; Initialize default pass pricing
(map-set pass-pricing u1 u1000000)   ;; Single ride: 1 STX
(map-set pass-pricing u2 u8000000)   ;; Weekly: 8 STX (20% discount)
(map-set pass-pricing u3 u35000000)  ;; Monthly: 35 STX (30% discount)
(map-set pass-pricing u4 u350000000) ;; Annual: 350 STX (42% discount)

;; Initialize zone multipliers
(map-set zone-multipliers u1 u100)  ;; Zone 1: 1.0x
(map-set zone-multipliers u2 u125)  ;; Zone 2: 1.25x
(map-set zone-multipliers u3 u150)  ;; Zone 3: 1.5x
(map-set zone-multipliers u4 u200)  ;; Zone 4: 2.0x

;; Read-only functions

(define-read-only (get-token-balance (user principal))
    (default-to u0 (map-get? token-balances user))
)

(define-read-only (get-token-price)
    (var-get token-price)
)

(define-read-only (get-pass-details (pass-id uint))
    (map-get? active-passes pass-id)
)

(define-read-only (get-pass-type-info (pass-type-id uint))
    (map-get? pass-types pass-type-id)
)

(define-read-only (get-pass-pricing (pass-type-id uint))
    (map-get? pass-pricing pass-type-id)
)

(define-read-only (get-user-passes (user principal))
    (default-to (list) (map-get? user-passes user))
)

(define-read-only (get-ride-history (user principal))
    (default-to u0 (map-get? ride-history user))
)

(define-read-only (is-system-paused)
    (var-get system-paused)
)

(define-read-only (get-total-revenue)
    (var-get total-revenue)
)

(define-read-only (get-total-tokens-sold)
    (var-get total-tokens-sold)
)

(define-read-only (get-total-rides-taken)
    (var-get total-rides-taken)
)

(define-read-only (get-zone-multiplier (zone-id uint))
    (default-to u100 (map-get? zone-multipliers zone-id))
)

(define-read-only (calculate-zone-price (base-price uint) (zone-id uint))
    (let (
        (multiplier (get-zone-multiplier zone-id))
    )
        (/ (* base-price multiplier) u100)
    )
)

(define-read-only (is-pass-valid (pass-id uint))
    (match (map-get? active-passes pass-id)
        pass-data (
            and 
                (> (get rides-remaining pass-data) u0)
                (< burn-block-height (get expiry-block pass-data))
        )
        false
    )
)

;; Private functions

(define-private (add-pass-to-user (user principal) (pass-id uint))
    (let (
        (current-passes (get-user-passes user))
    )
        (map-set user-passes user (unwrap-panic (as-max-len? (append current-passes pass-id) u100)))
    )
)

(define-private (increment-ride-history (user principal))
    (let (
        (current-rides (get-ride-history user))
    )
        (map-set ride-history user (+ current-rides u1))
        (var-set total-rides-taken (+ (var-get total-rides-taken) u1))
    )
)

;; Public functions

(define-public (purchase-tokens (amount uint))
    (let (
        (cost (* amount (var-get token-price)))
        (buyer tx-sender)
        (current-balance (get-token-balance buyer))
    )
        (asserts! (not (var-get system-paused)) err-system-paused)
        (asserts! (> amount u0) err-invalid-amount)
        
        ;; Transfer STX from buyer to contract
        (try! (stx-transfer? cost buyer (as-contract tx-sender)))
        
        ;; Update balances and stats
        (map-set token-balances buyer (+ current-balance amount))
        (var-set total-revenue (+ (var-get total-revenue) cost))
        (var-set total-tokens-sold (+ (var-get total-tokens-sold) amount))
        
        (ok amount)
    )
)

(define-public (transfer-tokens (recipient principal) (amount uint))
    (let (
        (sender tx-sender)
        (sender-balance (get-token-balance sender))
        (recipient-balance (get-token-balance recipient))
    )
        (asserts! (not (var-get system-paused)) err-system-paused)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= sender-balance amount) err-insufficient-balance)
        
        ;; Update balances
        (map-set token-balances sender (- sender-balance amount))
        (map-set token-balances recipient (+ recipient-balance amount))
        
        (ok true)
    )
)

(define-public (purchase-pass (pass-type-id uint))
    (let (
        (buyer tx-sender)
        (pass-info (unwrap! (get-pass-type-info pass-type-id) err-invalid-pass-type))
        (price (unwrap! (get-pass-pricing pass-type-id) err-invalid-pass-type))
        (new-pass-id (+ (var-get pass-id-nonce) u1))
        (validity-blocks (* (get validity-days pass-info) u144)) ;; Approx 144 blocks per day
        (expiry (+ burn-block-height validity-blocks))
    )
        (asserts! (not (var-get system-paused)) err-system-paused)
        
        ;; Transfer payment
        (try! (stx-transfer? price buyer (as-contract tx-sender)))
        
        ;; Create pass
        (map-set active-passes new-pass-id {
            owner: buyer,
            pass-type: pass-type-id,
            rides-remaining: (get rides pass-info),
            expiry-block: expiry,
            activated-block: burn-block-height,
            total-rides: (get rides pass-info)
        })
        
        ;; Update user passes list
        (add-pass-to-user buyer new-pass-id)
        
        ;; Update stats
        (var-set pass-id-nonce new-pass-id)
        (var-set total-revenue (+ (var-get total-revenue) price))
        
        (ok new-pass-id)
    )
)

(define-public (consume-ride-with-token)
    (let (
        (rider tx-sender)
        (balance (get-token-balance rider))
    )
        (asserts! (not (var-get system-paused)) err-system-paused)
        (asserts! (>= balance u1) err-insufficient-balance)
        
        ;; Deduct token
        (map-set token-balances rider (- balance u1))
        
        ;; Update ride history
        (increment-ride-history rider)
        
        (ok true)
    )
)

(define-public (consume-ride-with-pass (pass-id uint))
    (let (
        (rider tx-sender)
        (pass-data (unwrap! (get-pass-details pass-id) err-pass-not-found))
        (rides-left (get rides-remaining pass-data))
    )
        (asserts! (not (var-get system-paused)) err-system-paused)
        (asserts! (is-eq (get owner pass-data) rider) err-owner-only)
        (asserts! (> rides-left u0) err-no-rides-remaining)
        (asserts! (< burn-block-height (get expiry-block pass-data)) err-pass-expired)
        
        ;; Update pass
        (map-set active-passes pass-id 
            (merge pass-data {rides-remaining: (- rides-left u1)})
        )
        
        ;; Update ride history
        (increment-ride-history rider)
        
        (ok true)
    )
)

(define-public (refund-pass (pass-id uint))
    (let (
        (requester tx-sender)
        (pass-data (unwrap! (get-pass-details pass-id) err-pass-not-found))
        (pass-type-id (get pass-type pass-data))
        (rides-remaining (get rides-remaining pass-data))
        (total-rides (get total-rides pass-data))
        (pass-price (unwrap! (get-pass-pricing pass-type-id) err-invalid-pass-type))
    )
        (asserts! (not (var-get system-paused)) err-system-paused)
        (asserts! (is-eq (get owner pass-data) requester) err-owner-only)
        
        ;; Calculate refund (proportional to unused rides)
        (let (
            (refund-amount (/ (* pass-price rides-remaining) total-rides))
        )
            (asserts! (> refund-amount u0) err-pass-not-refundable)
            
            ;; Transfer refund
            (try! (as-contract (stx-transfer? refund-amount tx-sender requester)))
            
            ;; Invalidate pass
            (map-set active-passes pass-id 
                (merge pass-data {rides-remaining: u0})
            )
            
            (ok refund-amount)
        )
    )
)

;; Administrative functions

(define-public (set-token-price (new-price uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (> new-price u0) err-invalid-amount)
        (var-set token-price new-price)
        (ok true)
    )
)

(define-public (set-pass-pricing (pass-type-id uint) (new-price uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (> new-price u0) err-invalid-amount)
        (asserts! (is-some (get-pass-type-info pass-type-id)) err-invalid-pass-type)
        (map-set pass-pricing pass-type-id new-price)
        (ok true)
    )
)

(define-public (create-pass-type (pass-type-id uint) (rides uint) (validity-days uint) (name (string-ascii 50)) (price uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (> rides u0) err-invalid-amount)
        (asserts! (> validity-days u0) err-invalid-amount)
        (asserts! (> price u0) err-invalid-amount)
        
        (map-set pass-types pass-type-id {rides: rides, validity-days: validity-days, name: name})
        (map-set pass-pricing pass-type-id price)
        (ok true)
    )
)

(define-public (set-zone-multiplier (zone-id uint) (multiplier uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (> multiplier u0) err-invalid-amount)
        (map-set zone-multipliers zone-id multiplier)
        (ok true)
    )
)

(define-public (pause-system)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set system-paused true)
        (ok true)
    )
)

(define-public (unpause-system)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set system-paused false)
        (ok true)
    )
)

(define-public (withdraw-revenue (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (> amount u0) err-invalid-amount)
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        (ok true)
    )
)

;; title: transit-pass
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

