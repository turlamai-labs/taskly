#lang racket/base
;; Ordinary product startup over the production native carrier, in its own
;; disposable process/profile. Never call startup-activate from the verifier:
;; only the real frontend may activate the selected database.
(require glaze/app glaze/window racket/file racket/runtime-path
         (only-in glaze/native-transport native-app-origin)
         "backend/main.rkt" "backend/business-api.rkt"
         "racket/taskly/paths.rkt"
         "racket/taskly/planning-snapshot-file.rkt"
         "racket/taskly/planning-selection-file.rkt"
         "racket/taskly/planning-lease.rkt")

(define-runtime-path frontend-dist "apps/desktop/dist")
(define-runtime-path evidence-dir ".glaze/verify")
(define root (make-temporary-file "taskly-native-product-~a" 'directory))

(define (ensure ok message)
  (unless ok (error 'product-native-verify "~a" message)))
(define (wait-for predicate label)
  (define end (+ (current-inexact-milliseconds) 60000))
  (let loop ()
    (cond [(predicate) => values]
          [(>= (current-inexact-milliseconds) end)
           (error 'product-native-verify "Timed out: ~a" label)]
          [else (sleep 0.1) (loop)])))
(define (capture-evidence wv name)
  (define shot (webview-capture! wv))
  (ensure (and shot (file-exists? shot) (> (file-size shot) 0)) name)
  (make-directory* evidence-dir)
  (copy-file shot (build-path evidence-dir name) #:exists-ok? #t))

(parameterize ([current-taskly-home root]
               [current-environment-variables
                (environment-variables-copy (current-environment-variables))])
  (dynamic-wind
   void
   (lambda ()
     (putenv "TASKLY_E2E" "0")
     (putenv "TASKLY_PLANNING_CANDIDATE" "")
     (putenv "TASKLY_PLANNING_SELECTION" "")
     (putenv "TASKLY_PLANNING_LEASE_ROOT" "")
     (define chosen (build-path root "product.sqlite"))
     (define metadata (product-planning-selection-file))
     (make-directory* (taskly-directory))
     (prepare-empty-v6! chosen)
     (write-planning-selection! metadata chosen)
     (define metadata-before (file->bytes metadata))
     (start-product-engine!)
     (ensure (product-worker?) "Expected trusted product worker")
     (ensure (equal? (planning-candidate/json "owner-status" (hasheq))
                     (hasheq 'owner "planning")) "Unexpected owner")
     (ensure (equal? (planning-candidate/json "status" (hasheq))
                     (hasheq 'enabled #f)) "Worker was bound before the page")
     (define passed? #f)
     (define-values (_kind stop)
       (run-app
        #:public-dir frontend-dist
        #:api api #:transport 'native #:api-token #t #:events event-bus
        #:title "Taskly" #:width 1100 #:height 760
        #:quit-on-last-window? #t
        #:on-ready
        (lambda (wv url)
          (with-handlers ([exn:fail?
                           (lambda (e)
                             (eprintf "[product-native] ~a\n" (exn-message e)))])
            (ensure (equal? url "glaze://app/") "Expected ordinary native root URL")
            (install-host! wv url)
            (wait-for
             (lambda ()
               (equal? (planning-candidate/json "status" (hasheq))
                       (hasheq 'enabled #t 'generation 1)))
             "ordinary page activates canonical V6 selection")
            (wait-for (lambda () (equal? (webview-title wv) "Taskly"))
                      "ordinary main page title")
            ;; WebView2 exposes Glaze's intercepted localhost origin,
            ;; while WebKit exposes the custom scheme. Neither is an HTTP
            ;; listener in native mode. Check the pinned framework's
            ;; platform origin exactly, including absence of a query/hash.
            (define expected-origin (native-app-origin))
            (ensure (equal? (webview-url wv) expected-origin)
                    (format "Unexpected main page navigation: ~s (expected ~s)"
                            (webview-url wv) expected-origin))
            (capture-evidence wv "taskly-product-native-workspace.png")
            (host-open-capture!)
            (define popup (wait-for host-capture-window "native capture window"))
            (wait-for (lambda () (equal? (webview-title popup) "Taskly Capture Ready"))
                      "ordinary capture page ready")
            (ensure (equal? (webview-url popup) (string-append expected-origin "#capture"))
                    (format "Unexpected capture page navigation: ~s (expected ~s#capture)"
                            (webview-url popup) expected-origin))
            (capture-evidence popup "taskly-product-native-capture.png")
            (ensure (equal? metadata-before (file->bytes metadata))
                    "Ordinary startup changed persisted selection")
            (ensure (not (file-exists? (default-database-path)))
                    "Unexpected legacy database")
            (set! passed? #t))
          (define popup (host-capture-window))
          (when (and popup (not (webview-closed? popup))) (webview-close popup))
          (webview-close wv))))
     (stop)
     (host-teardown!)
     (ensure passed? "Native startup smoke failed")
     (define held (acquire-planning-lease! chosen (product-planning-lease-root)))
     (release-planning-lease! held)
     (ensure (equal? metadata-before (file->bytes metadata))
             "Teardown changed persisted selection")
     (ensure (not (file-exists? (default-database-path)))
             "Teardown created a legacy database"))
   (lambda ()
     (host-teardown!)
     (delete-directory/files root))))
(displayln "[product-native] ALL PASS")
