#lang racket/base

;; JSON boundary and the persistent application-owned worker. Glaze
;; routes call these directly; there is no secondary wire protocol.

(require glaze/api      ; exn:fail:glaze:bad-param — message passes both carriers
         json
         racket/file
         racket/async-channel
         racket/match
         racket/string
         "../racket/taskly/config.rkt"
         "../racket/taskly/paths.rkt"
         "../racket/taskly/updater.rkt"
         "planning-candidate.rkt")

(provide get_setting set_setting app_info check_updates start_download update_state
         start-business-worker! product-worker? on-worker/param
         planning-candidate/json close-planning-candidate!
         planning-candidate-export! planning-candidate-prepare-copy!
         planning-candidate-select! planning-candidate-copy-check!
         planning-candidate-prepare-new!
         set-planning-change-handler!)

;; A persistent application-owned worker keeps SQLite connections and
;; updater threads outside the short-lived Glaze request custodians.
(define requests (make-async-channel))
(define worker-lock (make-semaphore 1))
(define worker (box #f))
(define worker-product-config (box #f))
(define (start-business-worker! #:product-config [product-config #f])
  (call-with-semaphore
   worker-lock
   (lambda ()
     (when (and (unbox worker)
                (not (equal? product-config (unbox worker-product-config))))
       (error 'taskly "Configuration cannot change within a worker lifetime."))
     (unless (unbox worker)
       ;; Freeze and validate configuration without opening a database.
       (candidate-enter-exclusive! candidate #:product-config product-config)
       (set-box! worker-product-config product-config)
       (set-box! worker
         (thread
          (lambda ()
            (let loop ()
              (match-define (list thunk reply) (async-channel-get requests))
              (with-handlers ([exn:fail? (lambda (e) (async-channel-put reply (cons 'error e)))])
                (async-channel-put reply (cons 'ok (thunk))))
              (loop)))))))))
(define (product-worker?) (and (unbox worker-product-config) #t))
(define (on-business-worker thunk)
  (unless (unbox worker) (error 'taskly "business worker not started"))
  (define reply (make-async-channel))
  (async-channel-put requests (list thunk reply))
  (match (async-channel-get reply)
    [(cons 'ok v) v]
    [(cons 'error e) (raise e)]))
;; Every worker failure reaches the page as a bad-param with the message.
(define (on-worker/param thunk)
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail? (lambda (e)
                                  (raise (exn:fail:glaze:bad-param
                                          (exn-message e) (current-continuation-marks))))])
       (thunk)))))

;; ---- host preferences ---------------------------------------------------

;; Keys and values are validated here so hosts can persist preferences
;; without each one re-implementing the config grammar.
(define allowed-settings
  '(("language" ("zh" "en"))
    ("theme" ("system" "light" "dark"))
    ("close-to-tray" ("0" "1"))
    ;; Host-declared install shape (Windows: msi vs portable zip; Linux:
    ;; appimage vs deb/rpm vs tarball) — the updater picks the download
    ;; flavor from it (UPDATE.md).
    ("install-flavor" ("zip" "msi" "appimage" "package" "tarball"))
    ;; UPDATE.md auto-check toggle: silent launch/4h checks skip when "0";
    ;; the manual Check for Updates… item always runs.
    ("auto-check-updates" ("0" "1"))))
(define integer-settings '("last-update-check"))
(define free-settings '("global-quick-add"))

(define (set_setting key value)
  (define normalized-key (string-downcase (string-trim key)))
  (unless (or (assoc normalized-key allowed-settings)
              (member normalized-key integer-settings)
              (member normalized-key free-settings))
    (error 'set_setting "unknown setting: ~a" normalized-key))
  (cond
    [(assoc normalized-key allowed-settings)
     (unless (member value (cadr (assoc normalized-key allowed-settings)))
       (error 'set_setting "invalid value for ~a: ~a" normalized-key value))]
    [(member normalized-key free-settings)
     (when (> (string-length value) 200)
       (error 'set_setting "invalid value for ~a: ~a" normalized-key value))]
    [else
     (define parsed (string->number (string-trim value)))
     (unless (and parsed (exact-integer? parsed))
       (error 'set_setting "invalid value for ~a: ~a" normalized-key value))])
  (define config (read-config))
  ;; read-config returns a mutable hash — hash-set! (not the
  ;; immutable-only hash-set) or every write would fail and hosts'
  ;; try?-swallowed RPC errors would silently drop preferences.
  (hash-set! config normalized-key (string-trim value))
  (write-config! config)
  ;; Unset keys read as the empty string so hosts parse a single shape.
  (config-ref config normalized-key ""))

;; Raw config read for host-side state. Unset keys read as "".
(define (get_setting key)
  (config-ref (read-config) (string-downcase (string-trim key)) ""))

;; Identity and data locations for the settings 关于 group (#157). Reads
;; only release constants and paths; touches no network and no database.
(define (app_info)
  (hasheq 'version app-version
          'platform (symbol->string (platform-symbol))
          'architecture (symbol->string (architecture-symbol))
          'configPath (path->string (config-file-path))))

;; ---- online update --------------------------------------------------------
;; The host verifies and downloads the signed artifact; installation and
;; the silent 4-hour throttle (last-update-check) stay with the page.
(define (check_updates)
  (with-handlers
      ([exn:fail?
        (lambda (e)
          (hasheq 'status "error" 'error (exn-message e) 'currentVersion app-version))])
    (define result (perform-check!))
    (define (opt key) (let ([v (hash-ref result key #f)]) (and v v)))
    (hasheq 'status (hash-ref result 'status "error")
            'error (opt 'message)
            'currentVersion (hash-ref result 'currentVersion app-version)
            'availableVersion (opt 'availableVersion)
            'build (opt 'build)
            'publishedAt (opt 'publishedAt)
            'installer (opt 'installer)
            'sizeBytes (opt 'sizeBytes))))

;; A second call while a transfer is active is the cancellation signal
;; used by the generated clients.
(define (start_download)
  (with-handlers
      ([exn:fail? (lambda (e) (set-update-error! (exn-message e)))])
    (if (download-running?)
        (cancel-download!)
        (start-download! (taskly-directory))))
  'null)

(define (update_state)
  (define s (update-state-snapshot))
  (hasheq 'phase (hash-ref s 'phase "idle")
          'percent (hash-ref s 'percent 0)
          'message (hash-ref s 'message #f)
          'downloadedPath (hash-ref s 'downloadedPath #f)
          'availableVersion (hash-ref s 'availableVersion #f)))

;; ---- planning ------------------------------------------------------------
(define candidate (make-planning-candidate))
;; This is an invalidation, not a data event. Only successful task
;; mutations publish it. Native delivery is best effort.
(define planning-change-handler (box void))
(define (set-planning-change-handler! handler)
  (unless (and (procedure? handler) (procedure-arity-includes? handler 0))
    (error 'planning "Expected zero-argument change handler."))
  (set-box! planning-change-handler handler))
(define planning-mutations
  '("create" "quick-capture" "save" "complete" "reopen" "focus"
    "create-project" "update-project" "delete-project" "reorder"
    "delete-with-undo" "undo-delete" "delete"))
(define (notify-planning-change!)
  (with-handlers ([exn:fail? (lambda (_) (log-error "Could not publish planning change."))])
    ((unbox planning-change-handler))))
(define (planning-candidate/json method args)
  (on-worker/param
   (lambda ()
     (define result (candidate-dispatch! candidate method args))
     (when (member method planning-mutations) (notify-planning-change!))
     result)))
(define (close-planning-candidate!)
  (when (unbox worker)
    (on-business-worker (lambda () (candidate-close! candidate)))))

(define (planning-candidate-export! generation [target #f])
  (on-worker/param (lambda () (candidate-export-snapshot! candidate generation target))))
(define (planning-candidate-prepare-copy! generation kind source target)
  (on-worker/param (lambda () (candidate-prepare-copy! candidate generation kind source target))))
(define (planning-candidate-select! generation [target #f])
  (on-worker/param (lambda () (candidate-select! candidate generation target))))
(define (planning-candidate-copy-check! generation)
  (on-worker/param (lambda () (candidate-copy-check! candidate generation))))
(define (planning-candidate-prepare-new! generation [target #f])
  (on-worker/param (lambda () (candidate-prepare-new! candidate generation target))))
