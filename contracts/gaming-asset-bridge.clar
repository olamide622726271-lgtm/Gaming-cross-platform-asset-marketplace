;; Gaming Cross-Platform Asset Bridge
;; Enables trading of in-game assets across multiple games with NFT standard

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-price (err u103))
(define-constant err-asset-listed (err u104))
(define-constant err-not-listed (err u105))
(define-constant err-insufficient-funds (err u106))
(define-constant err-self-transfer (err u107))
(define-constant err-invalid-royalty (err u108))
(define-constant err-game-not-registered (err u109))

;; Rarity levels
(define-constant rarity-common u1)
(define-constant rarity-uncommon u2)
(define-constant rarity-rare u3)
(define-constant rarity-epic u4)
(define-constant rarity-legendary u5)
(define-constant rarity-mythic u6)

;; Data Variables
(define-data-var asset-counter uint u0)
(define-data-var listing-counter uint u0)
(define-data-var marketplace-fee-percentage uint u250) ;; 2.5%

;; Data Maps

;; Game registry
(define-map games
    (string-ascii 64)
    {
        developer: principal,
        active: bool,
        royalty-percentage: uint,
        total-assets: uint,
        registered-at: uint
    }
)

;; NFT Assets
(define-map assets
    uint
    {
        owner: principal,
        game-id: (string-ascii 64),
        asset-type: (string-ascii 32),
        name: (string-ascii 128),
        rarity: uint,
        metadata-uri: (string-ascii 256),
        attributes: (string-ascii 512),
        minted-at: uint,
        transferable: bool
    }
)

;; Marketplace listings
(define-map listings
    uint
    {
        asset-id: uint,
        seller: principal,
        price: uint,
        active: bool,
        listed-at: uint
    }
)

;; Offers/Bids
(define-map offers
    {asset-id: uint, bidder: principal}
    {
        amount: uint,
        expires-at: uint,
        active: bool
    }
)

;; Trading history
(define-map trade-history
    uint
    {
        asset-id: uint,
        from: principal,
        to: principal,
        price: uint,
        timestamp: uint
    }
)

;; Owner asset lookup
(define-map owner-assets
    principal
    (list 100 uint)
)

;; Game asset lookup
(define-map game-assets
    (string-ascii 64)
    (list 200 uint)
)

;; Trade counter for history
(define-data-var trade-counter uint u0)

;; Read-only functions

(define-read-only (get-asset (asset-id uint))
    (map-get? assets asset-id)
)

(define-read-only (get-game (game-id (string-ascii 64)))
    (map-get? games game-id)
)

(define-read-only (get-listing (listing-id uint))
    (map-get? listings listing-id)
)

(define-read-only (get-offer (asset-id uint) (bidder principal))
    (map-get? offers {asset-id: asset-id, bidder: bidder})
)

(define-read-only (get-owner-assets (owner principal))
    (default-to (list) (map-get? owner-assets owner))
)

(define-read-only (get-game-assets (game-id (string-ascii 64)))
    (default-to (list) (map-get? game-assets game-id))
)

(define-read-only (get-trade-history (trade-id uint))
    (map-get? trade-history trade-id)
)

(define-read-only (calculate-fees (price uint) (game-id (string-ascii 64)))
    (let
        (
            (game (unwrap! (map-get? games game-id) (err err-game-not-registered)))
            (marketplace-fee (/ (* price (var-get marketplace-fee-percentage)) u10000))
            (royalty-fee (/ (* price (get royalty-percentage game)) u10000))
            (seller-amount (- (- price marketplace-fee) royalty-fee))
        )
        (ok {
            marketplace-fee: marketplace-fee,
            royalty-fee: royalty-fee,
            seller-amount: seller-amount
        })
    )
)

;; Public functions

;; Register a game
(define-public (register-game
    (game-id (string-ascii 64))
    (developer principal)
    (royalty-percentage uint)
)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= royalty-percentage u1000) err-invalid-royalty) ;; Max 10%
        
        (map-set games game-id {
            developer: developer,
            active: true,
            royalty-percentage: royalty-percentage,
            total-assets: u0,
            registered-at: stacks-block-height
        })
        (ok true)
    )
)

