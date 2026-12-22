#lang racket/base
(require db rackunit racket/file
         "../taskly/planning-snapshot-file.rkt" "../taskly/planning.rkt"
         "../taskly/planning-store.rkt" "../taskly/planning-session.rkt"
         "../taskly/validation.rkt" "../taskly/errors.rkt")
(define root (make-temporary-file "taskly-live-integrity-~a" 'directory))
(define path (build-path root "candidate.db"))
(define count (add1 max-backup-tasks))
(define note-size (* 64 1024))
(define (with-connection proc)
  (define conn (sqlite3-connect #:database path #:mode 'read/write))
  (dynamic-wind void (lambda () (proc conn)) (lambda () (disconnect conn))))
(define (fails-with pattern)
  (lambda (e) (and (exn:fail:taskly? e) (regexp-match? pattern (exn-message e)))))
(dynamic-wind
 void
 (lambda ()
   (prepare-empty-database! path)
   (with-connection
    (lambda (conn)
      (define project (candidate-create-project! conn "Tasks"))
      (query-exec conn "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<?) INSERT INTO tasks(id,list_id,text,completed,created_at) SELECT i,?,'Task',0,'2026-01-01T00:00:00+08:00' FROM n" count project)
      (query-exec conn "INSERT INTO task_plans(task_id,schedule,deadline,recurrence) SELECT id,'anytime',due_date,'none' FROM tasks")
      (query-exec conn "UPDATE tasks SET notes=? WHERE id=1" (make-string note-size #\a))))
   ;; Neither exchange limit is a live database corruption condition.
   (define s (open-planning-session path))
   (dynamic-wind void
    (lambda ()
      (check-equal? (string-length (planning-detail-notes (planning-task-detail s 1))) note-size)
      (check-equal? (planning-detail-id (planning-task-detail s count)) count)
      (check-exn (fails-with #rx"invalid tasks rows")
                 (lambda () (planning-command! s 'export-backup)))
      ;; Oversized export is non-destructive; ordinary mutations still work.
      (check-equal? (string-length (planning-detail-notes (planning-task-detail s 1))) note-size)
      (planning-command! s 'save-detail 1 "Edited" 1 (deadline-plan #f)
                         #f 0 '() '() #f #f)
      (check-false (planning-detail-notes (planning-task-detail s 1)))
      (check-exn (fails-with #rx"invalid tasks rows")
                 (lambda () (planning-command! s 'export-backup)))
      (check-true (planning-command! s 'delete-task count))
      (define backup (planning-command! s 'export-backup))
      (check-equal? (length (hash-ref backup 'tasks)) max-backup-tasks)
      ;; Restore remains bounded too; no deletion may occur on rejection.
      (define oversized (hash-set backup 'tasks (cons (car (hash-ref backup 'tasks)) (hash-ref backup 'tasks))))
      (check-exn (fails-with #rx"invalid tasks rows")
                 (lambda () (planning-command! s 'restore-backup oversized)))
      (check-equal? (planning-command! s 'export-backup) backup))
    (lambda () (close-planning-session! s)))
   (define reopened (open-planning-session path))
   (dynamic-wind void
    (lambda () (check-equal? (planning-detail-title (planning-task-detail reopened 1)) "Edited"))
    (lambda () (close-planning-session! reopened)))
   ;; Relaxing exchange-only caps must not relax relationship validation.
   (with-connection (lambda (conn) (query-exec conn "DELETE FROM task_plans WHERE task_id=1")))
   (check-exn (fails-with #rx"missing task plan") (lambda () (open-planning-session path))))
 (lambda () (delete-directory/files root)))
