#lang racket/base
(require db json rackunit racket/file
         "../taskly/db.rkt" "../taskly/planning.rkt" "../taskly/planning-store.rkt"
         "../taskly/planning-backup.rkt" "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-planning-backup-~a" 'directory))
(define path (build-path root "candidate.db"))
(define day "2026-12-03")
(dynamic-wind void
 (lambda ()
   (close-taskly-db (create-taskly-db path))
   (define conn (sqlite3-connect #:database path #:mode 'read/write))
   (dynamic-wind void
    (lambda ()
      (migrate-planning-candidate! conn)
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
      (define legacy
        (hasheq 'format "taskly-backup" 'version 1
                'lists (list (hasheq 'id 9 'name "Old" 'icon #f 'color #f))
                'tasks (list (hasheq 'listId 9 'text "Old task" 'completed #t
                                     'dueDate day 'dueTime "09:00" 'notes "keep"
                                     'createdAt "2026-01-01" 'priority 2 'tags '("work")
                                     'subtasks '() 'url ""))))
      (candidate-restore-v2! conn (legacy-backup->v2 legacy))
      (check-equal? (candidate-plan conn 1) (legacy-task-plan day))
      (check-true (sql-null? (query-value conn "SELECT completed_on FROM task_plans WHERE task_id=1")))
      (check-equal? (query-value conn "SELECT due_time FROM tasks WHERE id=1") "09:00")
      (check-equal? (query-value conn "SELECT completed FROM tasks WHERE id=1") 1))
    (lambda () (disconnect conn))))
 (lambda () (delete-directory/files root)))