;; Mint a new gaming asset NFT
(define-public (mint-asset
    (game-id (string-ascii 64))
    (asset-type (string-ascii 32))
    (name (string-ascii 128))
    (rarity uint)
    (metadata-uri (string-ascii 256))
    (attributes (string-ascii 512))
    (recipient principal)
)
    (let
        (
            (asset-id (+ (var-get asset-counter) u1))
            (game (unwrap! (map-get? games game-id) err-game-not-registered))
        )
        (asserts! (or (is-eq tx-sender (get developer game)) 
                      (is-eq tx-sender contract-owner)) err-unauthorized)
        (asserts! (get active game) err-game-not-registered)
        (asserts! (and (>= rarity rarity-common) (<= rarity rarity-mythic)) err-not-found)
        
        ;; Create asset
        (map-set assets asset-id {
            owner: recipient,
            game-id: game-id,
            asset-type: asset-type,
            name: name,
            rarity: rarity,
            metadata-uri: metadata-uri,
            attributes: attributes,
            minted-at: stacks-block-height,
            transferable: true
        })
        
        ;; Update counters and lookups
        (var-set asset-counter asset-id)
        (map-set games game-id (merge game {total-assets: (+ (get total-assets game) u1)}))
        (map-set owner-assets recipient 
            (unwrap! (as-max-len? (append (get-owner-assets recipient) asset-id) u100) err-not-found))
        (map-set game-assets game-id 
            (unwrap! (as-max-len? (append (get-game-assets game-id) asset-id) u200) err-not-found))
        
        (ok asset-id)
    )
)

;; Transfer asset
(define-public (transfer-asset (asset-id uint) (recipient principal))
    (let
        (
            (asset (unwrap! (map-get? assets asset-id) err-not-found))
            (current-owner-assets (get-owner-assets (get owner asset)))
            (new-owner-assets (get-owner-assets recipient))
        )
        (asserts! (is-eq tx-sender (get owner asset)) err-unauthorized)
        (asserts! (not (is-eq tx-sender recipient)) err-self-transfer)
        (asserts! (get transferable asset) err-unauthorized)
        
        ;; Update asset owner
        (map-set assets asset-id (merge asset {owner: recipient}))
        
        ;; Update owner lookups
        (map-set owner-assets recipient 
            (unwrap! (as-max-len? (append new-owner-assets asset-id) u100) err-not-found))
        
        (ok true)
    )
)

;; List asset for sale
(define-public (list-asset (asset-id uint) (price uint))
    (let
        (
            (asset (unwrap! (map-get? assets asset-id) err-not-found))
            (listing-id (+ (var-get listing-counter) u1))
        )
        (asserts! (is-eq tx-sender (get owner asset)) err-unauthorized)
        (asserts! (> price u0) err-invalid-price)
        (asserts! (get transferable asset) err-unauthorized)
        
        (map-set listings listing-id {
            asset-id: asset-id,
            seller: tx-sender,
            price: price,
            active: true,
            listed-at: stacks-block-height
        })
        
        (var-set listing-counter listing-id)
        (ok listing-id)
    )
)

;; Unlist asset
(define-public (unlist-asset (listing-id uint))
    (let
        (
            (listing (unwrap! (map-get? listings listing-id) err-not-found))
        )
        (asserts! (is-eq tx-sender (get seller listing)) err-unauthorized)
        (asserts! (get active listing) err-not-listed)
        
        (map-set listings listing-id (merge listing {active: false}))
        (ok true)
    )
)

