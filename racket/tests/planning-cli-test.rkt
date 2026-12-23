#lang racket/base
(require db json rackunit racket/file racket/string
         "../taskly/paths.rkt" "../taskly/errors.rkt"
         "../taskly/planning-cli.rkt"
         "../taskly/planning-snapshot-file.rkt"
         "../taskly/planning-selection-file.rkt"
         "legacy-database-fixture.rkt")

(define root (make-temporary-file "taskly-cli-~a" 'directory))
;; The CLI reports failures as a JSON object on stderr with the Taskly
;; exit code; successes print one JSON value on stdout.
(define (run positionals flags)
  (define out (open-output-string))
  (define err (open-output-string))
  (define code
    (parameterize ([current-output-port out] [current-error-port err])
      (with-handlers ([exn:fail:taskly?
                       (lambda (e)
                         (write-json (hasheq 'exitCode (exn:fail:taskly-exit-code e)
                                             'message (exn-message e))
                                     (current-error-port))
                         (newline (current-error-port))
                         (exn:fail:taskly-exit-code e))])
        (run-planning-cli positionals flags))))
  (values code (get-output-string out) (get-output-string err)))
(define (ok positionals flags)
  (define-values (code out err) (run positionals flags))
  (check-equal? code 0 err)
  (check-equal? err "")
  (string->jsexpr out))
(define (reject code positionals flags)
  (define-values (actual out err) (run positionals flags))
  (check-equal? actual code err)
  (check-equal? out "")
  (check-equal? (hash-ref (string->jsexpr err) 'exitCode) code))

(define day "2026-12-07")
(define query (jsexpr->string (hasheq 'day day 'view "all" 'project 'null)))
(define (capture title)
  (jsexpr->string
   (hasheq 'title title 'project 'null
           'plan (hasheq 'schedule "inbox" 'start 'null 'deadline 'null
                         'recurrence "none" 'anchor 'null))))

(dynamic-wind
 void
 (lambda ()
   (parameterize ([current-taskly-home root])
     (define first (build-path root "first.sqlite"))
     (define second (build-path root "second.sqlite"))
     (define missing (build-path root "missing.sqlite"))
     (define metadata (build-path root "selection.json"))
     (define export (build-path root "export.sqlite"))
     (define recovered (build-path root "recovered.sqlite"))
     (define foreign (build-path root "foreign.sqlite"))
     (define (db path) (hasheq 'db (path->string path)))
     (define (selection) (hasheq 'selection (path->string metadata)))
     ;; Help prints usage text and exits 0.
     (define-values (help-code help-out _) (run '("help") (hasheq)))
     (check-equal? help-code 0)
     (check-true (string-contains? help-out "planning init"))
     (check-equal? (ok '("init") (db first)) (hasheq 'status "prepared"))
     (check-equal? (ok '("init") (db second)) (hasheq 'status "prepared"))
     (reject 4 '("init") (db first))
     (check-false (file-exists? missing))
     (check-equal? (ok (list "recover" (path->string first)) (db recovered))
                   (hasheq 'status "prepared"))
     (check-true (file-exists? recovered))
     (reject 4 (list "recover" (path->string missing)) (db missing))
     ;; Databases written by 0.1–0.3 upgrade into a separate copy.
     (define legacy (build-path root "legacy.sqlite"))
     (define upgraded (build-path root "upgraded.sqlite"))
     (create-legacy-database! legacy)
     (check-equal? (ok (list "upgrade" (path->string legacy)) (db upgraded))
                   (hasheq 'status "prepared"))
     (check-true (file-exists? upgraded))
     (check-equal? (map (lambda (t) (hash-ref t 'id)) (hash-ref (ok (list "snapshot" query) (db upgraded)) 'tasks))
                   '(42 43 44))
     ;; A current database is not an upgrade candidate.
     (reject 4 (list "upgrade" (path->string first)) (db (build-path root "never.sqlite")))
     (check-false (file-exists? (build-path root "never.sqlite")))
     ;; A file that is not a planning database is never adopted.
     (prepare-empty-database! foreign)
     (let ([conn (sqlite3-connect #:database foreign #:mode 'read/write)])
       (dynamic-wind (lambda () (query-exec conn "PRAGMA user_version = 5"))
                     void (lambda () (disconnect conn))))
     (reject 4 (list "snapshot" query) (db foreign))
     ;; Explicit database: create, read, export.
     (define created (ok (list "create" (capture "First task")) (db first)))
     (check-equal? (hash-ref created 'title) "First task")
     (define snapshot (ok (list "snapshot" query) (db first)))
     (check-equal? (map (lambda (t) (hash-ref t 'id)) (hash-ref snapshot 'tasks))
                   (list (hash-ref created 'id)))
     (check-equal? (ok (list "export" (path->string export)) (db first))
                   (hasheq 'status "exported"))
     (check-true (file-exists? export))
     (reject 4 (list "export" (path->string export)) (db export))
     ;; No selection record yet: --selection refuses without creating one.
     (reject 4 (list "snapshot" query) (selection))
     (check-false (file-exists? metadata))
     ;; The selection record routes every method to the same database.
     (write-planning-selection! metadata first)
     (define before (file->bytes metadata))
     (define via-selection (ok (list "create" (capture "Selected task")) (selection)))
     (check-equal? (hash-ref via-selection 'title) "Selected task")
     (check-equal? (length (hash-ref (ok (list "snapshot" query) (selection)) 'tasks)) 2)
     (check-equal? (file->bytes metadata) before)
     ;; Malformed payloads, missing arguments and unknown methods are refused.
     (reject 2 (list "snapshot" "not json") (db first))
     (reject 2 (list "no-such-method" "{}") (db first))
     (reject 2 '("snapshot") (db first))
     (reject 4 '("create" "{}") (db missing))
     ;; --db and --selection together is an error.
     (reject 2 (list "snapshot" query)
             (hasheq 'db (path->string first) 'selection (path->string metadata)))
     ;; A selected file that is not a planning database is refused.
     (write-planning-selection! metadata foreign)
     (reject 4 (list "snapshot" query) (selection))
     (check-true (file-exists? second))))
 (lambda () (delete-directory/files root)))
