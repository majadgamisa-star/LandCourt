;; LandCourt DAO - Blockchain Land Dispute Resolution System
;; A decentralized autonomous organization for transparent land dispute arbitration

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-insufficient-stake (err u105))
(define-constant err-voting-closed (err u106))
(define-constant err-already-voted (err u107))
(define-constant err-invalid-vote (err u108))
(define-constant err-dispute-active (err u109))
(define-constant err-invalid-evidence (err u110))

;; Minimum stake required to become an arbiter (in microSTX)
(define-constant min-arbiter-stake u1000000) ;; 1 STX

;; Voting period in blocks
(define-constant voting-period u1440) ;; ~24 hours assuming 1 minute blocks

;; Data Variables
(define-data-var next-dispute-id uint u1)
(define-data-var next-arbiter-id uint u1)
(define-data-var dao-treasury uint u0)
(define-data-var total-arbiters uint u0)
(define-data-var dispute-fee uint u100000) ;; 0.1 STX to file a dispute

;; Data Maps

;; Land Registry - tracks land ownership and basic information
(define-map land-registry
  { land-id: (string-ascii 64) }
  {
    owner: principal,
    description: (string-ascii 256),
    location: (string-ascii 128),
    size-acres: uint,
    registered-at: uint,
    status: (string-ascii 32) ;; "active", "disputed", "transferred"
  }
)

;; Dispute Records
(define-map disputes
  { dispute-id: uint }
  {
    land-id: (string-ascii 64),
    plaintiff: principal,
    defendant: principal,
    dispute-type: (string-ascii 64), ;; "ownership", "boundary", "easement", "inheritance"
    description: (string-ascii 512),
    evidence-hash: (string-ascii 64),
    status: (string-ascii 32), ;; "open", "voting", "resolved", "appealed"
    created-at: uint,
    voting-deadline: uint,
    resolution: (optional (string-ascii 256)),
    winner: (optional principal),
    stake-amount: uint
  }
)

;; Arbiter Registry
(define-map arbiters
  { arbiter-id: uint }
  {
    address: principal,
    stake: uint,
    reputation-score: uint,
    cases-resolved: uint,
    active: bool,
    joined-at: uint,
    specialization: (string-ascii 64)
  }
)

;; Arbiter lookup by principal
(define-map arbiter-by-address
  { address: principal }
  { arbiter-id: uint }
)

;; Voting records for disputes
(define-map dispute-votes
  { dispute-id: uint, arbiter: principal }
  {
    vote: (string-ascii 32), ;; "plaintiff", "defendant", "dismiss"
    reasoning: (string-ascii 256),
    voted-at: uint
  }
)

;; Vote tallies for each dispute
(define-map vote-tallies
  { dispute-id: uint }
  {
    plaintiff-votes: uint,
    defendant-votes: uint,
    dismiss-votes: uint,
    total-votes: uint
  }
)

;; Evidence submissions
(define-map evidence-submissions
  { dispute-id: uint, submitter: principal, evidence-id: uint }
  {
    evidence-type: (string-ascii 64),
    description: (string-ascii 256),
    hash: (string-ascii 64),
    submitted-at: uint,
    verified: bool
  }
)

;; Public Functions

;; Register new land parcel
(define-public (register-land (land-id (string-ascii 64)) (description (string-ascii 256)) 
                            (location (string-ascii 128)) (size-acres uint))
  (let (
    (existing-land (map-get? land-registry { land-id: land-id }))
  )
    (asserts! (is-none existing-land) err-already-exists)
    (map-set land-registry
      { land-id: land-id }
      {
        owner: tx-sender,
        description: description,
        location: location,
        size-acres: size-acres,
        registered-at: stacks-block-height,
        status: "active"
      }
    )
    (ok true)
  )
)

;; Transfer land ownership (when no disputes)
(define-public (transfer-land (land-id (string-ascii 64)) (new-owner principal))
  (let (
    (land-info (unwrap! (map-get? land-registry { land-id: land-id }) err-not-found))
  )
    (asserts! (is-eq (get owner land-info) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status land-info) "active") err-dispute-active)
    (map-set land-registry
      { land-id: land-id }
      (merge land-info { owner: new-owner, status: "transferred" })
    )
    (ok true)
  )
)

;; File a land dispute
(define-public (file-dispute (land-id (string-ascii 64)) (defendant principal) 
                           (dispute-type (string-ascii 64)) (description (string-ascii 512))
                           (evidence-hash (string-ascii 64)))
  (let (
    (dispute-id (var-get next-dispute-id))
    (land-info (unwrap! (map-get? land-registry { land-id: land-id }) err-not-found))
    (fee (var-get dispute-fee))
  )
    ;; Charge dispute filing fee
    (try! (stx-transfer? fee tx-sender (as-contract tx-sender)))
    (var-set dao-treasury (+ (var-get dao-treasury) fee))
    
    ;; Update land status to disputed
    (map-set land-registry
      { land-id: land-id }
      (merge land-info { status: "disputed" })
    )
    
    ;; Create dispute record
    (map-set disputes
      { dispute-id: dispute-id }
      {
        land-id: land-id,
        plaintiff: tx-sender,
        defendant: defendant,
        dispute-type: dispute-type,
        description: description,
        evidence-hash: evidence-hash,
        status: "open",
        created-at: stacks-block-height,
        voting-deadline: (+ stacks-block-height voting-period),
        resolution: none,
        winner: none,
        stake-amount: fee
      }
    )
    
    ;; Initialize vote tally
    (map-set vote-tallies
      { dispute-id: dispute-id }
      {
        plaintiff-votes: u0,
        defendant-votes: u0,
        dismiss-votes: u0,
        total-votes: u0
      }
    )
    
    (var-set next-dispute-id (+ dispute-id u1))
    (ok dispute-id)
  )
)

