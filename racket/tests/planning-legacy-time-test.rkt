#lang racket/base
(require db rackunit racket/file
         "../taskly/db.rkt" "../taskly/planning.rkt"
         "../taskly/planning-store.rkt" "../taskly/planning-session.rkt"
         "../taskly/planning-backup.rkt" "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-legacy-time-~a" 'directory))
(define path (build-path root "candidate.db"))
(define day "2026-12-03")
(define plan (legacy-task-plan #f))
(dynamic-wind
 void
 (lambda ()
   (close-taskly-db (create-taskly-db path))
   (define conn (sqlite3-connect #:database path #:mode 'read/write))
   (dynamic-wind void
    (lambda ()
      ;; The V5 CLI clear-due contract permits this persisted state.
      (query-exec conn "INSERT INTO tasks(id,list_id,text,due_time,completed,created_at) VALUES(42,1,'Legacy','09:30',0,'2026-01-01')")
      (migrate-planning-candidate! conn))
    (lambda () (disconnect conn)))
   (define s (open-planning-session path))
   (dynamic-wind void
    (lambda ()
      (define (save id p time)
        (planning-command! s 'save-detail id "Edited" 1 p #f 0 '() '() #f time))
      (check-equal? (planning-detail-due-time (planning-task-detail s 42)) "09:30")
      (check-equal? (planning-detail-plan (planning-task-detail s 42)) plan)
      (check-equal? (planning-reminders! s #f #:now-date day #:now-time "23:59") '())
      (define backup (planning-command! s 'export-backup))
      (planning-command! s 'restore-backup backup)
      (check-equal? (planning-command! s 'export-backup) backup)
      (check-equal? (planning-detail-due-time (save 42 plan "09:30")) "09:30")
      (check-exn exn:fail:taskly? (lambda () (save 42 plan "10:30")))
      (check-exn exn:fail:taskly? (lambda () (save 42 plan "25:00")))
      (check-equal? (planning-detail-due-time (planning-task-detail s 42)) "09:30")
      (define fresh (planning-command! s 'create-task "Fresh" plan 1))
      (check-exn exn:fail:taskly? (lambda () (save fresh plan "09:30")))
      (check-false (planning-detail-due-time (save 42 plan #f)))
      (define dated (task-plan 'anytime #f day 'none #f))
      (save 42 dated "09:30")
      (check-exn exn:fail:taskly? (lambda () (save 42 plan "09:30")))
      (check-false (planning-detail-due-time (save 42 plan #f)))
      ;; V1 exchange files must also round-trip the old CLI state.
      (define legacy
        (hasheq 'format "taskly-backup" 'version 1
                'lists (list (hasheq 'id 1 'name "Old" 'icon #f 'color #f))
                'tasks (list (hasheq 'listId 1 'text "Old task" 'completed #f
                                     'dueDate "" 'dueTime "09:30" 'notes ""
                                     'createdAt "2026-01-01" 'priority 0 'tags '()
                                     'subtasks '() 'url ""))))
      (planning-command! s 'restore-backup (legacy-backup->v2 legacy))
      (check-equal? (planning-detail-due-time (planning-task-detail s 1)) "09:30")
      (check-equal? (planning-detail-plan (planning-task-detail s 1)) plan)
      (check-equal? (planning-reminders! s #f #:now-date day #:now-time "23:59") '()))
    (lambda () (close-planning-session! s))))
 (lambda () (delete-directory/files root)))
