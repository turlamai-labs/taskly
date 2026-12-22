#lang racket/base

;; Revision storage shared by the planning database (sync.rkt). The tables
;; live in the product database itself; nothing here opens a file.
(require db json "errors.rkt" "sync-revisions.rkt")
(provide initialize-sync-tables! commit-batch-on-connection! read-revisions)

(define (bad message) (raise-taskly 'validation 2 message))
(define (fail message) (raise-taskly 'database 4 message))
(define (check-identity workspace device)
  (unless (and (sync-id? workspace) (sync-id? device))
    (bad "Invalid synchronization workspace or device identity.")))

;; Must run inside the transaction that creates the domain schema.
(define (initialize-sync-tables! conn workspace device)
  (check-identity workspace device)
  (unless (in-transaction? conn) (fail "Synchronization tables require a transaction."))
  (query-exec conn "CREATE TABLE sync_identity (singleton INTEGER PRIMARY KEY CHECK(singleton=1), workspace TEXT NOT NULL, device TEXT NOT NULL)")
  (query-exec conn "INSERT INTO sync_identity VALUES (1,?,?)" workspace device)
  (query-exec conn "CREATE TABLE sync_revisions (operation TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL)")
  (query-exec conn "CREATE TABLE sync_outbox (operation TEXT PRIMARY KEY NOT NULL REFERENCES sync_revisions(operation))"))

(define (read-revisions conn)
  (for/list ([row (in-list (query-rows conn "SELECT operation,payload FROM sync_revisions ORDER BY operation"))])
    (define op (string->jsexpr (vector-ref row 1)))
    (unless (and (hash? op) (equal? (hash-ref op 'operation #f) (vector-ref row 0)))
      (fail "Synchronization revision identity mismatch."))
    op))

;; Normalize JSON before comparison and storage so persisted replay
;; comparison is independent of input hash iteration order. The reducer
;; validates both existing and proposed revisions before any insertion.
(define (normalize op)
  (with-handlers ([exn:fail? (lambda (_) (bad "Invalid synchronization JSON."))])
    (string->jsexpr (jsexpr->string op))))
(define (operation-id op) (hash-ref op 'operation))
(define (commit-batch-on-connection! conn workspace device ops local?)
  (unless (in-transaction? conn) (fail "Synchronization append requires a transaction."))
  (unless (list? ops) (bad "Expected synchronization revision list."))
  (define incoming (map normalize ops))
  (define existing (read-revisions conn))
  (define result (reconcile-revisions workspace (append existing incoming)))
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
