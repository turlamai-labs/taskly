#lang racket/base

;; Offline command-line access to a planning database. Reuses the session
;; and wire contracts; never writes preferences or changes the selection.
(require db json racket/path racket/string
         "errors.rkt" "planning-session.rkt" "planning-wire.rkt" "sync-directory.rkt"
         "planning-snapshot-file.rkt" "planning-selection-file.rkt"
         "planning-lease.rkt" "paths.rkt")
(provide run-planning-cli explicit-planning-file? planning-methods)

(define planning-methods
  '("snapshot" "search" "detail" "create" "save" "complete" "reopen"
    "focus" "create-project" "update-project" "delete-project" "reorder" "delete"
    "sync/outbox" "sync/state" "sync/conflicts" "sync/import" "sync/resolve"))
(define read-methods '("snapshot" "search" "detail" "sync/outbox" "sync/state" "sync/conflicts"))
;; Directory exchange moves revision files between devices. The path is a
;; command-line concern, never part of the wire contract.
(define directory-methods '("sync-bind" "sync-publish" "sync-receive"))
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
                       (= 7 (integer-bytes->integer header #f #t 60 64)))))))))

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

(define (execute method args path flags)
  (cond
    [(equal? method "init")
     (no-args args)
     (file-op (lambda () (prepare-empty-database! path)) "prepared")]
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
    [(equal? method "upgrade")
     (define source (path->complete-path (one-arg args "Upgrade requires a database written by Taskly 0.1–0.3.")))
     (file-op
      (lambda ()
        (define held (acquire-planning-lease! source (cli-lease-root)))
        (dynamic-wind void
                      (lambda () (prepare-upgraded-copy! source path))
                      (lambda () (release-planning-lease! held))))
      "prepared")]
    [(equal? method "export")
     (define target (one-arg args "Export requires a new destination path."))
     (file-op (lambda ()
                (with-planning path (lambda (s) (planning-export-snapshot! s target))
                               #:read-only? #t))
              "exported")]
    [(member method directory-methods)
     (no-args args)
     (define root (hash-ref flags 'directory #f))
     (unless (string? root) (bad "Directory exchange requires --directory ROOT."))
     (define dir (path->complete-path root))
     (with-planning
      path
      (lambda (s)
        (cond
          [(equal? method "sync-bind")
           (prepare-sync-directory! dir (planning-sync-workspace s))
           (hasheq 'status "bound")]
          [(equal? method "sync-publish")
           (hasheq 'published (planning-sync-publish! s dir))]
          [else
           (hasheq 'pending (length (hash-ref (planning-sync-receive! s dir) 'pending)))])))]
    [(member method planning-methods)
     (define args-json (payload (one-arg args "Planning method requires one JSON object.")))
     (with-planning path (lambda (s) (planning-rpc/json s method args-json))
                    #:read-only? (and (member method read-methods) #t))]
    [else (bad "Unknown offline planning method.")]))

;; Resolve the database the desktop currently uses. The selection file is
;; only a path hint; the session validates the database independently.
(define (product-target)
  (with-handlers ([exn:fail? (lambda (_) (db-fail "Planning selection is missing or invalid."))])
    (define target (read-planning-selection (product-planning-selection-file)))
    (unless (and target (explicit-planning-file? (path->string target)))
      (db-fail "Planning selection is missing, invalid or not a planning database."))
    (path->string target)))

;; File operations create or copy databases, so they always name the
;; target explicitly instead of following the desktop selection.
(define file-methods '("init" "recover" "upgrade" "export"))

(define (run-planning-cli positionals flags)
  (unless (and (pair? positionals) (andmap (lambda (k) (memq k '(db selection))) (hash-keys flags)))
    (bad "Use planning help."))
  (define method (car positionals))
  (define args (cdr positionals))
  (cond
    [(equal? method "help")
     (no-args args)
     (displayln "Taskly planning command line")
     (displayln "planning help")
     (displayln "planning init --db NEW.sqlite")
     (displayln "planning recover SNAPSHOT.sqlite --db NEW.sqlite")
     (displayln "planning upgrade OLD.sqlite --db NEW.sqlite   (database written by Taskly 0.1–0.3)")
     (displayln "planning export NEW.sqlite --db CURRENT.sqlite")
     (displayln "planning METHOD 'JSON_OBJECT' [--db PATH | --selection FILE]")
     (displayln (string-append "Methods: " (string-join planning-methods ", ")))
     (displayln "planning sync-bind|sync-publish|sync-receive --directory ROOT [--db PATH]")
     (displayln "Without --db or --selection, planning methods use the database the desktop app has selected.")
     0]
    [else
     (define db-path (hash-ref flags 'db #f))
     (define selection (hash-ref flags 'selection #f))
     (define directory (hash-ref flags 'directory #f))
     (when (and db-path selection)
       (bad "Use either --db PATH or --selection FILE, not both."))
     (when (and selection (not (member method planning-methods)))
       (bad "--selection is only supported by planning methods."))
     (when (and directory (not (member method directory-methods)))
       (bad "--directory is only supported by directory exchange methods."))
     (when (and (member method directory-methods) (not directory))
       (bad "Directory exchange requires --directory ROOT."))
     (when (and (member method file-methods) (not db-path))
       (bad "File operations require an explicit --db PATH."))
     (define raw
       (cond
         [selection
          (with-handlers ([exn:fail? (lambda (_) (db-fail "Planning selection is missing or invalid."))])
            (define target (read-planning-selection (path->complete-path selection)))
            (unless (and target (explicit-planning-file? (path->string target)))
              (db-fail "Planning selection is missing, invalid or not a planning database."))
            (path->string target))]
         [db-path]
         [(product-planning-selection-present?) (product-target)]
         [else #f]))
     (unless (and (string? raw) (not (string=? (string-trim raw) "")))
       (bad "Planning requires --db PATH, --selection FILE or a database selected by the desktop app."))
     (with-handlers ([exn:fail:taskly? raise]
                     [exn:fail:sql? (lambda (e) (db-fail (exn-message e)))])
       (define result (execute method args (path->complete-path raw) flags))
       (write-json result)
       (newline)
       0)]))

;; Direct entry: racket planning-cli.rkt METHOD 'JSON' [--db PATH].
;; Positionals may also follow a bare "--" so JSON never has to be parsed
;; as a flag. Errors use the stderr envelope
;; {"ok":false,"error":"...","exitCode":N}; success prints one JSON value.
(module+ main
  (define positionals '())
  (define flags (make-hash))
  (define argv (current-command-line-arguments))
  (let loop ([i 0] [literal? #f])
    (when (< i (vector-length argv))
      (define arg (vector-ref argv i))
      (cond
        [literal?
         (set! positionals (append positionals (list arg)))
         (loop (add1 i) #t)]
        [(string=? arg "--") (loop (add1 i) #t)]
        [(member arg '("--db" "--selection" "--directory"))
         (when (= (add1 i) (vector-length argv))
           (bad (format "~a requires a path." arg)))
         (hash-set! flags (string->symbol (substring arg 2)) (vector-ref argv (add1 i)))
         (loop (+ i 2) #f)]
        [else
         (set! positionals (append positionals (list arg)))
         (loop (add1 i) #f)])))
  (with-handlers ([exn:fail:taskly?
                   (lambda (e)
                     (write-json (hasheq 'ok #f
                                         'error (exn-message e)
                                         'exitCode (exn:fail:taskly-exit-code e))
                                 (current-error-port))
                     (newline (current-error-port))
                     (exit (exn:fail:taskly-exit-code e)))]
                  [exn:fail?
                   (lambda (e)
                     (write-json (hasheq 'ok #f 'error (exn-message e) 'exitCode 1)
                                 (current-error-port))
                     (newline (current-error-port))
                     (exit 1))])
    (exit (run-planning-cli positionals flags))))
