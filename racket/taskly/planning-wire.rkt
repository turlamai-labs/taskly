#lang racket/base
;; Explicit JSON DTOs shared by future Glaze and Rivet adapters. Not a
;; registered RPC endpoint; session ownership and authorization stay in host.
(require racket/match racket/list "planning.rkt" "planning-session.rkt"
         "planning-store.rkt" "model.rkt" "errors.rkt" "reminder.rkt" "clock.rkt" "sync-revisions.rkt")
(provide plan->json json->plan detail->json snapshot->json
         planning-json-read planning-json-save! planning-rpc/json)
(define (bad msg) (raise-taskly 'validation 2 msg))
(define (n v) (if v v 'null))
(define (o v) (if (eq? v 'null) #f v))
(define (field p k) (hash-ref p k (lambda () (bad (format "Missing field: ~a" k)))))
(define (shape p keys)
  (unless (and (hash? p) (= (hash-count p) (length keys))
               (andmap (lambda (k) (hash-has-key? p k)) keys))
    (bad "Unexpected DTO fields.")))
(define (snapshot->json s)
  (define rev (planning-state-review s))
  (hasheq 'day (planning-state-day s)
          'tasks (for/list ([t (in-list (planning-state-tasks s))])
                   (hasheq 'id (planning-row-id t) 'project (n (planning-row-project t))
                           'title (planning-row-title t) 'completed (planning-row-completed t)
                           'priority (planning-row-priority t) 'rank (n (planning-row-rank t))
                           'plan (plan->json (planning-row-plan t))
                           'completedOn (n (planning-row-completed-on t))))
          'projects (for/list ([p (in-list (planning-state-projects s))])
                      (hasheq 'id (planning-project-id p) 'name (planning-project-name p)
                              'icon (n (planning-project-icon p)) 'color (n (planning-project-color p))
                              'area (n (planning-project-area p))))
          'focus (planning-state-focus s)
          'review (hasheq 'completed (planning-review-completed rev)
                          'remaining (planning-review-remaining rev) 'inbox (planning-review-inbox rev))))
(define (planning-json-read s id) (detail->json (planning-task-detail s id)))
(define (planning-json-save! s id p)
  (shape p '(title project plan notes priority tags subtasks url dueTime))
  (define subs (field p 'subtasks))
  (unless (list? subs) (bad "Subtasks must be an array."))
  (detail->json
   (planning-command! s 'save-detail id (field p 'title) (o (field p 'project))
                      (json->plan (field p 'plan)) (o (field p 'notes))
                      (field p 'priority) (field p 'tags)
                      (for/list ([x (in-list subs)])
                        (shape x '(text done))
                        (subtask (field x 'text) (field x 'done)))
                      (o (field p 'url)) (o (field p 'dueTime)))))

;; Transport-neutral RPC handler, invoked by an already authenticated local
;; host with a bound candidate session. No path, session creation, backup
;; restore, arbitrary SQL or filesystem access in this route vocabulary.
(define (id-field p key)
  (define v (field p key))
  (unless (and (exact-integer? v) (<= 1 v 9007199254740991))
    (bad "Expected positive JS-safe integer ID."))
  v)
(define (project-field p)
  (if (eq? (field p 'project) 'null) #f (id-field p 'project)))
(define (day-field p)
  (define d (field p 'day))
  (unless (civil-day? d) (bad "Invalid civil day."))
  d)
(define (planning-rpc/json s method args)
  (case (if (string? method) (string->symbol method) method)
    [(reminders)
     (shape args '(startup))
     (define now (now-seconds))
     (for/list ([r (in-list (planning-reminders! s (field args 'startup) #:now-date (local-date-string now) #:now-time (local-time-string now)))])
       (define task (reminder-decision-task r))
       (hasheq 'token (reminder-decision-token r) 'kind (reminder-decision-kind r) 'count (reminder-decision-count r)
               'task (if task (hasheq 'id (task-item-id task) 'title (task-item-text task)
                                       'deadline (task-item-due-date task) 'dueTime (n (task-item-due-time task))) 'null)))]
    [(reminder-ack)
     (shape args '(token phase))
     (hasheq 'ok (planning-reminder-ack! s (field args 'token) (field args 'phase)))]
    [(snapshot)
     (define with-completed? (hash-has-key? args 'completed))
     (if with-completed? (shape args '(day view project completed)) (shape args '(day view project)))
     (define completed (and with-completed? (field args 'completed)))
     (unless (boolean? completed) (bad "Expected a boolean completed flag."))
     (define view (field args 'view))
     (unless (and (string? view) (member view '("all" "inbox" "today" "upcoming" "anytime" "someday" "logbook" "project")))
       (bad "Unknown planning view."))
     (snapshot->json (planning-snapshot s (day-field args) #:view (string->symbol view)
                                        #:project (project-field args) #:completed? completed))]
    [(counts)
     (shape args '(day))
     (let-values ([(views projects) (planning-counts s (day-field args))])
       (hasheq 'views (let ([out (make-hasheq)])
                        (for ([v (in-list '(inbox today upcoming anytime someday logbook))])
                          (hash-set! out v (hash-ref views v 0)))
                        out)
               'projects (for/list ([(id n) (in-hash projects)]) (hasheq 'id id 'count n))))]
    [(search)
     (shape args '(day keyword))
     (snapshot->json (planning-search s (day-field args) (field args 'keyword)))]
    [(detail)
     (shape args '(id))
     (planning-json-read s (id-field args 'id))]
    [(create)
     (shape args '(title plan project))
     (define id (planning-command! s 'create-task (field args 'title)
                                   (json->plan (field args 'plan)) (project-field args)))
     (planning-json-read s id)]
    [(quick-capture)
     (shape args '(text))
     (planning-json-read s (planning-command! s 'quick-capture (field args 'text)))]
    [(save)
     (shape args '(id draft))
     (define draft (field args 'draft))
     (unless (hash? draft) (bad "Invalid detail draft."))
     (project-field draft)
     (planning-json-save! s (id-field args 'id) draft)]
    [(complete)
     (shape args '(id day))
     (hasheq 'successorId (n (planning-command! s 'complete (id-field args 'id) (day-field args))))]
    [(reopen)
     (shape args '(id))
     (hasheq 'status (symbol->string (planning-command! s 'reopen (id-field args 'id))))]
    [(focus)
     (shape args '(id day))
     (hasheq 'status (symbol->string (planning-command! s 'toggle-focus (day-field args) (id-field args 'id))))]
    [(create-project)
     (shape args '(name area))
     (hasheq 'id (planning-command! s 'create-project (field args 'name) (o (field args 'area))))]
    [(update-project)
     (shape args '(id name area))
     (planning-command! s 'update-project (id-field args 'id) (field args 'name) (o (field args 'area)))
     (hasheq 'ok #t)]
    [(delete-project)
     (shape args '(id))
     (planning-command! s 'delete-project (id-field args 'id))
     (hasheq 'ok #t)]
    [(reorder)
     (shape args '(id neighbor))
     (planning-command! s 'reorder (id-field args 'id) (id-field args 'neighbor))
     (hasheq 'ok #t)]
    [(delete-with-undo)
     (shape args '(id))
     (hasheq 'token (n (planning-command! s 'delete-with-undo (id-field args 'id))))]
    [(undo-delete)
     (shape args '(token))
     (hasheq 'status (symbol->string (planning-command! s 'undo-delete (id-field args 'token))))]
    [(delete)
     (shape args '(id))
     (hasheq 'deleted (planning-command! s 'delete-task (id-field args 'id)))]
    ;; Revision exchange. Directory paths stay with the host and the
    ;; command line; the wire only moves revisions and decisions.
    [(sync/outbox) (shape args '()) (planning-sync-outbox s)]
    [(sync/state) (shape args '()) (planning-sync-state s)]
    [(sync/conflicts) (shape args '()) (planning-sync-conflicts s)]
    [(sync/import)
     (unless (and (hash? args) (equal? (hash-count args) 1) (list? (hash-ref args 'revisions #f)))
       (bad "Expected a revision list."))
     (planning-sync-import! s (hash-ref args 'revisions))]
    [(sync/resolve)
     (shape args '(kind entity expected chosen))
     (define kind (field args 'kind))
     (unless (and (string? kind) (sync-kind? kind)) (bad "Unknown entity kind."))
     (unless (and (list? (field args 'expected)) (andmap sync-id? (field args 'expected)))
       (bad "Invalid conflict set."))
     (planning-sync-resolve! s (string->symbol kind) (field args 'entity) (field args 'expected) (field args 'chosen))]
    [else (bad "Unknown planning RPC.")]))
