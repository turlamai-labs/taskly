#lang racket/base

;; Desktop host composition: mobile imports business-backend.rkt directly.
;; Keep the signed desktop updater out of the iOS application bundle.
(require "business-backend.rkt"
         "updater.rkt"
         "dto.rkt"
         "paths.rkt")

(provide (all-from-out "business-backend.rkt")
         check_updates start_download update_state)

;; ------------------------------------------------------------ online update
;; The desktop Glaze distribution pattern: this backend verifies and
;; downloads the signed artifact; hosts own installation and the silent
;; 4-hour throttle (last-update-check config key, shared/spec/UPDATE.md).

(define (update-check->record result)
  (define (opt key) (nullable (hash-ref result key #f)))
  (UpdateCheck
   (hash-ref result 'status "error")
   (opt 'message)
   (hash-ref result 'currentVersion app-version)
   (opt 'availableVersion)
   (opt 'build)
   (opt 'publishedAt)
   (opt 'installer)
   (opt 'sizeBytes)))

;; Never raises: network/manifest failures surface as status "error" so a
;; headless check can't take the host down with it.
(define (check_updates)
  (with-handlers
      ([exn:fail?
        (lambda (e)
          (UpdateCheck "error" (nullable (exn-message e)) app-version
                       (void) (void) (void) (void) (void)))])
    (update-check->record (perform-check!))))

;; Runs on a backend worker thread; the host follows progress via
;; update_state. A second call while a transfer is active is the cancellation
;; signal used by the generated clients (keeps the RPC schema backward
;; compatible while making the existing Cancel controls real).
(define (start_download)
  (with-handlers
      ([exn:fail? (lambda (e) (set-update-error! (exn-message e)))])
    (if (download-running?)
        (cancel-download!)
        (start-download! (taskly-directory))))
  (void))

(define (update_state)
  (define s (update-state-snapshot))
  (UpdateState
   (hash-ref s 'phase "idle")
   (hash-ref s 'percent 0)
   (nullable (hash-ref s 'message #f))
   (nullable (hash-ref s 'downloadedPath #f))
   (nullable (hash-ref s 'availableVersion #f))))


(module+ rpcs
  (provide get_setting set_setting open_database close_database
           create_database migrate_database
           export_backup preview_backup restore_backup))
