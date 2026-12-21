#lang racket/base
(require db rackunit racket/file
         "../taskly/db.rkt" "../taskly/planning-store.rkt"
         "../taskly/planning-manager.rkt" "../taskly/planning-selection-file.rkt"
         "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-selection-~a" 'directory))
(define metadata (build-path root "selection.json"))
(define a (build-path root "A space.sqlite"))
(define b (build-path root "B.sqlite"))
(define v5 (build-path root "V5.sqlite"))
(define plan (hasheq 'schedule "inbox" 'start 'null 'deadline 'null 'recurrence "none" 'anchor 'null))
(define (manager) (make-planning-manager #:selection-file metadata))
(define (prepare path)
  (close-taskly-db (create-taskly-db path))
  (define conn (sqlite3-connect #:database path #:mode 'read/write))
  (dynamic-wind void (lambda () (migrate-planning-candidate! conn)) (lambda () (disconnect conn))))
(define (with-manager proc)
  (define m (manager))
  (dynamic-wind void (lambda () (proc m)) (lambda () (planning-manager-close! m))))
(define (call m s method args)
  (planning-manager-dispatch! m (planning-selection-generation s) method args))
(dynamic-wind
 void
 (lambda ()
   (prepare a)
   (prepare b)
   (close-taskly-db (create-taskly-db v5))
   (with-manager
    (lambda (m)
      (check-false (planning-selection-path (planning-manager-restore! m)))
      (define first (planning-manager-activate! m a))
      (check-equal? (read-planning-selection metadata) a)
      (define id (hash-ref (call m first "create" (hasheq 'title "Keep A" 'plan plan 'project 'null)) 'id))
      (define saved (file->bytes metadata))
      (check-exn exn:fail:taskly? (lambda () (planning-manager-activate! m v5)))
      (check-equal? (file->bytes metadata) saved)
      ;; An inaccessible selection location must not retire the old session.
      (delete-file metadata)
      (make-directory metadata)
      (check-exn exn:fail:taskly? (lambda () (planning-manager-activate! m b)))
      (check-equal? (planning-manager-state m) first)
      (check-equal? (hash-ref (call m first "detail" (hasheq 'id id)) 'title) "Keep A")
      (delete-directory metadata)
      (call-with-output-file metadata (lambda (out) (write-bytes saved out)))
      (define second (planning-manager-activate! m b))
      (check-equal? (read-planning-selection metadata) b)
      (check-true (> (planning-selection-generation second) (planning-selection-generation first)))
      (call m second "create" (hasheq 'title "Keep B" 'plan plan 'project 'null))))
   (with-manager
    (lambda (m)
      (define restored (planning-manager-restore! m))
      (check-equal? (planning-selection-path restored) b)
      (check-equal? (hash-ref (call m restored "detail" (hasheq 'id 1)) 'title) "Keep B")))
   ;; No fallback if the selected file disappears.
   (delete-file b)
   (with-manager
    (lambda (m)
      (check-exn exn:fail:taskly? (lambda () (planning-manager-restore! m)))
      (check-false (planning-selection-path (planning-manager-state m)))))
   (call-with-output-file metadata #:exists 'truncate/replace
     (lambda (out) (display "not JSON" out)))
   (with-manager
    (lambda (m)
      (check-exn exn:fail:taskly? (lambda () (planning-manager-restore! m)))
      (check-exn exn:fail:taskly? (lambda () (planning-manager-activate! m a)))
      (check-equal? (file->string metadata) "not JSON")))
   (check-false (for/or ([entry (in-list (directory-list root))])
                  (regexp-match? #rx"^\\.taskly-selection-" (path->string entry)))))
 (lambda () (delete-directory/files root)))
