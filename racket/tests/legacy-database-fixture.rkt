#lang racket/base
;; Test-only fixture: a database exactly as Taskly 0.1–0.2 wrote it
;; (user_version 5, no application_id). Shared by core tests, host tests
;; and the real-window recovery verifier. Never used by the product.
(require db racket/file racket/path)
(provide create-legacy-database! create-legacy-database-with-wal!)

(define schema
  '("CREATE TABLE lists (\n    id INTEGER PRIMARY KEY AUTOINCREMENT,\n    name TEXT NOT NULL,\n    icon TEXT,\n    color INTEGER,\n    created_at TEXT NOT NULL\n)"
    "CREATE TABLE tasks (\n    id INTEGER PRIMARY KEY AUTOINCREMENT,\n    list_id INTEGER,\n    text TEXT NOT NULL,\n    due_date TEXT,\n    due_time TEXT,\n    completed INTEGER DEFAULT 0,\n    created_at TEXT NOT NULL,\n    notes TEXT, priority INTEGER DEFAULT 0, tags TEXT, subtasks TEXT, url TEXT,\n    FOREIGN KEY (list_id) REFERENCES lists (id)\n)"
    "CREATE INDEX idx_tasks_list_id ON tasks(list_id)"
    "CREATE INDEX idx_tasks_completed ON tasks(completed)"
    "CREATE INDEX idx_tasks_due_date ON tasks(due_date)"))

;; Rows mirror a real 0.2 database: fractional-second timestamps, a task
;; whose list was deleted, a completed task and a reminder time.
(define (seed! conn)
  (query-exec conn "INSERT INTO lists(id,name,icon,color,created_at) VALUES(1,'工作','📋',-16745729,'2026-12-13T15:28:42.0000000+08:00')")
  (query-exec conn "INSERT INTO tasks(id,list_id,text,due_date,due_time,completed,created_at,notes,priority,tags,subtasks,url) VALUES(42,1,'Legacy task','2026-12-03','09:30',1,'2026-01-01T08:00:00.1234567+08:00','keep',2,'[\"work\"]','[{\"text\":\"check\",\"done\":true}]','https://example.com')")
  (query-exec conn "INSERT INTO tasks(id,list_id,text,due_time,completed,created_at) VALUES(43,1,'Dormant reminder','08:15',0,'2026-01-01T08:00:00.7654321+08:00')")
  (query-exec conn "INSERT INTO tasks(id,list_id,text,completed,created_at) VALUES(44,2,'Orphaned task',0,'2026-01-02T08:00:00+08:00')")
  (query-exec conn "INSERT INTO tasks(id,list_id,text,completed,created_at) VALUES(99,1,'Deleted',0,'2026-01-01')")
  (query-exec conn "DELETE FROM tasks WHERE id=99")
  (query-exec conn "PRAGMA user_version = 5"))

(define (standalone? path)
  (for/and ([suffix (in-list '("-wal" "-shm" "-journal"))])
    (define sidecar (string-append (path->string path) suffix))
    (not (or (file-exists? sidecar) (directory-exists? sidecar) (link-exists? sidecar)))))

;; A closed 0.2 database: one standalone file without journals.
(define (create-legacy-database! path)
  (define target (path->complete-path path))
  (when (or (file-exists? target) (directory-exists? target) (link-exists? target))
    (error 'legacy-database-fixture "Fixture destination must not exist."))
  (define dir (make-temporary-file "taskly-legacy-seed-~a" 'directory (path-only target)))
  (dynamic-wind
   void
   (lambda ()
     (define seed (build-path dir "seed.sqlite"))
     (define conn (sqlite3-connect #:database seed #:mode 'create))
     (dynamic-wind
      void
      (lambda ()
        (for ([sql (in-list schema)]) (query-exec conn sql))
        (seed! conn)
        (query-exec conn "VACUUM INTO ?" (path->string target)))
      (lambda () (disconnect conn)))
     (unless (standalone? target)
       (error 'legacy-database-fixture "SQLite did not produce a standalone fixture.")))
   (lambda () (delete-directory/files dir))))

;; A 0.2 database that was not closed cleanly: committed frames remain in
;; the write-ahead log. Any reader sees them; the upgrade must too.
(define (create-legacy-database-with-wal! path)
  (define target (path->complete-path path))
  (when (or (file-exists? target) (directory-exists? target) (link-exists? target))
    (error 'legacy-database-fixture "Fixture destination must not exist."))
  (define dir (make-temporary-file "taskly-legacy-wal-~a" 'directory (path-only target)))
  (dynamic-wind
   void
   (lambda ()
     (define seed (build-path dir "seed.sqlite"))
     (define conn (sqlite3-connect #:database seed #:mode 'create))
     (dynamic-wind
      void
      (lambda ()
        (query-value conn "PRAGMA journal_mode=WAL")
        (query-value conn "PRAGMA wal_autocheckpoint=0")
        (for ([sql (in-list schema)]) (query-exec conn sql))
        (seed! conn)
        ;; Keep the committed frames out of the main file: copy the
        ;; database and its log before any checkpoint can run.
        (copy-file seed target)
        (copy-file (string-append (path->string seed) "-wal")
                   (string-append (path->string target) "-wal")))
      (lambda () (disconnect conn))))
   (lambda () (delete-directory/files dir))))
