#lang racket/base
(require db rackunit racket/file
         "../taskly/paths.rkt"
         "../taskly/planning-selection-file.rkt"
         "../taskly/planning-startup.rkt"
         "../taskly/planning-manager.rkt"
         "../taskly/planning-snapshot-file.rkt")

(define root (make-temporary-file "taskly-startup-~a" 'directory))
(dynamic-wind
 void
 (lambda ()
   (parameterize ([current-taskly-home root])
     (define metadata (build-path root "selection.json"))
     (define dir (taskly-directory))
     (define missing (build-path root "missing.sqlite"))
     (define selected (build-path root "chosen.sqlite"))
     (define (discover) (discover-planning-startup metadata))
     (define (expect mode path)
       (check-equal? (discover) (planning-startup mode path)))
     (define (write-file path value)
       (call-with-output-file path #:exists 'truncate/replace
         (lambda (out) (display value out))))
     ;; No selection record: first run. Nothing is created or remembered.
     (expect 'fresh #f)
     (check-false (directory-exists? dir))
     (check-false (file-exists? metadata))
     (make-directory* dir)
     (write-file selected "chosen placeholder")
     (write-planning-selection! metadata selected)
     (define saved (file->bytes metadata))
     (expect 'selection-present selected)
     (delete-file selected)
     (expect 'selection-missing selected)
     (make-directory selected)
     (expect 'selection-invalid #f)
     (check-equal? (file->bytes metadata) saved)
     (write-file metadata "not JSON")
     (expect 'selection-invalid #f)
     (check-equal? (file->string metadata) "not JSON")
     (delete-file metadata)
     (make-directory metadata)
     (expect 'selection-invalid #f)
     (delete-directory metadata)
     (check-false (file-exists? missing))))
 (lambda () (delete-directory/files root)))

;; Exercise actual startup binding, not just filesystem discovery.
(define activation-root (make-temporary-file "taskly-startup-activation-~a" 'directory))
(dynamic-wind
 void
 (lambda ()
   (parameterize ([current-taskly-home activation-root])
     (define metadata (build-path activation-root "selection.json"))
     (define locks (build-path activation-root "locks"))
     (define selected (build-path activation-root "selected.sqlite"))
     (define foreign (build-path activation-root "foreign.sqlite"))
     (define m (make-planning-manager #:selection-file metadata #:lease-root locks))
     (define blocker (make-planning-manager #:lease-root locks))
     (define (startup) (planning-manager-startup! m))
     (define (expect mode generation)
       (check-equal? (startup) (planning-startup-outcome mode generation)))
     (define (write-file path value)
       (call-with-output-file path #:exists 'truncate/replace
         (lambda (out) (display value out))))
     (define (unbound?)
       (check-false (planning-selection-path (planning-manager-state m))))
     (dynamic-wind
      void
      (lambda ()
        (expect 'fresh 0)
        (unbound?)
        (check-false (directory-exists? (taskly-directory)))
        (check-false (directory-exists? locks))
        (make-directory* (taskly-directory))
        (write-file metadata "invalid metadata")
        (expect 'selection-invalid 0)
        (unbound?)
        (check-equal? (file->string metadata) "invalid metadata")
        (delete-file metadata)
        ;; A selected file that is not a planning database is not
        ;; permission to activate or change it.
        (prepare-empty-database! foreign)
        (let ([conn (sqlite3-connect #:database foreign #:mode 'read/write)])
          (dynamic-wind (lambda () (query-exec conn "PRAGMA user_version = 5"))
                        void (lambda () (disconnect conn))))
        (define foreign-bytes (file->bytes foreign))
        (write-planning-selection! metadata foreign)
        (define foreign-selection (file->bytes metadata))
        (expect 'selection-unavailable 0)
        (unbound?)
        (check-equal? (file->bytes metadata) foreign-selection)
        (check-equal? (file->bytes foreign) foreign-bytes)
        (prepare-empty-database! selected)
        (write-planning-selection! metadata selected)
        ;; Keep noncanonical but valid formatting, proving restore never
        ;; republishes metadata even on a successful activation.
        (call-with-output-file metadata #:exists 'append
          (lambda (out) (display "  \n" out)))
        (define saved (file->bytes metadata))
        (planning-manager-activate! blocker selected)
        (expect 'selection-unavailable 0)
        (unbound?)
        (check-equal? (file->bytes metadata) saved)
        (planning-manager-close! blocker)
        (expect 'active 1)
        (expect 'active 1)
        (check-equal? (file->bytes metadata) saved)
        (check-equal? (planning-selection-path (planning-manager-state m)) selected)
        (check-equal? (hash-ref
                       (planning-manager-dispatch! m 1 "snapshot"
                         (hasheq 'day "2026-12-07" 'view "all" 'project 'null))
                       'tasks) '())
        (planning-manager-close! m)
        (check-exn exn:fail? (lambda ()
                              (planning-manager-dispatch! m 1 "snapshot"
                                (hasheq 'day "2026-12-07" 'view "all" 'project 'null))))
        (expect 'active 3)
        (check-equal? (file->bytes metadata) saved)
        (planning-manager-close! m)
        (delete-file selected)
        (expect 'selection-missing 4)
        (unbound?)
        (check-false (file-exists? selected))
        (check-equal? (file->bytes metadata) saved)
        (check-equal? (file->bytes foreign) foreign-bytes)
        (check-false (file-exists? (config-file-path))))
      (lambda () (planning-manager-close! blocker) (planning-manager-close! m)))))
 (lambda () (delete-directory/files activation-root)))
