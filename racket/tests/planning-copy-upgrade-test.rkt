#lang racket/base
;; Upgrade copies of databases written by Taskly 0.1–0.3 (the 0.4.0
;; release could not open them). The source is never modified.
(require db rackunit racket/file
         "legacy-database-fixture.rkt"
         "../taskly/planning.rkt"
         "../taskly/planning-store.rkt"
         "../taskly/planning-session.rkt"
         "../taskly/planning-snapshot-file.rkt"
         "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-copy-upgrade-~a" 'directory))
(define day "2026-12-23")
(define (with-db path mode proc)
  (define conn (sqlite3-connect #:database path #:mode mode))
  (dynamic-wind void (lambda () (proc conn)) (lambda () (disconnect conn))))
(define (rows conn sql) (query-rows conn sql))
(define (no-staging?)
  (check-false (for/or ([entry (in-list (directory-list root))])
                 (regexp-match? #rx"^\\.taskly-(snapshot|upgrade)-" (path->string entry)))))
(define (open-and-check target)
  (define s (open-planning-session target))
  (dynamic-wind
   void
   (lambda ()
     (define detail (planning-task-detail s 42))
     (check-equal? (planning-detail-title detail) "Legacy task")
     (check-equal? (planning-detail-plan detail) (deadline-plan "2026-12-03"))
     (check-true (planning-detail-completed detail))
     ;; The 0.2 engine never recorded the completion day; none is invented.
     (check-false (planning-detail-completed-on detail))
     (check-equal? (planning-detail-due-time detail) "09:30")
     (check-equal? (planning-detail-created-at detail) "2026-01-01T08:00:00+08:00")
     (check-equal? (planning-detail-notes detail) "keep")
     (check-false (planning-detail-project (planning-task-detail s 44)))
     ;; A reminder time without a deadline never fired; it is not carried.
     (check-false (planning-detail-due-time (planning-task-detail s 43)))
     (check-exn exn:fail:taskly? (lambda () (planning-task-detail s 99)))
     (define state (planning-snapshot s day #:view 'all))
     (check-equal? (length (planning-state-tasks state)) 3)
     (check-equal? (map planning-project-name (planning-state-projects state)) '("工作"))
     ;; Every row has an initial revision and the identity space is fresh.
     (check-equal? (length (planning-sync-outbox s)) 4)
     (with-db target 'read-only
      (lambda (conn)
       (check-equal? (query-value conn "SELECT COUNT(*) FROM sync_task_identity") 3)
       (check-equal? (query-value conn "SELECT COUNT(*) FROM sync_project_identity") 1)))
     ;; Ordinary edits work on upgraded rows, including completed ones.
     (define edited (planning-command! s 'save-detail 42 "Edited" 1 (deadline-plan "2026-12-03") #f 0 '() '() #f "09:30"))
     (check-equal? (planning-detail-title edited) "Edited")
     (check-equal? (planning-command! s 'complete 44 day) #f)
     (check-equal? (planning-detail-completed-on (planning-task-detail s 44)) day)
     (check-equal? (planning-command! s 'create-task "New" (deadline-plan #f) 1) 100)
     (define backup (planning-command! s 'export-backup))
     (check-equal? (length (hash-ref backup 'tasks)) 4)
     (check-equal? (hash-ref (planning-command! s 'restore-backup backup) 'ok) #t)
     (check-equal? (length (planning-sync-outbox s)) 5))
   (lambda () (close-planning-session! s))))

(dynamic-wind
 void
 (lambda ()
   ;; --- closed 0.2 database -------------------------------------------
   (define source (build-path root "closed.sqlite"))
   (define target (build-path root "closed-upgraded.sqlite"))
   (create-legacy-database! source)
   (define before (file->bytes source))
   (check-equal? (prepare-upgraded-copy! source target) target)
   (check-equal? (file->bytes source) before)
   (with-db source 'read-only
     (lambda (conn)
       (check-equal? (query-value conn "PRAGMA user_version") 5)
       (check-equal? (query-value conn "PRAGMA application_id") 0)
       (check-equal? (query-value conn "SELECT list_id FROM tasks WHERE id=44") 2)
       (check-equal? (query-value conn "SELECT due_time FROM tasks WHERE id=43") "08:15")))
   (with-db target 'read-only
     (lambda (conn)
       (check-equal? (query-value conn "PRAGMA user_version") 7)
       (check-equal? (query-value conn "PRAGMA application_id") application-id)
       (check-equal? (query-list conn "PRAGMA integrity_check") '("ok"))
       (check-equal? (rows conn "PRAGMA foreign_key_check") '())
       ;; Content columns are preserved; only the documented repairs differ.
       (check-equal? (rows conn "SELECT id,list_id,text,due_date,due_time,completed,notes,priority,tags,subtasks,url FROM tasks ORDER BY id")
                     (list (vector 42 1 "Legacy task" "2026-12-03" "09:30" 1 "keep" 2 "[\"work\"]" "[{\"text\":\"check\",\"done\":true}]" "https://example.com")
                           (vector 43 1 "Dormant reminder" sql-null sql-null 0 sql-null 0 sql-null sql-null sql-null)
                           (vector 44 sql-null "Orphaned task" sql-null sql-null 0 sql-null 0 sql-null sql-null sql-null)))
       (check-equal? (rows conn "SELECT task_id,schedule,start_date,deadline,recurrence,anchor,completed_on,successor_id FROM task_plans ORDER BY task_id")
                     (list (vector 42 "anytime" sql-null "2026-12-03" "none" sql-null sql-null sql-null)
                           (vector 43 "anytime" sql-null sql-null "none" sql-null sql-null sql-null)
                           (vector 44 "anytime" sql-null sql-null "none" sql-null sql-null sql-null)))
       (check-equal? (query-value conn "SELECT created_at FROM lists WHERE id=1") "2026-12-13T15:28:42+08:00")
       ;; The 0.2 high-water marks survive so new IDs never collide.
       (check-equal? (query-value conn "SELECT seq FROM sqlite_sequence WHERE name='tasks'") 99)
       (check-equal? (query-value conn "SELECT COUNT(*) FROM sync_revisions") 4)
       (check-equal? (query-value conn "SELECT COUNT(*) FROM sync_outbox") 4)))
   (open-and-check target)
   (no-staging?)
   ;; --- committed write-ahead frames ------------------------------------
   (define open-source (build-path root "open.sqlite"))
   (define open-target (build-path root "open-upgraded.sqlite"))
   (create-legacy-database-with-wal! open-source)
   (define open-before (file->bytes open-source))
   (check-true (file-exists? (string-append (path->string open-source) "-wal")))
   (prepare-upgraded-copy! open-source open-target)
   (check-equal? (file->bytes open-source) open-before)
   (check-true (file-exists? (string-append (path->string open-source) "-wal")))
   (with-db open-target 'read-only
     (lambda (conn)
       (check-equal? (query-value conn "PRAGMA user_version") 7)
       (check-equal? (query-value conn "SELECT COUNT(*) FROM tasks") 3)
       (check-equal? (query-value conn "SELECT text FROM tasks WHERE id=42") "Legacy task")))
   (open-and-check open-target)
   (no-staging?)
   ;; --- 0.3 planning database -------------------------------------------
   (define planning-source (build-path root "planning.sqlite"))
   (define planning-target (build-path root "planning-upgraded.sqlite"))
   (create-legacy-database! planning-source)
   ;; 0.3.0 shape: domain tables without the revision store.
   (with-db planning-source 'read/write (lambda (conn) (upgrade-legacy-store! conn)))
   (with-db planning-source 'read-only
     (lambda (conn) (check-equal? (query-value conn "PRAGMA user_version") 6)))
   (prepare-upgraded-copy! planning-source planning-target)
   (with-db planning-target 'read-only
     (lambda (conn)
       (check-equal? (query-value conn "PRAGMA user_version") 7)
       (check-equal? (query-value conn "PRAGMA application_id") application-id)
       (check-equal? (query-value conn "SELECT COUNT(*) FROM sync_task_identity") 3)))
   (open-and-check planning-target)
   ;; --- refusals ----------------------------------------------------------
   (define refused (build-path root "refused.sqlite"))
   (define taken (build-path root "taken.sqlite"))
   (define bad-date (build-path root "bad-date.sqlite"))
   (define current (build-path root "current.sqlite"))
   (define never (build-path root "never.sqlite"))
   (create-legacy-database! refused)
   (define refused-before (file->bytes refused))
   (check-exn exn:fail:taskly? (lambda () (prepare-upgraded-copy! refused refused)))
   (check-equal? (file->bytes refused) refused-before)
   (call-with-output-file taken (lambda (out) (display "keep" out)))
   (check-exn exn:fail:taskly? (lambda () (prepare-upgraded-copy! refused taken)))
   (check-equal? (file->string taken) "keep")
   (check-exn exn:fail:taskly? (lambda () (prepare-upgraded-copy! (build-path root "absent.sqlite") never)))
   (check-false (file-exists? never))
   ;; A current database is not an upgrade candidate.
   (prepare-empty-database! current)
   (define current-before (file->bytes current))
   (check-exn exn:fail:taskly? (lambda () (prepare-upgraded-copy! current never)))
   (check-false (file-exists? never))
   (check-equal? (file->bytes current) current-before)
   ;; An impossible deadline stops the upgrade before anything is written.
   (create-legacy-database! bad-date)
   (with-db bad-date 'read/write (lambda (conn) (query-exec conn "UPDATE tasks SET due_date='2026-02-30' WHERE id=42")))
   (define bad-before (file->bytes bad-date))
   (define rejected (build-path root "rejected.sqlite"))
   (check-exn exn:fail:taskly? (lambda () (prepare-upgraded-copy! bad-date rejected)))
   (check-false (file-exists? rejected))
   (check-equal? (file->bytes bad-date) bad-before)
   (no-staging?))
 (lambda () (delete-directory/files root)))
