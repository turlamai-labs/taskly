#lang racket/base

;; Real-window verification for the Taskly glaze host (#141, slice 1).
;; The family pattern (glaze docs/product-acceptance.md): wait for the
;; native window, check title/URL, capture a PNG, drive the typed routes
;; over the loopback HTTP adapter, then close. Slice 5 extends this into
;; the full first-run / persistence / restart journeys.
;;
;; Run: racket verify.rkt   (needs a graphical session; WebView2 runtime
;; on Windows, WKWebView on macOS, WebKitGTK + Xvfb on Linux CI).

(require glaze/app
         glaze/window
         glaze/tray/main
         json
         db
         (only-in "racket/taskly/db.rkt" create-taskly-db close-taskly-db)
         "backend/tests/offline-v5-fixture.rkt"
         "racket/taskly/planning-store.rkt"
         "racket/taskly/planning-selection-file.rkt"
         net/url
         racket/file
         racket/port
         racket/runtime-path
         racket/string
         "backend/main.rkt"
         "racket/taskly/paths.rkt"
         "racket/taskly/updater.rkt") ; current-update-base-url test seam

(define-runtime-path frontend-dist "apps/desktop/dist")
(define-runtime-path evidence-dir ".glaze/verify")

;; Isolation: the verifier never touches the real ~/.taskly — the serve
;; thread inherits this parameter (same pattern as the wire tests).
(current-taskly-home (make-temporary-file "taskly-verify-~a" 'directory))
;; The update feed is pinned to a closed port so journey j18 sees a real,
;; deterministic failed attempt instead of the live manifest (same seam as
;; business-contract-test.rkt).
(current-update-base-url "https://127.0.0.1:9/taskly")

;; Open the in-page journey harness gate for this verifier only.
(putenv "TASKLY_E2E" "1")
;; Separate fixture, never the active V5 journey database.
(define candidate-path (build-path (current-taskly-home) "planning-candidate.sqlite"))
(close-taskly-db (create-taskly-db candidate-path))
(define candidate-conn (sqlite3-connect #:database candidate-path #:mode 'read/write))
(dynamic-wind void (lambda () (migrate-planning-candidate! candidate-conn))
              (lambda () (disconnect candidate-conn)))
;; Exercise actual persisted-selection startup, not an explicit DB override.
(define candidate-selection (build-path (current-taskly-home) "planning-selection.json"))
(write-planning-selection! candidate-selection candidate-path)
(putenv "TASKLY_PLANNING_SELECTION" (path->string candidate-selection))
(putenv "TASKLY_PLANNING_CANDIDATE" "")

(define verdicts '())

;; Start the engine transport (the app's module+ main does the same).
(start-engine!)

(define (post-json base path body)
  (define url (string->url (string-append base path)))
  (define resp
    (post-pure-port url
                    (string->bytes/utf-8 (jsexpr->string body))
                    '("Content-Type: application/json")))
  (define text (port->string resp))
  (close-input-port resp)
  (with-handlers ([exn:fail? (lambda (_) text)])
    (string->jsexpr text)))

;; Fail fast on a rejected test seam request. Never accidentally open a
;; real native modal in unattended acceptance. All carrier fields are
;; explicit, including the optional string slot.
(define (stage-planning-pick! base source [target #f])
  (define result
    (post-json base "api/host/e2e_fs"
               (hasheq 'op (if target "stage_pick_pair" "stage_pick")
                       'path (path->string source)
                       'data (if target (path->string target) ""))))
  (unless (and (hash? result) (eq? (hash-ref result 'exists #f) #t))
    (error 'verify "Could not stage planning file picker: ~v" result)))

(define-values (_kind stop)
  (run-app
   #:public-dir frontend-dist
   #:api api
   #:transport 'http
   #:api-token #f
   #:events event-bus
   #:title "Taskly"
   #:width 1100
   #:height 760
   #:on-ready
   (lambda (wv url)
     ;; Wait for the page (its <title> is Taskly).
     (define deadline (+ (current-inexact-milliseconds) 20000))
     (define loaded?
       (let loop ()
         (cond
           [(equal? (webview-title wv) "Taskly") #t]
           [(>= (current-inexact-milliseconds) deadline) #f]
           [else (sleep 0.1) (loop)])))
     ;; Give the boot flow (open/create default db + snapshot) a moment.
     (sleep 1.5)
     (define url-ok? (equal? (webview-url wv) url))
     (define shot (and loaded? (webview-capture! wv)))
     (define saved-shot
       (cond
         [(and shot (file-exists? shot))
          (make-directory* evidence-dir)
          (define dest (build-path evidence-dir "taskly-window.png"))
          (copy-file shot dest #:exists-ok? #t)
          dest]
         [else #f]))
     ;; Drive the typed routes over the same adapter the page uses.
     (define health (post-json url "api/health" (hasheq)))
     (define default-db (post-json url "api/rpc/default_database" (hasheq)))
     ;; First-run journey through the real window's backend: the page
     ;; shows the startup gate (isolated home has no database), then the
     ;; typed routes exercise create → mutate → backup → close.
     (define db-folder (build-path (current-taskly-home) "journey"))
     (make-directory* db-folder)
     (define created (post-json url "api/rpc/create_database"
                                (hasheq 'folder (path->string db-folder) 'name "Verify")))
     (define added (post-json url "api/rpc/add_task"
                              (hasheq 'text "verify task" 'listId 'null
                                      'dueDate 'null 'dueTime 'null 'notes 'null)))
     (define task-id (and (hash? added) (hash-ref added 'id #f)))
     (define snap (post-json url "api/rpc/load_snapshot"
                             (hasheq 'view "all" 'listId 'null 'showCompleted #t)))
     (define done (post-json url "api/rpc/set_completed"
                             (hasheq 'id task-id 'completed #t)))
     (define renamed (post-json url "api/rpc/update_task_text"
                                (hasheq 'id task-id 'text "renamed")))
     (define deleted (post-json url "api/rpc/delete_task" (hasheq 'id task-id)))
     (define new-list (post-json url "api/rpc/create_list"
                                 (hasheq 'name "L2" 'icon 'null 'color 'null)))
     (define list-id (and (hash? new-list) (hash-ref new-list 'id #f)))
     (define list-deleted (post-json url "api/rpc/delete_list" (hasheq 'id list-id)))
     (define backup-path (build-path (current-taskly-home) "backup.json"))
     (define exported (post-json url "api/rpc/export_backup"
                                 (hasheq 'path (path->string backup-path))))
     (define preview (post-json url "api/rpc/preview_backup"
                                (hasheq 'path (path->string backup-path))))
     (define closed (post-json url "api/rpc/close_database" (hasheq)))
     ;; Negative path: the engine's message must reach the client (glaze
     ;; bad-param channel), so the UI can tell missing from corrupt.
     (define missing
       (post-json url "api/rpc/open_database"
                  (hasheq 'path (path->string (build-path (current-taskly-home) "nope.sqlite")))))
     ;; ---- slice 3: thin-host capabilities in the real window ----
     (install-host! wv url)
     (define sc-ok
       (post-json url "api/host/shortcut" (hasheq 'accelerator "Ctrl+Alt+T")))
     (define sc-registered (host-shortcut-registered?))
     (define sc-bad
       (post-json url "api/host/shortcut" (hasheq 'accelerator "Ctrl+NotAKey")))
     (define sc-preserved (host-shortcut-registered?))
     (define sc-re
       (post-json url "api/host/shortcut" (hasheq 'accelerator "Ctrl+Alt+T")))
     (define autostart (post-json url "api/host/autostart" (hasheq)))
     (define autostart-dev
       (post-json url "api/host/autostart_set" (hasheq 'enabled #t)))
     ;; ---- #157: About links open through an https-only whitelist. Only
     ;; refusals are driven here — an accepted URL would launch a browser
     ;; in the CI session.
     (define open-refused-lookalike
       (post-json url "api/host/open_url" (hasheq 'url "https://taskly-evil.jrtx.site/")))
     (define open-refused-file
       (post-json url "api/host/open_url" (hasheq 'url "file:///etc/passwd")))
     (define open-refused-other-repo
       (post-json url "api/host/open_url"
                  (hasheq 'url "https://github.com/other/repo/issues")))
     ;; Declared platform exception (PRODUCT-SPEC §6): macOS CI sessions
     ;; grant no global-hotkey trust (TCC / agent session), so live
     ;; registration is asserted on Windows + Linux; macOS asserts the
     ;; API contract (valid shape accepted-or-denied structurally, invalid
     ;; accelerator rejected with the engine message).
     (define macos? (eq? (system-type 'os) 'macosx))
     ;; Quick-capture popup: second real window on the #capture route.
     (post-json url "api/rpc/open_database"
                (hasheq 'path (path->string (build-path db-folder "taskly.sqlite"))))
     (host-open-capture!)
     (define cap-wv (host-capture-window))
     (define cap-deadline (+ (current-inexact-milliseconds) 15000))
     (define cap-loaded?
       (let loop ()
         (cond
           [(and cap-wv (equal? (webview-title cap-wv) "Taskly Capture Ready")) #t]
           [(>= (current-inexact-milliseconds) cap-deadline) #f]
           [else (sleep 0.1) (loop)])))
     (define cap-shot (and cap-wv (webview-capture! cap-wv)))
     (define saved-cap-shot
       (cond
         [(and cap-shot (file-exists? cap-shot))
          (make-directory* evidence-dir)
          (define dest (build-path evidence-dir "taskly-capture.png"))
          (copy-file cap-shot dest #:exists-ok? #t)
          dest]
         [else #f]))
     (define cap-done (post-json url "api/host/capture_done" (hasheq)))
     (sleep 0.8)
     (define cap-closed? (and cap-wv (webview-closed? cap-wv)))
     ;; ---- slice 5: in-page PRODUCT-SPEC §6 journey harness ----
     ;; Same real window, fresh document load on the #e2e route (a bare
     ;; hash change would not re-run the page); the host gate is open only
     ;; because this verifier sets TASKLY_E2E=1 (production pages inert).
     (webview-navigate wv (string-append url "?e2e=1#e2e"))
     (define e2e-deadline (+ (current-inexact-milliseconds) 180000))
     (define e2e-reports
       (let loop ()
         (define state (post-json url "api/host/e2e" (hasheq)))
         (define reps (and (hash? state) (hash-ref state 'reports '())))
         (cond
           [(and (list? reps)
                 (for/or ([r (in-list reps)])
                   (and (hash? r) (equal? (hash-ref r 'id "") "done"))))
            reps]
           [(>= (current-inexact-milliseconds) e2e-deadline) reps]
           [else (sleep 0.5) (loop)])))
     (define (e2e-ok? jid)
       (and (list? e2e-reports)
            (for/or ([r (in-list e2e-reports)])
              (and (hash? r) (equal? (hash-ref r 'id "") jid)
                   (eq? #t (hash-ref r 'ok #f))))))
     (for ([r (in-list (if (list? e2e-reports) e2e-reports '()))])
       (when (hash? r)
         (printf "[verify:e2e] ~a ok=~a ~a\n"
                 (hash-ref r 'id "?") (hash-ref r 'ok #f) (hash-ref r 'detail ""))))
     (define e2e-shot (webview-capture! wv))
     (define saved-e2e-shot
       (cond
         [(and e2e-shot (file-exists? e2e-shot))
          (make-directory* evidence-dir)
          (define dest (build-path evidence-dir "taskly-e2e.png"))
          (copy-file e2e-shot dest #:exists-ok? #t)
          dest]
         [else #f]))
     ;; Run the candidate journey in the real embedded WebView, through
     ;; the actual page handlers and Glaze HTTP carrier. Keep all existing
     ;; production-window verdicts and evidence.
     (webview-navigate wv (string-append url "?planning-e2e=1#planning"))
     (define planning-deadline (+ (current-inexact-milliseconds) 120000))
     (define planning-reports
       (let loop ()
         (define state (post-json url "api/host/e2e" (hasheq)))
         (define reports (and (hash? state) (hash-ref state 'reports '())))
         (cond
           [(and (list? reports) (for/or ([r (in-list reports)])
              (and (hash? r) (equal? (hash-ref r 'id "") "planning-done")))) reports]
           [(>= (current-inexact-milliseconds) planning-deadline) reports]
           [else (sleep 0.5) (loop)])))
     (define (planning-ok? id)
       (and (list? planning-reports)
            (for/or ([r (in-list planning-reports)])
              (and (hash? r) (equal? (hash-ref r 'id "") id)
                   (eq? #t (hash-ref r 'ok #f))))))
     (for ([r (in-list (if (list? planning-reports) planning-reports '()))]
           #:when (and (hash? r) (string-prefix? (hash-ref r 'id "") "planning-")))
       (printf "[verify:planning] ~a ok=~a ~a\n" (hash-ref r 'id) (hash-ref r 'ok #f) (hash-ref r 'detail "")))
     ;; Exercise the actual host route and staged native save picker after
     ;; the real-window journey. No path may be supplied in its payload.
     (define export-target (build-path (current-taskly-home) "planning-export.sqlite"))
     (define export-binding (post-json url "api/host/planning_candidate"
                                      (hasheq 'method "status" 'args (hasheq))))
     (define export-generation (and (hash? export-binding) (hash-ref export-binding 'generation #f)))
     (define export-ok?
       (and (exact-nonnegative-integer? export-generation)
            (let ()
              (define (export-request generation payload)
                (post-json url "api/host/planning_candidate"
                           (hasheq 'method "export-snapshot"
                                   'args (hasheq 'generation generation 'payload payload))))
              (define stale (export-request (add1 export-generation) (hasheq)))
              (define injected (export-request export-generation
                                               (hasheq 'path (path->string export-target))))
              (stage-planning-pick! url export-target)
              (define result (export-request export-generation (hasheq)))
              (and (hash? stale) (hash-has-key? stale 'error)
                   (hash? injected) (hash-has-key? injected 'error)
                   (hash? result) (equal? (hash-ref result 'status #f) "exported")
                   (file-exists? export-target)
                   (let ([conn (sqlite3-connect #:database export-target #:mode 'read-only)])
                     (dynamic-wind void
                       (lambda () (and (= 6 (query-value conn "PRAGMA user_version"))
                                       (equal? '("ok") (query-list conn "PRAGMA integrity_check"))
                                       (> (query-value conn "SELECT count(*) FROM tasks") 0)))
                       (lambda () (disconnect conn))))
                   (let ([bytes (file->bytes export-target)])
                     (stage-planning-pick! url export-target)
                     (define collision (export-request export-generation (hasheq)))
                     (and (hash? collision) (hash-has-key? collision 'error)
                          (equal? bytes (file->bytes export-target))))))))
     (define copy-ok?
       (and export-ok?
            (let ()
              (define recovered (build-path (current-taskly-home) "planning-recovered.sqlite"))
              (define legacy (build-path (current-taskly-home) "planning-legacy.sqlite"))
              (define upgraded (build-path (current-taskly-home) "planning-upgraded.sqlite"))
              (create-offline-v5! legacy)
              (define legacy-bytes (file->bytes legacy))
              (define backup-bytes (file->bytes export-target))
              (define (request method generation payload)
                (post-json url "api/host/planning_candidate"
                           (hasheq 'method method 'args (hasheq 'generation generation 'payload payload))))
              (define (stage source target)
                (stage-planning-pick! url source target))
              (define stale (request "recover-copy" (add1 export-generation) (hasheq)))
              (define injected (request "upgrade-copy" export-generation (hasheq 'source (path->string legacy))))
              (stage export-target recovered)
              (define recovery (request "recover-copy" export-generation (hasheq)))
              (stage legacy upgraded)
              (define upgrade (request "upgrade-copy" export-generation (hasheq)))
              (define (prepared? result path)
                (and (hash? result) (equal? (hash-ref result 'status #f) "prepared")
                     (file-exists? path)
                     (let ([conn (sqlite3-connect #:database path #:mode 'read-only)])
                       (dynamic-wind void
                         (lambda () (and (= 6 (query-value conn "PRAGMA user_version"))
                                         (equal? '("ok") (query-list conn "PRAGMA integrity_check"))))
                         (lambda () (disconnect conn))))))
              (and (hash? stale) (hash-has-key? stale 'error)
                   (hash? injected) (hash-has-key? injected 'error)
                   (prepared? recovery recovered) (prepared? upgrade upgraded)
                   (equal? backup-bytes (file->bytes export-target))
                   (equal? legacy-bytes (file->bytes legacy))
                   (equal? export-binding
                           (post-json url "api/host/planning_candidate" (hasheq 'method "status" 'args (hasheq))))
                   (equal? candidate-path
                           (read-planning-selection candidate-selection))))))
     (define planning-shot (webview-capture! wv))
     (define saved-planning-shot
       (and planning-shot (file-exists? planning-shot)
            (let ([dest (build-path evidence-dir "taskly-planning.png")])
              (make-directory* evidence-dir)
              (copy-file planning-shot dest #:exists-ok? #t)
              dest)))
     ;; Select the recovered file after capturing the original workspace.
     (define selection-ok?
       (and copy-ok?
            (let ()
              (define recovered (build-path (current-taskly-home) "planning-recovered.sqlite"))
              (define (request method generation payload)
                (post-json url "api/host/planning_candidate"
                           (hasheq 'method method 'args (hasheq 'generation generation 'payload payload))))
              (define management (post-json url "api/host/planning_candidate"
                                          (hasheq 'method "selection-status" 'args (hasheq))))
              (define injected (request "select-database" export-generation
                                       (hasheq 'path (path->string recovered))))
              (stage-planning-pick! url recovered)
              (define result (request "select-database" export-generation (hasheq)))
              (define old (request "snapshot" export-generation
                                   (hasheq 'day "2026-12-03" 'view "all" 'project 'null)))
              (and (hash? management) (eq? #t (hash-ref management 'selected #f))
                   (hash? injected) (hash-has-key? injected 'error)
                   (hash? result) (equal? (hash-ref result 'status #f) "selected")
                   (> (hash-ref result 'generation -1) export-generation)
                   (hash? old) (hash-has-key? old 'error)
                   (equal? recovered (read-planning-selection candidate-selection))))))
     ;; Native first-run preparation: retain the current selection,
     ;; and prove cancellation, collision and stale payload guards.
     (define new-ok?
       (and selection-ok?
            (let ()
              (define fresh (build-path (current-taskly-home) "planning-fresh.sqlite"))
              (define before (read-planning-selection candidate-selection))
              (define state (post-json url "api/host/planning_candidate"
                                       (hasheq 'method "selection-status" 'args (hasheq))))
              (define generation (and (hash? state) (hash-ref state 'generation #f)))
              (define (request gen payload)
                (post-json url "api/host/planning_candidate"
                           (hasheq 'method "prepare-new" 'args (hasheq 'generation gen 'payload payload))))
              (define (error-result? v) (and (hash? v) (hash-has-key? v 'error)))
              (define (unchanged?)
                (and (equal? before (read-planning-selection candidate-selection))
                     (equal? state (post-json url "api/host/planning_candidate"
                                             (hasheq 'method "selection-status" 'args (hasheq))))))
              (and (exact-positive-integer? generation)
                   (error-result? (request (add1 generation) (hasheq)))
                   (error-result? (request generation (hasheq 'path (path->string fresh))))
                   (not (file-exists? fresh))
                   (let ([staged (post-json url "api/host/e2e_fs"
                                           (hasheq 'op "stage_pick_cancel" 'path "" 'data ""))])
                     (and (hash? staged) (eq? #t (hash-ref staged 'exists #f))
                          (let ([cancelled (request generation (hasheq))])
                            (and (hash? cancelled) (equal? "cancelled" (hash-ref cancelled 'status #f))))))
                   (not (file-exists? fresh))
                   (unchanged?)
                   (begin (stage-planning-pick! url fresh)
                          (let ([prepared (request generation (hasheq))])
                            (and (hash? prepared) (equal? "prepared" (hash-ref prepared 'status #f))
                                 (file-exists? fresh))))
                   (let ([conn (sqlite3-connect #:database fresh #:mode 'read-only)])
                     (dynamic-wind void
                       (lambda ()
                         (and (= 6 (query-value conn "PRAGMA user_version"))
                              (equal? '("ok") (query-list conn "PRAGMA integrity_check"))
                              (= 0 (query-value conn "SELECT count(*) FROM lists"))
                              (= 0 (query-value conn "SELECT count(*) FROM tasks"))))
                       (lambda () (disconnect conn))))
                   (let ([bytes (file->bytes fresh)])
                     (stage-planning-pick! url fresh)
                     (and (error-result? (request generation (hasheq)))
                          (equal? bytes (file->bytes fresh))))
                   (unchanged?)))))
     (set! verdicts
           (list (cons 'page-loaded loaded?)
                 (cons 'url url-ok?)
                 (cons 'capture (and saved-shot (> (file-size saved-shot) 0)))
                 (cons 'health-ok (and (hash? health) (hash-ref health 'ok #f)))
                 (cons 'default-db (and (string? default-db)
                                        (non-empty-string? default-db)))
                 (cons 'create-db (and (hash? created) (list? (hash-ref created 'lists #f))))
                 (cons 'add-task (and (integer? task-id) task-id))
                 (cons 'snapshot (and (hash? snap)
                                      (= 1 (length (hash-ref snap 'tasks '())))))
                 (cons 'complete (and (hash? done) (eq? #t (hash-ref done 'completed #f))))
                 (cons 'rename (and (hash? renamed)
                                    (equal? "renamed" (hash-ref renamed 'text #f))))
                 (cons 'delete-task (eq? #t deleted))
                 (cons 'create-list (and (integer? list-id) list-id))
                 (cons 'delete-list (eq? #t list-deleted))
                 (cons 'export (and (integer? exported) exported))
                 (cons 'preview (and (hash? preview) (integer? (hash-ref preview 'taskCount #f))))
                 (cons 'close-db (eq? 'null closed))
                 (cons 'error-message (and (hash? missing)
                                           (string? (hash-ref missing 'error #f))
                                           (string-contains? (hash-ref missing 'error "") "not found")))
                 (cons 'shortcut-register (or macos?
                                              (and (hash? sc-ok) (eq? #t (hash-ref sc-ok 'ok #f))
                                                   (equal? "Ctrl+Alt+T" (hash-ref sc-ok 'accelerator #f)))))
                 (cons 'shortcut-live (or macos? sc-registered))
                 (cons 'shortcut-preserved (or (not sc-registered) sc-preserved))
                 (cons 'shortcut-invalid (and (hash? sc-bad)
                                              (string-contains? (hash-ref sc-bad 'error "") "invalid accelerator")))
                 (cons 'shortcut-reregister (or macos?
                                                (and (hash? sc-re) (eq? #t (hash-ref sc-re 'ok #f)))))
                 (cons 'autostart-get (and (hash? autostart) (hash-has-key? autostart 'enabled)
                                           (eq? #f (hash-ref autostart 'installed #t))))
                 (cons 'autostart-dev-guard (and (hash? autostart-dev)
                                                 (string-contains? (hash-ref autostart-dev 'error "") "installed build")))
                 (cons 'tray (or (not (tray-supported?)) (host-tray-live?)))
                 (cons 'capture-loaded cap-loaded?)
                 (cons 'capture-shot (and saved-cap-shot (> (file-size saved-cap-shot) 0)))
                 (cons 'capture-done (eq? #t cap-done))
                 (cons 'capture-closed cap-closed?)
                 (cons 'e2e-setup (e2e-ok? "setup"))
                 (cons 'e2e-j01 (e2e-ok? "j01-quick-edit-escape"))
                 (cons 'e2e-j02 (e2e-ok? "j02-quick-edit-return"))
                 (cons 'e2e-j03 (e2e-ok? "j03-quick-edit-save"))
                 (cons 'e2e-j04 (e2e-ok? "j04-quick-edit-save-failure"))
                 (cons 'e2e-j05 (e2e-ok? "j05-quick-edit-cancel"))
                 (cons 'e2e-j06 (e2e-ok? "j06-detail-field-change"))
                 (cons 'e2e-j07 (e2e-ok? "j07-detail-persist-failure"))
                 (cons 'e2e-j08 (e2e-ok? "j08-detail-close-persisted"))
                 (cons 'e2e-j09 (e2e-ok? "j09-delete-undo"))
                 (cons 'e2e-j10 (e2e-ok? "j10-delete-timeout"))
                 (cons 'e2e-j11 (e2e-ok? "j11-search-refresh"))
                 (cons 'e2e-j12 (e2e-ok? "j12-database-switch"))
                 (cons 'e2e-j13 (e2e-ok? "j13-gate-create-collision"))
                 (cons 'e2e-j14 (e2e-ok? "j14-recovery-missing-retry-relocate"))
                 (cons 'e2e-j15 (e2e-ok? "j15-migrate-success-collision-failure"))
                 (cons 'e2e-j16 (e2e-ok? "j16-backup-export-restore-refused"))
                 (cons 'e2e-j17 (e2e-ok? "j17-new-task-default-list"))
                 (cons 'e2e-j18 (e2e-ok? "j18-about-update-check"))
                 (cons 'open-url-refused (and (not (eq? open-refused-lookalike #t))
                                              (not (eq? open-refused-file #t))
                                              (not (eq? open-refused-other-repo #t))))
                 (cons 'e2e-done (e2e-ok? "done"))
                 (cons 'e2e-shot (and saved-e2e-shot (> (file-size saved-e2e-shot) 0)))
                 (cons 'planning-capture (planning-ok? "planning-capture"))
                 (cons 'planning-detail (planning-ok? "planning-detail"))
                 (cons 'planning-focus (planning-ok? "planning-focus"))
                 (cons 'planning-undo (planning-ok? "planning-undo"))
                 (cons 'planning-repeat (planning-ok? "planning-repeat"))
                 (cons 'planning-search (planning-ok? "planning-search"))
                 (cons 'planning-order (planning-ok? "planning-order"))
                 (cons 'planning-cancel (planning-ok? "planning-cancel"))
                 (cons 'planning-done (planning-ok? "planning-done"))
                 (cons 'planning-native-export export-ok?)
                 (cons 'planning-native-copy copy-ok?)
                 (cons 'planning-native-selection selection-ok?)
                 (cons 'planning-native-new new-ok?)
                 (cons 'planning-shot (and saved-planning-shot (> (file-size saved-planning-shot) 0)))))
     (webview-close wv))))

(stop)
(host-teardown!)
(for ([verdict (in-list verdicts)])
  (printf "[verify] ~a = ~a\n" (car verdict) (cdr verdict)))
(unless (and (pair? verdicts) (andmap cdr verdicts))
  (eprintf "[verify] native UI verification failed\n")
  (exit 1))
(displayln "[verify] ALL PASS")