#lang racket/base
;; Test-only fixture factory shared by the adapter and real-window verifier.
;; SQLite on some platforms keeps journal sidecars after disconnect even
;; when the journal mode was switched. Build the fixture with Taskly's
;; actual V5 schema, then VACUUM INTO a distinct standalone file.
(require db racket/file racket/path "../../racket/taskly/db.rkt")
(provide create-offline-v5!)

(define (assert-standalone! path)
  (unless (file-exists? path)
    (error 'offline-v5-fixture "SQLite did not produce the standalone fixture."))
  (for ([suffix (in-list '("-wal" "-shm" "-journal"))])
    (define sidecar (string-append (path->string path) suffix))
    (when (or (file-exists? sidecar) (directory-exists? sidecar) (link-exists? sidecar))
      (error 'offline-v5-fixture "Unexpected fixture sidecar: ~a" suffix))))

(define (create-offline-v5! path)
  (define target (path->complete-path path))
  (when (or (file-exists? target) (directory-exists? target) (link-exists? target))
    (error 'offline-v5-fixture "Fixture destination must not exist."))
  (define dir (make-temporary-file "taskly-v5-seed-~a" 'directory (path-only target)))
  (dynamic-wind
   void
   (lambda ()
     (define seed (create-taskly-db (build-path dir "seed.sqlite")))
     (dynamic-wind
      void
      (lambda ()
        (define conn (taskly-db-connection seed))
        (unless (= 5 (query-value conn "PRAGMA user_version"))
          (error 'offline-v5-fixture "Expected V5 seed schema."))
        (query-exec conn "VACUUM INTO ?" (path->string target)))
      (lambda () (close-taskly-db seed)))
     (assert-standalone! target)
     (define conn (sqlite3-connect #:database target #:mode 'read-only))
     (dynamic-wind
      void
      (lambda ()
        (unless (and (= 5 (query-value conn "PRAGMA user_version"))
                     (equal? '("ok") (query-list conn "PRAGMA integrity_check"))
                     (zero? (query-value conn "SELECT count(*) FROM tasks")))
          (error 'offline-v5-fixture "Invalid standalone V5 fixture.")))
      (lambda () (disconnect conn)))
     (assert-standalone! target))
   ;; Only this test-owned seed directory is deleted. Never remove a
   ;; journal from the source selected by a real user.
   (lambda () (delete-directory/files dir))))
