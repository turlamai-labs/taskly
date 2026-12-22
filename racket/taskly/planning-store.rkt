#lang racket/base
;; Planning storage. One schema, created in a single step; there is no
;; older store to migrate from.
(require db racket/match json "planning.rkt" "errors.rkt" "clock.rkt" "validation.rkt" "model.rkt")
(provide create-planning-schema! ensure-planning-schema! candidate-plan candidate-set-plan!
         candidate-complete! candidate-reopen! candidate-focus candidate-toggle-focus!
         candidate-review (struct-out planning-review)
         candidate-create-task! candidate-delete-task! candidate-move-task!
         candidate-create-project! candidate-update-project! candidate-delete-project!
         candidate-delete-project-with-tasks!
         candidate-projects (struct-out planning-project))

(define (fail message) (raise-taskly 'database 4 message))
(define (nullable value) (if value value sql-null))
(define (value-or-false v) (if (sql-null? v) #f v))
;; The sync store has a distinct on-disk version. Only the trusted
;; capture adapter may reuse business functions on its explicitly checked
;; connection; ordinary sessions still reject it.
(define experimental-sync-connection (make-parameter #f))
(define (require-v6 conn)
  (define version (query-value conn "PRAGMA user_version"))
  (unless (or (= version 6)
              (and (= version 7) (eq? conn (experimental-sync-connection))))
    (fail "Expected a staged v6 database.")))
(module+ sync-capture
  (provide call-with-experimental-sync-store)
  (define (call-with-experimental-sync-store conn proc)
    (unless (and (= (query-value conn "PRAGMA user_version") 7)
                 (= (query-value conn "PRAGMA application_id") 1414744651))
      (fail "Expected an experimental synchronization store."))
    (parameterize ([experimental-sync-connection conn]) (proc))))

;; The complete planning schema, created in one transaction on a private
;; empty connection. A failure leaves no partial schema behind.
(define (create-planning-schema! conn)
  (unless (and (= 0 (query-value conn "PRAGMA user_version"))
               (null? (query-rows conn "SELECT name FROM sqlite_master")))
    (fail "Schema creation requires an empty database."))
  (call-with-transaction
   conn
   (lambda ()
     (query-exec conn "CREATE TABLE lists (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, icon TEXT, color INTEGER, created_at TEXT NOT NULL)")
     (query-exec conn "CREATE TABLE tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, list_id INTEGER, text TEXT NOT NULL, due_date TEXT, due_time TEXT, completed INTEGER DEFAULT 0, created_at TEXT NOT NULL, notes TEXT, priority INTEGER DEFAULT 0, tags TEXT, subtasks TEXT, url TEXT, FOREIGN KEY (list_id) REFERENCES lists (id))")
     (create-planning-indexes! conn)
     (create-planning-tables! conn)
     (query-exec conn "PRAGMA user_version = 6"))))

;; Databases written by 0.3.0 may predate the area and order tables.
;; The additions are idempotent and never touch existing rows.
(define (ensure-planning-schema! conn)
  (call-with-transaction
   conn
   (lambda ()
     (create-planning-tables! conn))))

(define (create-planning-indexes! conn)
  (query-exec conn "CREATE INDEX IF NOT EXISTS idx_tasks_list_id ON tasks(list_id)")
  (query-exec conn "CREATE INDEX IF NOT EXISTS idx_tasks_completed ON tasks(completed)")
  (query-exec conn "CREATE INDEX IF NOT EXISTS idx_tasks_due_date ON tasks(due_date)"))

(define (create-planning-tables! conn)
  (query-exec conn "CREATE TABLE IF NOT EXISTS task_plans (task_id INTEGER PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE, schedule TEXT NOT NULL CHECK(schedule IN ('inbox','anytime','someday','dated')), start_date TEXT, deadline TEXT, recurrence TEXT NOT NULL CHECK(recurrence IN ('none','daily','weekly','monthly')), anchor INTEGER, completed_on TEXT, successor_id INTEGER)")
  (query-exec conn "CREATE TABLE IF NOT EXISTS daily_focus (day TEXT NOT NULL, slot INTEGER NOT NULL CHECK(slot BETWEEN 1 AND 3), task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE, PRIMARY KEY(day,slot), UNIQUE(day,task_id))")
  (query-exec conn "CREATE TABLE IF NOT EXISTS areas (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE)")
  (query-exec conn "CREATE TABLE IF NOT EXISTS project_areas (project_id INTEGER PRIMARY KEY REFERENCES lists(id) ON DELETE CASCADE, area_id INTEGER NOT NULL REFERENCES areas(id))")
  (query-exec conn "CREATE TABLE IF NOT EXISTS task_order (task_id INTEGER PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE, rank INTEGER NOT NULL CHECK(rank>0))"))

(define (candidate-plan conn id)
  (require-v6 conn)
  (define row (query-maybe-row conn "SELECT schedule,start_date,deadline,recurrence,anchor FROM task_plans WHERE task_id=?" id))
  (and row
       (match row
         [(vector schedule start deadline recurrence anchor)
          (validate-plan!
           (task-plan (string->symbol schedule) (value-or-false start)
                      (value-or-false deadline) (string->symbol recurrence)
                      (value-or-false anchor)))])))

(define (candidate-set-plan! conn id plan)
  (validate-plan! plan)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (unless (candidate-plan conn id) (fail "Task planning record not found."))
     (query-exec conn "UPDATE task_plans SET schedule=?,start_date=?,deadline=?,recurrence=?,anchor=? WHERE task_id=?"
                 (symbol->string (task-plan-schedule plan))
                 (nullable (task-plan-start plan))
                 (nullable (task-plan-deadline plan))
                 (symbol->string (task-plan-recurrence plan))
                 (nullable (task-plan-anchor plan)) id)
     ;; Keep the deadline projection intact. A cleared deadline must
     ;; not retain a reminder time.
     (query-exec conn "UPDATE tasks SET due_date=?, due_time=CASE WHEN ? IS NULL THEN NULL ELSE due_time END WHERE id=?"
                 (nullable (task-plan-deadline plan))
                 (nullable (task-plan-deadline plan)) id)
     plan)))

;; Explicit completion (not a toggle): replay returns the same successor.
;; The isolated candidate connection is serialized by its owning worker.
(define (check-day day)
  (unless (civil-day? day) (fail "Invalid planning day.")))
(define (task-state conn id)
  (or (query-maybe-row conn "SELECT t.completed,p.successor_id FROM tasks t JOIN task_plans p ON p.task_id=t.id WHERE t.id=?" id)
      (fail "Task planning record not found.")))

(define (reset-subtasks raw)
  (cond
    [(sql-null? raw) sql-null]
    [else
     (define items (string->jsexpr raw))
     (unless (and (list? items)
                  (andmap (lambda (item)
                            (and (hash? item) (string? (hash-ref item 'text #f))
                                 (boolean? (hash-ref item 'done 'invalid)))) items))
       (fail "Invalid subtask data; recurrence not created."))
     (jsexpr->string (map (lambda (item) (hash-set item 'done #f)) items))]))

(define (candidate-complete! conn id day)
  (check-day day)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (match-define (vector completed successor) (task-state conn id))
     (cond
       [(= completed 1) (value-or-false successor)]
       [(not (sql-null? successor)) (fail "Incomplete task already has a successor.")]
       [else
        (define next (next-occurrence (candidate-plan conn id) day))
        (define new-id
          (and next
               (let ([subtasks (reset-subtasks (query-value conn "SELECT subtasks FROM tasks WHERE id=?" id))])
                 (query-exec conn
                             "INSERT INTO tasks(list_id,text,due_date,due_time,completed,created_at,notes,priority,tags,subtasks,url) SELECT list_id,text,?,CASE WHEN ? IS NULL THEN NULL ELSE due_time END,0,?,notes,priority,tags,?,url FROM tasks WHERE id=?"
                             (nullable (task-plan-deadline next))
                             (nullable (task-plan-deadline next))
                             (local-timestamp) subtasks id)
                 (let ([new-id (query-value conn "SELECT last_insert_rowid()")])
                   (query-exec conn "INSERT INTO task_plans(task_id,schedule,start_date,deadline,recurrence,anchor) VALUES(?,?,?,?,?,?)"
                               new-id (symbol->string (task-plan-schedule next))
                               (nullable (task-plan-start next))
                               (nullable (task-plan-deadline next))
                               (symbol->string (task-plan-recurrence next))
                               (nullable (task-plan-anchor next)))
                   new-id))))
        (query-exec conn "UPDATE tasks SET completed=1 WHERE id=?" id)
        (query-exec conn "UPDATE task_plans SET completed_on=?,successor_id=? WHERE task_id=?" day (nullable new-id) id)
        new-id]))))

(define (candidate-reopen! conn id)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (match-define (vector completed successor) (task-state conn id))
     (cond
       [(not (sql-null? successor)) 'locked]
       [(= completed 0) 'unchanged]
       [else
        (query-exec conn "UPDATE tasks SET completed=0 WHERE id=?" id)
        (query-exec conn "UPDATE task_plans SET completed_on=NULL WHERE task_id=?" id)
        'restored]))))

(define (candidate-focus conn day)
  (require-v6 conn)
  (check-day day)
  (query-list conn "SELECT f.task_id FROM daily_focus f JOIN tasks t ON t.id=f.task_id JOIN task_plans p ON p.task_id=t.id WHERE f.day=? ORDER BY f.slot" day))

(define (candidate-toggle-focus! conn day id)
  (check-day day)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (define ids (candidate-focus conn day))
     (define plan (candidate-plan conn id))
     (define eligible?
       (and plan
            (= 0 (query-value conn "SELECT completed FROM tasks WHERE id=?" id))
            (plan-in-view? plan 'today day)))
     (define-values (result next) (daily-focus-toggle ids id eligible?))
     (when (memq result '(added removed))
       (query-exec conn "DELETE FROM daily_focus WHERE day=?" day)
       (for ([task-id (in-list next)] [slot (in-naturals 1)])
         (query-exec conn "INSERT INTO daily_focus(day,slot,task_id) VALUES(?,?,?)" day slot task-id)))
     result)))

(struct planning-review (completed remaining inbox) #:transparent)
(define (candidate-review conn day)
  (require-v6 conn)
  (check-day day)
  (define ids (query-list conn "SELECT t.id FROM tasks t JOIN task_plans p ON p.task_id=t.id WHERE t.completed=0 ORDER BY t.id"))
  (planning-review
   (query-list conn "SELECT t.id FROM tasks t JOIN task_plans p ON p.task_id=t.id WHERE t.completed=1 AND p.completed_on=? ORDER BY t.id" day)
   (filter (lambda (id) (plan-in-view? (candidate-plan conn id) 'today day)) ids)
   (filter (lambda (id) (plan-in-view? (candidate-plan conn id) 'inbox day)) ids)))

;; Candidate CRUD. Use this boundary exclusively. NULL list_id means unassigned.
(define (check-project conn project)
  (when (and project
             (not (query-maybe-value conn "SELECT id FROM lists WHERE id=?" project)))
    (fail "Project not found.")))

(define (candidate-create-task! conn title plan #:project [project #f]
                                #:notes [notes #f] #:due-time [time #f])
  (define text (validate-task-text! title))
  (validate-plan! plan)
  (unless (or (not notes) (string? notes))
    (raise-taskly 'validation 2 "Notes must be text."))
  (when time
    (unless (and (task-plan-deadline plan) (string? time)
                 (regexp-match? #px"^(?:[01][0-9]|2[0-3]):[0-5][0-9]$" time))
      (raise-taskly 'validation 2 "A reminder time requires a deadline and valid HH:mm.")))
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (check-project conn project)
     (query-exec conn "INSERT INTO tasks(list_id,text,due_date,due_time,notes,completed,created_at) VALUES(?,?,?,?,?,0,?)"
                 (nullable project) text (nullable (task-plan-deadline plan))
                 (nullable time) (nullable notes) (local-timestamp))
     (define id (query-value conn "SELECT last_insert_rowid()"))
     (query-exec conn "INSERT INTO task_plans(task_id,schedule,start_date,deadline,recurrence,anchor) VALUES(?,?,?,?,?,?)"
                 id (symbol->string (task-plan-schedule plan)) (nullable (task-plan-start plan))
                 (nullable (task-plan-deadline plan)) (symbol->string (task-plan-recurrence plan))
                 (nullable (task-plan-anchor plan)))
     id)))

(define (candidate-move-task! conn id project)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (task-state conn id)
     (check-project conn project)
     (query-exec conn "UPDATE tasks SET list_id=? WHERE id=?" (nullable project) id)
     (void))))

(define (candidate-delete-task! conn id)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (cond
       [(not (candidate-plan conn id)) #f]
       [else
        ;; Keep predecessor successor IDs as historical tombstones: replay
        ;; must never recreate an explicitly deleted successor.
        (query-exec conn "DELETE FROM task_order WHERE task_id=?" id)
        (query-exec conn "DELETE FROM daily_focus WHERE task_id=?" id)
        (query-exec conn "DELETE FROM task_plans WHERE task_id=?" id)
        (query-exec conn "DELETE FROM tasks WHERE id=?" id)
        #t]))))

(struct planning-project (id name icon color area) #:transparent)
(define (candidate-projects conn)
  (require-v6 conn)
  (for/list ([row (in-list (query-rows conn "SELECT l.id,l.name,l.icon,l.color,a.name FROM lists l LEFT JOIN project_areas p ON p.project_id=l.id LEFT JOIN areas a ON a.id=p.area_id ORDER BY l.id"))])
    (match row [(vector id name icon color area)
                (planning-project id name (value-or-false icon) (value-or-false color) (value-or-false area))])))

(define (area-id! conn area)
  (and area
       (let ([name (validate-list-name! area)])
         (query-exec conn "INSERT OR IGNORE INTO areas(name) VALUES(?)" name)
         (query-value conn "SELECT id FROM areas WHERE name=?" name))))
(define (check-project-name conn name area-id exclude)
  (when (query-maybe-value conn "SELECT l.id FROM lists l LEFT JOIN project_areas p ON p.project_id=l.id WHERE l.name=? AND p.area_id IS ? AND l.id<>? LIMIT 1"
                           name (nullable area-id) exclude)
    (fail "A project with this name already exists in the area.")))
(define (assign-area! conn id area-id)
  (query-exec conn "DELETE FROM project_areas WHERE project_id=?" id)
  (when area-id
    (query-exec conn "INSERT INTO project_areas(project_id,area_id) VALUES(?,?)" id area-id)))
(define (candidate-create-project! conn name #:area [area #f]
                                   #:icon [icon default-list-icon]
                                   #:color [color default-list-color])
  (define clean (validate-list-name! name))
  (unless (and (string? icon) (exact-integer? color)
               (<= -2147483648 color 2147483647))
    (raise-taskly 'validation 2 "Expected a project icon and signed ARGB color."))
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (define aid (area-id! conn area))
     (check-project-name conn clean aid 0)
     (query-exec conn "INSERT INTO lists(name,icon,color,created_at) VALUES(?,?,?,?)"
                 clean icon color (local-timestamp))
     (define id (query-value conn "SELECT last_insert_rowid()"))
     (assign-area! conn id aid)
     id)))
(define (candidate-update-project! conn id name #:area [area #f])
  (define clean (validate-list-name! name))
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (check-project conn id)
     (define aid (area-id! conn area))
     (check-project-name conn clean aid id)
     (query-exec conn "UPDATE lists SET name=? WHERE id=?" clean id)
     (assign-area! conn id aid)
     (void))))
(define (candidate-delete-project! conn id)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (check-project conn id)
     (query-exec conn "UPDATE tasks SET list_id=NULL WHERE list_id=?" id)
     (query-exec conn "DELETE FROM project_areas WHERE project_id=?" id)
     (query-exec conn "DELETE FROM lists WHERE id=?" id)
     (void))))

;; Destructive list deletion removes the list AND its tasks. Keep this
;; separate from ordinary project deletion, which detaches tasks. No wire action exposes this destructive variant.
(define (candidate-delete-project-with-tasks! conn id)
  (call-with-transaction
   conn
   (lambda ()
     (require-v6 conn)
     (cond
       [(not (query-maybe-value conn "SELECT id FROM lists WHERE id=?" id)) #f]
       [else
        (unless (= 1 (query-value conn "PRAGMA foreign_keys"))
          (fail "Cascade deletion requires enabled foreign keys."))
        ;; Foreign keys cascade to planning rows, focus and manual order;
        ;; successor_id deliberately has no foreign key: surviving
        ;; predecessors retain historical tombstones.
        (query-exec conn "DELETE FROM tasks WHERE list_id=?" id)
        (query-exec conn "DELETE FROM project_areas WHERE project_id=?" id)
        (query-exec conn "DELETE FROM lists WHERE id=?" id)
        #t]))))
