#lang racket/base

;; Isolated, fresh experimental format: ordinary V5/V6 clients refuse it.
;; Actual domain mutations and revision/outbox writes use ONE transaction
;; and ONE connection, not two commits across independent databases.
(require db json racket/file racket/path racket/random racket/match
         "errors.rkt" "planning.rkt" "planning-store.rkt" "planning-session.rkt"
         "planning-wire.rkt" "planning-snapshot-file.rkt" "sync-task-revisions.rkt"
         (submod "planning-store.rkt" sync-capture)
         (submod "planning-session.rkt" sync-capture)
         (submod "sync-journal.rkt" sync-capture))
(provide create-sync-planning! sync-planning-command! sync-planning-outbox
         sync-planning-state)

(define (bad message) (raise-taskly 'validation 2 message))
(define (fail message) (raise-taskly 'database 4 message))
(define (check-ids workspace device)
  (unless (and (sync-id? workspace) (sync-id? device))
    (bad "Invalid workspace or device identity.")))
(define (new-id)
  (define digits "0123456789abcdef")
  (list->string
   (for*/list ([byte (in-bytes (crypto-random-bytes 16))]
               [n (in-list (list (quotient byte 16) (remainder byte 16)))])
     (string-ref digits n))))
(define (occupied? p)
  (or (file-exists? p) (directory-exists? p) (link-exists? p)))
(define (check-target! path)
  (when (or (occupied? path)
            (for/or ([suffix '("-wal" "-shm" "-journal")])
              (occupied? (string-append (path->string path) suffix))))
    (fail "Experimental sync destination is occupied.")))

(define (create-sync-planning! path workspace device)
  (check-ids workspace device)
  (define target (path->complete-path path))
  (check-target! target)
  (define parent (path-only target))
  (unless (and parent (directory-exists? parent))
    (fail "Experimental sync parent directory is missing."))
  (define stage (make-temporary-file ".taskly-sync-planning-~a" 'directory parent))
  (define staged (build-path stage "planning.sqlite"))
  (dynamic-wind
   void
   (lambda ()
     (prepare-empty-v6! staged)
     (define conn (sqlite3-connect #:database staged #:mode 'read/write))
     (dynamic-wind
      void
      (lambda ()
        (query-exec conn "PRAGMA foreign_keys=ON")
        (call-with-transaction
         conn
         (lambda ()
           (initialize-sync-tables! conn workspace device)
           ;; Keep identity after deletion; local integers never travel.
           (query-exec conn "CREATE TABLE sync_task_identity (local_id INTEGER PRIMARY KEY, task TEXT UNIQUE NOT NULL, head TEXT UNIQUE NOT NULL REFERENCES sync_revisions(operation))")
           (query-exec conn "PRAGMA application_id = 1414744651")
           (query-exec conn "PRAGMA user_version = 7"))))
      (lambda () (disconnect conn)))
     (check-target! target)
     (rename-file-or-directory staged target #f)
     target)
   (lambda () (delete-directory/files stage))))

;; Trusted single-owner experimental API; no host registration, no
;; migration of existing databases, no arbitrary callback on the wire.
(define (with-store path workspace device proc)
  (check-ids workspace device)
  (unless (and (file-exists? path) (not (link-exists? path)))
    (fail "Experimental sync database is missing or invalid."))
  (define conn (sqlite3-connect #:database path #:mode 'read/write))
  (dynamic-wind
   void
   (lambda ()
     (query-exec conn "PRAGMA foreign_keys=ON")
     (call-with-experimental-sync-store
      conn
      (lambda ()
        (call-with-transaction
         conn
         (lambda ()
           (unless (equal? (query-rows conn "SELECT singleton,workspace,device FROM sync_identity")
                           (list (vector 1 workspace device)))
             (fail "Experimental sync database identity mismatch."))
           (proc conn))))))
   (lambda () (disconnect conn))))
(define (limited-plan! plan)
  (validate-plan! plan)
  (unless (eq? (task-plan-recurrence plan) 'none)
    (bad "Recurring tasks are not yet supported by sync capture.")))
(define (project-free-value conn id)
  (define d (detail conn id))
  (unless (not (planning-detail-project d))
    (bad "Project identities are not yet supported by sync capture."))
  (limited-plan! (planning-detail-plan d))
  ;; Full logical task detail, but never the device-local integer ID.
  (hash-remove (detail->json d) 'id))
(define (make-revision workspace device task parents value)
  (hasheq 'version 1 'workspace workspace 'device device 'task task
          'operation (new-id) 'parents parents 'value value))
(define (append-revision! conn workspace device op)
  (commit-batch-on-connection! conn workspace device (list op) #t)
  (hash-ref op 'operation))
(define (existing-revision conn id)
  (unless (and (exact-positive-integer? id) (<= id 9007199254740991))
    (bad "Invalid local task ID."))
  (define row (query-maybe-row conn "SELECT m.task,m.head,r.payload FROM sync_task_identity m JOIN sync_revisions r ON r.operation=m.head WHERE m.local_id=?" id))
  (unless row (bad "Task has no synchronization identity."))
  (define previous (string->jsexpr (vector-ref row 2)))
  (unless (equal? (hash-ref previous 'value) (project-free-value conn id))
    (fail "Task changed outside synchronization capture."))
  (values (vector-ref row 0) (vector-ref row 1) (hash-ref previous 'value)))

;; A bounded vertical slice: actual Inbox/unassigned nonrecurring create,
;; edit title/plan, complete, reopen and delete. No new duplicate domain SQL.
(define (sync-planning-command! path workspace device command . args)
  (with-store
   path workspace device
   (lambda (conn)
     (match (cons command args)
       [(list 'create title plan)
        (limited-plan! plan)
        (define id (candidate-create-task! conn title plan))
        (define task (new-id))
        (define op (make-revision workspace device task '() (project-free-value conn id)))
        (define head (append-revision! conn workspace device op))
        (query-exec conn "INSERT INTO sync_task_identity VALUES (?,?,?)" id task head)
        id]
       [(or (list 'edit id _ _) (list 'complete id _) (list 'reopen id) (list 'delete id))
        (define-values (task parent before) (existing-revision conn id))
        (define result
          (match (cons command args)
            [(list 'edit _ title plan)
             (limited-plan! plan)
             (define old (detail conn id))
             (save-detail! conn id title #f plan (planning-detail-notes old)
                           (planning-detail-priority old) (planning-detail-tags old)
                           (planning-detail-subtasks old) (planning-detail-url old)
                           (if (task-plan-deadline plan) (planning-detail-due-time old) #f))
             id]
            [(list 'complete _ day) (candidate-complete! conn id day)]
            [(list 'reopen _) (candidate-reopen! conn id)]
            [(list 'delete _) (candidate-delete-task! conn id)]))
        (define after (if (eq? command 'delete) 'null (project-free-value conn id)))
        (unless (equal? before after)
          (define op (make-revision workspace device task (list parent) after))
          (define head (append-revision! conn workspace device op))
          (query-exec conn "UPDATE sync_task_identity SET head=? WHERE local_id=?" head id))
        result]
       [_ (bad "Unsupported experimental synchronization task command.")]))))
(define (sync-planning-outbox path workspace device)
  (with-store path workspace device
    (lambda (conn)
      (map string->jsexpr
           (query-list conn "SELECT r.payload FROM sync_outbox o JOIN sync_revisions r USING(operation) ORDER BY o.operation")))))
(define (sync-planning-state path workspace device)
  (with-store path workspace device
    (lambda (conn) (reconcile-task-revisions workspace (read-revisions conn)))))
