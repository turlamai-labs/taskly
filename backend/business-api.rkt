#lang racket/base

;; JSON boundary and persistent application-owned business worker.
;; No secondary wire protocol or transport handshake.

(require glaze/api      ; exn:fail:glaze:bad-param — message passes both carriers
         json
         racket/file
         racket/match
         racket/runtime-path
          racket/string
         racket/async-channel
         (prefix-in dto: "../racket/taskly/dto.rkt")
         (prefix-in engine: "../racket/taskly/backend.rkt")
         "planning-candidate.rkt")

(provide rpc-spec
         rpc-names
         json->dto
         dto->json
         rpc/json)

(define-runtime-path schema-path "../glaze-schema.json")

(define schema
  (hash-ref (call-with-input-file schema-path read-json) 'schema))

(define record-table
  (for/hash ([r (in-list (hash-ref schema 'records))])
    (values (hash-ref r 'name) r)))

(define rpc-table
  (for/hash ([command (in-list (hash-ref schema 'commands))]
             #:when (string-prefix? (hash-ref command 'name) "rpc"))
    (define name (hash-ref command 'name))
    (define suffix (substring name 3))
    (values (string-append (string-downcase (substring suffix 0 1))
                           (substring suffix 1))
            command)))

(define (rpc-names)
  (sort (hash-keys rpc-table) string<?))

(define (rpc-spec name)
  (hash-ref rpc-table name
            (lambda () (error 'rpc/json "unknown RPC: ~a" name))))

;; ---- identifier mapping -------------------------------------------------
;; Schema names are kebab-case (list-id, show-completed); the web DTOs are
;; camelCase (listId, showCompleted). The mapping is mechanical and total.

(define (kebab->camel s)
  (define parts (string-split s "-"))
  (string-append*
   (cons (car parts)
         (for/list ([p (in-list (cdr parts))])
           (if (zero? (string-length p))
               ""
               (string-append (string-upcase (substring p 0 1))
                              (substring p 1)))))))

(define (camel->kebab s)
  (regexp-replace* #rx"([A-Z])" s
                   (lambda (m _capture) (string-append "-" (string-downcase m)))))

(module+ test
  (require rackunit)
  (check-equal? (kebab->camel "list-id") "listId")
  (check-equal? (kebab->camel "show-completed") "showCompleted")
  (check-equal? (kebab->camel "id") "id")
  (check-equal? (camel->kebab "listId") "list-id")
  (check-equal? (camel->kebab "showCompleted") "show-completed")
  (for ([r (in-list (hash-values rpc-table))])
    (for ([a (in-list (hash-ref r 'parameters))])
      (check-equal? (kebab->camel (camel->kebab (hash-ref a 'name)))
                    (hash-ref a 'name)))))

;; ---- JSON -> DTO --------------------------------------------------------

(define constructors
  (hash
   "AppInfo" dto:AppInfo
   "BackupPreview" dto:BackupPreview
   "QuickAddParse" dto:QuickAddParse
   "ReminderDecision" dto:ReminderDecision
   "Settings" dto:Settings
   "SmartCounts" dto:SmartCounts
   "Snapshot" dto:Snapshot
   "Subtask" dto:Subtask
   "Task" dto:Task
   "TodoList" dto:TodoList
   "UpdateCheck" dto:UpdateCheck
   "UpdateState" dto:UpdateState))

(define (json->dto v t)
  (match (hash-ref t 'kind)
    ["scalar"
     (match (hash-ref t 'name)
       ["Null" (void)]
       ["Value" v]
       ["Int64"
        (unless (and (exact-integer? v) (<= -9223372036854775808 v 9223372036854775807))
          (error 'rpc/json "expected integer, got: ~e" v))
        v]
       ["Bool"
        (unless (boolean? v)
          (error 'rpc/json "expected boolean, got: ~e" v))
        v]
       ["String"
        (unless (string? v)
          (error 'rpc/json "expected string, got: ~e" v))
        v]
       [other (error 'rpc/json "unsupported scalar type: ~a" other)])]
    ["optional"
     ;; Only JSON null means absent — #f and 0 are real values.
     (if (eq? v 'null)
         (void)
         (json->dto v (hash-ref t 'element)))]
    ["list"
     (unless (list? v)
       (error 'rpc/json "expected array, got: ~e" v))
     (for/list ([x (in-list v)])
       (json->dto x (hash-ref t 'element)))]
    ["reference"
     (unless (hash? v)
       (error 'rpc/json "expected object for record ~a, got: ~e"
              (hash-ref t 'name) v))
     (define rec (hash-ref record-table (hash-ref t 'name)))
     (apply (hash-ref constructors (hash-ref t 'name))
            (for/list ([f (in-list (hash-ref rec 'fields))])
              (define key (string->symbol (hash-ref f 'name)))
              (json->dto (hash-ref v key 'null) (hash-ref f 'type))))]
    [kind (error 'rpc/json "unsupported type kind: ~a" kind)]))

;; ---- DTO -> JSON --------------------------------------------------------

(define (dto->json v t)
  (match (hash-ref t 'kind)
    ["scalar"
     (match (hash-ref t 'name)
       ["Null" 'null]
       ["Value" (if (void? v) 'null v)]
       [else (if (void? v) 'null v)])]
    ["optional"
     (if (void? v) 'null (dto->json v (hash-ref t 'element)))]
    ["list"
     (for/list ([x (in-list v)])
       (dto->json x (hash-ref t 'element)))]
    ["reference"
     (define rec (hash-ref record-table (hash-ref t 'name)))
     (define fields (hash-ref rec 'fields))
     (for/hash ([f (in-list fields)])
       (define name (hash-ref f 'name))
       (values (string->symbol name)
               (dto->json (dto:record-ref v (string->symbol (camel->kebab name))) (hash-ref f 'type))))]
    [kind (error 'rpc/json "unsupported type kind: ~a" kind)]))

;; A persistent application-owned worker keeps SQLite connections and
;; updater threads outside the short-lived Glaze request custodians.
(define requests (make-async-channel))
(define worker-lock (make-semaphore 1))
(define worker (box #f))
(define worker-owner (box #f))
(define worker-product-config (box #f))
;; A trusted host chooses this once, before the request loop starts.
;; The existing default is unchanged. Environment variables alone never
;; select the exclusive worker; it is still a development candidate.
(define (start-business-worker! #:database-owner [owner 'legacy]
                                #:product-config [product-config #f])
  (unless (and (memq owner '(legacy planning))
               (or (not product-config) (eq? owner 'planning)))
    (error 'taskly "Unknown or incompatible database owner."))
  (call-with-semaphore
   worker-lock
   (lambda ()
     (when (and (unbox worker)
                (or (not (eq? owner (unbox worker-owner)))
                    (not (equal? product-config (unbox worker-product-config)))))
       (error 'taskly "Database owner or configuration cannot change within a worker lifetime."))
     (unless (unbox worker)
       (when (eq? owner 'planning)
         ;; Freeze and validate candidate configuration without opening
         ;; a database; retire the old engine before worker admission.
         (candidate-enter-exclusive! candidate #:product-config product-config)
         (engine:close_database))
       (set-box! worker-product-config product-config)
       (set-box! worker-owner owner)
       (set-box! worker
         (thread
          (lambda ()
            (let loop ()
              (match-define (list thunk reply) (async-channel-get requests))
              (with-handlers ([exn:fail? (lambda (e) (async-channel-put reply (cons 'error e)))])
                (async-channel-put reply (cons 'ok (thunk))))
              (loop)))))))))
(define (product-worker?) (and (unbox worker-product-config) #t))
(provide product-worker? start-business-worker! planning-candidate/json close-planning-candidate!
         planning-candidate-export! planning-candidate-prepare-copy!
         planning-candidate-select! planning-candidate-copy-check! planning-candidate-prepare-new!)
(define (on-business-worker thunk)
  (unless (unbox worker) (error 'taskly "business worker not started"))
  (define reply (make-async-channel))
  (async-channel-put requests (list thunk reply))
  (match (async-channel-get reply)
    [(cons 'ok v) v]
    [(cons 'error e) (raise e)]))

(define handlers
  (hash
   "open_database" engine:open_database
   "create_database" engine:create_database
   "migrate_database" engine:migrate_database
   "export_backup" engine:export_backup
   "preview_backup" engine:preview_backup
   "restore_backup" engine:restore_backup
   "close_database" engine:close_database
   "load_snapshot" engine:load_snapshot
   "add_task" engine:add_task
   "update_task" engine:update_task
   "update_task_text" engine:update_task_text
   "set_completed" engine:set_completed
   "delete_task" engine:delete_task
   "search_tasks" engine:search_tasks
   "create_list" engine:create_list
   "update_list" engine:update_list
   "delete_list" engine:delete_list
   "default_database" engine:default_database
   "parse_due" engine:parse_due
   "parse_quick_add" engine:parse_quick_add
   "reminder_decisions" engine:reminder_decisions
   "acknowledge_reminder" engine:acknowledge_reminder
   "get_settings" engine:get_settings
   "set_setting" engine:set_setting
   "get_setting" engine:get_setting
   "check_updates" engine:check_updates
   "start_download" engine:start_download
   "update_state" engine:update_state
   "app_info" engine:app_info))
;; Default deny any legacy RPC in exclusive mode unless it is known
;; not to read or mutate a task database. New RPCs require an explicit
;; ownership decision, not an implicit legacy fallback.
(define shared-rpcs
  '("parse_due" "parse_quick_add" "get_settings" "set_setting" "get_setting"
    "check_updates" "start_download" "update_state" "app_info"))
(define (rpc/json name args)
  (define spec (rpc-spec name))
  (define arguments
    (for/list ([a (in-list (hash-ref spec 'parameters))])
      (define key (string->symbol (hash-ref a 'name)))
      (json->dto (hash-ref args key 'null) (hash-ref a 'type))))
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail?
                      (lambda (e)
                        (raise (exn:fail:glaze:bad-param
                                (exn-message e) (current-continuation-marks))))])
       (when (and (eq? (unbox worker-owner) 'planning)
                  (not (member name shared-rpcs)))
         (error 'taskly "Legacy database RPC unavailable in exclusive planning mode."))
       (dto->json (apply (hash-ref handlers name) arguments)
                   (hash-ref spec 'result))))))

;; The production V5 worker is reused, but its database/session is never
;; passed to the candidate adapter. Candidate files are host-selected.
(define candidate (make-planning-candidate))
;; This is an invalidation, not a data event. Only exclusive-mode
;; successful task mutations publish it; legacy candidate verification
;; does not wake a V5 workspace. Native delivery is best effort.
(define planning-change-handler (box void))
(provide set-planning-change-handler!)
(define (set-planning-change-handler! handler)
  (unless (and (procedure? handler) (procedure-arity-includes? handler 0))
    (error 'planning "Expected zero-argument change handler."))
  (set-box! planning-change-handler handler))
(define planning-mutations
  '("create" "quick-capture" "save" "complete" "reopen" "focus"
    "create-project" "update-project" "delete-project" "reorder"
    "delete-with-undo" "undo-delete" "delete"))
(define (notify-planning-change!)
  (with-handlers ([exn:fail? (lambda (_) (log-error "Could not publish planning change."))])
    ((unbox planning-change-handler))))
(define (planning-candidate/json method args)
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail? (lambda (e)
                                 (raise (exn:fail:glaze:bad-param
                                         (exn-message e) (current-continuation-marks))))])
       (when (and (equal? method "startup-activate")
                  (not (eq? (unbox worker-owner) 'planning)))
         (error 'planning "Validated startup requires an exclusive planning worker."))
       (if (equal? method "owner-status")
           (begin
             (unless (and (hash? args) (zero? (hash-count args)))
               (error 'planning "Owner status takes no arguments."))
             ;; Ownership is immutable and contains no filesystem paths.
             (hasheq 'owner (symbol->string (unbox worker-owner))))
           (let ([result (candidate-dispatch! candidate method args)])
             (when (and (eq? (unbox worker-owner) 'planning)
                        (member method planning-mutations))
               (notify-planning-change!))
             result))))))
(define (close-planning-candidate!)
  (when (unbox worker)
    (on-business-worker (lambda () (candidate-close! candidate)))))

(define (planning-candidate-export! generation [target #f])
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail? (lambda (e)
                                 (raise (exn:fail:glaze:bad-param
                                         (exn-message e) (current-continuation-marks))))])
       (candidate-export-snapshot! candidate generation target)))))

(define (planning-candidate-prepare-copy! generation kind source target)
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail? (lambda (e)
                                 (raise (exn:fail:glaze:bad-param
                                         (exn-message e) (current-continuation-marks))))])
       ;; The V5 service and candidate share this worker. Reject the
       ;; process-owned source by file identity, even through an alias.
       (when (engine:active-database-file? source)
         (error 'planning "Close the active V5 database before preparing a copy."))
       (candidate-prepare-copy! candidate generation kind source target)))))

(define (planning-candidate-select! generation [target #f])
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail? (lambda (e)
                                 (raise (exn:fail:glaze:bad-param
                                         (exn-message e) (current-continuation-marks))))])
       (when (and target (engine:active-database-file? target))
         (error 'planning "Close the active V5 database before opening a V6 database."))
       (candidate-select! candidate generation target)))))
(define (planning-candidate-copy-check! generation)
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail? (lambda (e)
                                 (raise (exn:fail:glaze:bad-param
                                         (exn-message e) (current-continuation-marks))))])
       (candidate-copy-check! candidate generation)))))

(define (planning-candidate-prepare-new! generation [target #f])
  (on-business-worker
   (lambda ()
     (with-handlers ([exn:fail? (lambda (e)
                                 (raise (exn:fail:glaze:bad-param
                                         (exn-message e) (current-continuation-marks))))])
       (when (and target (engine:active-database-file? target))
         (error 'planning "Cannot create a database over the active V5 database."))
       (candidate-prepare-new! candidate generation target)))))
