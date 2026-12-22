#lang racket/base

;; Offline command-line access to a planning database. Reuses the session
;; and wire contracts; never writes preferences or changes the selection.
(require db json racket/path racket/string
         "errors.rkt" "planning-session.rkt" "planning-wire.rkt"
         "planning-snapshot-file.rkt" "planning-selection-file.rkt"
         "planning-lease.rkt" "paths.rkt")
(provide run-planning-cli explicit-planning-file? planning-methods)

(define planning-methods
  '("snapshot" "search" "detail" "create" "save" "complete" "reopen"
    "focus" "create-project" "update-project" "delete-project" "reorder" "delete"))
(define read-methods '("snapshot" "search" "detail"))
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
;; The authoritative version check runs inside the session.
(define (explicit-planning-file? raw)
  (and (string? raw)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (and (file-exists? raw)
              (call-with-input-file raw
                (lambda (in)
                  (define header (read-bytes 64 in))
                  (and (bytes? header) (= 64 (bytes-length header))
                       (bytes=? (subbytes header 0 16) #"SQLite format 3\0")
                       (= 6 (integer-bytes->integer header #f #t 60 64)))))))))

;; The CLI always participates in the same local lease as the GUI.
;; Historical custom roots are retained only for isolated E2E fixtures.
(define (cli-lease-root)
  (or (and (equal? (getenv "TASKLY_E2E") "1")
           (not (product-planning-selection-present?))
           (configured-planning-lease-root))
      (product-planning-lease-root)))

;; The session owns both SQLite and its lease.
(define (with-planning path proc #:read-only? [read-only? #f])
  (define s
    (with-handlers ([exn:fail?
                     (lambda (e)
                       (raise (exn:fail:taskly (exn-message e)
                                               (exn-continuation-marks e) 'database 4)))])
      (open-planning-session path #:read-only? read-only?
                             #:lease-root (cli-lease-root) #:offline? #t)))
  (dynamic-wind void (lambda () (proc s)) (lambda () (close-planning-session! s))))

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
    [(equal? method "recover")
     (define source (path->complete-path (one-arg args "Recover requires a snapshot path.")))
     (file-op
      (lambda ()
        ;; Keep the source lease across verification and publication.
        (define held (acquire-planning-lease! source (cli-lease-root)))
        (dynamic-wind void
                      (lambda () (recover-planning-snapshot! source path))
                      (lambda () (release-planning-lease! held))))
      "prepared")]
    [(equal? method "export")
     (define target (one-arg args "Export requires a new destination path."))
     (file-op (lambda ()
                (with-planning path (lambda (s) (planning-export-snapshot! s target))
                               #:read-only? #t))
              "exported")]
    [(member method planning-methods)
     (define args-json (payload (one-arg args "Planning method requires one JSON object.")))
     (with-planning path (lambda (s) (planning-rpc/json s method args-json))
                    #:read-only? (and (member method read-methods) #t))]
    [else (bad "Unknown offline planning method.")]))

(define (run-planning-cli positionals flags)
  (unless (and (pair? positionals) (andmap (lambda (k) (memq k '(db selection json))) (hash-keys flags)))
    (bad "Use planning help."))
  (define method (car positionals))
  (define args (cdr positionals))
  (cond
    [(equal? method "help")
     (no-args args)
     (displayln "Offline planning (close Taskly and other writers first)")
     (displayln "planning init|recover|export --db PATH [SOURCE_OR_DESTINATION]")
     (displayln "planning METHOD JSON_OBJECT (--db PATH | --selection FILE)")
     (displayln (string-join planning-methods ", "))
     0]
    [else
     (define db-path (hash-ref flags 'db #f))
     (define selection (hash-ref flags 'selection #f))
     (when (and db-path selection)
       (bad "Use either --db PATH or --selection FILE, not both."))
     (when (and selection (not (member method planning-methods)))
       (bad "--selection is only supported by planning methods."))
     ;; Selection metadata is a path hint, not a lock; the chosen database
     ;; is independently validated by the session.
     (define raw
       (cond
         [selection
          (with-handlers ([exn:fail? (lambda (_) (db-fail "Planning selection is missing or invalid."))])
            (define target (read-planning-selection (path->complete-path selection)))
            (unless (and target (explicit-planning-file? (path->string target)))
              (db-fail "Planning selection is missing, invalid or not a planning database."))
            (path->string target))]
         [else db-path]))
     (unless (and (string? raw) (not (string=? (string-trim raw) "")))
       (bad "Offline planning requires an explicit --db PATH or --selection FILE."))
     (with-handlers ([exn:fail:taskly? raise]
                     [exn:fail:sql? (lambda (e) (db-fail (exn-message e)))])
       (define result (execute method args (path->complete-path raw)))
       (write-json result)
       (newline)
       0)]))
