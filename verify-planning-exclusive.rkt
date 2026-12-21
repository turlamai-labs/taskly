#lang racket/base
;; Separate process: immutable exclusive owner, never the production V5
;; verifier's worker or a real user's database. Existing HTTP window carrier.
(require glaze/app glaze/window json net/url racket/file racket/port
         racket/runtime-path
         "backend/main.rkt"
         "backend/business-api.rkt"
         "racket/taskly/paths.rkt"
         "racket/taskly/planning-snapshot-file.rkt"
         "racket/taskly/planning-selection-file.rkt")

(define-runtime-path frontend-dist "apps/desktop/dist")
(define-runtime-path evidence-dir ".glaze/verify")
(define root (make-temporary-file "taskly-exclusive-verify-~a" 'directory))
(current-taskly-home root)
(define selected (build-path root "planning.sqlite"))
(define metadata (build-path root "selection.json"))
(prepare-empty-v6! selected)
(write-planning-selection! metadata selected)
(define metadata-before (file->bytes metadata))
(putenv "TASKLY_E2E" "1")
(putenv "TASKLY_PLANNING_CANDIDATE" "")
(putenv "TASKLY_PLANNING_SELECTION" (path->string metadata))
(putenv "TASKLY_PLANNING_LEASE_ROOT" (path->string (build-path root "locks")))
(start-engine! #:database-owner 'planning)

(define (post-json base path body)
  (define in (post-pure-port (string->url (string-append base path))
                            (string->bytes/utf-8 (jsexpr->string body))
                            '("Content-Type: application/json")))
  (define raw (port->string in))
  (close-input-port in)
  (with-handlers ([exn:fail? (lambda (_) raw)]) (string->jsexpr raw)))
(define (planning base method args)
  (post-json base "api/host/planning_candidate" (hasheq 'method method 'args args)))
(define (ensure ok message)
  (unless ok (error 'exclusive-verify "~a" message)))
(define (wait-for predicate label)
  (define end (+ (current-inexact-milliseconds) 60000))
  (let loop ()
    (cond [(predicate) => values]
          [(>= (current-inexact-milliseconds) end)
           (error 'exclusive-verify "Timed out: ~a" label)]
          [else (sleep 0.1) (loop)])))
(define (reports base)
  (define state (post-json base "api/host/e2e" (hasheq)))
  (ensure (and (hash? state) (hash-ref state 'enabled #f)) "Host test gate unavailable")
  (define rs (hash-ref state 'reports))
  (for ([r (in-list rs)])
    (unless (hash-ref r 'ok #f)
      (error 'exclusive-verify "Failed page report: ~v" r)))
  rs)
(define (wait-report base id)
  (wait-for (lambda ()
              (for/or ([r (in-list (reports base))])
                (equal? (hash-ref r 'id) id)))
            id))
(define (signal base id)
  (post-json base "api/host/e2e_report"
             (hasheq 'id id 'ok #t 'detail "verifier checkpoint")))
(define (capture-evidence wv name)
  (define shot (webview-capture! wv))
  (ensure (and shot (file-exists? shot) (> (file-size shot) 0)) name)
  (make-directory* evidence-dir)
  (copy-file shot (build-path evidence-dir name) #:exists-ok? #t))
(define passed? #f)

(define-values (_kind stop)
  (run-app
   #:public-dir frontend-dist
   #:api api #:transport 'http #:api-token #f #:events event-bus
   #:title "Taskly" #:width 1100 #:height 760
   #:on-ready
   (lambda (wv url)
     (with-handlers ([exn:fail? (lambda (e) (eprintf "[exclusive] ~a\n" (exn-message e)))])
       (ensure (equal? (planning url "owner-status" (hasheq)) (hasheq 'owner "planning"))
               "Expected exclusive owner")
       ;; The actual planning page must activate the persisted selection.
       (ensure (equal? (planning url "status" (hasheq)) (hasheq 'enabled #f))
               "Unexpected binding before planning page startup")
       ;; Native popup opens with the same explicit test query; ordinary
       ;; production install-host! receives its unmodified root URL.
       (define test-url (string-append url "?exclusive-e2e=1"))
       (install-host! wv test-url)
       (webview-navigate wv (string-append test-url "#planning"))
       (wait-report url "exclusive-fixture")
       (ensure (equal? (planning url "status" (hasheq)) (hasheq 'enabled #t 'generation 1))
               "Planning page failed to activate V6")
       (define created
         (planning url "quick-capture"
                   (hasheq 'generation 1 'payload (hasheq 'text "Exclusive external mutation"))))
       (ensure (and (hash? created) (equal? (hash-ref created 'title #f) "Exclusive external mutation"))
               "Independent mutation failed")
       (wait-report url "exclusive-external-refresh")
       (wait-report url "exclusive-editor-ready")
       (host-open-capture!)
       (define popup (wait-for host-capture-window "capture window"))
       (wait-report url "exclusive-popup-ready")
       (capture-evidence popup "taskly-exclusive-capture.png")
       (signal url "exclusive-popup-submit")
       (wait-for (lambda () (reports url) (webview-closed? popup)) "popup closes")
       (signal url "exclusive-popup-closed")
       (wait-report url "exclusive-draft-preserved")
       (wait-report url "exclusive-cancel-refresh")
       (wait-report url "exclusive-done")
       (capture-evidence wv "taskly-exclusive-workspace.png")
       (ensure (equal? metadata-before (file->bytes metadata)) "Selection was rewritten")
       (ensure (not (file-exists? (default-database-path))) "Unexpected legacy database")
       (ensure (with-handlers ([exn:fail? (lambda (_) #t)])
                 (rpc/json "load_snapshot" (hasheq 'view "all" 'listId 'null 'showCompleted #t))
                 #f)
               "Legacy read unexpectedly succeeded")
       (set! passed? #t))
     ;; Preserve native window lifecycle failures as failures.
     (define popup (host-capture-window))
     (when (and popup (not (webview-closed? popup))) (webview-close popup))
     (webview-close wv))))
(stop)
(host-teardown!)
(delete-directory/files root)
(unless passed? (exit 1))
(displayln "[exclusive] ALL PASS")
