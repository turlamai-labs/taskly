#lang racket/base
(require db rackunit racket/file
         "../taskly/planning-snapshot-file.rkt" "../taskly/planning.rkt"
         "../taskly/planning-store.rkt" "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-planning-store-~a" 'directory))
(define path (build-path root "planning.db"))
(define (with-connection proc)
  (define conn (sqlite3-connect #:database path #:mode 'read/write))
  (dynamic-wind void (lambda () (proc conn)) (lambda () (disconnect conn))))
(dynamic-wind
 void
 (lambda ()
   (prepare-empty-database! path)
   (with-connection
    (lambda (conn)
      (check-equal? (query-value conn "PRAGMA user_version") 7)
      ;; Schema creation refuses a database that is not empty.
      (check-exn exn:fail:taskly? (lambda () (create-planning-schema! conn)))
      (define project (candidate-create-project! conn "Release"))
      (define id (candidate-create-task! conn "Projects" (task-plan 'anytime #f "2026-12-03" 'none #f)
                                         #:project project #:due-time "09:00"))
      (check-equal? (candidate-plan conn id) (task-plan 'anytime #f "2026-12-03" 'none #f))
      (check-true (sql-null? (query-value conn "SELECT completed_on FROM task_plans WHERE task_id=?" id)))
      ;; An end before the start is refused and changes nothing.
      (check-exn exn:fail:taskly?
                 (lambda () (candidate-set-plan! conn id (task-plan 'dated "2026-12-04" "2026-12-03" 'none #f))))
      (check-equal? (candidate-plan conn id) (task-plan 'anytime #f "2026-12-03" 'none #f))
      (define next (task-plan 'dated "2026-12-01" "2026-12-05" 'weekly #f))
      (check-equal? (candidate-set-plan! conn id next) next)
      (check-equal? (query-value conn "SELECT due_date FROM tasks WHERE id=?" id) "2026-12-05")
      (check-equal? (query-value conn "SELECT due_time FROM tasks WHERE id=?" id) "09:00")
      ;; Clearing the deadline also clears the projected reminder time.
      (candidate-set-plan! conn id (task-plan 'someday #f #f 'none #f))
      (check-true (sql-null? (query-value conn "SELECT due_time FROM tasks WHERE id=?" id))))))
 (lambda () (delete-directory/files root)))
