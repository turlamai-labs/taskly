#lang racket/base

;; Isolated, fresh experimental format: ordinary V5/V6 clients refuse it.
;; Actual domain mutations and revision/outbox writes use ONE transaction
;; and ONE connection, not two commits across independent databases.
;; Tasks and projects both carry stable global identities; a task value
;; names its project by that identity, never by a device-local integer.
(require db json racket/file racket/path racket/random racket/match racket/list
         "validation.rkt" "model.rkt" "errors.rkt" "planning.rkt" "planning-store.rkt" "planning-session.rkt"
         "planning-wire.rkt" "planning-snapshot-file.rkt" "sync-revisions.rkt"
         (submod "planning-store.rkt" sync-capture)
         (submod "planning-session.rkt" sync-capture)
         (submod "sync-journal.rkt" sync-capture)
         (submod "sync-directory.rkt" planning-transport))
(provide create-sync-planning! sync-planning-command! sync-planning-outbox
         sync-planning-state sync-planning-import!
         sync-planning-directory-publish! sync-planning-directory-receive!
         sync-planning-resolve! sync-planning-local-tasks sync-planning-local-projects)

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
(define (timestamp? v)
  (and (string? v)
       (regexp-match? #px"^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9][+-](?:[01][0-9]|2[0-3]):[0-5][0-9]$" v)
       (civil-day? (substring v 0 10))))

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
           (query-exec conn "CREATE TABLE sync_project_identity (local_id INTEGER PRIMARY KEY, project TEXT UNIQUE NOT NULL, head TEXT UNIQUE NOT NULL REFERENCES sync_revisions(operation))")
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

;; Identity bookkeeping is keyed by entity kind so the same helpers serve
;; tasks and projects. Column names follow the kind for readable SQL.
(define (identity-table kind) (if (eq? kind 'project) "sync_project_identity" "sync_task_identity"))
(define (identity-column kind) (if (eq? kind 'project) "project" "task"))
(define (mapping conn kind entity)
  (query-maybe-row conn (format "SELECT m.local_id,m.head,r.payload FROM ~a m JOIN sync_revisions r ON r.operation=m.head WHERE m.~a=?"
                                (identity-table kind) (identity-column kind)) entity))
(define (set-mapping-head! conn kind entity local head)
  (query-exec conn (format "UPDATE ~a SET head=? WHERE ~a=?" (identity-table kind) (identity-column kind)) head entity)
  (void))
(define (live-local? conn kind id)
  (and id
       (case kind
         [(task) (query-maybe-value conn "SELECT id FROM tasks WHERE id=?" id)]
         [(project) (query-maybe-value conn "SELECT id FROM lists WHERE id=?" id)])))

(define (limited-plan! plan)
  (validate-plan! plan)
  (unless (eq? (task-plan-recurrence plan) 'none)
    (bad "Recurring tasks are not yet supported by sync capture.")))

;; A project is "active" locally while its row exists and its last
;; materialized head is not a deletion. Tasks in a deleted or not yet
;; received project are logically unassigned on this device.
(define (active-project-entity conn local-id)
  (define row (and local-id (mapping-by-local conn local-id)))
  (and row
       (live-local? conn 'project local-id)
       (not (eq? (hash-ref (string->jsexpr (vector-ref row 1)) 'value) 'null))
       (vector-ref row 0)))
(define (mapping-by-local conn local-id)
  (query-maybe-row conn "SELECT m.project,r.payload FROM sync_project_identity m JOIN sync_revisions r ON r.operation=m.head WHERE m.local_id=?" local-id))
(define (local-project conn entity)
  (and (sync-id? entity)
       (let ([id (query-maybe-value conn "SELECT local_id FROM sync_project_identity WHERE project=?" entity)])
         (and id (live-local? conn 'project id) id))))

(define (project-value conn id)
  (define row (query-maybe-row conn "SELECT name,icon,color,created_at FROM lists WHERE id=?" id))
  (unless row (fail "Project row is missing."))
  (define area (query-maybe-value conn "SELECT a.name FROM project_areas p JOIN areas a ON a.id=p.area_id WHERE p.project_id=?" id))
  (hasheq 'name (vector-ref row 0) 'icon (vector-ref row 1) 'color (vector-ref row 2)
          'area (if area area 'null) 'createdAt (vector-ref row 3)))
(define project-keys '(name icon color area createdAt))
(define (validate-project-value! v)
  (unless (and (shape? v project-keys)
               (equal? (hash-ref v 'name) (validate-list-name! (hash-ref v 'name)))
               (string? (hash-ref v 'icon))
               (exact-integer? (hash-ref v 'color))
               (<= -2147483648 (hash-ref v 'color) 2147483647)
               (or (eq? (hash-ref v 'area) 'null)
                   (equal? (hash-ref v 'area) (validate-list-name! (hash-ref v 'area))))
               (timestamp? (hash-ref v 'createdAt)))
    (bad "Unsupported or invalid synchronized project."))
  (void))

;; Full logical task detail. The local integer ID never travels; the
;; project travels as its global identity or null.
(define (task-value conn id)
  (define d (detail conn id))
  (limited-plan! (planning-detail-plan d))
  (hash-set (hash-remove (detail->json d) 'id) 'project
            (let ([entity (active-project-entity conn (planning-detail-project d))])
              (if entity entity 'null))))
;; A revision may name a project this device has deleted or not yet
;; received; the projection is unassigned either way, so both sides of a
;; comparison drop such a reference before checking for out-of-band edits.
(define (normalize-task-value conn v)
  (if (and (hash? v) (sync-id? (hash-ref v 'project #f)) (not (local-project conn (hash-ref v 'project))))
      (hash-set v 'project 'null)
      v))
(define (check-revision-size! op)
  (when (> (bytes-length (jsexpr->bytes op)) max-revision-bytes)
    (bad "Synchronization revision exceeds the size limit.")))
(define (make-revision workspace device kind entity parents value)
  ;; A tombstone carries no business record to validate.
  (unless (eq? value 'null)
    (case kind
      [(task) (validate-value! value)]
      [(project) (validate-project-value! value)]))
  (define op
    (hasheq 'version 1 'kind (symbol->string kind) 'workspace workspace 'device device 'entity entity
            'operation (new-id) 'parents parents 'value value))
  ;; Reject before committing an entity that could never be published.
  (check-revision-size! op)
  op)
(define (append-revision! conn workspace device op)
  (commit-batch-on-connection! conn workspace device (list op) #t)
  (hash-ref op 'operation))
(define (state conn workspace)
  (reconcile-revisions workspace (read-revisions conn)))
(define (entity-state-for st kind entity)
  (for/first ([t (in-list (hash-ref st 'entities))]
              #:when (and (equal? (hash-ref t 'kind) (symbol->string kind))
                          (equal? (hash-ref t 'entity) entity)))
    t))
(define (check-local-id! kind id)
  (unless (and (exact-positive-integer? id) (<= id 9007199254740991))
    (bad "Invalid local ID.")))
;; Precondition of every local edit: the entity has one ready active head
;; and the local projection still equals that head's value.
(define (existing-revision conn workspace kind id)
  (check-local-id! kind id)
  (define row (query-maybe-row conn (format "SELECT m.~a,m.head,r.payload FROM ~a m JOIN sync_revisions r ON r.operation=m.head WHERE m.local_id=?"
                                            (identity-column kind) (identity-table kind)) id))
  (unless row (bad "Entity has no synchronization identity."))
  (define current (entity-state-for (state conn workspace) kind (vector-ref row 0)))
  (unless (and current (equal? (hash-ref current 'status) "active")
               (equal? (hash-ref (car (hash-ref current 'heads)) 'operation) (vector-ref row 1)))
    (bad "Entity has unresolved synchronization changes."))
  (define previous (string->jsexpr (vector-ref row 2)))
  (define projection (case kind [(task) (task-value conn id)] [(project) (project-value conn id)]))
  (unless (equal? (case kind
                    [(task) (normalize-task-value conn (hash-ref previous 'value))]
                    [(project) (hash-ref previous 'value)])
                  projection)
    (fail "Entity changed outside synchronization capture."))
  (values (vector-ref row 0) (vector-ref row 1) (hash-ref previous 'value)))

;; A bounded vertical slice: Inbox/unassigned nonrecurring tasks with an
;; optional synchronized project, plus projects. No new duplicate domain SQL.
(define (sync-planning-command! path workspace device command . args)
  (with-store
   path workspace device
   (lambda (conn)
     (define st (state conn workspace))
     (match (cons command args)
       [(list 'create title plan project)
        (limited-plan! plan)
        (define id (candidate-create-task! conn title plan #:project (local-project conn project)))
        (define task (new-id))
        (define op (make-revision workspace device 'task task '() (task-value conn id)))
        (define head (append-revision! conn workspace device op))
        (query-exec conn "INSERT INTO sync_task_identity VALUES (?,?,?)" id task head)
        id]
       [(or (list 'edit id _ _) (list 'save id _) (list 'complete id _) (list 'reopen id) (list 'delete id))
        (define-values (task parent before) (existing-revision conn workspace 'task id))
        (define result
          (match (cons command args)
            [(list 'edit _ title plan)
             (limited-plan! plan)
             (define old (detail conn id))
             (save-detail! conn id title (planning-detail-project old) plan (planning-detail-notes old)
                           (planning-detail-priority old) (planning-detail-tags old)
                           (planning-detail-subtasks old) (planning-detail-url old)
                           (if (task-plan-deadline plan) (planning-detail-due-time old) #f))
             id]
            [(list 'save _ draft)
             (define a (detail-arguments (lambda (e) (local-project conn e)) draft))
             (apply save-detail! conn id a)
             id]
            [(list 'complete _ day) (candidate-complete! conn id day)]
            [(list 'reopen _) (candidate-reopen! conn id)]
            [(list 'delete _) (candidate-delete-task! conn id)]))
        (define after (if (eq? command 'delete) 'null (task-value conn id)))
        (unless (equal? (normalize-task-value conn before) after)
          (define op (make-revision workspace device 'task task (list parent) after))
          (define head (append-revision! conn workspace device op))
          (set-mapping-head! conn 'task task id head))
        result]
       [(list 'create-project name area icon color)
        (define id (candidate-create-project! conn name #:area area #:icon icon #:color color))
        (define project (new-id))
        (define op (make-revision workspace device 'project project '() (project-value conn id)))
        (define head (append-revision! conn workspace device op))
        (query-exec conn "INSERT INTO sync_project_identity VALUES (?,?,?)" id project head)
        id]
       [(list 'update-project id name area)
        (define-values (project parent before) (existing-revision conn workspace 'project id))
        (candidate-update-project! conn id name #:area area)
        (define after (project-value conn id))
        (unless (equal? before after)
          (define op (make-revision workspace device 'project project (list parent) after))
          (define head (append-revision! conn workspace device op))
          (set-mapping-head! conn 'project project id head))
        id]
       [(list 'delete-project id)
        (define-values (project parent before) (existing-revision conn workspace 'project id))
        ;; Ordinary project deletion detaches tasks. Each synchronized
        ;; task receives its own revision so other devices apply the same
        ;; detachment instead of seeing an out-of-band change.
        (define attached
          (query-rows conn "SELECT m.task,m.local_id FROM sync_task_identity m JOIN tasks t ON t.id=m.local_id WHERE t.list_id=? ORDER BY m.task" id))
        (candidate-delete-project! conn id)
        (for ([row (in-list attached)])
          (define t (entity-state-for st 'task (vector-ref row 0)))
          (when (and t (equal? (hash-ref t 'status) "active"))
            (define local (vector-ref row 1))
            (define after (task-value conn local))
            (unless (equal? (hash-ref (hash-ref (car (hash-ref t 'heads)) 'value) 'project) 'null)
              (define op (make-revision workspace device 'task (vector-ref row 0)
                                        (list (hash-ref (car (hash-ref t 'heads)) 'operation)) after))
              (define head (append-revision! conn workspace device op))
              (set-mapping-head! conn 'task (vector-ref row 0) local head))))
        (define op (make-revision workspace device 'project project (list parent) 'null))
        (define head (append-revision! conn workspace device op))
        (set-mapping-head! conn 'project project id head)
        id]
       [_ (bad "Unsupported experimental synchronization command.")]))))
(define (sync-planning-outbox path workspace device)
  (with-store path workspace device
    (lambda (conn)
      (map string->jsexpr
           (query-list conn "SELECT r.payload FROM sync_outbox o JOIN sync_revisions r USING(operation) ORDER BY o.operation")))))
(define (sync-planning-state path workspace device)
  (with-store path workspace device (lambda (conn) (state conn workspace))))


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
;; The project reference is resolved through a callback so the same
;; validation serves a live connection and a connection-free import check.
(define (detail-arguments resolve-project draft)
  (unless (and (shape? draft editable-keys)
               (or (eq? (hash-ref draft 'project) 'null) (sync-id? (hash-ref draft 'project)))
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
  (list title (resolve-project (hash-ref draft 'project)) plan (optional (hash-ref draft 'notes)) priority tags clean-subs url time))
(define (value->draft v)
  (for/hasheq ([key (in-list editable-keys)])
    (values key (hash-ref v key))))
(define (validate-value! v)
  (unless (eq? v 'null)
    (unless (and (shape? v (append editable-keys '(createdAt completed completedOn)))
                 (string? (hash-ref v 'createdAt))
                 (timestamp? (hash-ref v 'createdAt))
                 (boolean? (hash-ref v 'completed))
                 (if (hash-ref v 'completed)
                     (civil-day? (hash-ref v 'completedOn))
                     (eq? (hash-ref v 'completedOn) 'null)))
      (bad "Unsupported or invalid synchronized task detail."))
    (detail-arguments (lambda (_) #f) (value->draft v))
    (void)))

(define (assert-projection! conn kind row)
  (when row
    (define id (vector-ref row 0))
    (define before (hash-ref (string->jsexpr (vector-ref row 2)) 'value))
    (unless (if (eq? before 'null)
                (not (live-local? conn kind id))
                (equal? (case kind
                          [(task) (task-value conn id)]
                          [(project) (project-value conn id)])
                        (case kind
                          [(task) (normalize-task-value conn before)]
                          [(project) before])))
      (fail "Local projection changed outside synchronization."))))

;; Materialize a causally complete single head using existing domain
;; functions. Remote timestamps are preserved, never regenerated. A
;; tombstone for an unseen entity needs no local integer allocation.
(define (materialize-project! conn t)
  (define project (hash-ref t 'entity))
  (define row (mapping conn 'project project))
  (assert-projection! conn 'project row)
  (unless (equal? (hash-ref t 'status) "conflict")
    (define op (car (hash-ref t 'heads)))
    (define head (hash-ref op 'operation))
    (define v (hash-ref op 'value))
    (unless (and row (equal? head (vector-ref row 1)))
      (define old-id (and row (vector-ref row 0)))
      (define live? (live-local? conn 'project old-id))
      (cond
        [(eq? v 'null)
         (when live? (candidate-delete-project! conn old-id))
         (when row (set-mapping-head! conn 'project project old-id head))]
        ;; A name that collides with another local project cannot be
        ;; materialized yet; the revision is kept and retried on the next
        ;; import instead of blocking every other entity.
        [(and live?
              (with-handlers ([exn:fail:taskly? (lambda (_) #f)])
                (candidate-update-project! conn old-id (hash-ref v 'name) #:area (optional (hash-ref v 'area)))
                #t))
         (query-exec conn "UPDATE lists SET icon=?,color=?,created_at=? WHERE id=?"
                     (hash-ref v 'icon) (hash-ref v 'color) (hash-ref v 'createdAt) old-id)
         (set-mapping-head! conn 'project project old-id head)]
        [(not live?)
         (define id (with-handlers ([exn:fail:taskly? (lambda (_) #f)])
                      (candidate-create-project! conn (hash-ref v 'name) #:area (optional (hash-ref v 'area))
                                                 #:icon (hash-ref v 'icon) #:color (hash-ref v 'color))))
         (when id
           (query-exec conn "UPDATE lists SET created_at=? WHERE id=?" (hash-ref v 'createdAt) id)
           (unless (equal? (project-value conn id) v)
             (fail "Synchronized project projection mismatch."))
           (if row
               (query-exec conn "UPDATE sync_project_identity SET local_id=?,head=? WHERE project=?" id head project)
               (query-exec conn "INSERT INTO sync_project_identity VALUES (?,?,?)" id project head)))]))))

(define (materialize-task! conn t)
  (define task (hash-ref t 'entity))
  (define row (mapping conn 'task task))
  (assert-projection! conn 'task row)
  (unless (equal? (hash-ref t 'status) "conflict")
    (define op (car (hash-ref t 'heads)))
    (define head (hash-ref op 'operation))
    (define v (hash-ref op 'value))
    (unless (and row (equal? head (vector-ref row 1)))
      (define old-id (and row (vector-ref row 0)))
      (define live? (and old-id (live-local? conn 'task old-id)))
      (cond
        [(eq? v 'null)
         (when live? (candidate-delete-task! conn old-id))
         (when row (set-mapping-head! conn 'task task old-id head))]
        [else
         (define plan (json->plan (hash-ref v 'plan)))
         (define title (hash-ref v 'title))
         (define id (if live? old-id (candidate-create-task! conn title plan)))
         (define old (detail conn id))
         (apply save-detail! conn id (detail-arguments (lambda (e) (local-project conn e)) (value->draft v)))
         (when (and (planning-detail-completed old)
                    (or (not (hash-ref v 'completed))
                        (not (equal? (planning-detail-completed-on old) (hash-ref v 'completedOn)))))
           (candidate-reopen! conn id))
         (when (hash-ref v 'completed)
           (candidate-complete! conn id (hash-ref v 'completedOn)))
         ;; Creation is immutable metadata from the originating revision,
         ;; not a user-editable field or the receiving device's time.
         (query-exec conn "UPDATE tasks SET created_at=? WHERE id=?" (hash-ref v 'createdAt) id)
         (unless (equal? (task-value conn id) (normalize-task-value conn v))
           (fail "Synchronized task projection mismatch."))
         (if row
             (query-exec conn "UPDATE sync_task_identity SET local_id=?,head=? WHERE task=?" id head task)
             (query-exec conn "INSERT INTO sync_task_identity VALUES (?,?,?)" id task head))]))))

(define (materialize! conn t)
  (case (string->symbol (hash-ref t 'kind))
    [(project) (materialize-project! conn t)]
    [(task) (materialize-task! conn t)]))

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
       (unless (eq? (hash-ref op 'value) 'null)
         (case (string->symbol (hash-ref op 'kind))
           [(task) (validate-value! (hash-ref op 'value))]
           [(project) (validate-project-value! (hash-ref op 'value))])))
     ;; Projects first so incoming tasks can attach to them.
     (for* ([kind (in-list '("project" "task"))]
            [t (in-list (hash-ref result 'entities))]
            #:when (equal? (hash-ref t 'kind) kind))
       (materialize! conn t))
     result)))

;; Choose an explicitly observed head, including a deletion. Require the
;; exact current conflict set so a stale decision never erases a new edit.
(define (sync-planning-resolve! path workspace device kind entity expected chosen)
  (with-store
   path workspace device
   (lambda (conn)
     (define t (entity-state-for (state conn workspace) kind entity))
     (unless (and t (equal? (hash-ref t 'status) "conflict"))
       (bad "Expected a current entity conflict."))
     (define heads (hash-ref t 'heads))
     (define ids (map (lambda (op) (hash-ref op 'operation)) heads))
     (unless (equal? expected ids) (bad "Synchronization conflict changed."))
     (define selected (findf (lambda (op) (equal? chosen (hash-ref op 'operation))) heads))
     (unless selected (bad "Unknown conflict head."))
     (define v (hash-ref selected 'value))
     (define result
       (commit-batch-on-connection! conn workspace device
                                    (list (make-revision workspace device kind entity ids v)) #t))
     (for ([item (in-list (hash-ref result 'entities))])
       (when (and (equal? (hash-ref item 'kind) (symbol->string kind))
                  (equal? (hash-ref item 'entity) entity))
         (materialize! conn item)))
     result)))

(define (sync-planning-local-tasks path workspace device)
  (with-store
   path workspace device
   (lambda (conn)
     (for/list ([row (in-list (query-rows conn "SELECT m.local_id,m.task FROM sync_task_identity m JOIN tasks t ON t.id=m.local_id ORDER BY m.task"))])
       (hasheq 'localId (vector-ref row 0) 'task (vector-ref row 1)
               'value (task-value conn (vector-ref row 0)))))))
(define (sync-planning-local-projects path workspace device)
  (with-store
   path workspace device
   (lambda (conn)
     (for/list ([row (in-list (query-rows conn "SELECT m.local_id,m.project FROM sync_project_identity m JOIN lists l ON l.id=m.local_id ORDER BY m.project"))])
       (hasheq 'localId (vector-ref row 0) 'project (vector-ref row 1)
               'value (project-value conn (vector-ref row 0)))))))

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
