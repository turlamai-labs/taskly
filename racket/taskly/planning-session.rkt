#lang racket/base
;; Application boundary. No Glaze/Rivet dependencies.
;; The session owns the connection and serializes every request. Every
;; mutation records an immutable revision in the same transaction
;; (sync.rkt), so the domain tables are always a projection of the
;; revision graph and the outbox names what other devices have not seen.
(require db json racket/file racket/path racket/list racket/vector racket/match
         "planning.rkt" "planning-store.rkt" "planning-backup.rkt"
         "planning-snapshot-file.rkt" "planning-lease.rkt" "date-parser.rkt"
         "sync.rkt" "sync-directory.rkt"
         "reminder.rkt" "errors.rkt" "clock.rkt" "validation.rkt" "model.rkt" racket/string)
(provide open-planning-session close-planning-session!
         planning-export-snapshot!
         planning-command! planning-snapshot planning-counts
         (struct-out planning-row) (struct-out planning-state)
         (struct-out planning-detail) planning-task-detail planning-search planning-reminders! planning-reminder-ack!
         planning-sync-outbox planning-sync-import! planning-sync-state planning-sync-conflicts
         planning-sync-publish! planning-sync-receive! planning-sync-resolve! planning-sync-workspace)

(struct session (conn lock closed? undo serial reminders lease workspace device) #:mutable)
(struct deleted-task (token task plan focus rank entity) #:transparent)
(struct planning-row (id project title completed plan completed-on priority rank) #:transparent)
(struct planning-state (day tasks projects focus review) #:transparent)
(define (fail message) (raise-taskly 'validation 2 message))
(define (opt v) (if (sql-null? v) #f v))
(define (decode-list raw) (if (sql-null? raw) '() (string->jsexpr raw)))
(define (attached-task-ids conn project)
  (query-list conn "SELECT id FROM tasks WHERE list_id=?" project))
(define (offline-fail message) (raise-taskly 'database 4 message))
(define (assert-offline-file path)
  (unless (file-exists? path) (offline-fail "Planning database does not exist."))
  ;; Run after the cooperative lease and before SQLite opens.
  (for ([suffix (in-list '("-wal" "-shm" "-journal"))])
    (define sidecar (string-append (path->string path) suffix))
    (when (or (file-exists? sidecar) (directory-exists? sidecar) (link-exists? sidecar))
      (offline-fail "Close the database and resolve its journals before offline planning access."))))
(define (open-planning-session path #:read-only? [read-only? #f]
                               #:lease-root [lease-root #f] #:offline? [offline? #f])
  ;; No implicit creation: the caller prepares a new database explicitly.
  (unless (file-exists? path) (fail "Planning database does not exist."))
  (when (and offline? (not lease-root))
    (offline-fail "Offline planning requires a database lease."))
  (define held (and lease-root (acquire-planning-lease! path lease-root)))
  (define conn #f)
  (with-handlers ([exn?
                   (lambda (e)
                     ;; Retain the lease if disconnect itself fails.
                     (when conn (disconnect conn))
                     (when held (release-planning-lease! held))
                     (raise e))])
    (when offline? (assert-offline-file (path->complete-path path)))
    (set! conn (sqlite3-connect #:database path #:mode (if read-only? 'read-only 'read/write)))
    (require-store! conn)
    (query-exec conn "PRAGMA foreign_keys=ON")
    (unless (= (query-value conn "PRAGMA foreign_keys") 1)
      (fail "Foreign keys could not be enabled."))
    (define-values (workspace device) (sync-identity conn))
    ;; Read-only consumers must never run schema DDL. Require a complete
    ;; database and verify physical consistency.
    (when read-only?
      (unless (and (equal? (query-list conn "PRAGMA integrity_check") '("ok"))
                   (null? (query-rows conn "PRAGMA foreign_key_check")))
        (fail "Planning database integrity validation failed.")))
    ;; Validate live consistency, not the size limits of backup exchange.
    (candidate-validate-live! conn)
    (session conn (make-semaphore 1) #f #f 0 (make-reminder-session) held workspace device)))
(define (with-session s proc)
  (call-with-semaphore (session-lock s)
    (lambda ()
      (when (session-closed? s) (fail "Planning session is closed."))
      (proc (session-conn s)))))
;; Trusted host file-picker boundary, deliberately outside the wire
;; command dispatcher. The lock serializes export with task mutations.
(define (planning-export-snapshot! s target)
  (with-session s (lambda (conn) (candidate-write-snapshot! conn target))))
(define (close-planning-session! s)
  (call-with-semaphore (session-lock s)
    (lambda ()
      (unless (session-closed? s)
        (disconnect (session-conn s))
        (when (session-lease s) (release-planning-lease! (session-lease s)))
        (set-session-undo! s #f)
        (set-session-closed?! s #t)))))
(define (snapshot conn day view project [completed? #f])
  (unless (civil-day? day) (fail "Invalid planning day."))
  (unless (memq view '(all inbox today upcoming anytime someday logbook project))
    (fail "Unknown planning view."))
  (when (and (eq? view 'project) (not (exact-positive-integer? project)))
    (fail "Project view requires an ID."))
  (define tasks
    (for/list ([row (in-list (query-rows conn "SELECT t.id,t.list_id,t.text,t.completed,p.completed_on,t.priority,o.rank FROM tasks t JOIN task_plans p ON p.task_id=t.id LEFT JOIN task_order o ON o.task_id=t.id ORDER BY t.id"))])
      (define id (vector-ref row 0))
      (planning-row id (opt (vector-ref row 1)) (vector-ref row 2)
                    (= 1 (vector-ref row 3)) (candidate-plan conn id)
                    (opt (vector-ref row 4)) (or (opt (vector-ref row 5)) 0) (opt (vector-ref row 6)))))
  (define visible
    (filter (lambda (t)
              (case view
                [(all) #t]
                [(logbook) (planning-row-completed t)]
                [(project) (or completed? (not (planning-row-completed t)))]
                [else (and (or completed? (not (planning-row-completed t)))
                           (plan-in-view? (planning-row-plan t) view day))]))
            tasks))
  (planning-state day visible (candidate-projects conn)
                  (candidate-focus conn day) (candidate-review conn day)))
(define (planning-snapshot s day #:view [view 'today] #:project [project #f] #:completed? [completed? #f])
  (with-session s (lambda (conn) (snapshot conn day view project completed?))))
;; Open-task counts per smart view and per project. The same view rules as
;; the snapshot decide membership, so badges can never disagree with lists.
(define (counts conn day)
  (unless (civil-day? day) (fail "Invalid planning day."))
  (define views (make-hash))
  (define projects (make-hash))
  (for ([row (in-list (query-rows conn "SELECT t.id,t.list_id,t.completed FROM tasks t JOIN task_plans p ON p.task_id=t.id ORDER BY t.id"))])
    (if (= 1 (vector-ref row 2))
        (hash-update! views 'logbook add1 0)
        (let ([plan (candidate-plan conn (vector-ref row 0))])
          (for ([v (in-list '(inbox today upcoming anytime someday))])
            (when (plan-in-view? plan v day) (hash-update! views v add1 0)))
          (define project (opt (vector-ref row 1)))
          (when project (hash-update! projects project add1 0)))))
  (values views projects))
(define (planning-counts s day)
  (with-session s (lambda (conn) (counts conn day))))

;; Closed command vocabulary; transport adapters must translate typed DTOs
;; into these operations. No SQL, filesystem paths or arbitrary procedure
;; invocation accepted through this dispatcher.
;;
;; Every mutation runs in one transaction together with its revision
;; capture, so a failed capture rolls the domain change back and a
;; committed change always has its revision in the outbox.
(define (planning-command! s command . args)
  (with-session s
    (lambda (conn)
      (define ws (session-workspace s))
      (define dev (session-device s))
      (define (tx proc) (call-with-transaction conn proc))
      (define (new-task! title plan project [time #f])
        (tx (lambda ()
              (define id (candidate-create-task! conn title plan #:project project #:due-time time))
              (record-task! conn ws dev id)
              id)))
      (define (change-task! id proc)
        (tx (lambda ()
              (define result (proc))
              (record-task-change! conn ws dev id)
              result)))
      (define (remove-task! id)
        (tx (lambda ()
              ;; Capture identity while the row still exists.
              (when (candidate-plan conn id) (adopt-task! conn ws dev id))
              (define result (candidate-delete-task! conn id))
              (when result (tombstone-task! conn ws dev id))
              result)))
      (case command
        [(create-task)
         (unless (= (length args) 3) (fail "Expected title, plan and project."))
         (new-task! (car args) (cadr args) (caddr args))]
        [(quick-capture)
         (unless (and (= (length args) 1) (string? (car args)))
           (fail "Expected quick capture text."))
         (define-values (title command) (extract-quick-add-command (car args)))
         (define-values (deadline time)
           (if command (parse-due-expression command) (values #f #f)))
         ;; Inbox has no deadline. An explicitly supplied date is an
         ;; actionable deadline, not a start date. The existing create
         ;; transaction persists both the plan and reminder time.
         (new-task! title
                    (if deadline (deadline-plan deadline)
                        (task-plan 'inbox #f #f 'none #f))
                    #f time)]
        [(set-plan)
         (change-task! (car args) (lambda () (apply candidate-set-plan! conn args)))]
        [(save-detail)
         (change-task! (car args) (lambda () (apply save-task-detail! conn args)))]
        [(move-task)
         (change-task! (car args) (lambda () (apply candidate-move-task! conn args)))]
        [(reorder)
         (tx (lambda ()
               (apply reorder! conn args)
               (record-order! conn ws dev)
               (hasheq 'ok #t)))]
        [(toggle-focus)
         (unless (= (length args) 2) (fail "Expected day and task ID."))
         (tx (lambda ()
               (define result (candidate-toggle-focus! conn (car args) (cadr args)))
               (when (memq result '(added removed))
                 (record-focus! conn ws dev (car args)))
               result))]
        [(delete-task)
         (define result (remove-task! (car args)))
         (when result (set-session-undo! s #f))
         result]
        [(delete-with-undo)
         (unless (= (length args) 1) (fail "Expected task ID."))
         (define id (car args))
         (tx (lambda ()
              (when (candidate-plan conn id) (adopt-task! conn ws dev id))
              (define entity (task-entity conn id))
              (when entity (tombstone-task! conn ws dev id))
              (delete-with-undo! s conn id entity)))]
        [(undo-delete)
         (unless (= (length args) 1) (fail "Expected undo token."))
         (tx (lambda ()
              (define saved (session-undo s))
              (define result (undo-delete! s conn (car args)))
              (when (and (eq? result 'restored) saved (deleted-task-entity saved))
                (resurrect-task! conn ws dev (vector-ref (deleted-task-task saved) 0) (deleted-task-entity saved)))
              result))]
        [(complete)
         (unless (= (length args) 2) (fail "Expected task ID and day."))
         (define id (car args))
         (tx (lambda ()
              (define successor (candidate-complete! conn id (cadr args)))
              ;; A recurring task's new occurrence gets its own identity.
              (when (and (exact-positive-integer? successor) (candidate-plan conn successor)
                         (not (task-entity conn successor)))
                (record-task! conn ws dev successor))
              (record-task-change! conn ws dev id)
              successor))]
        [(reopen)
         (change-task! (car args) (lambda () (apply candidate-reopen! conn args)))]
        [(create-project)
         (unless (= (length args) 2) (fail "Expected name and area."))
         (tx (lambda ()
              (define id (candidate-create-project! conn (car args) #:area (cadr args)))
              (record-project! conn ws dev id)
              id))]
        [(update-project)
         (unless (= (length args) 3) (fail "Expected ID, name and area."))
         (tx (lambda ()
              (define id (car args))
              (define attached (attached-task-ids conn id))
              (candidate-update-project! conn id (cadr args) #:area (caddr args))
              (record-project-change! conn ws dev id)
              ;; Tasks keep their project; only the project value changed.
              (for ([t (in-list attached)]) (record-task-change! conn ws dev t))
              id))]
        [(delete-project)
         (unless (= (length args) 1) (fail "Expected project ID."))
         (tx (lambda ()
              (define id (car args))
              ;; Ordinary project deletion detaches its tasks; each task
              ;; gets its own revision so other devices apply the same change.
              (define attached (attached-task-ids conn id))
              (for ([t (in-list attached)]) (adopt-task! conn ws dev t))
              (adopt-project! conn ws dev id)
              (candidate-delete-project! conn id)
              (for ([t (in-list attached)]) (record-task-change! conn ws dev t))
              (tombstone-project! conn ws dev id)
              id))]
        [(export-backup)
         (unless (null? args) (fail "Export accepts no arguments."))
         (candidate-export-v2 conn)]
        ;; Restore accepts already-confirmed data from a trusted adapter,
        ;; not an arbitrary path. UI confirmation is a separate gate.
        [(restore-backup)
         (unless (= (length args) 1) (fail "Expected confirmed backup payload."))
         (define p (car args))
         (unless (hash? p) (fail "Expected backup object."))
         (tx (lambda ()
              (candidate-restore-v2! conn p)
              ;; A restored backup is a new identity space: every row gets
              ;; a fresh identity and an initial revision.
              (sync-reset! conn ws dev)))
         (set-session-undo! s #f)
         (set-session-reminders! s (make-reminder-session))
         (hasheq 'ok #t)]
        [else (fail "Unknown planning command.")]))))

;; Revision exchange for the host and the command line. Directory paths
;; are accepted here, never through the wire dispatcher.
(define (planning-sync-workspace s) (session-workspace s))
(define (planning-sync-outbox s)
  (with-session s (lambda (conn) (sync-outbox conn))))
(define (planning-sync-state s)
  (with-session s (lambda (conn) (sync-state conn (session-workspace s)))))
(define (planning-sync-conflicts s)
  (with-session s (lambda (conn) (sync-conflicts conn (session-workspace s)))))
(define (planning-sync-import! s ops)
  (with-session s (lambda (conn) (sync-import! conn (session-workspace s) (session-device s) ops))))
(define (planning-sync-publish! s root)
  (with-session s
    (lambda (conn)
      (for/sum ([op (in-list (sync-outbox conn))])
        (publish-directory-revision! root (session-workspace s) op)
        (sync-ack! conn (session-device s) (list (hash-ref op 'operation)))
        1))))
(define (planning-sync-receive! s root)
  (with-session s
    (lambda (conn)
      (sync-import! conn (session-workspace s) (session-device s)
                    (read-directory-revisions root (session-workspace s))))))
(define (planning-sync-resolve! s kind entity expected chosen)
  (with-session s
    (lambda (conn) (sync-resolve! conn (session-workspace s) (session-device s) kind entity expected chosen))))

;; All editable fields commit together. Completion, creation timestamp and
;; successor linkage are store-owned; clients cannot overwrite them.
(define (planning-task-detail s id)
  (with-session s (lambda (conn) (task-detail conn id))))

;; Search globally, including completed history; literal substring matching
;; means "%" and "_" are not interpreted as SQL wildcards. Use the same
;; session lock for the complete result and planning projection.
(define (planning-search s day keyword)
  (define q (string-foldcase (validate-search-keyword! keyword)))
  (with-session s
    (lambda (conn)
      (define state (snapshot conn day 'all #f))
      (define ids
        (for/list ([row (in-list (query-rows conn "SELECT id,text,notes,tags FROM tasks ORDER BY id"))]
                   #:when
                   (or (string-contains? (string-foldcase (vector-ref row 1)) q)
                       (and (not (sql-null? (vector-ref row 2)))
                            (string-contains? (string-foldcase (vector-ref row 2)) q))
                       (for/or ([tag (in-list (decode-list (vector-ref row 3)))])
                         (string-contains? (string-foldcase tag) q))))
          (vector-ref row 0)))
      (define selected (for/hash ([id (in-list ids)]) (values id #t)))
      (struct-copy planning-state state
                   [tasks (filter (lambda (row) (hash-has-key? selected (planning-row-id row)))
                                  (planning-state-tasks state))]))))

;; Single last deletion, scoped to this session. Copy the exact SQL rows,
;; including completion and successor IDs; never restore a whole backup
;; over subsequent edits. Delete and restore are individually atomic.
(define (delete-with-undo! s conn id entity)
  (define token (add1 (session-serial s)))
  (define saved
    (call-with-transaction conn
      (lambda ()
        (define task (query-maybe-row conn "SELECT id,list_id,text,due_date,due_time,completed,created_at,notes,priority,tags,subtasks,url FROM tasks WHERE id=?" id))
        (and task
             (let ([plan (query-row conn "SELECT task_id,schedule,start_date,deadline,recurrence,anchor,completed_on,successor_id FROM task_plans WHERE task_id=?" id)]
                   [focus (query-rows conn "SELECT day,slot,task_id FROM daily_focus WHERE task_id=? ORDER BY day,slot" id)]
                   [rank (query-maybe-value conn "SELECT rank FROM task_order WHERE task_id=?" id)])
               (query-exec conn "DELETE FROM task_order WHERE task_id=?" id)
               (query-exec conn "DELETE FROM daily_focus WHERE task_id=?" id)
               (query-exec conn "DELETE FROM task_plans WHERE task_id=?" id)
               (query-exec conn "DELETE FROM tasks WHERE id=?" id)
               (deleted-task token task plan focus rank entity))))))
  (when saved
    (set-session-serial! s token)
    (set-session-undo! s saved))
  (and saved token))
(define (undo-delete! s conn token)
  (define saved (session-undo s))
  (cond
    [(or (not saved) (not (equal? token (deleted-task-token saved)))) 'expired]
    [else
     (call-with-transaction conn
       (lambda ()
         (define task (vector-copy (deleted-task-task saved)))
         (define id (vector-ref task 0))
         (define project (vector-ref task 1))
         ;; If the original project was deleted meanwhile, retain the task
         ;; without resurrecting the project.
         (unless (or (sql-null? project) (query-maybe-value conn "SELECT id FROM lists WHERE id=?" project))
           (vector-set! task 1 sql-null))
         (when (query-maybe-value conn "SELECT id FROM tasks WHERE id=?" id)
           (fail "Cannot restore: task ID already exists."))
         (apply query-exec conn "INSERT INTO tasks(id,list_id,text,due_date,due_time,completed,created_at,notes,priority,tags,subtasks,url) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)" (vector->list task))
         (apply query-exec conn "INSERT INTO task_plans(task_id,schedule,start_date,deadline,recurrence,anchor,completed_on,successor_id) VALUES(?,?,?,?,?,?,?,?)" (vector->list (deleted-task-plan saved)))
         (when (and (deleted-task-rank saved)
                    (not (query-maybe-value conn "SELECT task_id FROM task_order WHERE rank=?" (deleted-task-rank saved))))
           (query-exec conn "INSERT INTO task_order(task_id,rank) VALUES(?,?)" id (deleted-task-rank saved)))
         ;; Preserve existing choices. Restore the original slot if free;
         ;; otherwise take a free slot, never evict a later focus choice.
         (for ([row (in-list (deleted-task-focus saved))])
           (define day (vector-ref row 0))
           (define preferred (vector-ref row 1))
           (define occupied (query-list conn "SELECT slot FROM daily_focus WHERE day=?" day))
           (define free (for/first ([slot (in-list (cons preferred '(1 2 3)))] #:unless (member slot occupied)) slot))
           (when free (query-exec conn "INSERT INTO daily_focus(day,slot,task_id) VALUES(?,?,?)" day free id)))))
     (set-session-undo! s #f)
     'restored]))

;; Global relative order, projected into each view. Reorder two adjacent
;; visible tasks by exchanging their positions in the global sequence;
;; unseen tasks retain their positions. Serialize and validate on the server.
(define (reorder! conn id neighbor)
  (unless (and (exact-positive-integer? id) (exact-positive-integer? neighbor) (not (= id neighbor)))
    (fail "Invalid manual reorder."))
  (call-with-transaction conn
    (lambda ()
      (define ids (query-list conn "SELECT t.id FROM tasks t LEFT JOIN task_order o ON o.task_id=t.id ORDER BY o.rank IS NULL,o.rank,t.id"))
      (unless (and (member id ids) (member neighbor ids)) (fail "Task no longer exists."))
      (define next (map (lambda (v) (cond [(= v id) neighbor] [(= v neighbor) id] [else v])) ids))
      (query-exec conn "DELETE FROM task_order")
      (for ([v (in-list next)] [rank (in-naturals 1)])
        (query-exec conn "INSERT INTO task_order(task_id,rank) VALUES(?,?)" v rank))
      (void))))

;; Reuse the existing product reminder policy rather than fork eligibility
;; and delivery lifecycle. Wire callers use a single clock sample.
(define (planning-reminders! s startup?
                            #:now-date [day (local-date-string)]
                            #:now-time [time (local-time-string)])
  (unless (and (boolean? startup?) (civil-day? day) (string? time)
               (regexp-match? #px"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$" time))
    (fail "Invalid reminder poll."))
  (with-session s
    (lambda (conn)
      (define tasks
        (for/list ([row (in-list (query-rows conn "SELECT t.id,t.list_id,t.text,p.deadline,t.due_time,t.created_at FROM tasks t JOIN task_plans p ON p.task_id=t.id WHERE t.completed=0 AND p.deadline IS NOT NULL ORDER BY t.id"))])
          (task-item (vector-ref row 0) (opt (vector-ref row 1))
                     (vector-ref row 2) (vector-ref row 3) (opt (vector-ref row 4))
                     #f (vector-ref row 5) #f #f 0 '() '() #f)))
      (reminder-session-decide! (session-reminders s) tasks startup?
                                #:now-date day #:now-time time))))
(define (planning-reminder-ack! s token phase)
  (unless (and (string? token) (member phase '("attempted" "delivered" "failed")))
    (fail "Invalid reminder acknowledgement."))
  (with-session s
    (lambda (_)
      (reminder-session-acknowledge! (session-reminders s) token phase))))