;; Join as arbiter by staking STX
(define-public (join-as-arbiter (specialization (string-ascii 64)))
  (let (
    (arbiter-id (var-get next-arbiter-id))
    (existing-arbiter (map-get? arbiter-by-address { address: tx-sender }))
  )
    (asserts! (is-none existing-arbiter) err-already-exists)
    
    ;; Stake the minimum required amount
    (try! (stx-transfer? min-arbiter-stake tx-sender (as-contract tx-sender)))
    
    ;; Add to treasury
    (var-set dao-treasury (+ (var-get dao-treasury) min-arbiter-stake))
    
    ;; Register arbiter
    (map-set arbiters
      { arbiter-id: arbiter-id }
      {
        address: tx-sender,
        stake: min-arbiter-stake,
        reputation-score: u100, ;; Starting reputation
        cases-resolved: u0,
        active: true,
        joined-at: stacks-block-height,
        specialization: specialization
      }
    )
    
    ;; Create address lookup
    (map-set arbiter-by-address
      { address: tx-sender }
      { arbiter-id: arbiter-id }
    )
    
    (var-set next-arbiter-id (+ arbiter-id u1))
    (var-set total-arbiters (+ (var-get total-arbiters) u1))
    (ok arbiter-id)
  )
)

;; Submit vote on a dispute (only arbiters)
(define-public (vote-on-dispute (dispute-id uint) (vote (string-ascii 32)) (reasoning (string-ascii 256)))
  (let (
    (dispute-info (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
    (arbiter-lookup (unwrap! (map-get? arbiter-by-address { address: tx-sender }) err-unauthorized))
    (arbiter-info (unwrap! (map-get? arbiters { arbiter-id: (get arbiter-id arbiter-lookup) }) err-not-found))
    (existing-vote (map-get? dispute-votes { dispute-id: dispute-id, arbiter: tx-sender }))
    (current-tally (unwrap! (map-get? vote-tallies { dispute-id: dispute-id }) err-not-found))
  )
    ;; Validate arbiter is active
    (asserts! (get active arbiter-info) err-unauthorized)
    
    ;; Check dispute is in voting phase
    (asserts! (is-eq (get status dispute-info) "open") err-voting-closed)
    
    ;; Check voting deadline
    (asserts! (< stacks-block-height (get voting-deadline dispute-info)) err-voting-closed)
    
    ;; Check arbiter hasn't voted yet
    (asserts! (is-none existing-vote) err-already-voted)
    
    ;; Validate vote option
    (asserts! (or (is-eq vote "plaintiff") (or (is-eq vote "defendant") (is-eq vote "dismiss"))) err-invalid-vote)
    
    ;; Record vote
    (map-set dispute-votes
      { dispute-id: dispute-id, arbiter: tx-sender }
      {
        vote: vote,
        reasoning: reasoning,
        voted-at: stacks-block-height
      }
    )
    
    ;; Update vote tally
    (let (
      (new-tally
        (if (is-eq vote "plaintiff")
          (merge current-tally { plaintiff-votes: (+ (get plaintiff-votes current-tally) u1) })
          (if (is-eq vote "defendant")
            (merge current-tally { defendant-votes: (+ (get defendant-votes current-tally) u1) })
            (merge current-tally { dismiss-votes: (+ (get dismiss-votes current-tally) u1) })
          )
        )
      )
    )
      (map-set vote-tallies
        { dispute-id: dispute-id }
        (merge new-tally { total-votes: (+ (get total-votes new-tally) u1) })
      )
    )
    (ok true)
  )
)

;; Resolve dispute based on votes (can be called by anyone after voting period)
(define-public (resolve-dispute (dispute-id uint))
  (let (
    (dispute-info (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
    (vote-tally (unwrap! (map-get? vote-tallies { dispute-id: dispute-id }) err-not-found))
    (plaintiff-votes (get plaintiff-votes vote-tally))
    (defendant-votes (get defendant-votes vote-tally))
    (dismiss-votes (get dismiss-votes vote-tally))
    (land-info (unwrap! (map-get? land-registry { land-id: (get land-id dispute-info) }) err-not-found))
  )
    ;; Check dispute is still open
    (asserts! (is-eq (get status dispute-info) "open") err-invalid-status)
    
    ;; Check voting deadline has passed
    (asserts! (>= stacks-block-height (get voting-deadline dispute-info)) err-voting-closed)
    
    ;; Determine winner based on majority vote
    (let (
      (winner 
        (if (> plaintiff-votes defendant-votes)
          (if (> plaintiff-votes dismiss-votes)
            (some (get plaintiff dispute-info))
            none)
          (if (> defendant-votes dismiss-votes)
            (some (get defendant dispute-info))
            none)))
      (resolution-text
        (if (> plaintiff-votes defendant-votes)
          (if (> plaintiff-votes dismiss-votes)
            "Dispute resolved in favor of plaintiff"
            "Dispute dismissed by arbiter majority")
          (if (> defendant-votes dismiss-votes)
            "Dispute resolved in favor of defendant" 
            "Dispute dismissed by arbiter majority")))
    )
      ;; Update dispute status
      (map-set disputes
        { dispute-id: dispute-id }
        (merge dispute-info {
          status: "resolved",
          resolution: (some resolution-text),
          winner: winner
        })
      )
      
      ;; Update land ownership if there's a winner
      (match winner
        winning-party
          (map-set land-registry
            { land-id: (get land-id dispute-info) }
            (merge land-info { owner: winning-party, status: "active" })
          )
        ;; If dismissed, restore original status
        (map-set land-registry
          { land-id: (get land-id dispute-info) }
          (merge land-info { status: "active" })
        )
      )
      
      (ok true)
    )
  )
)

;; Submit evidence for a dispute
(define-public (submit-evidence (dispute-id uint) (evidence-type (string-ascii 64)) 
                              (description (string-ascii 256)) (hash (string-ascii 64)))
  (let (
    (dispute-info (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
    (evidence-id stacks-block-height) ;; Simple evidence ID using block height
  )
    ;; Only plaintiff or defendant can submit evidence
    (asserts! (or (is-eq tx-sender (get plaintiff dispute-info)) 
                  (is-eq tx-sender (get defendant dispute-info))) err-unauthorized)
    
    ;; Dispute must be open
    (asserts! (is-eq (get status dispute-info) "open") err-invalid-status)
    
    (map-set evidence-submissions
      { dispute-id: dispute-id, submitter: tx-sender, evidence-id: evidence-id }
      {
        evidence-type: evidence-type,
        description: description,
        hash: hash,
        submitted-at: stacks-block-height,
        verified: false
      }
    )
    (ok evidence-id)
  )
)

;; Withdraw arbiter stake (only if no active disputes)
(define-public (withdraw-arbiter-stake)
  (let (
    (arbiter-lookup (unwrap! (map-get? arbiter-by-address { address: tx-sender }) err-not-found))
    (arbiter-info (unwrap! (map-get? arbiters { arbiter-id: (get arbiter-id arbiter-lookup) }) err-not-found))
  )
    (asserts! (get active arbiter-info) err-invalid-status)
    
    ;; Deactivate arbiter
    (map-set arbiters
      { arbiter-id: (get arbiter-id arbiter-lookup) }
      (merge arbiter-info { active: false })
    )
    
    ;; Return stake
    (try! (as-contract (stx-transfer? (get stake arbiter-info) tx-sender tx-sender)))
    
    ;; Update treasury
    (var-set dao-treasury (- (var-get dao-treasury) (get stake arbiter-info)))
    (var-set total-arbiters (- (var-get total-arbiters) u1))
    
    (ok true)
  )
)

;; Read-only functions

;; Get land information
(define-read-only (get-land-info (land-id (string-ascii 64)))
  (map-get? land-registry { land-id: land-id })
)

;; Get dispute information
(define-read-only (get-dispute-info (dispute-id uint))
  (map-get? disputes { dispute-id: dispute-id })
)

;; Get arbiter information
(define-read-only (get-arbiter-info (arbiter-id uint))
  (map-get? arbiters { arbiter-id: arbiter-id })
)

;; Get vote tally for dispute
(define-read-only (get-vote-tally (dispute-id uint))
  (map-get? vote-tallies { dispute-id: dispute-id })
)

;; Get DAO treasury balance
(define-read-only (get-dao-treasury)
  (var-get dao-treasury)
)

;; Get total number of arbiters
(define-read-only (get-total-arbiters)
  (var-get total-arbiters)
)

;; Get current dispute fee
(define-read-only (get-dispute-fee)
  (var-get dispute-fee)
)

;; Get next dispute ID
(define-read-only (get-next-dispute-id)
  (var-get next-dispute-id)
)

;; Check if address is an active arbiter
(define-read-only (is-active-arbiter (address principal))
  (match (map-get? arbiter-by-address { address: address })
    arbiter-lookup
      (match (map-get? arbiters { arbiter-id: (get arbiter-id arbiter-lookup) })
        arbiter-info (get active arbiter-info)
        false
      )
    false
  )
)

;; Admin functions (contract owner only)

;; Update dispute fee
(define-public (set-dispute-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set dispute-fee new-fee)
    (ok true)
  )
)

;; title: land-court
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

