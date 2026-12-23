#lang racket/base
;; Planning route on the persistent business worker. Both
;; database and selection-file paths are configured exclusively by host.
(require racket/path "../racket/taskly/planning-manager.rkt"
         "../racket/taskly/planning-startup.rkt"
         "../racket/taskly/planning-lease.rkt")
(provide make-planning-candidate candidate-dispatch! candidate-close!
         candidate-enter-exclusive!
         candidate-export-snapshot! candidate-prepare-copy!
         candidate-select! candidate-copy-check! candidate-prepare-new!
         copy-source-title)
(struct candidate (manager selection-file lease-root exclusive?) #:mutable)
(define (make-planning-candidate) (candidate #f #f #f #f))
(define (env-path name)
  (define p (getenv name))
  (and p (not (equal? p "")) (path->complete-path p)))
;; Freeze host-owned selection and coordination configuration once a
;; manager exists. A change requires a fresh host, even after close.
(define (check-configuration! c file root)
  (when (and (candidate-manager c)
             (not (and (equal? file (candidate-selection-file c))
                       (equal? root (candidate-lease-root c)))))
    (error 'planning "Planning host configuration changed; restart required.")))
(define (ensure-manager! c file root)
  (check-configuration! c file root)
  (unless (candidate-manager c)
    (set-candidate-manager! c (make-planning-manager #:selection-file file #:lease-root root))
    (set-candidate-selection-file! c file)
    (set-candidate-lease-root! c root))
  (candidate-manager c))
;; The exclusive worker never admits the development path override, even
;; if the process environment changes after construction.
(define (exclusive-configuration)
  (define file (getenv "TASKLY_PLANNING_SELECTION"))
  (define root (configured-planning-lease-root))
  (unless (and (equal? (getenv "TASKLY_E2E") "1")
               (member (getenv "TASKLY_PLANNING_CANDIDATE") '(#f ""))
               file (path-string? file) (complete-path? file) root)
    (error 'planning "Exclusive planning requires trusted selection and lease configuration."))
  (values (path->complete-path file) root))
(define (candidate-enter-exclusive! c #:product-config [config #f])
  (define-values (file root)
    (if config
        (begin
          (unless (and (list? config) (= (length config) 2)
                       (andmap (lambda (p) (and (path-string? p) (complete-path? p))) config))
            (error 'planning "Invalid trusted product configuration."))
          (values (path->complete-path (car config)) (path->complete-path (cadr config))))
        (exclusive-configuration)))
  (ensure-manager! c file root)
  (set-candidate-exclusive?! c (if config 'product #t))
  (void))
(define (product? c) (eq? (candidate-exclusive? c) 'product))
(define (check-exclusive! c)
  (when (and (candidate-exclusive? c) (not (product? c)))
    (define-values (file root) (exclusive-configuration))
    (check-configuration! c file root)))
;; Only a trusted host may install fixed product configuration. Environment
;; variables, browser payloads and the acceptance gate cannot override it.
(define (candidate-config c)
  (if (product? c)
      (values #t #f (candidate-selection-file c) (candidate-lease-root c))
      (let* ([gate? (equal? (getenv "TASKLY_E2E") "1")]
             [path (and gate? (env-path "TASKLY_PLANNING_CANDIDATE"))]
             [file (and gate? (env-path "TASKLY_PLANNING_SELECTION"))])
        (values gate? path file (and (or path file) (configured-planning-lease-root))))))
(define (candidate-dispatch! c method args)
  (check-exclusive! c)
  (define-values (gate? path file root) (candidate-config c))
  (define enabled? (or path file))
  (define m (candidate-manager c))
  (when enabled? (check-configuration! c file root))
  (cond
    [(equal? method "startup-activate")
     (unless (and (hash? args) (zero? (hash-count args)))
       (error 'planning "Startup activation takes no arguments."))
     (unless (and (candidate-exclusive? c) gate? file (not path))
       (error 'planning "Validated startup requires exclusive persistent selection."))
     (define s (planning-manager-startup! (ensure-manager! c file root)))
     (hasheq 'mode (symbol->string (planning-startup-outcome-mode s))
             'generation (planning-startup-outcome-generation s))]
    [(equal? method "startup-status")
     (unless (and (hash? args) (zero? (hash-count args)))
       (error 'planning "Startup status takes no arguments."))
     (if (and gate? file (not path))
         (hasheq 'available #t
                 'mode (symbol->string
                        (planning-startup-mode (discover-planning-startup file))))
         (hasheq 'available #f))]
    [(equal? method "selection-status")
     (unless (and (hash? args) (zero? (hash-count args)))
       (error 'planning "Selection status takes no arguments."))
     (if (and gate? file (not path))
         (selection-state/json (planning-manager-state (selection-manager c)))
         (hasheq 'available #f))]
    [(equal? method "status")
     (unless (and (hash? args) (zero? (hash-count args)))
       (error 'planning "Status takes no arguments."))
     (cond
       [(not enabled?) (hasheq 'enabled #f)]
       [else
        ;; Lazy construction sees the verifier's actual host environment.
        ;; Keep one manager for the lifetime of this adapter, including
        ;; close/rebind, so its generation cannot silently reset.
        (set! m (ensure-manager! c file root))
        (define current (planning-manager-state m))
        (define s
          (cond [(candidate-exclusive? c) current]
                [path (planning-manager-activate! m path)]
                [(planning-selection-path current) current]
                [else (planning-manager-restore! m)]))
        (if (planning-selection-path s)
            (hasheq 'enabled #t 'generation (planning-selection-generation s))
            (hasheq 'enabled #f))])]
    [else
     (unless enabled? (error 'planning "Planning candidate is disabled."))
     (unless (and (hash? args) (= 2 (hash-count args))
                  (hash-has-key? args 'generation) (hash-has-key? args 'payload)
                  (hash? (hash-ref args 'payload)))
       (error 'planning "Expected planning generation and payload."))
     ;; Development status may bind a file; exclusive startup activates
     ;; explicitly. Commands never bind a file themselves.
     (unless (and m
                  (let ([active (planning-selection-path (planning-manager-state m))])
                    (and active (or (not path) (equal? path active)))))
       (error 'planning "Planning candidate must be bound by status."))
     (planning-manager-dispatch! m (hash-ref args 'generation)
                                 method (hash-ref args 'payload))]))
(define (candidate-close! c)
  (when (candidate-manager c)
    (planning-manager-close! (candidate-manager c)))
  (void))

;; Called only by the native host on the business worker. A browser
;; cannot supply target; the dialog returns it to the host directly.
(define (bound-manager c)
  (check-exclusive! c)
  (define-values (gate? path file root) (candidate-config c))
  (unless gate? (error 'planning "Planning candidate is disabled."))
  (define m (candidate-manager c))
  (when (or path file)
    (check-configuration! c file root))
  (unless (and (or path file) m
               (let ([active (planning-selection-path (planning-manager-state m))])
                 (and active (or (not path) (equal? path active)))))
    (error 'planning "Planning candidate must be bound by status."))
  m)

(define (candidate-export-snapshot! c generation [target #f])
  (planning-manager-export-snapshot! (bound-manager c) generation target))

;; Interactive selection requires a fixed private metadata file, not an
;; environment DB override. It can initialize before any database opens.
(define (selection-manager c)
  (check-exclusive! c)
  (define-values (gate? path file root) (candidate-config c))
  (unless (and gate? file (not path))
    (error 'planning "Interactive planning selection is unavailable."))
  (ensure-manager! c file root))

(define (selection-state/json s)
  (hasheq 'available #t 'selected (and (planning-selection-path s) #t)
          'generation (planning-selection-generation s)))

(define (candidate-select! c generation [target #f])
  (selection-state/json (planning-manager-select! (selection-manager c) generation target)))

(define (copy-manager c)
  (define-values (_gate? path _file _root) (candidate-config c))
  (if path (bound-manager c) (selection-manager c)))
(define (candidate-copy-check! c generation)
  (planning-manager-select! (copy-manager c) generation)
  #t)
(define (candidate-prepare-copy! c generation kind source target)
  (planning-manager-prepare-copy! (copy-manager c) generation kind source target))
;; Title of the native source picker for a copy operation. It is total over
;; language and kind: the host hands it to the OS dialog, and an unmatched
;; clause once yielded void in English, so the upgrade picker failed before
;; it opened.
(define (copy-source-title kind zh?)
  (cond
    [(eq? kind 'recover) (if zh? "选择独立数据库备份" "Choose a standalone database snapshot")]
    [zh? "选择旧版数据库（0.1–0.3）"]
    [else "Choose a database written by Taskly 0.1–0.3"]))

;; A new file is prepared under the persistent-selection manager only.
;; The pre-dialog check and final publication share the same generation.
(define (candidate-prepare-new! c generation [target #f])
  (define m (selection-manager c))
  (if target
      (planning-manager-prepare-new! m generation target)
      (begin (planning-manager-select! m generation) #t)))