;; Buy listed asset
(define-public (buy-asset (listing-id uint))
    (let
        (
            (listing (unwrap! (map-get? listings listing-id) err-not-listed))
            (asset (unwrap! (map-get? assets (get asset-id listing)) err-not-found))
            (game (unwrap! (map-get? games (get game-id asset)) err-game-not-registered))
            (fees (unwrap! (calculate-fees (get price listing) (get game-id asset)) err-not-found))
            (trade-id (+ (var-get trade-counter) u1))
        )
        (asserts! (get active listing) err-not-listed)
        (asserts! (not (is-eq tx-sender (get seller listing))) err-self-transfer)
        
        ;; Transfer payment
        (try! (stx-transfer? (get marketplace-fee fees) tx-sender contract-owner))
        (try! (stx-transfer? (get royalty-fee fees) tx-sender (get developer game)))
        (try! (stx-transfer? (get seller-amount fees) tx-sender (get seller listing)))
        
        ;; Transfer asset ownership
        (map-set assets (get asset-id listing) (merge asset {owner: tx-sender}))
        
        ;; Update listing
        (map-set listings listing-id (merge listing {active: false}))
        
        ;; Record trade history
        (map-set trade-history trade-id {
            asset-id: (get asset-id listing),
            from: (get seller listing),
            to: tx-sender,
            price: (get price listing),
            timestamp: stacks-block-height
        })
        (var-set trade-counter trade-id)
        
        ;; Update owner assets
        (map-set owner-assets tx-sender 
            (unwrap! (as-max-len? (append (get-owner-assets tx-sender) (get asset-id listing)) u100) err-not-found))
        
        (ok trade-id)
    )
)

;; Make an offer on an asset
(define-public (make-offer
    (asset-id uint)
    (amount uint)
    (expires-at uint)
)
    (let
        (
            (asset (unwrap! (map-get? assets asset-id) err-not-found))
        )
        (asserts! (not (is-eq tx-sender (get owner asset))) err-self-transfer)
        (asserts! (> amount u0) err-invalid-price)
        (asserts! (> expires-at stacks-block-height) err-not-found)
        
        (map-set offers {asset-id: asset-id, bidder: tx-sender} {
            amount: amount,
            expires-at: expires-at,
            active: true
        })
        
        (ok true)
    )
)

;; Accept an offer
(define-public (accept-offer (asset-id uint) (bidder principal))
    (let
        (
            (asset (unwrap! (map-get? assets asset-id) err-not-found))
            (offer (unwrap! (map-get? offers {asset-id: asset-id, bidder: bidder}) err-not-found))
            (game (unwrap! (map-get? games (get game-id asset)) err-game-not-registered))
            (fees (unwrap! (calculate-fees (get amount offer) (get game-id asset)) err-not-found))
            (trade-id (+ (var-get trade-counter) u1))
        )
        (asserts! (is-eq tx-sender (get owner asset)) err-unauthorized)
        (asserts! (get active offer) err-not-found)
        (asserts! (<= stacks-block-height (get expires-at offer)) err-not-found)
        
        ;; Transfer payment
        (try! (stx-transfer? (get marketplace-fee fees) bidder contract-owner))
        (try! (stx-transfer? (get royalty-fee fees) bidder (get developer game)))
        (try! (stx-transfer? (get seller-amount fees) bidder tx-sender))
        
        ;; Transfer asset
        (map-set assets asset-id (merge asset {owner: bidder}))
        
        ;; Deactivate offer
        (map-set offers {asset-id: asset-id, bidder: bidder} (merge offer {active: false}))
        
        ;; Record trade
        (map-set trade-history trade-id {
            asset-id: asset-id,
            from: tx-sender,
            to: bidder,
            price: (get amount offer),
            timestamp: stacks-block-height
        })
        (var-set trade-counter trade-id)
        
        ;; Update owner assets
        (map-set owner-assets bidder 
            (unwrap! (as-max-len? (append (get-owner-assets bidder) asset-id) u100) err-not-found))
        
        (ok trade-id)
    )
)

;; Cancel offer
(define-public (cancel-offer (asset-id uint))
    (let
        (
            (offer (unwrap! (map-get? offers {asset-id: asset-id, bidder: tx-sender}) err-not-found))
        )
        (asserts! (get active offer) err-not-found)
        
        (map-set offers {asset-id: asset-id, bidder: tx-sender} (merge offer {active: false}))
        (ok true)
    )
)

;; Update marketplace fee (admin only)
(define-public (set-marketplace-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u500) err-invalid-royalty) ;; Max 5%
        (var-set marketplace-fee-percentage new-fee)
        (ok true)
    )
)

;; Toggle game active status
(define-public (toggle-game-status (game-id (string-ascii 64)))
    (let
        (
            (game (unwrap! (map-get? games game-id) err-game-not-registered))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set games game-id (merge game {active: (not (get active game))}))
        (ok true)
    )
)

;; title: gaming-asset-bridge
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

