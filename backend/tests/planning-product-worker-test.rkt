#lang racket/base
;; Separate lifetime: the actual trusted product startup must never
;; enable verifier filesystem operations or accept environment overrides.
(require rackunit glaze/api racket/file racket/runtime-path racket/system
         json
         "../../racket/taskly/cli.rkt"
         "../../racket/taskly/db.rkt"
         "../../racket/taskly/config.rkt"
         "../business-api.rkt"
         (only-in "../main.rkt" start-product-engine! start-engine!)
         (submod "../main.rkt" e2e-test)
         "../../racket/taskly/paths.rkt"
         "../../racket/taskly/planning-selection-file.rkt")
(define-runtime-path cli-module "../../racket/taskly/cli.rkt")
(define-runtime-path paths-module "../../racket/taskly/paths.rkt")
(define root (make-temporary-file "taskly-product-worker-~a" 'directory))
(define (run-local args)
  (define out (open-output-string))
  (define err (open-output-string))
  (define code (parameterize ([current-output-port out] [current-error-port err])
                 (run-cli args)))
  (list code (get-output-string out) (get-output-string err)))
(define (run-child args)
  (define executable (find-executable-path "racket"))
  (unless executable (error 'product-test "racket executable unavailable"))
  (define program
    (format "(let ([run (dynamic-require (string->path ~s) 'run-cli)] [home (dynamic-require (string->path ~s) 'current-taskly-home)]) (parameterize ([home (string->path ~s)]) (exit (run '~s))))"
            (path->string cli-module) (path->string paths-module)
            (path->string root) args))
  (system*/exit-code executable "-e" program))
(parameterize ([current-taskly-home root]
               [current-environment-variables (environment-variables-copy (current-environment-variables))])
  (dynamic-wind
   void
   (lambda ()
     (define chosen (build-path root "chosen.sqlite"))
     (define injected (build-path root "injected.json"))
     (define metadata (build-path (taskly-directory) "planning-selection.json"))
     (putenv "TASKLY_E2E" "1")
     (putenv "TASKLY_PLANNING_SELECTION" (path->string injected))
     (putenv "TASKLY_PLANNING_CANDIDATE" (path->string chosen))
     (putenv "TASKLY_PLANNING_LEASE_ROOT" "relative-invalid")
     (start-product-engine!)
     (start-product-engine!)
     (check-true (product-worker?))
     (check-exn exn:fail? start-engine!)
     (check-exn exn:fail? (lambda () (start-engine! #:database-owner 'planning)))
     (check-equal? (planning-candidate/json "owner-status" (hasheq)) (hasheq 'owner "planning"))
     (check-equal? (planning-candidate/json "startup-activate" (hasheq))
                   (hasheq 'mode "fresh" 'generation 0))
     (check-equal? (planning-candidate/json "selection-status" (hasheq))
                   (hasheq 'available #t 'selected #f 'generation 0))
     (define (refuse thunk) (check-exn exn:fail:glaze:bad-param? thunk))
     (refuse host-e2e-state)
     (refuse (lambda () (host-e2e-fs "write" (path->string injected) "blocked")))
     (refuse (lambda () (host-e2e-report! "blocked" #t "")))
     (refuse (lambda () (rpc/json "load_snapshot" (hasheq 'view "all" 'listId 'null 'showCompleted #t))))
     (check-false (file-exists? injected))
     (check-false (file-exists? metadata))
     (check-false (file-exists? chosen))
     (planning-candidate-prepare-new! 0 chosen)
     (check-false (file-exists? metadata))
     (check-equal? (planning-candidate-select! 0 chosen)
                   (hasheq 'available #t 'selected #t 'generation 1))
     (check-equal? (read-planning-selection metadata) chosen)
     (check-true (directory-exists? (build-path (taskly-directory) "planning-locks")))
     (putenv "TASKLY_E2E" "0")
     (putenv "TASKLY_PLANNING_SELECTION" "")
     (check-equal? (planning-candidate/json "status" (hasheq)) (hasheq 'enabled #t 'generation 1))
     (define payload (hasheq 'text "Product task"))
     (refuse (lambda () (planning-candidate/json "quick-capture" (hasheq 'generation 0 'payload payload))))
     (define task (planning-candidate/json "quick-capture" (hasheq 'generation 1 'payload payload)))
     (check-equal? (hash-ref task 'title) "Product task")
     (check-false (file-exists? injected))
     (check-false (file-exists? (default-database-path)))
     ;; The old remembered file remains explicitly accessible, but legacy
     ;; defaults must follow the selected V6 database rather than edit V5.
     (define old (build-path root "old.sqlite"))
     (close-taskly-db (create-taskly-db old))
     (write-config! (hash "last-db-path" (path->string old)))
     (define old-before (file->bytes old))
     (define config-before (file->bytes (config-file-path)))
     (define selection-before (file->bytes metadata))
     (define query "{\"day\":\"2026-12-10\",\"view\":\"all\",\"project\":null}")
     (define explicit (list "planning" "snapshot" query "--db" (path->string chosen)))
     (define selected (list "planning" "snapshot" query "--selection" (path->string metadata)))
     (define mutation (list "add" "Must not write" "--db" (path->string chosen)))
     (define implicit (list "add" "Must not write old"))
     (define exported (build-path root "export.sqlite"))
     (define export (list "planning" "export" (path->string exported) "--db" (path->string chosen)))
     (for ([args (in-list (list explicit selected mutation implicit export))])
       (define result (run-local args))
       (check-equal? (car result) 4 (caddr result))
       (check-equal? (hash-ref (string->jsexpr (caddr result)) 'exitCode) 4))
     ;; The no-path legacy read follows the selected V6 file too, but fails
     ;; with the historical [] prefix while the GUI owns the shared lease.
     (define busy-list (run-local (list "list" "--json")))
     (check-equal? (car busy-list) 4 (caddr busy-list))
     (check-equal? (cadr busy-list) (format "[]~n"))
     (check-equal? (run-child explicit) 4)
     ;; Even an inherited development gate/custom root cannot override
     ;; coordination with the persisted canonical selection.
     (putenv "TASKLY_E2E" "1")
     (putenv "TASKLY_PLANNING_LEASE_ROOT" (path->string (build-path root "untrusted-locks")))
     (check-equal? (run-child selected) 4)
     (check-equal? (run-child mutation) 4)
     (check-false (directory-exists? (build-path root "untrusted-locks")))
     (check-false (file-exists? exported))
     (check-equal? (file->bytes old) old-before)
     (check-equal? (file->bytes metadata) selection-before)
     (check-equal? (file->bytes (config-file-path)) config-before)
     (close-planning-candidate!)
     (check-equal? (run-child explicit) 0)
     (check-equal? (run-child selected) 0)
     (check-equal? (run-child export) 0)
     (check-true (file-exists? exported))
     ;; After the GUI worker releases its lease, the same legacy command
     ;; follows the selected V6 database instead of the remembered V5 file.
     (check-equal? (run-child implicit) 0)
     (define routed-list (run-local (list "list" "--json")))
     (check-equal? (car routed-list) 0 (caddr routed-list))
     (check-not-false
      (member "Must not write old"
              (map (lambda (task) (hash-ref task 'text))
                   (string->jsexpr (cadr routed-list)))))
     (check-equal? (file->bytes old) old-before)
     ;; Damaged metadata also prevents legacy implicit access.
     (call-with-output-file metadata #:exists 'truncate/replace
       (lambda (out) (display "invalid" out)))
     (check-equal? (car (run-local implicit)) 4)
     (check-equal? (file->string metadata) "invalid")
     (check-equal? (car (run-local (list "list" "--json" "--db" (path->string old)))) 0)
     (check-equal? (file->bytes (config-file-path)) config-before))
   (lambda () (close-planning-candidate!) (delete-directory/files root))))
