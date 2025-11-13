;; Virtual Real Estate Rental Market Contract
;; A decentralized platform for listing, renting, and managing virtual properties

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-listed (err u103))
(define-constant err-not-available (err u104))
(define-constant err-insufficient-payment (err u105))
(define-constant err-invalid-duration (err u106))
(define-constant err-already-rented (err u107))
(define-constant err-rental-expired (err u108))
(define-constant err-rental-active (err u109))
(define-constant err-invalid-price (err u110))

;; Data Variables
(define-data-var property-counter uint u0)
(define-data-var rental-counter uint u0)
(define-data-var platform-fee-percentage uint u5) ;; 5% platform fee

;; Property Structure
(define-map properties
    uint
    {
        owner: principal,
        name: (string-ascii 100),
        description: (string-ascii 500),
        location: (string-ascii 100),
        price-per-day: uint,
        is-listed: bool,
        total-rentals: uint,
        rating-sum: uint,
        rating-count: uint
    }
)

;; Rental Agreement Structure
(define-map rentals
    uint
    {
        property-id: uint,
        renter: principal,
        start-block: uint,
        end-block: uint,
        total-price: uint,
        is-active: bool,
        deposit: uint
    }
)

;; Active Rentals per Property
(define-map property-active-rental uint uint)

;; User's Active Rentals
(define-map user-rentals principal (list 50 uint))

;; Property Reviews
(define-map reviews
    {property-id: uint, renter: principal}
    {rating: uint, comment: (string-ascii 500), block-height: uint}
)

;; Read-only functions
(define-read-only (get-property (property-id uint))
    (map-get? properties property-id)
)

(define-read-only (get-rental (rental-id uint))
    (map-get? rentals rental-id)
)

(define-read-only (get-active-rental-for-property (property-id uint))
    (map-get? property-active-rental property-id)
)

(define-read-only (get-platform-fee)
    (var-get platform-fee-percentage)
)

(define-read-only (get-property-counter)
    (var-get property-counter)
)

(define-read-only (calculate-rental-cost (price-per-day uint) (blocks uint))
    (let ((days (/ blocks u144))) ;; Assuming ~144 blocks per day
        (* price-per-day days)
    )
)

(define-read-only (get-property-rating (property-id uint))
    (match (get-property property-id)
        property-data
            (if (> (get rating-count property-data) u0)
                (ok (/ (get rating-sum property-data) (get rating-count property-data)))
                (ok u0)
            )
        (err err-not-found)
    )
)

(define-read-only (is-rental-active (rental-id uint))
    (match (get-rental rental-id)
        rental-data
            (ok (and 
                (get is-active rental-data)
                (< block-height (get end-block rental-data))
            ))
        (err err-not-found)
    )
)

;; Public functions

;; List a new property
(define-public (list-property (name (string-ascii 100)) (description (string-ascii 500)) 
                              (location (string-ascii 100)) (price-per-day uint))
    (let ((property-id (+ (var-get property-counter) u1)))
        (asserts! (> price-per-day u0) err-invalid-price)
        (asserts! (> (len name) u0) err-invalid-price)
        (asserts! (> (len description) u0) err-invalid-price)
        (asserts! (> (len location) u0) err-invalid-price)
        (map-set properties property-id
            {
                owner: tx-sender,
                name: name,
                description: description,
                location: location,
                price-per-day: price-per-day,
                is-listed: true,
                total-rentals: u0,
                rating-sum: u0,
                rating-count: u0
            }
        )
        (var-set property-counter property-id)
        (ok property-id)
    )
)

;; Update property listing status
(define-public (toggle-listing (property-id uint))
    (let ((property (unwrap! (get-property property-id) err-not-found)))
        (asserts! (is-eq tx-sender (get owner property)) err-unauthorized)
        (asserts! (is-none (get-active-rental-for-property property-id)) err-rental-active)
        (map-set properties property-id
            (merge property {is-listed: (not (get is-listed property))})
        )
        (ok true)
    )
)

;; Update property price
(define-public (update-price (property-id uint) (new-price uint))
    (let ((property (unwrap! (get-property property-id) err-not-found)))
        (asserts! (is-eq tx-sender (get owner property)) err-unauthorized)
        (asserts! (> new-price u0) err-invalid-price)
        (map-set properties property-id
            (merge property {price-per-day: new-price})
        )
        (ok true)
    )
)

