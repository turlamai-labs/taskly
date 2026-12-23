#lang racket/base
;; Host-owned activation boundary. No browser-supplied paths.
;; One manager owns one active session.
(require racket/file racket/path "planning-session.rkt" "planning-wire.rkt" "errors.rkt"
         "planning-selection-file.rkt" "planning-snapshot-file.rkt"
         "planning-lease.rkt" "planning-startup.rkt")
(provide make-planning-manager planning-manager-state
         planning-manager-activate! planning-manager-restore! planning-manager-close! planning-manager-dispatch!
         planning-manager-export-snapshot! planning-manager-prepare-copy!
         planning-manager-select! planning-manager-prepare-new!
         planning-manager-startup!
         (struct-out planning-selection)
         (struct-out planning-startup-outcome))

(struct planning-selection (path generation) #:transparent)
;; Host-neutral, path-free outcome for the future production coordinator.
(struct planning-startup-outcome (mode generation) #:transparent)
(struct manager (lock session path identity generation selection-file lease-root) #:mutable)
(define (make-planning-manager #:selection-file [file #f] #:lease-root [root #f])
  ;; The trusted host must choose the same private local root as other
  ;; participants. The existing callers remain opt-out by default.
  (manager (make-semaphore 1) #f #f #f 0
           (and file (path->complete-path file))
           (and root (path->complete-path root))))
(define (fail msg) (raise-taskly 'validation 2 msg))
(define (selection m) (planning-selection (manager-path m) (manager-generation m)))
(define (locked m proc) (call-with-semaphore (manager-lock m) proc))
(define (planning-manager-state m)
  (locked m (lambda () (selection m))))

;; Caller holds manager lock. Persistence is the commit point: a failed
;; open or selection write closes only the candidate and leaves the old
;; selection/generation available. After publication, retire the old session.
(define (activate-locked! m path #:restore? [restore? #f])
  (define target (path->complete-path path))
  (unless (file-exists? target) (fail "Planning candidate does not exist."))
  (define identity (file-or-directory-identity target))
  (cond
    [(and (manager-session m) (equal? identity (manager-identity m)))
     (selection m)]
    [else
     (define next (open-planning-session target #:lease-root (manager-lease-root m)))
     (with-handlers ([exn:fail?
                      (lambda (e)
                        (close-planning-session! next)
                        (raise e))])
       (when (manager-selection-file m)
         (if restore?
             ;; Startup is not a selection change. Validate that the
             ;; observed choice still matches, but never rewrite it.
             (unless (equal? (read-planning-selection (manager-selection-file m)) target)
               (fail "Planning selection changed during restore."))
             (write-planning-selection! (manager-selection-file m) target))))
     (define previous (manager-session m))
     (set-manager-session! m next)
     (set-manager-path! m target)
     (set-manager-identity! m identity)
     (set-manager-generation! m (add1 (manager-generation m)))
     ;; The selection is already committed. Do not report a failed switch
     ;; or roll back a published path if retiring the old connection fails.
     (when previous
       (with-handlers ([exn:fail? (lambda (_) (log-error "Could not retire previous planning session after activation."))])
         (close-planning-session! previous)))
     (selection m)]))

(define (planning-manager-activate! m path)
  (locked m (lambda () (activate-locked! m path))))

(define (planning-manager-restore! m)
  (locked m
    (lambda ()
      (when (manager-session m) (fail "Planning manager is already active."))
      (unless (manager-selection-file m) (fail "No planning selection file configured."))
      (define path (read-planning-selection (manager-selection-file m)))
      (if path (activate-locked! m path #:restore? #t) (selection m)))))

;; Distinguish a present path from a successfully bound session. Discover
;; and attempt restore under the same manager lock. No other database
;; is opened here and no new database is created on any recovery outcome.
(define (planning-manager-startup! m)
  (locked m
    (lambda ()
      (define (outcome mode)
        (planning-startup-outcome mode (manager-generation m)))
      (unless (manager-selection-file m)
        (fail "No planning selection file configured."))
      (cond
        [(manager-session m) (outcome 'active)]
        [else
         (define discovered
           (discover-planning-startup (manager-selection-file m)))
         (case (planning-startup-mode discovered)
           [(selection-present)
            (with-handlers ([exn:fail? (lambda (_) (outcome 'selection-unavailable))])
              (activate-locked! m (planning-startup-path discovered) #:restore? #t)
              (outcome 'active))]
           [else (outcome (planning-startup-mode discovered))])]))))

(define (planning-manager-close! m)
  (locked m
    (lambda ()
      (when (manager-session m)
        (close-planning-session! (manager-session m))
        (set-manager-session! m #f)
        (set-manager-path! m #f)
        (set-manager-identity! m #f)
        (set-manager-generation! m (add1 (manager-generation m))))
      (selection m))))

(define (planning-manager-dispatch! m generation method args)
  ;; Do not release the lock between validation and the wire call.
  ;; Even compound wire operations (create then read) are isolated from
  ;; a database switch. Never pass the raw session to the host.
  (locked m
    (lambda ()
      (require-generation! m generation)
      (planning-rpc/json (manager-session m) method args))))

(define (check-generation! m generation)
  (unless (and (exact-nonnegative-integer? generation)
               (= generation (manager-generation m)))
    (fail "Stale planning database generation.")))
(define (require-generation! m generation)
  (check-generation! m generation)
  (unless (manager-session m) (fail "No active planning database.")))

;; Native selection may repair an empty or missing selection. #f only
;; checks the generation before opening the picker.
(define (planning-manager-select! m generation [target #f])
  (locked m
    (lambda ()
      (check-generation! m generation)
      (if target (activate-locked! m target) (selection m)))))

;; Trusted host-only operation. #f is the pre-dialog check, not an
;; export. Revalidate after the picker returns under the same lock used
;; by dispatch and activation; a delayed picker cannot export a new DB.
(define (planning-manager-export-snapshot! m generation [target #f])
  (locked m
    (lambda ()
      (require-generation! m generation)
      (if target
          (planning-export-snapshot! (manager-session m) target)
          #t))))

;; Native-host-only: prepare an independent verified copy, never select
;; it automatically. `recover` copies a snapshot; `upgrade` converts a
;; database written by Taskly 0.1–0.3. Both paths originate from the
;; trusted host picker.
(define (planning-manager-prepare-copy! m generation kind source target)
  (locked m
    (lambda ()
      (check-generation! m generation)
      (when (and (manager-session m) (file-exists? source)
                 (equal? (file-or-directory-identity source) (manager-identity m)))
        (fail "Close the source database before preparing a copy."))
      (define operation
        (case kind
          [(recover) recover-planning-snapshot!]
          [(upgrade) prepare-upgraded-copy!]
          [else (fail "Unknown planning copy operation.")]))
      ;; Copy operations read an existing source outside the active
      ;; session. Keep the source lease until staged publication and
      ;; verification finish. Destination publication remains no-replace.
      (define root (manager-lease-root m))
      (if root
          (let ([held (acquire-planning-lease! source root)])
            (dynamic-wind void
                          (lambda () (operation source target))
                          (lambda () (release-planning-lease! held))))
          (operation source target)))))

;; Trusted host-only first-run preparation. Recheck after a native save
;; picker; generation 0 is valid before the first active database.
;; Preparation never writes selection metadata or binds the new file.
(define (planning-manager-prepare-new! m generation target)
  (locked m
    (lambda ()
      (check-generation! m generation)
      (prepare-empty-database! target))))
