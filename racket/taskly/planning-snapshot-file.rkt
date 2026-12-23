#lang racket/base
;; Trusted local snapshot boundary. Neither paths nor SQL are accepted
;; from the planning wire dispatcher.
(require db racket/file racket/path
         "planning-backup.rkt" "planning-store.rkt" "sync.rkt" "errors.rkt")
(provide candidate-write-snapshot! recover-planning-snapshot! prepare-empty-database!
         prepare-upgraded-copy!)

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
  (require-store! conn)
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

;; First-run creation. The database is built in a private staging
;; directory and published only after it passes the same checks as a
;; snapshot restore. The workspace and device identities are random and
;; fixed at creation.
(define (prepare-empty-database! target #:workspace [workspace (new-sync-id)] #:device [device (new-sync-id)])
  (publish-staged! target
    (lambda (staged)
      (define conn (sqlite3-connect #:database staged #:mode 'create))
      (dynamic-wind
       void
       (lambda ()
         (query-exec conn "PRAGMA foreign_keys=ON")
         (call-with-transaction
          conn
          (lambda ()
            (create-planning-schema! conn)
            (initialize-sync-store! conn workspace device)))
         (verify! conn))
       (lambda () (disconnect conn))))))

(define (candidate-write-snapshot! conn target)
  (require-store! conn)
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

;; Upgrade a database written by Taskly 0.1–0.3 into a new verified copy.
;; The source is never opened writable: it is copied together with its
;; journals into a private directory, so committed write-ahead frames are
;; replayed exactly as any reader would see them and stale journals from a
;; crashed 0.2 writer cannot block the upgrade. The copy is migrated,
;; given a fresh revision identity space and verified before publication.
(define (prepare-upgraded-copy! source target
                                #:workspace [workspace (new-sync-id)] #:device [device (new-sync-id)])
  (define original (path->complete-path source))
  (unless (file-exists? original) (fail "Previous database does not exist."))
  (define dest (path->complete-path target))
  (check-target! dest)
  (define parent (path-only dest))
  (unless (and parent (directory-exists? parent))
    (fail "Snapshot destination directory does not exist."))
  (define stage (make-temporary-file ".taskly-upgrade-~a" 'directory parent))
  (dynamic-wind
   void
   (lambda ()
     (define copy (build-path stage "source.sqlite"))
     (copy-file original copy)
     (for ([suffix (in-list '("-wal" "-journal"))])
       (define sidecar (string-append (path->string original) suffix))
       (when (file-exists? sidecar)
         (copy-file sidecar (string-append (path->string copy) suffix))))
     (define conn (sqlite3-connect #:database copy #:mode 'read/write))
     (dynamic-wind
      void
      (lambda ()
        (query-exec conn "PRAGMA foreign_keys=ON")
        (upgrade-legacy-store! conn)
        (call-with-transaction conn
          (lambda () (initialize-sync-store! conn workspace device)))
        ;; Every row receives an initial revision, as a restored backup does.
        (sync-reset! conn workspace device)
        (verify! conn)
        (candidate-write-snapshot! conn dest))
      (lambda () (disconnect conn))))
   (lambda () (delete-directory/files stage))))