;; Rent a property
(define-public (rent-property (property-id uint) (duration-blocks uint))
    (let (
        (property (unwrap! (get-property property-id) err-not-found))
        (rental-id (+ (var-get rental-counter) u1))
        (days (/ duration-blocks u144))
        (total-cost (* (get price-per-day property) days))
        (deposit (/ total-cost u10)) ;; 10% deposit
        (total-payment (+ total-cost deposit))
    )
        (asserts! (get is-listed property) err-not-available)
        (asserts! (is-none (get-active-rental-for-property property-id)) err-already-rented)
        (asserts! (> duration-blocks u0) err-invalid-duration)
        (asserts! (not (is-eq tx-sender (get owner property))) err-unauthorized)
        
        ;; Transfer payment to contract
        (try! (stx-transfer? total-payment tx-sender (as-contract tx-sender)))
        
        ;; Create rental record
        (map-set rentals rental-id
            {
                property-id: property-id,
                renter: tx-sender,
                start-block: block-height,
                end-block: (+ block-height duration-blocks),
                total-price: total-cost,
                is-active: true,
                deposit: deposit
            }
        )
        
        ;; Mark property as rented
        (map-set property-active-rental property-id rental-id)
        
        ;; Update property rental count
        (map-set properties property-id
            (merge property {total-rentals: (+ (get total-rentals property) u1)})
        )
        
        (var-set rental-counter rental-id)
        (ok rental-id)
    )
)

;; Complete rental and release payment
(define-public (complete-rental (rental-id uint))
    (let (
        (rental (unwrap! (get-rental rental-id) err-not-found))
        (property (unwrap! (get-property (get property-id rental)) err-not-found))
        (platform-fee (/ (* (get total-price rental) (var-get platform-fee-percentage)) u100))
        (owner-payment (- (get total-price rental) platform-fee))
        (total-refund (+ owner-payment (get deposit rental)))
    )
        (asserts! (get is-active rental) err-not-available)
        (asserts! (>= block-height (get end-block rental)) err-rental-active)
        
        ;; Transfer payment to property owner
        (try! (as-contract (stx-transfer? total-refund tx-sender (get owner property))))
        
        ;; Mark rental as complete
        (map-set rentals rental-id (merge rental {is-active: false}))
        (map-delete property-active-rental (get property-id rental))
        
        (ok true)
    )
)

;; Early termination by renter (forfeit deposit)
(define-public (terminate-rental (rental-id uint))
    (let (
        (rental (unwrap! (get-rental rental-id) err-not-found))
        (property (unwrap! (get-property (get property-id rental)) err-not-found))
        (refund (/ (get total-price rental) u2)) ;; 50% refund
    )
        (asserts! (is-eq tx-sender (get renter rental)) err-unauthorized)
        (asserts! (get is-active rental) err-not-available)
        (asserts! (< block-height (get end-block rental)) err-rental-expired)
        
        ;; Partial refund to renter
        (try! (as-contract (stx-transfer? refund tx-sender (get renter rental))))
        
        ;; Payment to owner (deposit + remaining)
        (try! (as-contract (stx-transfer? 
            (- (+ (get total-price rental) (get deposit rental)) refund) 
            tx-sender 
            (get owner property)
        )))
        
        ;; Mark rental as complete
        (map-set rentals rental-id (merge rental {is-active: false}))
        (map-delete property-active-rental (get property-id rental))
        
        (ok true)
    )
)

;; Submit review
(define-public (submit-review (property-id uint) (rating uint) (comment (string-ascii 500)))
    (let ((property (unwrap! (get-property property-id) err-not-found)))
        (asserts! (<= rating u5) err-invalid-price)
        (asserts! (>= rating u1) err-invalid-price)
        
        (map-set reviews {property-id: property-id, renter: tx-sender}
            {rating: rating, comment: comment, block-height: block-height}
        )
        
        (map-set properties property-id
            (merge property {
                rating-sum: (+ (get rating-sum property) rating),
                rating-count: (+ (get rating-count property) u1)
            })
        )
        (ok true)
    )
)

;; Admin: Update platform fee
(define-public (set-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u20) err-invalid-price) ;; Max 20% fee
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)

;; Admin: Withdraw platform fees
(define-public (withdraw-fees (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        (ok true)
    )
)