#lang racket/base

;; Private experimental SQLite revision journal. Neither this database nor
;; the current V6 database is copied to a synchronization directory.
(require db json racket/file racket/path racket/list
         "errors.rkt" "sync-task-revisions.rkt")
(provide create-sync-journal! open-sync-journal close-sync-journal!
         sync-journal-state sync-journal-append! sync-journal-import!
         sync-journal-outbox sync-journal-ack! sync-journal-workspace)

(struct journal (conn workspace device lock [closed? #:mutable]))
(define (sync-journal-workspace j) (journal-workspace j))
(define application-id 1414744650)
(define (bad message) (raise-taskly 'validation 2 message))
(define (fail message) (raise-taskly 'database 4 message))
(define (occupied? path)
  (or (file-exists? path) (directory-exists? path) (link-exists? path)))
(define (check-identity workspace device)
  (unless (and (sync-id? workspace) (sync-id? device))
    (bad "Invalid synchronization workspace or device identity.")))
(define (check-target! path)
  (when (or (occupied? path)
            (for/or ([suffix '("-wal" "-shm" "-journal")])
              (occupied? (string-append (path->string path) suffix))))
    (fail "Synchronization journal destination is occupied.")))

(define (initialize-sync-tables! conn workspace device)
  (check-identity workspace device)
  (unless (in-transaction? conn) (fail "Synchronization tables require a transaction."))
  (query-exec conn "CREATE TABLE sync_identity (singleton INTEGER PRIMARY KEY CHECK(singleton=1), workspace TEXT NOT NULL, device TEXT NOT NULL)")
  (query-exec conn "INSERT INTO sync_identity VALUES (1,?,?)" workspace device)
  (query-exec conn "CREATE TABLE sync_revisions (operation TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL)")
  (query-exec conn "CREATE TABLE sync_outbox (operation TEXT PRIMARY KEY NOT NULL REFERENCES sync_revisions(operation))"))

(define (create-sync-journal! path workspace device)
  (check-identity workspace device)
  (define target (path->complete-path path))
  (check-target! target)
  (define parent (path-only target))
  (unless (and parent (directory-exists? parent))
    (fail "Synchronization journal parent directory does not exist."))
  (define stage (make-temporary-file ".taskly-sync-~a" 'directory parent))
  (define staged (build-path stage "journal.sqlite"))
  (dynamic-wind
   void
   (lambda ()
     (define conn (sqlite3-connect #:database staged #:mode 'create))
     (dynamic-wind
      void
      (lambda ()
        (query-exec conn "PRAGMA foreign_keys=ON")
        (call-with-transaction
         conn
         (lambda ()
           (initialize-sync-tables! conn workspace device)
           (query-exec conn "PRAGMA application_id = 1414744650")
           (query-exec conn "PRAGMA user_version = 1"))))
      (lambda () (disconnect conn)))
     (check-target! target)
     ;; Non-replacing publication even when another creator raced us.
     (rename-file-or-directory staged target #f)
     target)
   (lambda () (delete-directory/files stage))))

(define (read-revisions conn)
  (for/list ([row (in-list (query-rows conn "SELECT operation,payload FROM sync_revisions ORDER BY operation"))])
    (define op (string->jsexpr (vector-ref row 1)))
    (unless (and (hash? op) (equal? (hash-ref op 'operation #f) (vector-ref row 0)))
      (fail "Synchronization journal operation identity mismatch."))
    op))
(define (state conn workspace)
  (reconcile-task-revisions workspace (read-revisions conn)))

(define (open-sync-journal path workspace device)
  (check-identity workspace device)
  (unless (and (file-exists? path) (not (link-exists? path)))
    (fail "Synchronization journal is missing or invalid."))
  (define conn (sqlite3-connect #:database path #:mode 'read/write))
  (with-handlers ([exn? (lambda (e) (disconnect conn) (raise e))])
    (unless (and (= (query-value conn "PRAGMA application_id") application-id)
                 (= (query-value conn "PRAGMA user_version") 1))
      (fail "Unsupported synchronization journal format."))
    (query-exec conn "PRAGMA foreign_keys=ON")
    (call-with-transaction
     conn
     (lambda ()
       (unless (equal? (query-rows conn "SELECT singleton,workspace,device FROM sync_identity")
                       (list (vector 1 workspace device)))
         (fail "Synchronization journal belongs to another workspace or device."))
       (unless (and (equal? (query-list conn "PRAGMA integrity_check") '("ok"))
                    (null? (query-rows conn "PRAGMA foreign_key_check")))
         (fail "Synchronization journal integrity check failed."))
       (state conn workspace)
       (for ([payload (in-list (query-list conn "SELECT r.payload FROM sync_outbox o JOIN sync_revisions r USING(operation)"))])
         (unless (equal? (hash-ref (string->jsexpr payload) 'device) device)
           (fail "Synchronization outbox contains a foreign device revision.")))))
    (journal conn workspace device (make-semaphore 1) #f)))

(define (with-journal j proc)
  (call-with-semaphore
   (journal-lock j)
   (lambda ()
     (when (journal-closed? j) (fail "Synchronization journal is closed."))
     (call-with-transaction (journal-conn j) (lambda () (proc (journal-conn j)))))))
(define (close-sync-journal! j)
  (call-with-semaphore
   (journal-lock j)
   (lambda ()
     (unless (journal-closed? j)
       (disconnect (journal-conn j))
       (set-journal-closed?! j #t)))))

(define (sync-journal-state j)
  (with-journal j (lambda (conn) (state conn (journal-workspace j)))))

;; Normalize JSON before comparison and storage. This keeps persisted replay
;; comparison independent of input hash iteration order. The reducer validates
;; both old and proposed revisions before any insertion.
(define (normalize op)
  (with-handlers ([exn:fail? (lambda (_) (bad "Invalid synchronization JSON."))])
    (string->jsexpr (jsexpr->string op))))
(define (operation-id op) (hash-ref op 'operation))
(define (commit-batch-on-connection! conn workspace device ops local?)
  (unless (in-transaction? conn) (fail "Synchronization append requires a transaction."))
  (unless (list? ops) (bad "Expected synchronization revision list."))
  (define incoming (map normalize ops))
     (define existing (read-revisions conn))
     (define result (reconcile-task-revisions workspace (append existing incoming)))
     (define known (make-hash))
     (for ([op (in-list existing)]) (hash-set! known (operation-id op) #t))
     (define pending (map operation-id (hash-ref result 'pending)))
     (for ([op (in-list incoming)])
       (define id (operation-id op))
       (define authored-here? (equal? (hash-ref op 'device) device))
       (when (and local? (or (not authored-here?) (member id pending)))
         (bad "Local revision must belong to this device and have complete ancestry."))
       ;; An exact echo is harmless. An unknown revision claiming our device
       ;; identity is not imported; restore/rejoin needs an explicit path.
       (unless (hash-has-key? known id)
         (when (and (not local?) authored-here?)
           (bad "Unknown incoming revision claims this device identity."))
         (query-exec conn "INSERT INTO sync_revisions(operation,payload) VALUES (?,?)"
                     id (jsexpr->string op))
         (when local?
           (query-exec conn "INSERT INTO sync_outbox(operation) VALUES (?)" id))
         (hash-set! known id #t)))
     result)
(define (commit-batch! j ops local?)
  (with-journal
   j
   (lambda (conn)
     (commit-batch-on-connection! conn (journal-workspace j) (journal-device j) ops local?))))
(define (sync-journal-append! j op) (commit-batch! j (list op) #t))
(define (sync-journal-import! j ops) (commit-batch! j ops #f))
(define (sync-journal-outbox j)
  (with-journal
   j
   (lambda (conn)
     (map string->jsexpr
          (query-list conn "SELECT r.payload FROM sync_outbox o JOIN sync_revisions r USING(operation) ORDER BY o.operation")))))

;; Only acknowledge known local operations after the caller has durably
;; published/received them. A retry never queues an already acknowledged
;; operation again. The immutable revision remains in history.
(define (sync-journal-ack! j ids)
  (unless (and (list? ids) (andmap sync-id? ids))
    (bad "Invalid synchronization acknowledgement."))
  (with-journal
   j
   (lambda (conn)
     (for ([id (in-list ids)])
       (define payload (query-maybe-value conn "SELECT payload FROM sync_revisions WHERE operation=?" id))
       (unless (and payload (equal? (hash-ref (string->jsexpr payload) 'device) (journal-device j)))
         (bad "Cannot acknowledge unknown or foreign synchronization revision."))
       (query-exec conn "DELETE FROM sync_outbox WHERE operation=?" id))
     (void))))

;; Shared transaction primitives for the private sync-enabled planning
;; store. Caller owns the same connection, transaction and identity.
(module+ sync-capture
  (provide initialize-sync-tables! commit-batch-on-connection! read-revisions))
