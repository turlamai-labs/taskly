#lang racket/base
(require db rackunit racket/file json
         "../taskly/planning-snapshot-file.rkt" "../taskly/planning.rkt"
         "../taskly/planning-store.rkt" "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-planning-completion-~a" 'directory))
(define path (build-path root "candidate.db"))
(define day "2026-12-03")
(dynamic-wind
 void
 (lambda ()
   (prepare-empty-database! path)
   (define conn (sqlite3-connect #:database path #:mode 'read/write))
   (dynamic-wind
    void
    (lambda ()
      (define project (candidate-create-project! conn "Tasks"))
      (for ([id '(1 2 3 4 5)])
        (query-exec conn "INSERT INTO tasks(id,list_id,text,due_date,due_time,completed,created_at,subtasks) VALUES(?,?, 'task','2026-12-03','09:00',0,'2026-01-01',?)"
                    id project "[{\"text\":\"check\",\"done\":true}]"))
      (query-exec conn "INSERT INTO task_plans(task_id,schedule,deadline,recurrence) SELECT id,'anytime',due_date,'none' FROM tasks")

      (candidate-set-plan! conn 1 (task-plan 'dated day day 'weekly #f))
      (candidate-set-plan! conn 5 (task-plan 'inbox #f #f 'none #f))
      (for ([id '(1 2 3)]) (check-eq? (candidate-toggle-focus! conn day id) 'added))
      (check-eq? (candidate-toggle-focus! conn day 4) 'full)
      (check-eq? (candidate-toggle-focus! conn day 5) 'ineligible)
      (check-equal? (candidate-focus conn day) '(1 2 3))
      (define successor (candidate-complete! conn 1 day))
      (check-true (exact-positive-integer? successor))
      (check-equal? (candidate-complete! conn 1 day) successor)
      (check-equal? (query-value conn "SELECT count(*) FROM tasks") 6)
      (check-equal? (candidate-plan conn successor) (task-plan 'dated "2026-12-10" "2026-12-10" 'weekly #f))
      (check-equal? (string->jsexpr (query-value conn "SELECT subtasks FROM tasks WHERE id=?" successor)) (list (hasheq 'done #f 'text "check")))
      (check-eq? (candidate-reopen! conn 1) 'locked)
      (check-false (candidate-complete! conn 2 day))
      (check-false (candidate-complete! conn 2 day))
      (check-equal? (candidate-focus conn day) '(1 2 3))
      (check-equal? (candidate-review conn day) (planning-review '(1 2) '(3 4) '(5)))
      (check-eq? (candidate-reopen! conn 2) 'restored)
      (check-eq? (candidate-toggle-focus! conn day 1) 'removed)
      (check-eq? (candidate-toggle-focus! conn day 4) 'added)
      (check-equal? (candidate-focus conn day) '(2 3 4))
      (check-equal? (candidate-focus conn "2026-12-04") '())
      ;; Failure after insertion attempt must preserve original completion.
      (candidate-set-plan! conn 3 (task-plan 'dated day day 'weekly #f))
      (query-exec conn "CREATE TRIGGER reject_successor BEFORE INSERT ON task_plans BEGIN SELECT RAISE(ABORT,'fixture rejection'); END")
      (check-exn exn:fail? (lambda () (candidate-complete! conn 3 day)))
      (check-equal? (query-value conn "SELECT completed FROM tasks WHERE id=3") 0)
      (check-equal? (query-value conn "SELECT count(*) FROM tasks") 6))
    (lambda () (disconnect conn)))
   (define reopened (sqlite3-connect #:database path #:mode 'read/write))
   (dynamic-wind void
    (lambda () (check-equal? (candidate-focus reopened day) '(2 3 4)))
    (lambda () (disconnect reopened))))
 (lambda () (delete-directory/files root)))
