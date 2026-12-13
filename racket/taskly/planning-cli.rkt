#lang racket/base

;; Explicit offline V6 CLI adapter. Reuse the session and DTO contracts;
;; never fall back to the V5 default, write preferences, or select a DB.
(require db json racket/path racket/string
         "errors.rkt" "planning-session.rkt" "planning-wire.rkt"
         "planning-snapshot-file.rkt" "planning-backup.rkt"
         "planning-selection-file.rkt" "planning-lease.rkt" "paths.rkt")
(provide run-planning-cli explicit-v6-file? product-selected-v6-path
         with-offline-v6-projection offline-v6-transition! offline-v6-edit!
         offline-v6-project!)

(define methods
  '("snapshot" "search" "detail" "create" "save" "complete" "reopen"
    "focus" "create-project" "update-project" "delete-project" "reorder" "delete"))
(define (bad message) (raise-taskly 'validation 2 message))
(define (db-fail message) (raise-taskly 'database 4 message))
(define (one-arg args message)
  (unless (= (length args) 1) (bad message))
  (car args))
(define (no-args args)
  (unless (null? args) (bad "Unexpected planning arguments.")))
(define (payload text)
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail? (lambda (_) (bad "Expected exactly one JSON object."))])
    (define in (open-input-string text))
    (define value (read-json in))
    (unless (and (hash? value) (eof-object? (read-json in)))
      (bad "Expected exactly one JSON object."))
    value))
;; A raw SQLite header is only a routing hint, never schema validation.
;; Avoid opening an unrelated V5 database merely to choose its adapter.
;; For V6, reject sidecars under the lease before SQLite is opened.
;; The authoritative version check below still runs inside SQLite.
(define (explicit-v6-file? raw)
  (and (string? raw)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (and (file-exists? raw)
              (call-with-input-file raw
                (lambda (in)
                  (define header (read-bytes 64 in))
                  (and (bytes? header) (= 64 (bytes-length header))
                       (bytes=? (subbytes header 0 16) #"SQLite format 3\0")
                       (= 6 (integer-bytes->integer header #f #t 60 64)))))))))

;; Resolve the canonical product selection for legacy database commands.
;; A present but malformed, missing-target or non-V6 selection is an error;
;; never silently fall back to the remembered V5 database.
(define (product-selected-v6-path)
  (and (product-planning-selection-present?)
       (with-handlers ([exn:fail?
                        (lambda (_) (db-fail "Planning selection is missing, invalid or not V6."))])
         (define target (read-planning-selection (product-planning-selection-file)))
         (unless (and target (explicit-v6-file? (path->string target)))
           (db-fail "Planning selection is missing, invalid or not V6."))
         (path->string target))))

;; A product CLI always participates in the same local lease as the GUI.
;; Historical custom roots are retained only for isolated E2E fixtures;
;; a canonical selection record (even malformed) takes precedence.
(define (cli-lease-root)
  (or (and (equal? (getenv "TASKLY_E2E") "1")
           (not (product-planning-selection-present?))
           (configured-planning-lease-root))
      (product-planning-lease-root)))

;; The session owns both SQLite and its lease. Preserve the
;; legacy formatter, but never expose a writable connection to it.
(define (with-planning path proc #:read-only? [read-only? #f]
                       #:on-open-error [on-open-error raise])
  (define s
    (with-handlers ([exn:fail?
                     (lambda (e)
                       (on-open-error
                        (exn:fail:taskly (exn-message e)
                                         (exn-continuation-marks e) 'database 4)))])
      (open-planning-session path #:read-only? read-only?
                             #:lease-root (cli-lease-root) #:offline? #t)))
  (dynamic-wind void (lambda () (proc s)) (lambda () (close-planning-session! s))))
(define (with-offline-v6-projection raw proc on-open-error)
  (with-planning (path->complete-path raw)
    (lambda (s) (planning-legacy-read s proc))
    #:read-only? #t #:on-open-error on-open-error))
;; Copy sources are outside a session. Keep the lease across
;; verification and publication, including failures.
(define (with-copy-source source proc)
  (define held (acquire-planning-lease! source (cli-lease-root)))
  (dynamic-wind void proc (lambda () (release-planning-lease! held))))
(define (offline-v6-transition! raw command id [day #f])
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail:sql? (lambda (e) (db-fail (exn-message e)))]
                  [exn:fail? (lambda (e) (raise-taskly 'generic 1 (exn-message e)))])
    (with-planning (path->complete-path raw)
      (lambda (s) (planning-legacy-transition! s command id day)))))

(define (offline-v6-edit! raw id build)
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail:sql? (lambda (e) (db-fail (exn-message e)))]
                  [exn:fail? (lambda (e) (raise-taskly 'generic 1 (exn-message e)))])
    (with-planning (path->complete-path raw)
      (lambda (s) (planning-legacy-edit! s id build)))))

(define (offline-v6-project! raw command . args)
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail:sql? (lambda (e) (db-fail (exn-message e)))]
                  [exn:fail? (lambda (e) (raise-taskly 'generic 1 (exn-message e)))])
    (with-planning (path->complete-path raw)
      (lambda (s) (apply planning-legacy-project! s command args)))))

(define (file-op thunk status)
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail? (lambda (e) (db-fail (exn-message e)))])
    (thunk)
    (hasheq 'status status)))
(define (execute method args path)
  (cond
    [(equal? method "init")
     (no-args args)
     (file-op (lambda () (prepare-empty-v6! path)) "prepared")]
    [(equal? method "upgrade")
     (define source (one-arg args "Upgrade requires a V5 source path."))
     (file-op (lambda () (with-copy-source source (lambda () (prepare-v6-copy! source path)))) "prepared")]
    [(equal? method "recover")
     (define source (one-arg args "Recover requires a V6 snapshot path."))
     (file-op (lambda () (with-copy-source source (lambda () (recover-planning-snapshot! source path)))) "prepared")]
    [(equal? method "export")
     (define target (one-arg args "Export requires a new destination path."))
     (file-op (lambda ()
                (with-planning path (lambda (s) (planning-export-snapshot! s target))
                               #:read-only? #t))
              "exported")]
    [(member method methods)
     (define args-json (payload (one-arg args "Planning method requires one JSON object.")))
     (with-planning path (lambda (s) (planning-rpc/json s method args-json))
                    #:read-only? (and (member method '("snapshot" "search" "detail")) #t))]
    [else (bad "Unknown offline planning method.")]))
;; Explicit selection metadata is read once per invocation. It is a
;; path hint, not an authorization or an interprocess lock; the chosen
;; database is independently validated by the normal offline session.
(define (resolve-selected-v6 raw)
  (unless (and (string? raw) (not (string=? (string-trim raw) "")))
    (bad "Expected a nonblank --selection FILE."))
  (with-handlers ([exn:fail? (lambda (_) (db-fail "Planning selection is missing, invalid or not V6."))])
    (define target (read-planning-selection (path->complete-path raw)))
    (unless (and target (explicit-v6-file? (path->string target)))
      (db-fail "Planning selection is missing, invalid or not V6."))
    (path->string target)))

(define (run-planning-cli positionals flags)
  (unless (and (pair? positionals) (andmap (lambda (k) (memq k '(db selection json))) (hash-keys flags)))
    (bad "Use planning help; legacy options are not accepted."))
  (define method (car positionals))
  (define args (cdr positionals))
  (cond
    [(equal? method "help")
     (no-args args)
     (displayln "Offline V6 planning (close Taskly and other writers first)")
     (displayln "planning init|upgrade|recover|export --db PATH [SOURCE_OR_DESTINATION]")
     (displayln "planning METHOD JSON_OBJECT (--db PATH | --selection FILE)")
     (displayln (string-join methods ", "))
     0]
    [else
     (define db-path (hash-ref flags 'db #f))
     (define selection (hash-ref flags 'selection #f))
     (when (and db-path selection)
       (bad "Use either --db PATH or --selection FILE, not both."))
     (when (and selection (not (member method methods)))
       (bad "--selection is only supported by planning DTO methods."))
     (define raw (if selection (resolve-selected-v6 selection) db-path))
     (unless (and (string? raw) (not (string=? (string-trim raw) "")))
       (bad "Offline planning requires an explicit --db PATH or --selection FILE."))
     (with-handlers ([exn:fail:taskly? raise]
                     [exn:fail:sql? (lambda (e) (db-fail (exn-message e)))]
                     [exn:fail? (lambda (e) (raise-taskly 'generic 1 (exn-message e)))])
       (define result (execute method args (path->complete-path raw)))
       (write-json result)
       (newline)
       0)]))
