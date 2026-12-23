#lang racket/base

;; Revision capture for the planning database. The domain tables are the
;; local projection of an immutable revision graph stored in the same
;; SQLite file. Local edits append a revision and queue it in the outbox
;; inside the transaction that changes the domain row; remote revisions
;; are applied to the projection without producing new revisions.
;;
;; Entities: task, project, focus (one per day) and order (one per
;; workspace). Every entity has a stable random identity; local integer
;; IDs never leave the device. See docs/SYNC-REVISIONS.md.
(require db json racket/random racket/match racket/list racket/string
         "errors.rkt" "planning.rkt" "planning-store.rkt" "validation.rkt" "model.rkt"
         "sync-revisions.rkt" "sync-journal.rkt" "sync-directory.rkt")
(provide initialize-sync-store! sync-identity new-sync-id adopt-task! adopt-project!
         record-task! record-task-change! tombstone-task! resurrect-task!
         record-project! record-project-change! tombstone-project!
         record-focus! record-order! task-entity
         sync-outbox sync-state sync-conflicts sync-import! sync-ack! sync-reset!
         sync-resolve!)

(define max-revision-bytes (* 1024 1024))
(define (bad message) (raise-taskly 'validation 2 message))
(define (fail message) (raise-taskly 'database 4 message))
(define (new-sync-id)
  (define digits "0123456789abcdef")
  (list->string
   (for*/list ([byte (in-bytes (crypto-random-bytes 16))]
               [n (in-list (list (quotient byte 16) (remainder byte 16)))])
     (string-ref digits n))))
(define (check-identity workspace device)
  (unless (and (sync-id? workspace) (sync-id? device))
    (bad "Invalid workspace or device identity.")))

;; Must run inside the transaction that creates the domain schema. The
;; version stamp is written last so a partial store never opens.
(define (initialize-sync-store! conn workspace device)
  (check-identity workspace device)
  (initialize-sync-tables! conn workspace device)
  (query-exec conn "CREATE TABLE sync_task_identity (local_id INTEGER PRIMARY KEY, task TEXT UNIQUE NOT NULL, head TEXT UNIQUE NOT NULL REFERENCES sync_revisions(operation))")
  (query-exec conn "CREATE TABLE sync_project_identity (local_id INTEGER PRIMARY KEY, project TEXT UNIQUE NOT NULL, head TEXT UNIQUE NOT NULL REFERENCES sync_revisions(operation))")
  (query-exec conn "CREATE TABLE sync_entity_head (kind TEXT NOT NULL, entity TEXT NOT NULL, head TEXT NOT NULL REFERENCES sync_revisions(operation), PRIMARY KEY(kind,entity))")
  (query-exec conn "PRAGMA application_id = 1414744651")
  (query-exec conn "PRAGMA user_version = 7"))
(define (sync-identity conn)
  (define row (query-maybe-row conn "SELECT workspace,device FROM sync_identity WHERE singleton=1"))
  (unless row (fail "Planning database has no synchronization identity."))
  (values (vector-ref row 0) (vector-ref row 1)))

;; Identity bookkeeping keyed by entity kind.
(define (identity-table kind) (if (eq? kind 'project) "sync_project_identity" "sync_task_identity"))
(define (identity-column kind) (if (eq? kind 'project) "project" "task"))
(define (mapping conn kind entity)
  (query-maybe-row conn (format "SELECT m.local_id,m.head,r.payload FROM ~a m JOIN sync_revisions r ON r.operation=m.head WHERE m.~a=?"
                                (identity-table kind) (identity-column kind)) entity))
(define (mapping-by-local conn kind local-id)
  (query-maybe-row conn (format "SELECT m.~a,m.head,r.payload FROM ~a m JOIN sync_revisions r ON r.operation=m.head WHERE m.local_id=?"
                                (identity-column kind) (identity-table kind)) local-id))
(define (set-mapping-head! conn kind entity local head)
  (query-exec conn (format "UPDATE ~a SET head=? WHERE ~a=?" (identity-table kind) (identity-column kind)) head entity)
  (void))
(define (live-local? conn kind id)
  (and id
       (case kind
         [(task) (query-maybe-value conn "SELECT id FROM tasks WHERE id=?" id)]
         [(project) (query-maybe-value conn "SELECT id FROM lists WHERE id=?" id)])))
(define (singleton-head conn kind entity)
  (query-maybe-value conn "SELECT head FROM sync_entity_head WHERE kind=? AND entity=?" (symbol->string kind) entity))
(define (set-singleton-head! conn kind entity head)
  (query-exec conn "INSERT INTO sync_entity_head(kind,entity,head) VALUES(?,?,?) ON CONFLICT(kind,entity) DO UPDATE SET head=excluded.head"
              (symbol->string kind) entity head))
(define (task-entity conn id)
  (define row (query-maybe-row conn "SELECT task,head FROM sync_task_identity WHERE local_id=?" id))
  (and row (vector-ref row 0)))

(define (timestamp? v)
  (and (string? v)
       (regexp-match? #px"^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9][+-](?:[01][0-9]|2[0-3]):[0-5][0-9]$" v)
       (civil-day? (substring v 0 10))))

;; ---- values -------------------------------------------------------------
(define (active-project-entity conn local-id)
  (define row (and local-id (mapping-by-local conn 'project local-id)))
  (and row
       (live-local? conn 'project local-id)
       (not (eq? (hash-ref (string->jsexpr (vector-ref row 2)) 'value) 'null))
       (vector-ref row 0)))
(define (local-project conn entity)
  (and (sync-id? entity)
       (let ([id (query-maybe-value conn "SELECT local_id FROM sync_project_identity WHERE project=?" entity)])
         (and id (live-local? conn 'project id) id))))
(define (local-task conn entity)
  (and (sync-id? entity)
       (let ([id (query-maybe-value conn "SELECT local_id FROM sync_task_identity WHERE task=?" entity)])
         (and id (live-local? conn 'task id) id))))

(define (project-value conn id)
  (define row (query-maybe-row conn "SELECT name,icon,color,created_at FROM lists WHERE id=?" id))
  (unless row (fail "Project row is missing."))
  (define area (query-maybe-value conn "SELECT a.name FROM project_areas p JOIN areas a ON a.id=p.area_id WHERE p.project_id=?" id))
  (hasheq 'name (vector-ref row 0) 'icon (vector-ref row 1) 'color (vector-ref row 2)
          'area (if area area 'null) 'createdAt (vector-ref row 3)))
(define (project-keys) '(name icon color area createdAt))
(define (shape? v keys)
  (and (hash? v) (= (hash-count v) (length keys))
       (andmap (lambda (key) (hash-has-key? v key)) keys)))
(define (validate-project-value! v)
  (unless (and (shape? v (project-keys))
               (equal? (hash-ref v 'name) (validate-list-name! (hash-ref v 'name)))
               (string? (hash-ref v 'icon))
               (exact-integer? (hash-ref v 'color))
               (<= -2147483648 (hash-ref v 'color) 2147483647)
               (or (eq? (hash-ref v 'area) 'null)
                   (equal? (hash-ref v 'area) (validate-list-name! (hash-ref v 'area))))
               (timestamp? (hash-ref v 'createdAt)))
    (bad "Unsupported or invalid synchronized project.")))

(define editable-keys '(project title notes priority tags subtasks url dueTime plan))
(define task-keys (append editable-keys '(createdAt completed completedOn successor)))
(define (optional v) (if (eq? v 'null) #f v))
(define (nullable-text? v) (or (eq? v 'null) (string? v)))
;; Canonical editable arguments for save-task-detail!, validated through
;; the product validators. Noncanonical input is rejected, never fixed.
(define (detail-arguments resolve-project draft)
  (unless (and (shape? draft editable-keys)
               (or (eq? (hash-ref draft 'project) 'null) (sync-id? (hash-ref draft 'project)))
               (nullable-text? (hash-ref draft 'notes))
               (or (not (string? (hash-ref draft 'notes)))
                   (<= (string-length (hash-ref draft 'notes)) max-notes-length))
               (nullable-text? (hash-ref draft 'url))
               (nullable-text? (hash-ref draft 'dueTime))
               (list? (hash-ref draft 'subtasks)))
    (bad "Unsupported or invalid synchronized task draft."))
  (define title (hash-ref draft 'title))
  (define plan (json->plan (hash-ref draft 'plan)))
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
  (for/hasheq ([key (in-list editable-keys)]) (values key (hash-ref v key))))
(define (validate-task-value! v)
  (unless (and (shape? v task-keys)
               (timestamp? (hash-ref v 'createdAt))
               (boolean? (hash-ref v 'completed))
               ;; A completed task may have no completion day: 0.2 never
               ;; recorded one and the upgrade copy must not invent it.
               (if (hash-ref v 'completed)
                   (nullable-day? (hash-ref v 'completedOn))
                   (eq? (hash-ref v 'completedOn) 'null))
               (or (eq? (hash-ref v 'successor) 'null) (sync-id? (hash-ref v 'successor))))
    (bad "Unsupported or invalid synchronized task detail."))
  (detail-arguments (lambda (_) #f) (value->draft v))
  (void))
(define (nullable-day? v) (or (eq? v 'null) (civil-day? v)))
(define (validate-list-value! kind v)
  (unless (and (shape? v (if (eq? kind 'focus) '(day tasks) '(tasks)))
               (list? (hash-ref v 'tasks)) (andmap sync-id? (hash-ref v 'tasks))
               (equal? (hash-ref v 'tasks) (remove-duplicates (hash-ref v 'tasks)))
               (or (not (eq? kind 'focus)) (civil-day? (hash-ref v 'day))))
    (bad "Unsupported or invalid synchronized task list.")))

;; Full logical task detail. The local integer never travels; project and
;; successor travel as global identities or null.
(define (task-value conn id)
  (define d (task-detail conn id))
  (define successor (and (planning-detail-successor d)
                         (task-entity conn (planning-detail-successor d))))
  (hash-set (hash-set (hash-remove (detail->json d) 'id) 'project
                      (let ([entity (active-project-entity conn (planning-detail-project d))])
                        (if entity entity 'null)))
            'successor (if successor successor 'null)))
;; A revision may name an entity this device has deleted or not yet
;; received; the projection is unassigned either way, so both sides drop
;; such a reference before comparing.
(define (normalize-task-value conn v)
  (for/fold ([v v]) ([key (in-list '(project successor))])
    (if (and (hash? v) (sync-id? (hash-ref v key #f)) (not ((if (eq? key 'project) local-project local-task) conn (hash-ref v key))))
        (hash-set v key 'null)
        v)))
(define (focus-value conn day)
  (hasheq 'day day
          'tasks (for/list ([id (in-list (query-list conn "SELECT task_id FROM daily_focus WHERE day=? ORDER BY slot" day))]
                            #:when (task-entity conn id))
                   (task-entity conn id))))
(define (order-value conn)
  (hasheq 'tasks (query-list conn "SELECT m.task FROM task_order o JOIN sync_task_identity m ON m.local_id=o.task_id ORDER BY o.rank")))

;; ---- revisions ----------------------------------------------------------
(define (check-revision-size! op)
  (when (> (bytes-length (jsexpr->bytes op)) max-revision-bytes)
    (bad "Synchronization revision exceeds the size limit.")))
(define (make-revision workspace device kind entity parents value)
  (unless (eq? value 'null)
    (case kind
      [(task) (validate-task-value! value)]
      [(project) (validate-project-value! value)]
      [(focus order) (validate-list-value! kind value)]))
  (define op
    (hasheq 'version 1 'kind (symbol->string kind) 'workspace workspace 'device device 'entity entity
            'operation (new-sync-id) 'parents parents 'value value))
  (check-revision-size! op)
  op)
(define (append-revision! conn workspace device op)
  (commit-batch-on-connection! conn workspace device (list op) #t)
  (hash-ref op 'operation))
(define (state conn workspace) (reconcile-revisions workspace (read-revisions conn)))
(define (entity-state-for st kind entity)
  (for/first ([t (in-list (hash-ref st 'entities))]
              #:when (and (equal? (hash-ref t 'kind) (symbol->string kind))
                          (equal? (hash-ref t 'entity) entity)))
    t))
(define (check-local-id! id)
  (unless (and (exact-positive-integer? id) (<= id 9007199254740991)) (bad "Invalid local ID.")))

;; Precondition of every local edit: the entity has one ready active head
;; equal to the mapping. A conflicting or deleted entity cannot be edited
;; until the conflict is resolved. A row without identity (written by a
;; restore or a raw import) is adopted with an initial revision.
(define (adopt! conn workspace device kind id)
  (case kind
    [(task) (record-task! conn workspace device id)]
    [(project) (record-project! conn workspace device id)]))
(define (adopt-task! conn workspace device id)
  (unless (mapping-by-local conn 'task id) (record-task! conn workspace device id)))
(define (adopt-project! conn workspace device id)
  (unless (mapping-by-local conn 'project id) (record-project! conn workspace device id)))
(define (existing-revision conn workspace device kind id)
  (check-local-id! id)
  (unless (mapping-by-local conn kind id) (adopt! conn workspace device kind id))
  (define row (mapping-by-local conn kind id))
  (define current (entity-state-for (state conn workspace) kind (vector-ref row 0)))
  (unless (and current (equal? (hash-ref current 'status) "active")
               (equal? (hash-ref (car (hash-ref current 'heads)) 'operation) (vector-ref row 1)))
    (bad "Entity has unresolved synchronization changes."))
  (values (vector-ref row 0) (vector-ref row 1) (hash-ref (string->jsexpr (vector-ref row 2)) 'value)))

(define (record-task! conn workspace device id)
  (check-local-id! id)
  (define entity (new-sync-id))
  (define head (append-revision! conn workspace device
                                 (make-revision workspace device 'task entity '() (task-value conn id))))
  (query-exec conn "INSERT INTO sync_task_identity VALUES (?,?,?)" id entity head)
  entity)
(define (record-task-change! conn workspace device id)
  (define-values (entity parent before) (existing-revision conn workspace device 'task id))
  (define after (task-value conn id))
  (unless (equal? (normalize-task-value conn before) after)
    (define head (append-revision! conn workspace device
                                   (make-revision workspace device 'task entity (list parent) after)))
    (set-mapping-head! conn 'task entity id head))
  entity)
(define (tombstone-task! conn workspace device id)
  (define-values (entity parent _) (existing-revision conn workspace device 'task id))
  (define head (append-revision! conn workspace device
                                 (make-revision workspace device 'task entity (list parent) 'null)))
  (set-mapping-head! conn 'task entity id head)
  entity)
;; Undo of a deletion is a new revision whose parent is the tombstone, so
;; other devices apply the same restore instead of ignoring it.
(define (resurrect-task! conn workspace device id entity)
  (define parent (vector-ref (mapping conn 'task entity) 1))
  (define head (append-revision! conn workspace device
                                 (make-revision workspace device 'task entity (list parent) (task-value conn id))))
  (query-exec conn "UPDATE sync_task_identity SET local_id=?,head=? WHERE task=?" id head entity)
  (void))

(define (record-project! conn workspace device id)
  (check-local-id! id)
  (define entity (new-sync-id))
  (define head (append-revision! conn workspace device
                                 (make-revision workspace device 'project entity '() (project-value conn id))))
  (query-exec conn "INSERT INTO sync_project_identity VALUES (?,?,?)" id entity head)
  entity)
(define (record-project-change! conn workspace device id)
  (define-values (entity parent before) (existing-revision conn workspace device 'project id))
  (define after (project-value conn id))
  (unless (equal? before after)
    (define head (append-revision! conn workspace device
                                   (make-revision workspace device 'project entity (list parent) after)))
    (set-mapping-head! conn 'project entity id head))
  entity)
(define (tombstone-project! conn workspace device id)
  (define-values (entity parent _) (existing-revision conn workspace device 'project id))
  (define head (append-revision! conn workspace device
                                 (make-revision workspace device 'project entity (list parent) 'null)))
  (set-mapping-head! conn 'project entity id head)
  entity)

;; The focus entity identity derives from the day so every device addresses
;; the same entity without coordination. A plain 128-bit hash is enough
;; here: inputs are civil dates, not adversarial data.
(define (day-entity day)
  (unless (civil-day? day) (bad "Invalid focus day."))
  (define bytes (string->bytes/utf-8 (string-append "focus:" day)))
  (define lanes (make-vector 4 1))
  (for ([b (in-bytes bytes)] [i (in-naturals)])
    (define k (modulo i 4))
    (define v (vector-ref lanes k))
    (vector-set! lanes k (bitwise-and #xFFFFFFFF
                                      (bitwise-xor (+ (* v 259) b)
                                                   (arithmetic-shift v -3)))))
  (define digits "0123456789abcdef")
  (list->string
   (for*/list ([v (in-vector lanes)] [shift (in-list '(28 24 20 16 12 8 4 0))])
     (string-ref digits (bitwise-and (arithmetic-shift v (- shift)) 15)))))
(define (record-list! conn workspace device kind entity value)
  (define parent (singleton-head conn kind entity))
  (unless (and parent (equal? (hash-ref (string->jsexpr (query-value conn "SELECT payload FROM sync_revisions WHERE operation=?" parent)) 'value) value))
    (define head (append-revision! conn workspace device
                                   (make-revision workspace device kind entity (if parent (list parent) '()) value)))
    (set-singleton-head! conn kind entity head)))
(define (record-focus! conn workspace device day)
  (record-list! conn workspace device 'focus (day-entity day) (focus-value conn day)))
(define (record-order! conn workspace device)
  (record-list! conn workspace device 'order workspace (order-value conn)))

;; ---- exchange -----------------------------------------------------------
(define (sync-outbox conn)
  (map string->jsexpr
       (query-list conn "SELECT r.payload FROM sync_outbox o JOIN sync_revisions r USING(operation) ORDER BY o.operation")))
(define (sync-state conn workspace) (state conn workspace))
(define (sync-conflicts conn workspace)
  (filter (lambda (t) (equal? (hash-ref t 'status) "conflict")) (hash-ref (state conn workspace) 'entities)))
;; Only acknowledge revisions this device authored, after durable
;; publication. The immutable revision stays in history.
(define (sync-ack! conn device ids)
  (unless (and (list? ids) (andmap sync-id? ids)) (bad "Invalid synchronization acknowledgement."))
  (call-with-transaction
   conn
   (lambda ()
     (for ([id (in-list ids)])
       (define payload (query-maybe-value conn "SELECT payload FROM sync_revisions WHERE operation=?" id))
       (unless (and payload (equal? (hash-ref (string->jsexpr payload) 'device) device))
         (bad "Cannot acknowledge unknown or foreign synchronization revision."))
       (query-exec conn "DELETE FROM sync_outbox WHERE operation=?" id)))))

(define (assert-projection! conn kind row)
  (when row
    (define id (vector-ref row 0))
    (define before (hash-ref (string->jsexpr (vector-ref row 2)) 'value))
    (unless (if (eq? before 'null)
                (not (live-local? conn kind id))
                (equal? (case kind [(task) (task-value conn id)] [(project) (project-value conn id)])
                        (case kind [(task) (normalize-task-value conn before)] [(project) before])))
      (fail "Local projection changed outside synchronization."))))

;; Materialize one causally complete single head. Remote timestamps are
;; preserved; a tombstone for an unseen entity needs no local allocation.
;; Name collisions keep the revision for the next import instead of
;; blocking every other entity.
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
         (define id (if live? old-id (candidate-create-task! conn (hash-ref v 'title) plan)))
         (define old (task-detail conn id))
         (apply save-task-detail! conn id (detail-arguments (lambda (e) (local-project conn e)) (value->draft v)))
         ;; No recorded completion day is 'null on both sides.
         (define old-day (if (planning-detail-completed-on old) (planning-detail-completed-on old) 'null))
         (define want-day (hash-ref v 'completedOn))
         (when (and (planning-detail-completed old)
                    (or (not (hash-ref v 'completed))
                        (not (equal? old-day want-day))))
           (candidate-reopen! conn id))
         (define generated #f)
         (when (and (hash-ref v 'completed) (not (planning-detail-completed old)))
           (if (eq? want-day 'null)
               ;; The sender never recorded a completion day; none is invented.
               (query-exec conn "UPDATE tasks SET completed=1 WHERE id=?" id)
               (set! generated (candidate-complete! conn id want-day))))
         ;; The successor is part of the revision. A locally generated
         ;; placeholder is discarded; the real successor is linked when its
         ;; own revision arrives.
         (define linked (local-task conn (hash-ref v 'successor)))
         (when generated (candidate-delete-task! conn generated))
         (query-exec conn "UPDATE task_plans SET successor_id=? WHERE task_id=?" (if linked linked sql-null) id)
         (query-exec conn "UPDATE tasks SET created_at=? WHERE id=?" (hash-ref v 'createdAt) id)
         (unless (equal? (task-value conn id) (normalize-task-value conn v))
           (fail "Synchronized task projection mismatch."))
         (if row
             (query-exec conn "UPDATE sync_task_identity SET local_id=?,head=? WHERE task=?" id head task)
             (query-exec conn "INSERT INTO sync_task_identity VALUES (?,?,?)" id task head))]))))

(define (materialize-list! conn v)
  (define ids (filter values (map (lambda (e) (local-task conn e)) (hash-ref v 'tasks))))
  (if (hash-has-key? v 'day)
      (let ([day (hash-ref v 'day)])
        (query-exec conn "DELETE FROM daily_focus WHERE day=?" day)
        (for ([id (in-list ids)] [slot (in-naturals 1)] #:when (<= slot 3))
          (query-exec conn "INSERT OR IGNORE INTO daily_focus(day,slot,task_id) VALUES(?,?,?)" day slot id)))
      (begin
        (query-exec conn "DELETE FROM task_order")
        (for ([id (in-list ids)] [rank (in-naturals 1)])
          (query-exec conn "INSERT OR REPLACE INTO task_order(task_id,rank) VALUES(?,?)" id rank)))))

;; Successor links are resolved once every task of the batch exists, so a
;; parent arriving before its successor still ends up linked.
(define (relink-successors! conn)
  (for ([row (in-list (query-rows conn "SELECT m.local_id,r.payload FROM sync_task_identity m JOIN sync_revisions r ON r.operation=m.head"))])
    (define v (hash-ref (string->jsexpr (vector-ref row 1)) 'value))
    (define linked (and (hash? v) (local-task conn (hash-ref v 'successor))))
    (query-exec conn "UPDATE task_plans SET successor_id=? WHERE task_id=?"
                 (if linked linked sql-null) (vector-ref row 0))))

(define (materialize! conn t)
  (match (hash-ref t 'kind)
    ["project" (materialize-project! conn t)]
    ["task" (materialize-task! conn t)]
    [(or "focus" "order")
     (unless (equal? (hash-ref t 'status) "conflict")
       (define op (car (hash-ref t 'heads)))
       (define kind (string->symbol (hash-ref t 'kind)))
       (define entity (hash-ref t 'entity))
       (define head (hash-ref op 'operation))
       (unless (equal? (singleton-head conn kind entity) head)
         (materialize-list! conn (hash-ref op 'value))
         (set-singleton-head! conn kind entity head)))]))

;; Remote revisions enter in one transaction: the journal validates the
;; graph and stages the batch, then the projection is updated. Any failure
;; rolls back both the revisions and the domain rows.
(define (sync-import! conn workspace device ops)
  (call-with-transaction
   conn
   (lambda ()
     (define result (commit-batch-on-connection! conn workspace device ops #f))
     (for ([op (in-list ops)])
       (check-revision-size! op)
       (unless (eq? (hash-ref op 'value) 'null)
         (case (string->symbol (hash-ref op 'kind))
           [(task) (validate-task-value! (hash-ref op 'value))]
           [(project) (validate-project-value! (hash-ref op 'value))]
           [(focus order) (validate-list-value! (string->symbol (hash-ref op 'kind)) (hash-ref op 'value))])))
     ;; Projects first so tasks can attach; lists last so their tasks exist.
     (for* ([kind (in-list '("project" "task"))]
            [t (in-list (hash-ref result 'entities))]
            #:when (equal? (hash-ref t 'kind) kind))
       (materialize! conn t))
     (relink-successors! conn)
     (for* ([kind (in-list '("focus" "order"))]
            [t (in-list (hash-ref result 'entities))]
            #:when (equal? (hash-ref t 'kind) kind))
       (materialize! conn t))
     result)))

;; Choose one observed head, including a deletion. The exact conflict set
;; must be presented so a stale decision never erases a newer edit.
(define (sync-resolve! conn workspace device kind entity expected chosen)
  (call-with-transaction
   conn
   (lambda ()
     (define t (entity-state-for (state conn workspace) kind entity))
     (unless (and t (equal? (hash-ref t 'status) "conflict")) (bad "Expected a current entity conflict."))
     (define heads (hash-ref t 'heads))
     (define ids (map (lambda (op) (hash-ref op 'operation)) heads))
     (unless (equal? expected ids) (bad "Synchronization conflict changed."))
     (define selected (findf (lambda (op) (equal? chosen (hash-ref op 'operation))) heads))
     (unless selected (bad "Unknown conflict head."))
     (define result
       (commit-batch-on-connection! conn workspace device
                                    (list (make-revision workspace device kind entity ids (hash-ref selected 'value))) #t))
     (for ([item (in-list (hash-ref result 'entities))])
       (when (and (equal? (hash-ref item 'kind) (symbol->string kind))
                  (equal? (hash-ref item 'entity) entity))
         (materialize! conn item)))
     (when (eq? kind 'task) (relink-successors! conn))
     result)))

;; A restored backup is a new identity space. Every row gets a fresh
;; identity and an initial revision; the previous graph is discarded.
(define (sync-reset! conn workspace device)
  (call-with-transaction
   conn
   (lambda ()
     (for ([table (in-list '("sync_entity_head" "sync_task_identity" "sync_project_identity" "sync_outbox" "sync_revisions"))])
       (query-exec conn (format "DELETE FROM ~a" table)))
     (for ([id (in-list (query-list conn "SELECT id FROM lists ORDER BY id"))]) (record-project! conn workspace device id))
     (for ([id (in-list (query-list conn "SELECT id FROM tasks ORDER BY id"))]) (record-task! conn workspace device id))
     (for ([day (in-list (query-list conn "SELECT DISTINCT day FROM daily_focus ORDER BY day"))])
       (record-focus! conn workspace device day))
     (unless (null? (query-rows conn "SELECT task_id FROM task_order")) (record-order! conn workspace device))
     (void))))
