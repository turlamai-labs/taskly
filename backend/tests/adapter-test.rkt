#lang racket/base

;; Adapter contract test (#141): drive the glaze backend's JSON RPC
;; surface headlessly — direct handler dispatch, without a GUI. Runs on every machine (engine acceptance).
;;
;; Isolation mirrors backend-wire-test.rkt: a throwaway taskly home, so
;; no test touches ~/.taskly or the network.

(require glaze/api
         rackunit
         racket/file
         racket/path
         racket/string
         "../business-api.rkt"
         (prefix-in engine: "../../racket/taskly/backend.rkt")
         "../../racket/taskly/paths.rkt")

(define root (make-temporary-file "taskly-adapter-~a" 'directory))
(current-taskly-home root)
(start-business-worker!)
(check-equal? (planning-candidate/json "owner-status" (hasheq)) (hasheq 'owner "legacy"))
(check-exn exn:fail:glaze:bad-param?
           (lambda () (planning-candidate/json "startup-activate" (hasheq))))


;; The adapter surface must equal the schema surface (the python gate
;; checks the glaze route list; this checks the codec's runtime table).
(check-equal? (length (rpc-names)) 29 "29 RPCs in glaze-schema.json")

;; default_database resolves under the throwaway home.
(define default-db (rpc/json "default_database" (hasheq)))
(check-true (string? default-db))
(check-true (string-prefix? default-db (path->string root)))

;; First-run create → snapshot DTO shape (camelCase keys, record fields).
(define snap (rpc/json "create_database"
                       (hasheq 'folder (path->string root) 'name "Adapter Test")))
(check-true (hash? snap))
(check-true (hash-has-key? snap 'counts))
(check-true (hash-has-key? snap 'lists))
(check-true (hash-has-key? snap 'tasks))
(define counts (hash-ref snap 'counts))
(check-equal? (hash-ref counts 'today) 0)
(check-true (>= (length (hash-ref snap 'lists)) 1) "default list exists")

;; add_task with optional nulls → Task DTO with camelCase keys.
(define task (rpc/json "add_task"
                       (hasheq 'text "adapter task" 'listId 'null
                               'dueDate 'null 'dueTime 'null 'notes 'null)))
(check-true (hash? task))
(check-equal? (hash-ref task 'text) "adapter task")
(check-equal? (hash-ref task 'completed) #f)
(check-true (hash-has-key? task 'listId))
(check-true (hash-has-key? task 'dueDate))
(check-equal? (hash-ref task 'dueDate) 'null)
(define task-id (hash-ref task 'id))
(check-true (exact-integer? task-id))

;; load_snapshot with an optional list-id present and absent.
(define snap2 (rpc/json "load_snapshot"
                        (hasheq 'view "all" 'listId 'null 'showCompleted #t)))
(check-equal? (length (hash-ref snap2 'tasks)) 1)
(define snap3 (rpc/json "load_snapshot"
                        (hasheq 'view "all" 'listId (hash-ref task 'listId)
                                'showCompleted #t)))
(check-equal? (length (hash-ref snap3 'tasks)) 1)

;; set_completed round-trips a Bool; update_task accepts a record DTO.
(define done (rpc/json "set_completed" (hasheq 'id task-id 'completed #t)))
(check-equal? (hash-ref done 'completed) #t)
(define edited (rpc/json "update_task"
                         (hasheq 'task (hash-set done 'text "edited"))))
(check-equal? (hash-ref edited 'text) "edited")

;; search_tasks returns a list of record DTOs.
(define found (rpc/json "search_tasks" (hasheq 'keyword "edited")))
(check-true (list? found))
(check-equal? (length found) 1)
(check-equal? (hash-ref (car found) 'text) "edited")

;; parse_due / parse_quick_add: scalar + record results.
(check-equal? (rpc/json "parse_due" (hasheq 'expression "2099-01-01")) "2099-01-01")
(define qa (rpc/json "parse_quick_add" (hasheq 'text "pay rent @10am")))
(check-equal? (hash-ref qa 'text) "pay rent")
(check-equal? (hash-ref qa 'dueTime) "10:00")

;; settings record DTO.
(define settings (rpc/json "get_settings" (hasheq)))
(check-true (hash-has-key? settings 'language))
(check-true (hash-has-key? settings 'databasePath))

;; Engine validation errors surface as the engine's message (save-lifecycle
;; contract), not a generic failure: the codec raises glaze's bad-param,
;; whose message both carriers pass to the page.
(check-exn exn:fail:glaze:bad-param?
           (lambda () (rpc/json "parse_due" (hasheq 'expression "not a date"))))
(with-handlers ([exn:fail:glaze:bad-param?
                 (lambda (e)
                   (check-true (string-contains? (exn-message e) "Cannot parse")))])
  (rpc/json "parse_due" (hasheq 'expression "not a date at all")))

;; delete_task → Bool; close_database → Void (null on the JSON side).
(check-equal? (rpc/json "delete_task" (hasheq 'id task-id)) #t)
(check-equal? (rpc/json "close_database" (hasheq)) 'null)

(displayln "adapter contract test: all checks passed")
;; The actual host acceptance handlers must be disabled unless the
;; explicit test gate is set to exactly 1. A procedure value is truthy.
(require (submod "../main.rkt" e2e-test))
(parameterize ([current-environment-variables (environment-variables-copy (current-environment-variables))])
  (define gate-dir (make-temporary-file "taskly-e2e-gate-~a" 'directory))
  (define target (path->string (build-path gate-dir "forbidden.txt")))
  (dynamic-wind void
    (lambda ()
      (for ([value (in-list '("" "0" "true"))])
        (putenv "TASKLY_E2E" value)
        (check-exn exn:fail? host-e2e-state)
        (check-exn exn:fail? (lambda () (host-e2e-report! "disabled" #t "forbidden")))
        (check-exn exn:fail? (lambda () (host-e2e-fs "write" target "forbidden")))
        (check-false (file-exists? target)))
      (putenv "TASKLY_E2E" "1")
      (check-true (hash-ref (host-e2e-state) 'enabled))
      (check-true (hash-ref (host-e2e-fs "write" target "allowed") 'exists))
      (check-equal? (file->string target) "allowed"))
    (lambda () (delete-directory/files gate-dir))))
