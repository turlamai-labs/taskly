#lang racket/base
;; Trusted local snapshot boundary. Neither paths nor SQL are accepted
;; from the planning wire dispatcher.
(require db racket/file racket/path
         "planning-backup.rkt" "planning-store.rkt" "errors.rkt"
         (only-in "db.rkt" initialize-empty-taskly-schema!))
(provide candidate-write-snapshot! recover-planning-snapshot! prepare-v6-copy!
         prepare-empty-v6!)

(define (fail message) (raise-taskly 'database 4 message))
(define (occupied? path)
  (or (file-exists? path) (directory-exists? path) (link-exists? path)))
(define (sidecars? path)
  (for/or ([suffix '("-wal" "-shm" "-journal")])
    (and (occupied? (string-append (path->string path) suffix)) suffix)))
(define (check-target! path)
  (when (or (occupied? path) (sidecars? path))
    (fail "Snapshot destination or journal already exists.")))
(define (with-readonly path proc)
  (define conn (sqlite3-connect #:database path #:mode 'read-only))
  (dynamic-wind void (lambda () (proc conn)) (lambda () (disconnect conn))))
(define (verify-physical! conn)
  (unless (equal? (query-list conn "PRAGMA integrity_check") '("ok"))
    (fail "SQLite snapshot integrity check failed."))
  (unless (null? (query-rows conn "PRAGMA foreign_key_check"))
    (fail "SQLite snapshot foreign key check failed.")))
(define (verify! conn)
  (unless (= 6 (query-value conn "PRAGMA user_version"))
    (fail "Snapshot requires a prepared V6 database."))
  (verify-physical! conn)
  (candidate-validate-live! conn))

;; The builder may only write within its owned staging directory.
(define (publish-staged! target build!)
  (define dest (path->complete-path target))
  (check-target! dest)
  (define parent (path-only dest))
  (unless (and parent (directory-exists? parent))
    (fail "Snapshot destination directory does not exist."))
  ;; VACUUM INTO requires no active transaction. The serialized session
  ;; owns the connection. SQLite includes committed WAL content itself.
  (define stage (make-temporary-file ".taskly-snapshot-~a" 'directory parent))
  (define staged (build-path stage "snapshot.sqlite"))
  (dynamic-wind
   void
   (lambda ()
     (build! staged)
     (with-readonly staged verify!)
     (when (sidecars? staged)
       (fail "Snapshot is not a standalone database."))
     (check-target! dest)
     ;; Never replace a file, including one created after the first check.
     (rename-file-or-directory staged dest #f)
     dest)
   (lambda () (delete-directory/files stage))))

;; First-run creation is separate from legacy import and activation.
;; The private staged connection uses the same base schema as V5,
;; without enabling WAL or creating any user-visible legacy database.
(define (prepare-empty-v6! target)
  (publish-staged! target
    (lambda (staged)
      (define conn (sqlite3-connect #:database staged #:mode 'create))
      (dynamic-wind
       void
       (lambda ()
         (query-exec conn "PRAGMA foreign_keys=ON")
         (initialize-empty-taskly-schema! conn)
         (migrate-planning-candidate! conn)
         ;; A fresh planning workspace starts with Inbox, not a mandatory
         ;; project. This removes only the private initializer's empty
         ;; default list; existing legacy lists are never affected.
         (query-exec conn "DELETE FROM lists")
         (verify! conn))
       (lambda () (disconnect conn))))))

(define (candidate-write-snapshot! conn target)
  (unless (= 6 (query-value conn "PRAGMA user_version"))
    (fail "Snapshot requires a prepared V6 database."))
  (publish-staged! target
    (lambda (staged)
      (query-exec conn "VACUUM INTO ?" (path->string staged)))))

(define (recover-planning-snapshot! source target)
  (define original (path->complete-path source))
  (unless (and (file-exists? original) (not (sidecars? original)))
    (fail "Recovery requires a standalone snapshot without journals."))
  ;; Recovery creates a fresh file; it never opens the source writable.
  (check-target! (path->complete-path target))
  (with-readonly original
    (lambda (conn)
      (verify! conn)
      (candidate-write-snapshot! conn target))))

;; Migration is deliberately offline and non-destructive. Hosts must
;; close the old writer and obtain user confirmation before selecting a
;; new path. Do not switch configuration or expose this through wire RPC.
(define (legacy-state conn)
  (list (query-rows conn "SELECT * FROM lists ORDER BY id")
        (query-rows conn "SELECT * FROM tasks ORDER BY id")
        (query-rows conn "SELECT name,seq FROM sqlite_sequence WHERE name IN ('lists','tasks') ORDER BY name")))

(define (prepare-v6-copy! source target)
  (define original (path->complete-path source))
  (unless (file-exists? original)
    (fail "V5 database does not exist."))
  (define sidecar (sidecars? original))
  (when sidecar
    (fail (format "Close the V5 database and resolve its journals before upgrading (~a)." sidecar)))
  (check-target! (path->complete-path target))
  (with-readonly original
    (lambda (conn)
      (unless (= 5 (query-value conn "PRAGMA user_version"))
        (fail "Copy upgrade requires a V5 database."))
      (verify-physical! conn)
      (publish-staged! target
        (lambda (staged)
          (query-exec conn "VACUUM INTO ?" (path->string staged))
          (define copy (sqlite3-connect #:database staged #:mode 'read/write))
          (dynamic-wind
           void
           (lambda ()
             (unless (= 5 (query-value copy "PRAGMA user_version"))
               (fail "Staged database is not V5."))
             (query-exec copy "PRAGMA foreign_keys=ON")
             (verify-physical! copy)
             (define before (legacy-state copy))
             (migrate-planning-candidate! copy)
             (unless (equal? before (legacy-state copy))
               (fail "Migration changed legacy data or identity sequence."))
             ;; Verify while still private; publication rechecks after close.
             (verify! copy))
           (lambda () (disconnect copy))))))))
