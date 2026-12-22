#lang racket/base
;; Separate lifetime: the actual trusted product startup must never
;; enable verifier filesystem operations or accept environment overrides.
(require rackunit glaze/api racket/file racket/runtime-path racket/system
         json racket/string racket/list
         "../../racket/taskly/planning-cli.rkt"
         "../../racket/taskly/errors.rkt"
         "../../racket/taskly/planning-snapshot-file.rkt"
         "../../racket/taskly/config.rkt"
         "../business-api.rkt"
         (only-in "../main.rkt" start-product-engine! start-engine!)
         (submod "../main.rkt" e2e-test)
         "../../racket/taskly/paths.rkt"
         "../../racket/taskly/planning-selection-file.rkt")
(define-runtime-path cli-module "../../racket/taskly/planning-cli.rkt")
(define-runtime-path paths-module "../../racket/taskly/paths.rkt")
(define root (make-temporary-file "taskly-product-worker-~a" 'directory))
;; args: ("planning" METHOD ARG... "--db|--selection" PATH)
(define (split-args args)
  (define flag (index-of args "--db"))
  (define-values [rest key]
    (if flag (values flag 'db) (values (index-of args "--selection") 'selection)))
  (values (take (cdr args) (- rest 1)) (hasheq key (list-ref args (+ rest 1)))))
(define (run-local args)
  (define out (open-output-string))
  (define err (open-output-string))
  (define-values [positionals flags] (split-args args))
  (define code
    (parameterize ([current-output-port out] [current-error-port err])
      (with-handlers ([exn:fail:taskly?
                       (lambda (e)
                         (write-json (hasheq 'exitCode (exn:fail:taskly-exit-code e))
                                     (current-error-port))
                         (exn:fail:taskly-exit-code e))])
        (run-planning-cli positionals flags))))
  (list code (get-output-string out) (get-output-string err)))
(define (run-child args)
  (define executable (find-executable-path "racket"))
  (unless executable (error 'product-test "racket executable unavailable"))
  (define program
    (format "(let ([run (dynamic-require (string->path ~s) 'run-planning-cli)] [home (dynamic-require (string->path ~s) 'current-taskly-home)]) (parameterize ([home (string->path ~s)]) (exit (with-handlers ([exn:fail? (lambda (e) 4)]) (run '~s '~s)))))"
            (path->string cli-module) (path->string paths-module)
            (path->string root)
            (car (call-with-values (lambda () (split-args args)) list))
            (cadr (call-with-values (lambda () (split-args args)) list))))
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
     ;; A second start with the same configuration is a no-op.
     (start-product-engine!)
     (check-true (product-worker?))
     (check-equal? (planning-candidate/json "startup-activate" (hasheq))
                   (hasheq 'mode "fresh" 'generation 0))
     (check-equal? (planning-candidate/json "selection-status" (hasheq))
                   (hasheq 'available #t 'selected #f 'generation 0))
     (define (refuse thunk) (check-exn exn:fail:glaze:bad-param? thunk))
     (refuse host-e2e-state)
     (refuse (lambda () (host-e2e-fs "write" (path->string injected) "blocked")))
     (refuse (lambda () (host-e2e-report! "blocked" #t "")))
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
     (check-false (file-exists? (config-file-path)))
     (define selection-before (file->bytes metadata))
     (define query "{\"day\":\"2026-12-10\",\"view\":\"all\",\"project\":null}")
     (define explicit (list "planning" "snapshot" query "--db" (path->string chosen)))
     (define selected (list "planning" "snapshot" query "--selection" (path->string metadata)))
     (define mutation (list "planning" "create"
                            "{\"title\":\"Must not write\",\"project\":null,\"plan\":{\"schedule\":\"inbox\",\"start\":null,\"deadline\":null,\"recurrence\":\"none\",\"anchor\":null}}"
                            "--db" (path->string chosen)))
     (define exported (build-path root "export.sqlite"))
     (define export (list "planning" "export" (path->string exported) "--db" (path->string chosen)))
     ;; While the GUI owns the shared lease, every CLI access is refused.
     (for ([args (in-list (list explicit selected mutation export))])
       (define result (run-local args))
       (check-equal? (car result) 4 (caddr result))
       (check-equal? (hash-ref (string->jsexpr (caddr result)) 'exitCode) 4))
     (check-equal? (run-child explicit) 4)
     ;; Even an inherited development gate/custom root cannot override
     ;; coordination with the persisted canonical selection.
     (putenv "TASKLY_E2E" "1")
     (putenv "TASKLY_PLANNING_LEASE_ROOT" (path->string (build-path root "untrusted-locks")))
     (check-equal? (run-child selected) 4)
     (check-equal? (run-child mutation) 4)
     (check-false (directory-exists? (build-path root "untrusted-locks")))
     (check-false (file-exists? exported))
     (check-equal? (file->bytes metadata) selection-before)
     (close-planning-candidate!)
     (check-equal? (run-child explicit) 0)
     (check-equal? (run-child selected) 0)
     (check-equal? (run-child export) 0)
     (check-true (file-exists? exported))
     ;; Damaged metadata prevents selection-based access only.
     (call-with-output-file metadata #:exists 'truncate/replace
       (lambda (out) (display "invalid" out)))
     (check-equal? (car (run-local selected)) 4)
     (check-equal? (file->string metadata) "invalid")
     (check-equal? (car (run-local explicit)) 0)
     (check-false (file-exists? (config-file-path))))
   (lambda () (close-planning-candidate!) (delete-directory/files root))))
