#lang racket/base
;; Candidate-only application boundary. No Glaze/Rivet dependencies.
;; The session owns the connection and serializes every request.
(require db json racket/file racket/path racket/list racket/vector racket/match
         "planning.rkt" "planning-store.rkt" "planning-backup.rkt"
         "planning-snapshot-file.rkt" "planning-lease.rkt" "date-parser.rkt"
         "reminder.rkt" "errors.rkt" "clock.rkt" "validation.rkt" "model.rkt" racket/string
         (only-in "db.rkt" taskly-db db-task-by-id db-list-by-id))
(provide open-planning-session close-planning-session!
         planning-export-snapshot!
         planning-legacy-transition! planning-legacy-edit! planning-legacy-project!
         planning-legacy-read
         planning-command! planning-snapshot
         (struct-out planning-row) (struct-out planning-state)
         (struct-out planning-detail) planning-task-detail planning-search planning-reminders! planning-reminder-ack!)

(struct session (conn lock closed? undo serial reminders lease) #:mutable)
(struct deleted-task (token task plan focus rank) #:transparent)
(struct planning-row (id project title completed plan completed-on priority rank) #:transparent)
(struct planning-state (day tasks projects focus review) #:transparent)
(struct planning-detail (id project title notes priority tags subtasks url due-time created-at completed plan completed-on) #:transparent)
(define (fail message) (raise-taskly 'validation 2 message))
(define (opt v) (if (sql-null? v) #f v))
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
  ;; No implicit creation or migration: caller explicitly prepares a
  ;; separate candidate first. Never open the active v5 database here.
  (unless (file-exists? path) (fail "Planning candidate does not exist."))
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
    (unless (= (query-value conn "PRAGMA user_version") 6)
      (fail "Planning session requires a prepared v6 candidate."))
    (query-exec conn "PRAGMA foreign_keys=ON")
    (unless (= (query-value conn "PRAGMA foreign_keys") 1)
      (fail "Foreign keys could not be enabled."))
    ;; Read-only consumers must never run checkpoint DDL. Require an
    ;; already complete V6 database and verify physical consistency.
    (if read-only?
        (unless (and (equal? (query-list conn "PRAGMA integrity_check") '("ok"))
                     (null? (query-rows conn "PRAGMA foreign_key_check")))
          (fail "Planning database integrity validation failed."))
        ;; Additive, unreleased V6 checkpoint upgrade; never alters V5.
        (migrate-planning-candidate! conn))
    ;; Validate live consistency, not the size limits of backup exchange.
    (candidate-validate-live! conn)
    (session conn (make-semaphore 1) #f #f 0 (make-reminder-session) held)))
(define (with-session s proc)
  (call-with-semaphore (session-lock s)
    (lambda ()
      (when (session-closed? s) (fail "Planning session is closed."))
      (proc (session-conn s)))))
;; Trusted host file-picker boundary, deliberately outside the wire
;; command dispatcher. The lock serializes export with task mutations.
(define (planning-export-snapshot! s target)
  (with-session s (lambda (conn) (candidate-write-snapshot! conn target))))
;; Trusted offline CLI adapter only. Hold the session lock across the
;; legacy existence check, shared transaction and stored task projection.
;; The taskly-db wrapper is used ONLY for the existing read query, never
;; for V5 writes or initialization.
;; Trusted CLI formatter adapter; caller owns a read-only session.
;; The projection does not own or disconnect the underlying connection.
(define (planning-legacy-read s proc)
  (with-session s (lambda (conn) (proc (taskly-db conn #f)))))
(define (planning-legacy-transition! s command id [day #f])
  (unless (and (exact-integer? id) (<= 1 id 9007199254740991))
    (fail "Expected positive JS-safe integer ID."))
  (with-session s
    (lambda (conn)
      (define projection (taskly-db conn #f))
      (case command
        [(delete)
         (define deleted? (candidate-delete-task! conn id))
         (when deleted? (set-session-undo! s #f))
         deleted?]
        [(complete reopen)
         (unless (db-task-by-id projection id)
           (raise-taskly 'not-found 3 (format "Task not found: ~a" id)))
         (case command
           [(complete) (candidate-complete! conn id day)]
           [(reopen)
            (when (eq? (candidate-reopen! conn id) 'locked)
              (fail "Recurring task history is locked after successor creation."))])
         (db-task-by-id projection id)]
        [else (fail "Unknown legacy planning transition.")]))))

;; The trusted CLI parser constructs a legacy task-item using read-only
;; projection queries under the session lock. Only the shared V6 create
;; or save-detail transaction writes. No callback is exposed on the wire.
(define (planning-legacy-edit! s id build)
  (when id
    (unless (and (exact-integer? id) (<= 1 id 9007199254740991))
      (fail "Expected positive JS-safe integer ID.")))
  (with-session s
    (lambda (conn)
      (define projection (taskly-db conn #f))
      (define old (and id (db-task-by-id projection id)))
      (when (and id (not old))
        (raise-taskly 'not-found 3 (format "Task not found: ~a" id)))
      (define draft (build projection old))
      (define project (let ([p (task-item-list-id draft)]) (and (not (= p 0)) p)))
      (define deadline (task-item-due-date draft))
      (define result-id
        (if id
            (let* ([previous (detail conn id)]
                   [plan (planning-detail-plan previous)]
                   [next-plan
                    (struct-copy task-plan plan
                     [schedule (if (and deadline (memq (task-plan-schedule plan) '(inbox someday)))
                                   'anytime (task-plan-schedule plan))]
                     [deadline deadline])])
              (save-detail! conn id (task-item-text draft) project next-plan
                            (task-item-notes draft)
                            (planning-detail-priority previous)
                            (planning-detail-tags previous)
                            (planning-detail-subtasks previous)
                            (planning-detail-url previous)
                            (task-item-due-time draft))
              id)
            (candidate-create-task! conn (task-item-text draft)
                                    (if (or deadline project)
                                        (legacy-task-plan deadline)
                                        (task-plan 'inbox #f #f 'none #f))
                                    #:project project #:notes (task-item-notes draft)
                                    #:due-time (task-item-due-time draft))))
      (db-task-by-id projection result-id))))

;; Trusted offline CLI project aliases. The GUI's ordinary project
;; deletion retains its non-destructive detach semantics.
(define (planning-legacy-project! s command . args)
  (with-session s
    (lambda (conn)
      (case command
        [(create)
         (match-define (list name icon color) args)
         (define id (candidate-create-project! conn name #:icon icon #:color color))
         (db-list-by-id (taskly-db conn #f) id)]
        [(delete)
         (match-define (list id) args)
         (unless (and (exact-integer? id) (<= 1 id 9007199254740991))
           (fail "Expected positive JS-safe integer ID."))
         (define deleted? (candidate-delete-project-with-tasks! conn id))
         (when deleted? (set-session-undo! s #f))
         deleted?]
        [else (fail "Unknown legacy project action.")]))))

(define (close-planning-session! s)
  (call-with-semaphore (session-lock s)
    (lambda ()
      (unless (session-closed? s)
        (disconnect (session-conn s))
        (when (session-lease s) (release-planning-lease! (session-lease s)))
        (set-session-undo! s #f)
        (set-session-closed?! s #t)))))
(define (snapshot conn day view project)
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
                [(project) (equal? project (planning-row-project t))]
                [else (and (not (planning-row-completed t))
                           (plan-in-view? (planning-row-plan t) view day))]))
            tasks))
  (planning-state day visible (candidate-projects conn)
                  (candidate-focus conn day) (candidate-review conn day)))
(define (planning-snapshot s day #:view [view 'today] #:project [project #f])
  (with-session s (lambda (conn) (snapshot conn day view project))))

;; Closed command vocabulary; transport adapters must translate typed DTOs
;; into these operations. No SQL, filesystem paths or arbitrary procedure
;; invocation accepted through this dispatcher.
(define (planning-command! s command . args)
  (with-session s
    (lambda (conn)
      (case command
        [(create-task)
         (unless (= (length args) 3) (fail "Expected title, plan and project."))
         (candidate-create-task! conn (car args) (cadr args) #:project (caddr args))]
        [(quick-capture)
         (unless (and (= (length args) 1) (string? (car args)))
           (fail "Expected quick capture text."))
         (define-values (title command) (extract-quick-add-command (car args)))
         (define-values (deadline time)
           (if command (parse-due-expression command) (values #f #f)))
         ;; Inbox has no deadline. An explicitly supplied date is an
         ;; actionable deadline, not a start date. The existing create
         ;; transaction persists both the plan and reminder time.
         (candidate-create-task! conn title
           (if deadline (legacy-task-plan deadline)
               (task-plan 'inbox #f #f 'none #f))
           #:due-time time)]
        [(set-plan) (apply candidate-set-plan! conn args)]
        [(save-detail) (apply save-detail! conn args)]
        [(move-task) (apply candidate-move-task! conn args)]
        [(reorder) (apply reorder! conn args)]
        [(delete-task)
         (define result (apply candidate-delete-task! conn args))
         (when result (set-session-undo! s #f))
         result]
        [(delete-with-undo) (apply delete-with-undo! s conn args)]
        [(undo-delete) (apply undo-delete! s conn args)]
        [(complete) (apply candidate-complete! conn args)]
        [(reopen) (apply candidate-reopen! conn args)]
        [(toggle-focus) (apply candidate-toggle-focus! conn args)]
        [(create-project)
         (unless (= (length args) 2) (fail "Expected name and area."))
         (candidate-create-project! conn (car args) #:area (cadr args))]
        [(update-project)
         (unless (= (length args) 3) (fail "Expected ID, name and area."))
         (candidate-update-project! conn (car args) (cadr args) #:area (caddr args))]
        [(delete-project) (apply candidate-delete-project! conn args)]
        [(export-backup)
         (unless (null? args) (fail "Export accepts no arguments."))
         (candidate-export-v2 conn)]
        ;; Restore accepts already-confirmed data from a trusted adapter,
        ;; not an arbitrary path. UI confirmation is a separate gate.
        [(restore-backup)
         (unless (= (length args) 1) (fail "Expected confirmed backup payload."))
         (define p (car args))
         (unless (hash? p) (fail "Expected backup object."))
         (candidate-restore-v2! conn
           (if (equal? (hash-ref p 'version #f) 1) (legacy-backup->v2 p) p))
         (set-session-undo! s #f)
         (set-session-reminders! s (make-reminder-session))]
        [else (fail "Unknown planning command.")]))))

;; All editable fields commit together. Completion, creation timestamp and
;; successor linkage are server-owned; clients cannot overwrite them.
(define (decode-list raw)
  (if (sql-null? raw) '() (string->jsexpr raw)))
(define (detail conn id)
  (define row
    (query-maybe-row conn "SELECT t.id,t.list_id,t.text,t.notes,t.priority,t.tags,t.subtasks,t.url,t.due_time,t.created_at,t.completed,p.completed_on FROM tasks t JOIN task_plans p ON p.task_id=t.id WHERE t.id=?" id))
  (unless row (fail "Task not found."))
  (planning-detail id (opt (vector-ref row 1)) (vector-ref row 2)
                   (opt (vector-ref row 3)) (or (opt (vector-ref row 4)) 0)
                   (decode-list (vector-ref row 5))
                   (for/list ([x (in-list (decode-list (vector-ref row 6)))])
                     (subtask (hash-ref x 'text) (hash-ref x 'done)))
                   (opt (vector-ref row 7)) (opt (vector-ref row 8))
                   (vector-ref row 9) (= 1 (vector-ref row 10))
                   (candidate-plan conn id) (opt (vector-ref row 11))))
(define (planning-task-detail s id)
  (with-session s (lambda (conn) (detail conn id))))
(define (sql-opt v) (if v v sql-null))
(define (save-detail! conn id title project plan notes priority tags subtasks url time)
  (define text (validate-task-text! title))
  (validate-plan! plan)
  (validate-task-priority! priority)
  (define clean-tags (validate-task-tags! tags))
  (define clean-subs (validate-task-subtasks! subtasks))
  (define clean-url (validate-task-url! url))
  (unless (or (not notes) (string? notes)) (fail "Notes must be text."))
  (unless (or (not time)
              (and (string? time)
                   (regexp-match? #px"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$" time)))
    (fail "A reminder time requires valid HH:mm."))
  (unless (or (not project) (exact-positive-integer? project))
    (fail "Invalid project ID."))
  (call-with-transaction conn
    (lambda ()
      (define previous (detail conn id))
      ;; V5 --clear-due intentionally preserved due_time. Permit an
      ;; unchanged dormant legacy value during unrelated detail edits,
      ;; but never create a new time-only reminder or retain a time when
      ;; explicitly clearing an existing deadline.
      (when (and time (not (task-plan-deadline plan))
                 (not (and (not (task-plan-deadline (planning-detail-plan previous)))
                           (equal? time (planning-detail-due-time previous)))))
        (fail "A reminder time requires a deadline."))
      (when (and project (not (query-maybe-value conn "SELECT id FROM lists WHERE id=?" project)))
        (fail "Project not found."))
      (query-exec conn "UPDATE tasks SET text=?,list_id=?,due_date=?,due_time=?,notes=?,priority=?,tags=?,subtasks=?,url=? WHERE id=?"
                  text (sql-opt project) (sql-opt (task-plan-deadline plan))
                  (sql-opt time) (sql-opt notes) priority
                  (jsexpr->string clean-tags)
                  (jsexpr->string (for/list ([x (in-list clean-subs)])
                                    (hasheq 'text (subtask-text x) 'done (subtask-done x))))
                  (sql-opt clean-url) id)
      (query-exec conn "UPDATE task_plans SET schedule=?,start_date=?,deadline=?,recurrence=?,anchor=? WHERE task_id=?"
                  (symbol->string (task-plan-schedule plan))
                  (sql-opt (task-plan-start plan)) (sql-opt (task-plan-deadline plan))
                  (symbol->string (task-plan-recurrence plan)) (sql-opt (task-plan-anchor plan)) id)
      (detail conn id))))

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
(define (delete-with-undo! s conn id)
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
               (deleted-task token task plan focus rank))))))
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
;; and delivery lifecycle for V6. Wire callers use a single clock sample.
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

;; Trusted experimental capture adapter, not a product session or RPC.
(module+ sync-capture
  (provide detail save-detail!))
