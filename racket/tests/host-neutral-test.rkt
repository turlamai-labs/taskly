#lang racket/base

;; A host-neutral vertical slice: use only the mobile-safe entry module.
(require rackunit racket/file racket/path
         "../taskly/business-backend.rkt"
         "../taskly/dto.rkt"
         "../taskly/paths.rkt")
(define root (make-temporary-file "taskly-host-neutral-~a" 'directory))
(dynamic-wind
 void
 (lambda ()
   (parameterize ([current-taskly-home root])
     (define initial (create_database (path->string root) "Shared"))
     (check-equal? (length (Snapshot-lists initial)) 1)
     (define list-id (TodoList-id (car (Snapshot-lists initial))))
     (define added (add_task "Mobile contract" list-id (void) (void) (void)))
     (check-equal? (Task-text added) "Mobile contract")
     (define completed (set_completed (Task-id added) #t))
     (check-true (Task-completed completed))
     (close_database)
     (open_database (path->string (build-path root "taskly.sqlite")))
     ;; Default open snapshot excludes completed tasks; query the completed view explicitly.
     (define reopened (load_snapshot "completed" (void) #t))
     (check-equal? (length (Snapshot-tasks reopened)) 1)
     (check-true (Task-completed (car (Snapshot-tasks reopened))))
     (close_database)))
 (lambda () (close_database) (delete-directory/files root)))
