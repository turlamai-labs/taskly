#lang racket/base
(require db json rackunit racket/file
         "../taskly/planning-snapshot-file.rkt" "../taskly/planning.rkt" "../taskly/planning-store.rkt"
         "../taskly/planning-backup.rkt" "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-planning-backup-~a" 'directory))
(define path (build-path root "candidate.db"))
(define day "2026-12-03")
(dynamic-wind void
 (lambda ()
   (prepare-empty-database! path)
   (define conn (sqlite3-connect #:database path #:mode 'read/write))
   (dynamic-wind void
    (lambda ()

      (define project (candidate-create-project! conn "Release" #:area "Work"))
      (define task (candidate-create-task! conn "Review" (task-plan 'dated day day 'weekly #f) #:project project))
      (candidate-toggle-focus! conn day task)
      (define successor (candidate-complete! conn task day))
      (candidate-delete-task! conn successor)
      (define backup (candidate-export-v2 conn))
      (define json-roundtrip (string->jsexpr (jsexpr->string backup)))
      (candidate-create-task! conn "Temporary" (task-plan 'inbox #f #f 'none #f))
      (candidate-restore-v2! conn json-roundtrip)
      (check-equal? (candidate-export-v2 conn) backup)
      (check-equal? (candidate-focus conn day) (list task))
      (check-equal? (candidate-complete! conn task day) successor)
      (define added (candidate-create-task! conn "New" (task-plan 'inbox #f #f 'none #f)))
      (check-true (> added successor))
      (define before (candidate-export-v2 conn))
      (check-exn exn:fail:taskly?
                 (lambda () (candidate-restore-v2! conn (hash-set before 'daily_focus (list (list day 1 99999))))))
      (check-equal? (candidate-export-v2 conn) before)
      (query-exec conn "CREATE TRIGGER reject_restore BEFORE INSERT ON task_plans BEGIN SELECT RAISE(ABORT,'test'); END")
      (check-exn exn:fail? (lambda () (candidate-restore-v2! conn backup)))
      (check-equal? (candidate-export-v2 conn) before)
      (query-exec conn "DROP TRIGGER reject_restore")
      (check-equal? (query-value conn "SELECT completed FROM tasks WHERE id=1") 1))
    (lambda () (disconnect conn))))
 (lambda () (delete-directory/files root)))
