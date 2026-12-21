#lang racket/base

;; Isolated, fresh experimental format: ordinary V5/V6 clients refuse it.
;; Actual domain mutations and revision/outbox writes use ONE transaction
;; and ONE connection, not two commits across independent databases.
(require db json racket/file racket/path racket/random racket/match racket/list
         "validation.rkt" "model.rkt" "errors.rkt" "planning.rkt" "planning-store.rkt" "planning-session.rkt"
         "planning-wire.rkt" "planning-snapshot-file.rkt" "sync-task-revisions.rkt"
         (submod "planning-store.rkt" sync-capture)
         (submod "planning-session.rkt" sync-capture)
         (submod "sync-journal.rkt" sync-capture)
         (submod "sync-directory.rkt" planning-transport))
(provide create-sync-planning! sync-planning-command! sync-planning-outbox
         sync-planning-state sync-planning-import!
         sync-planning-directory-publish! sync-planning-directory-receive!
         sync-planning-resolve! sync-planning-local-tasks)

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
(define (check-revision-size! op)
  (when (> (bytes-length (jsexpr->bytes op)) max-revision-bytes)
    (bad "Synchronization revision exceeds the size limit.")))
(define (make-revision workspace device task parents value)
  (validate-value! value)
  (define op
    (hasheq 'version 1 'workspace workspace 'device device 'task task
            'operation (new-id) 'parents parents 'value value))
  ;; Reject before committing a task that could never be published.
  (check-revision-size! op)
  op)
(define (append-revision! conn workspace device op)
  (commit-batch-on-connection! conn workspace device (list op) #t)
  (hash-ref op 'operation))
(define (task-state-for conn workspace task)
  (for/first ([t (in-list (hash-ref (reconcile-task-revisions workspace (read-revisions conn)) 'tasks))]
              #:when (equal? (hash-ref t 'task) task))
    t))
(define (existing-revision conn workspace id)
  (unless (and (exact-positive-integer? id) (<= id 9007199254740991))
    (bad "Invalid local task ID."))
  (define row (query-maybe-row conn "SELECT m.task,m.head,r.payload FROM sync_task_identity m JOIN sync_revisions r ON r.operation=m.head WHERE m.local_id=?" id))
  (unless row (bad "Task has no synchronization identity."))
  (define current (task-state-for conn workspace (vector-ref row 0)))
  (unless (and current (equal? (hash-ref current 'status) "active")
               (equal? (hash-ref (car (hash-ref current 'heads)) 'operation) (vector-ref row 1)))
    (bad "Task has unresolved synchronization changes."))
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
       [(or (list 'edit id _ _) (list 'save id _) (list 'complete id _) (list 'reopen id) (list 'delete id))
        (define-values (task parent before) (existing-revision conn workspace id))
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
            [(list 'save _ draft)
             (apply save-detail! conn id (detail-arguments draft))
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


;; Same canonical editable shape for local full-detail saves and remote
;; application. Existing V6 validators own text, tags, priority, subtasks,
;; URL and plan semantics. The sync adapter rejects noncanonical values
;; instead of silently changing a received immutable revision.
(define editable-keys '(project title notes priority tags subtasks url dueTime plan))
(define (shape? v keys)
  (and (hash? v) (= (hash-count v) (length keys))
       (andmap (lambda (key) (hash-has-key? v key)) keys)))
(define (optional v) (if (eq? v 'null) #f v))
(define (nullable-text? v) (or (eq? v 'null) (string? v)))
(define (detail-arguments draft)
  (unless (and (shape? draft editable-keys)
               (eq? (hash-ref draft 'project) 'null)
               (nullable-text? (hash-ref draft 'notes))
               (nullable-text? (hash-ref draft 'url))
               (nullable-text? (hash-ref draft 'dueTime))
               (list? (hash-ref draft 'subtasks)))
    (bad "Unsupported or invalid synchronized task draft."))
  (define title (hash-ref draft 'title))
  (define plan (json->plan (hash-ref draft 'plan)))
  (limited-plan! plan)
  (define priority (validate-task-priority! (hash-ref draft 'priority)))
  (define tags (validate-task-tags! (hash-ref draft 'tags)))
  (define subs
    (for/list ([s (in-list (hash-ref draft 'subtasks))])
      (unless (shape? s '(text done)) (bad "Invalid synchronized subtask."))
      (subtask (hash-ref s 'text) (hash-ref s 'done))))
  (define clean-subs (validate-task-subtasks! subs))
  (define url (validate-task-url! (optional (hash-ref draft 'url))))
  (define time (optional (hash-ref draft 'dueTime)))
  (unless (and (equal? title (validate-task-text! title))
               (equal? (hash-ref draft 'plan) (plan->json plan))
               (equal? tags (hash-ref draft 'tags))
               (equal? clean-subs subs)
               (equal? (if url url 'null) (hash-ref draft 'url))
               (or (not time)
                   (and (task-plan-deadline plan)
                        (regexp-match? #px"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$" time))))
    (bad "Noncanonical synchronized task draft or invalid reminder time."))
  (list title #f plan (optional (hash-ref draft 'notes)) priority tags clean-subs url time))
(define (value->draft v)
  (for/hasheq ([key (in-list editable-keys)])
    (values key (hash-ref v key))))
(define (validate-value! v)
  (unless (eq? v 'null)
    (unless (and (shape? v (append editable-keys '(createdAt completed completedOn)))
                 (string? (hash-ref v 'createdAt))
                 (regexp-match? #px"^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9][+-](?:[01][0-9]|2[0-3]):[0-5][0-9]$"
                                (hash-ref v 'createdAt))
                 (civil-day? (substring (hash-ref v 'createdAt) 0 10))
                 (boolean? (hash-ref v 'completed))
                 (if (hash-ref v 'completed)
                     (civil-day? (hash-ref v 'completedOn))
                     (eq? (hash-ref v 'completedOn) 'null)))
      (bad "Unsupported or invalid synchronized task detail."))
    (detail-arguments (value->draft v))
    (void)))

(define (mapping conn task)
  (query-maybe-row conn "SELECT m.local_id,m.head,r.payload FROM sync_task_identity m JOIN sync_revisions r ON r.operation=m.head WHERE m.task=?" task))
(define (assert-projection! conn row)
  (when row
    (define id (vector-ref row 0))
    (define before (hash-ref (string->jsexpr (vector-ref row 2)) 'value))
    (unless (if (eq? before 'null)
                (not (query-maybe-value conn "SELECT id FROM tasks WHERE id=?" id))
                (equal? (project-free-value conn id) before))
      (fail "Local task projection changed outside synchronization."))))

;; Materialize a causally complete single head using existing task domain
;; functions. Remote timestamps are preserved, never regenerated. A
;; tombstone for an unseen task needs no local integer allocation.
(define (materialize! conn t)
  (define task (hash-ref t 'task))
  (define row (mapping conn task))
  (assert-projection! conn row)
  (unless (equal? (hash-ref t 'status) "conflict")
    (define op (car (hash-ref t 'heads)))
    (define head (hash-ref op 'operation))
    (define v (hash-ref op 'value))
    (unless (and row (equal? head (vector-ref row 1)))
      (define old-id (and row (vector-ref row 0)))
      (define live? (and old-id (query-maybe-value conn "SELECT id FROM tasks WHERE id=?" old-id)))
      (cond
        [(eq? v 'null)
         (when live? (candidate-delete-task! conn old-id))
         (when row
           (query-exec conn "UPDATE sync_task_identity SET head=? WHERE task=?" head task))]
        [else
         (define plan (json->plan (hash-ref v 'plan)))
         (define title (hash-ref v 'title))
         (define id (if live? old-id (candidate-create-task! conn title plan)))
         (define old (detail conn id))
         (apply save-detail! conn id (detail-arguments (value->draft v)))
         (when (and (planning-detail-completed old)
                    (or (not (hash-ref v 'completed))
                        (not (equal? (planning-detail-completed-on old) (hash-ref v 'completedOn)))))
           (candidate-reopen! conn id))
         (when (hash-ref v 'completed)
           (candidate-complete! conn id (hash-ref v 'completedOn)))
         ;; Creation is immutable metadata from the originating revision,
         ;; not a user-editable field or the receiving device's time.
         (query-exec conn "UPDATE tasks SET created_at=? WHERE id=?" (hash-ref v 'createdAt) id)
         (unless (equal? (project-free-value conn id) v)
           (fail "Synchronized task projection mismatch."))
         (if row
             (query-exec conn "UPDATE sync_task_identity SET local_id=?,head=? WHERE task=?" id head task)
             (query-exec conn "INSERT INTO sync_task_identity VALUES (?,?,?)" id task head))]))))

(define (sync-planning-import! path workspace device ops)
  (with-store
   path workspace device
   (lambda (conn)
     ;; The common journal validates identities/graph and atomically
     ;; stages the batch; invalid detail or failed application rolls back
     ;; every new revision as well as all domain mutations.
     (define result (commit-batch-on-connection! conn workspace device ops #f))
     (for ([op (in-list ops)])
       (check-revision-size! op)
       (validate-value! (hash-ref op 'value)))
     (for ([t (in-list (hash-ref result 'tasks))]) (materialize! conn t))
     result)))

;; Choose an explicitly observed head, including a deletion. Require the
;; exact current conflict set so a stale decision never erases a new edit.
(define (sync-planning-resolve! path workspace device task expected chosen)
  (with-store
   path workspace device
   (lambda (conn)
     (define t (task-state-for conn workspace task))
     (unless (and t (equal? (hash-ref t 'status) "conflict"))
       (bad "Expected a current task conflict."))
     (define heads (hash-ref t 'heads))
     (define ids (map (lambda (op) (hash-ref op 'operation)) heads))
     (unless (equal? expected ids) (bad "Synchronization conflict changed."))
     (define selected (findf (lambda (op) (equal? chosen (hash-ref op 'operation))) heads))
     (unless selected (bad "Unknown conflict head."))
     (define v (hash-ref selected 'value))
     (validate-value! v)
     (define result
       (commit-batch-on-connection! conn workspace device
                                    (list (make-revision workspace device task ids v)) #t))
     (for ([item (in-list (hash-ref result 'tasks))]) (materialize! conn item))
     result)))

(define (sync-planning-local-tasks path workspace device)
  (with-store
   path workspace device
   (lambda (conn)
     (for/list ([row (in-list (query-rows conn "SELECT m.local_id,m.task FROM sync_task_identity m JOIN tasks t ON t.id=m.local_id ORDER BY m.task"))])
       (hasheq 'localId (vector-ref row 0) 'task (vector-ref row 1)
               'value (project-free-value conn (vector-ref row 0)))))))

(define (sync-planning-directory-publish! path workspace device root)
  (for/sum ([op (in-list (sync-planning-outbox path workspace device))])
    (publish-directory-revision! root workspace op)
    ;; Verified local publication precedes acknowledgement, as for the
    ;; standalone journal. A failed acknowledgement leaves a safe retry.
    (with-store
     path workspace device
     (lambda (conn)
       (query-exec conn "DELETE FROM sync_outbox WHERE operation=?" (hash-ref op 'operation))))
    1))
(define (sync-planning-directory-receive! path workspace device root)
  (sync-planning-import! path workspace device (read-directory-revisions root workspace)))
