#lang racket/base

;; Taskly glaze backend (#141) — the single web UI's backend adapter.
;;
;; Glaze routes call business handlers directly, without a pipe or handshake.
;; DTO conversion is migrated separately.
;; Run:  pnpm --filter @taskly/desktop build   (once)
;;       racket backend/main.rkt
;; Dev:  raco glaze dev  /  TASKLY_TRANSPORT=http for the HTTP adapter.

(require glaze/app        ; run-app, open-app-window, app-quit!, current-app
         glaze/api        ; POST
         glaze/api-macros ; define-api-routes
         glaze/dialogs    ; pick-file/pick-folder/save-file-dialog
         glaze/events     ; make-event-bus, bus-broadcast!
         glaze/shell      ; shell-spawn! (reveal in the system file manager)
         glaze/types      ; GString, GInt64, GBool, GValue, goptional, grecord
         glaze            ; make-tray, make-menu-item, hotkey-register!, …
         glaze/autolaunch ; auto-launch-set! / auto-launch-enabled?
         glaze/global-shortcut ; string->hotkey / hotkey->string
         racket/file
         racket/runtime-path
         racket/string
         racket/system
         racket/path
         racket/port
         json
         "../racket/taskly/config.rkt" ; read-config / config-language (host prefs)
         (only-in "../racket/taskly/paths.rkt" taskly-directory
                  product-planning-selection-file product-planning-lease-root)
         "../racket/taskly/version.rkt"
         ;; Static require embeds the business functions in packaged builds.
         (prefix-in engine: "../racket/taskly/backend.rkt")
         "business-api.rkt"
         "planning-reminder-delivery.rkt")

;; The route list schema tooling reads (glaze.rktd points here).
;; The route schema can load without starting a window.
(provide api start-engine! start-product-engine!
         event-bus
         install-host! host-teardown!
         host-open-capture! host-capture-window host-shortcut-registered?
         host-tray-live?)

(define-runtime-path frontend-dist "../apps/desktop/dist")

(define bus (make-event-bus))
(define event-bus bus)

;; The engine publishes `changed` on every mutation (publish! in
;; racket/taskly/backend.rkt); relay it onto the glaze bus so both the
;; native GLZ1 carrier and the HTTP SSE endpoint push it to every window.
(engine:set-change-handler!
 (lambda (_snapshot)
   (bus-broadcast! bus 'changed 'null)))
;; Same authenticated carrier and path-free invalidation as V5.
(set-planning-change-handler!
 (lambda () (bus-broadcast! bus 'changed 'null)))

;; ---- Glaze native business record declarations --------------------
(define TAppInfo
  (grecord "AppInfo"
           "version" GString
           "platform" GString
           "architecture" GString
           "databasePath" GString
           "configPath" GString))

(define TBackupPreview
  (grecord "BackupPreview"
           "format" GString
           "version" GInt64
           "listCount" GInt64
           "taskCount" GInt64))

(define TQuickAddParse
  (grecord "QuickAddParse"
           "text" GString
           "dueDate" (goptional GString)
           "dueTime" (goptional GString)))

(define TSubtask
  (grecord "Subtask"
           "text" GString
           "done" GBool))

(define TTask
  (grecord "Task"
           "id" GInt64
           "listId" GInt64
           "listName" (goptional GString)
           "text" GString
           "completed" GBool
           "dueDate" (goptional GString)
           "dueTime" (goptional GString)
           "notes" (goptional GString)
           "createdAt" GString
           "priority" GInt64
           "tags" (glist GString)
           "subtasks" (glist TSubtask)
           "url" (goptional GString)))

(define TReminderDecision
  (grecord "ReminderDecision"
           "token" GString
           "kind" GString
           "count" GInt64
           "task" (goptional TTask)))

(define TSettings
  (grecord "Settings"
           "language" GString
           "theme" GString
           "closeToTray" GString
           "lastSelectedListId" GInt64
           "databasePath" GString
           "databaseName" GString
           "defaultListId" GInt64))

(define TSmartCounts
  (grecord "SmartCounts"
           "today" GInt64
           "planned" GInt64
           "all" GInt64
           "completed" GInt64))

(define TTodoList
  (grecord "TodoList"
           "id" GInt64
           "name" GString
           "icon" (goptional GString)
           "color" (goptional GInt64)
           "pendingCount" GInt64))

(define TSnapshot
  (grecord "Snapshot"
           "counts" TSmartCounts
           "lists" (glist TTodoList)
           "tasks" (glist TTask)))

(define TUpdateCheck
  (grecord "UpdateCheck"
           "status" GString
           "error" (goptional GString)
           "currentVersion" GString
           "availableVersion" (goptional GString)
           "build" (goptional GInt64)
           "publishedAt" (goptional GString)
           "installer" (goptional GString)
           "sizeBytes" (goptional GInt64)))

(define TUpdateState
  (grecord "UpdateState"
           "phase" GString
           "percent" GInt64
           "message" (goptional GString)
           "downloadedPath" (goptional GString)
           "availableVersion" (goptional GString)))

(define-api-routes api
  ;; health
  [(POST "api/health" #:returns (grecord "Health" "ok" GBool "version" GString))
   (health)
   (hasheq 'ok #t 'version app-version)]

  ;; database lifecycle
  [(POST "api/rpc/open_database" #:returns TSnapshot)
   (openDatabase [path GString])
   (rpc/json "open_database" (hasheq 'path path))]
  [(POST "api/rpc/create_database" #:returns TSnapshot)
   (createDatabase [folder GString] [name GString])
   (rpc/json "create_database" (hasheq 'folder folder 'name name))]
  [(POST "api/rpc/migrate_database" #:returns TSnapshot)
   (migrateDatabase [folder GString])
   ;; Actionable collision refusal before any write (PRODUCT-SPEC §6):
   ;; the engine's copy failure would surface as a raw internal error.
   (define target (build-path (path->complete-path (string-trim folder)) "taskly.sqlite"))
   (when (file-exists? target)
     (bad-param (format "target folder already holds a database: ~a" (path->string target))))
   (rpc/json "migrate_database" (hasheq 'folder folder))]
  [(POST "api/rpc/close_database" #:returns GNull)
   (closeDatabase)
   (rpc/json "close_database" (hasheq))]
  [(POST "api/rpc/default_database" #:returns GString)
   (defaultDatabase)
   (rpc/json "default_database" (hasheq))]

  ;; snapshot / tasks
  [(POST "api/rpc/load_snapshot" #:returns TSnapshot)
   (loadSnapshot [view GString] [listId (goptional GInt64)] [showCompleted GBool])
   (rpc/json "load_snapshot"
             (hasheq 'view view 'listId listId 'showCompleted showCompleted))]
  [(POST "api/rpc/add_task" #:returns TTask)
   (addTask [text GString] [listId (goptional GInt64)]
            [dueDate (goptional GString)] [dueTime (goptional GString)]
            [notes (goptional GString)])
   (rpc/json "add_task"
             (hasheq 'text text 'listId listId 'dueDate dueDate
                     'dueTime dueTime 'notes notes))]
  [(POST "api/rpc/update_task" #:returns TTask)
   (updateTask [task TTask])
   (rpc/json "update_task" (hasheq 'task task))]
  [(POST "api/rpc/update_task_text" #:returns TTask)
   (updateTaskText [id GInt64] [text GString])
   (rpc/json "update_task_text" (hasheq 'id id 'text text))]
  [(POST "api/rpc/set_completed" #:returns TTask)
   (setCompleted [id GInt64] [completed GBool])
   (rpc/json "set_completed" (hasheq 'id id 'completed completed))]
  [(POST "api/rpc/delete_task" #:returns GBool)
   (deleteTask [id GInt64])
   (rpc/json "delete_task" (hasheq 'id id))]
  [(POST "api/rpc/search_tasks" #:returns (glist TTask))
   (searchTasks [keyword GString])
   (rpc/json "search_tasks" (hasheq 'keyword keyword))]

  ;; lists
  [(POST "api/rpc/create_list" #:returns TTodoList)
   (createList [name GString] [icon (goptional GString)] [color (goptional GInt64)])
   (rpc/json "create_list" (hasheq 'name name 'icon icon 'color color))]
  [(POST "api/rpc/update_list" #:returns TTodoList)
   (updateList [item TTodoList])
   (rpc/json "update_list" (hasheq 'item item))]
  [(POST "api/rpc/delete_list" #:returns GBool)
   (deleteList [id GInt64])
   (rpc/json "delete_list" (hasheq 'id id))]

  ;; parsing
  [(POST "api/rpc/parse_due" #:returns GString)
   (parseDue [expression GString])
   (rpc/json "parse_due" (hasheq 'expression expression))]
  [(POST "api/rpc/parse_quick_add" #:returns TQuickAddParse)
   (parseQuickAdd [text GString])
   (rpc/json "parse_quick_add" (hasheq 'text text))]

  ;; reminders
  [(POST "api/rpc/reminder_decisions" #:returns (glist TReminderDecision))
   (reminderDecisions [startup GBool])
   (rpc/json "reminder_decisions" (hasheq 'startup startup))]
  [(POST "api/rpc/acknowledge_reminder" #:returns GBool)
   (acknowledgeReminder [token GString] [phase GString])
   (rpc/json "acknowledge_reminder" (hasheq 'token token 'phase phase))]

  ;; settings
  [(POST "api/rpc/get_settings" #:returns TSettings)
   (getSettings)
   (rpc/json "get_settings" (hasheq))]
  [(POST "api/rpc/set_setting" #:returns TSettings)
   (setSetting [key GString] [value GString])
   (rpc/json "set_setting" (hasheq 'key key 'value value))]
  [(POST "api/rpc/get_setting" #:returns GString)
   (getSetting [key GString])
   (rpc/json "get_setting" (hasheq 'key key))]

  ;; backup / restore
  [(POST "api/rpc/export_backup" #:returns GInt64)
   (exportBackup [path GString])
   (rpc/json "export_backup" (hasheq 'path path))]
  [(POST "api/rpc/preview_backup" #:returns TBackupPreview)
   (previewBackup [path GString])
   (rpc/json "preview_backup" (hasheq 'path path))]
  [(POST "api/rpc/restore_backup" #:returns TSnapshot)
   (restoreBackup [path GString])
   (rpc/json "restore_backup" (hasheq 'path path))]

  ;; updates
  [(POST "api/rpc/check_updates" #:returns TUpdateCheck)
   (checkUpdates)
   (rpc/json "check_updates" (hasheq))]
  [(POST "api/rpc/start_download" #:returns GNull)
   (startDownload)
   (rpc/json "start_download" (hasheq))]
  [(POST "api/rpc/update_state" #:returns TUpdateState)
   (updateState)
   (rpc/json "update_state" (hasheq))]
  [(POST "api/rpc/app_info" #:returns TAppInfo)
   (appInfo)
   (rpc/json "app_info" (hasheq))]

  ;; ---- host capabilities (not engine RPCs; outside the surface gate) ----
  ;; Open a Taskly link in the default browser (settings 关于 group, #157).
  ;; Refuses everything that is not an allowlisted https URL, so the page
  ;; cannot turn this into a general URL-handler primitive.
  [(POST "api/host/open_url" #:returns GBool)
   (openUrl [url GString])
   (open-url url)]
  ;; Native pickers/reveal for the single web UI. Dialogs block their
  ;; request thread until the user picks; #f means cancelled.
  [(POST "api/host/pick_folder" #:returns GValue)
   (pickFolder [title (goptional GString)])
   (host-pick-folder (or title #f))]
  [(POST "api/host/pick_file" #:returns GValue)
   (pickFile [title (goptional GString)] [filters GValue])
   (host-pick-file (or title #f) (or filters '()))]
  [(POST "api/host/save_file" #:returns GValue)
   (saveFile [title (goptional GString)] [defaultName (goptional GString)]
             [filters GValue])
   (save-file-dialog #:title (or title #f)
                     #:default-name (or defaultName #f)
                     #:filters (or filters '()))]
  [(POST "api/host/reveal" #:returns GBool)
   (reveal [path GString])
   (reveal-path path)]

  ;; ---- thin-host capabilities (#141 slice 3) -------------------------
  ;; Global quick-add accelerator: recorded in config `global-quick-add`
  ;; by the settings sheet, registered here with the OS (glaze hotkey).
  [(POST "api/host/shortcut" #:returns GValue)
   (shortcut [accelerator GString])
   (host-apply-shortcut! accelerator)]
  ;; Launch-at-login: the OS entry is the source of truth (no config key).
  [(POST "api/host/autostart" #:returns GValue)
   (autostart)
   (host-autostart-state)]
  [(POST "api/host/autostart_set" #:returns GValue)
   (autostartSet [enabled GBool])
   (host-autostart-set! enabled)]
  ;; Quick-capture popup finished (task added or Esc): push `changed` so
  ;; the main window refetches, then close the popup.
  [(POST "api/host/capture_done" #:returns GBool)
   (captureDone)
   (bus-broadcast! bus 'changed 'null)
   (define wv (unbox capture-wv))
   (when (and wv (not (webview-closed? wv))) (webview-close wv))
   #t]

  ;; Uses the existing authenticated Glaze carrier and persistent worker.
  ;; Product reminders are exclusively polled by the host, not a page.
  [(POST "api/host/planning_candidate" #:returns GValue)
   (planningCandidate [method GString] [args GValue])
   (cond
     [(equal? method "export-snapshot") (host-planning-export! args)]
     [(equal? method "recover-copy") (host-planning-copy! 'recover args)]
     [(equal? method "upgrade-copy") (host-planning-copy! 'upgrade args)]
     [(equal? method "select-database") (host-planning-select! args)]
     [(equal? method "prepare-new") (host-planning-new! args)]
     [(and (product-worker?) (member method '("reminders" "reminder-ack")))
      (bad-param "Product reminder delivery is host-owned.")]
     [else
      (define result (planning-candidate/json method args))
      (when (and (equal? method "startup-activate")
                 (equal? (hash-ref result 'mode #f) "active"))
        (wake-product-reminders!))
      result])]

  ;; ---- acceptance harness gate (#141 slice 5) ------------------------
  ;; The web UI carries an in-page journey harness (#e2e) because glaze
  ;; exposes no JS injection into the webview. These routes are inert
  ;; unless TASKLY_E2E=1 (acceptance jobs / verify.rkt only); the page
  ;; harness additionally requires the #e2e hash AND enabled=true here.
  [(POST "api/host/e2e" #:returns GValue)
   (e2e)
   (host-e2e-state)]
  [(POST "api/host/e2e_report" #:returns GBool)
   (e2eReport [id GString] [ok GBool] [detail GString])
   (host-e2e-report! id ok detail)
   #t]
  [(POST "api/host/e2e_fs" #:returns GValue)
   (e2eFs [op GString] [path GString] [data (goptional GString)])
   (host-e2e-fs op path (or data ""))])

;; Show a folder in the system file manager (settings → 所在文件夹).
;; Falls back to #f when no opener exists; the UI then shows the path.
(define (reveal-path path)
  (define dir
    (if (directory-exists? path)
        path
        (let-values ([(base name dir?) (split-path path)])
          (if (path? base) (path->string base) path))))
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (case (system-type 'os)
      [(windows) (shell-spawn! "explorer.exe" (list dir)) #t]
      [(macosx) (shell-spawn! "open" (list dir)) #t]
      [else (cond
              [(find-executable-path "xdg-open")
               (shell-spawn! "xdg-open" (list dir)) #t]
              [else #f])])))

;; The only destinations the 关于 group may hand to the browser: the
;; product site (manual included) and this repository on GitHub.
(define (taskly-link? url)
  (define m (regexp-match #px"^https://([A-Za-z0-9.-]+)(:\\d+)?(/[^#?]*)?[#?]?$" url))
  (and m
       (let ([host (string-downcase (list-ref m 1))]
             [path (or (list-ref m 3) "/")])
         (or (string=? host "taskly.jrtx.site")
             (and (string=? host "github.com")
                  (let ([repo "/turlamai/taskly"])
                    (or (string=? path repo)
                        (string-prefix? path (string-append repo "/")))))))))

;; Hand a Taskly link to the system browser. Same shape as reveal-path:
;; #f when no opener exists or the launch fails; the UI keeps the URL
;; visible so the user can still copy it.
(define (open-url url)
  (unless (taskly-link? url)
    (bad-param "refused: only Taskly links over https can be opened"))
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (case (system-type 'os)
      [(windows) (shell-spawn! "rundll32" (list "url.dll,FileProtocolHandler" url)) #t]
      [(macosx) (shell-spawn! "open" (list url)) #t]
      [else (cond
              [(find-executable-path "xdg-open")
               (shell-spawn! "xdg-open" (list url)) #t]
              [else #f])])))

;; ---- thin host runtime (#141 slice 3) --------------------------------
;; Tray + global hotkey + quick-capture popup + launch-at-login. The web
;; UI stays the only chrome; these are the OS-deep capabilities the issue
;; keeps as thin-host duties. All callbacks run on foreign threads (tray
;; worker, hotkey message pump), so they re-bind current-app explicitly.

(define main-wv (box #f))
(define capture-wv (box #f))
(define base-url (box #f))
(define host-app (box #f))
(define tray-handle (box #f))
(define registered-hk (box #f))

(define-runtime-path i18n-zh "../shared/i18n/zh.json")
(define-runtime-path i18n-en "../shared/i18n/en.json")
(define-runtime-path icon-ico "../assets/taskly.ico")
(define-runtime-path icon-png "../assets/icon-512.png")

;; Host-side labels (tray menu) read the same i18n single source as the
;; web table; language follows config `language` at tray install time.
(define (host-strings)
  (define lang (config-language (read-config)))
  (define path (if (equal? lang "zh") i18n-zh i18n-en))
  (with-handlers ([exn:fail? (lambda (_) (hasheq))])
    (call-with-input-file path (lambda (in) (read-json in)))))

(define (host-t strings key fallback)
  (define v (hash-ref strings key #f))
  (if (string? v) v fallback))

(define (installed-exe?)
  ;; Launch-at-login registers the running executable; under `racket
  ;; backend/main.rkt` (or any script, e.g. the verifier) run-file is the
  ;; interpreter or the source file, which must never become a login item.
  (define p (find-system-path 'run-file))
  (define name (string-downcase (path->string (file-name-from-path p))))
  (and (not (or (path-has-extension? p #".rkt") (path-has-extension? p #".rktd")))
       (not (member name '("racket.exe" "racket")))))

(define (bad-param message)
  (raise (exn:fail:glaze:bad-param message (current-continuation-marks))))

(define (with-host-app thunk)
  (parameterize ([current-app (unbox host-app)]) (thunk)))

;; Show/restore the main window; reopen it when the user closed it while
;; close-to-tray kept the app resident (PRODUCT-SPEC §2 tray contract).
(define (show-main!)
  (with-host-app
   (lambda ()
     (define wv (unbox main-wv))
     (if (and wv (not (webview-closed? wv)))
         (webview-focus! wv)
         (let ([w (open-app-window (unbox base-url)
                                   #:title "Taskly"
                                   #:width 1100
                                   #:height 760
                                   #:on-close main-close!)])
           (set-box! main-wv w))))))

;; Closing the main window: close-to-tray=1 keeps the tray-resident app
;; alive; =0 quits (the engine setting is the single source).
(define (main-close!)
  (set-box! main-wv #f)
  ;; Do not leave an invisible product process with no tray restore path.
  (when (or (equal? (config-close-to-tray (read-config)) "0")
            (and (product-worker?) (not (host-tray-live?))))
    (with-host-app (lambda () (app-quit! (unbox host-app))))))

;; The global-hotkey quick-capture popup: a second, small web window on
;; the same page (#capture route), same backend, same engine.
(define (host-open-capture!)
  (with-host-app
   (lambda ()
     (define wv (unbox capture-wv))
     (if (and wv (not (webview-closed? wv)))
         (webview-focus! wv)
         (let ([w (open-app-window (string-append (unbox base-url) "#capture")
                                   #:title "Taskly Quick Add"
                                   #:width 620
                                   #:height 150
                                   #:on-close (lambda () (set-box! capture-wv #f)))])
           (set-box! capture-wv w))))))

(define (host-capture-window) (unbox capture-wv))

(define (host-tray-live?) (and (unbox tray-handle) #t))

;; Register (or clear) the OS accelerator recorded in config. Returns the
;; canonical form so the settings sheet can display what the OS accepted.
(define shortcut-lock (make-semaphore 1))
(define (host-apply-shortcut! accelerator)
  (call-with-semaphore
   shortcut-lock
   (lambda ()
     (define old (unbox registered-hk))
     (cond
       [(or (string=? accelerator "") (string=? accelerator "disabled"))
        (when (and old (hotkey-registered? old))
          (unless (hotkey-unregister! old)
            (bad-param "Could not unregister the current shortcut.")))
        (set-box! registered-hk #f)
        (hasheq 'ok #t 'accelerator "")]
       [else
        ;; Validate and acquire before disturbing a working accelerator.
        (define hk (string->hotkey accelerator))
        (unless hk (bad-param (format "accelerator: invalid accelerator ~v" accelerator)))
        (unless (and old (hotkey=? old hk) (hotkey-registered? old))
          (unless (hotkey-register! hk host-open-capture!)
            (bad-param (format "accelerator already in use or unavailable: ~a" (hotkey->string hk))))
          (when (and old (not (hotkey=? old hk)) (hotkey-registered? old))
            (unless (hotkey-unregister! old)
              (unless (hotkey-unregister! hk)
                (log-warning "Could not roll back replacement shortcut."))
              (bad-param "Could not replace the current shortcut."))))
        (set-box! registered-hk hk)
        (hasheq 'ok #t 'accelerator (hotkey->string hk))]))))

(define (host-shortcut-registered?)
  (define hk (unbox registered-hk))
  (and hk (hotkey-registered? hk) #t))

(define (autostart-enabled-value)
  (define v (auto-launch-enabled? "Taskly"))
  (if (symbol? v) (symbol->string v) v))

(define (host-autostart-state)
  (hasheq 'enabled (autostart-enabled-value) 'installed (installed-exe?)))

(define (host-autostart-set! enabled)
  (unless (installed-exe?)
    (bad-param "autostart needs an installed build (raco glaze build), not the dev interpreter"))
  (with-handlers ([exn:fail? (lambda (e) (bad-param (exn-message e)))])
    (auto-launch-set! "Taskly" enabled))
  (host-autostart-state))

;; ---- acceptance harness gate (#141 slice 5) --------------------------
;; In-page journey reports + the few filesystem probes the database
;; lifecycle scenarios need (missing-file recovery, invalid backup).
;; Everything here refuses to run unless TASKLY_E2E=1.
(define (e2e-enabled?)
  (and (not (product-worker?)) (equal? (getenv "TASKLY_E2E") "1")))
(define e2e-reports (box '()))
(define e2e-next-pick (box #f))

;; Native pickers under the acceptance gate: a staged path (e2e_fs
;; stage_pick) answers the next pick so the dialog flow runs end-to-end
;; without an OS modal; production always opens the real picker.
(define (consume-staged-pick!)
  (define p (and (e2e-enabled?) (unbox e2e-next-pick)))
  (cond
    [(pair? p)
     (set-box! e2e-next-pick (and (pair? (cdr p)) (cdr p)))
     (car p)]
    [else (set-box! e2e-next-pick #f) p]))
(define (host-pick-folder title)
  (or (and (e2e-enabled?) (consume-staged-pick!))
      (pick-folder #:title title)))
(define (host-pick-file title filters)
  (or (and (e2e-enabled?) (consume-staged-pick!))
      (pick-file #:title title #:filters filters)))

;; Same route signature; the destination is chosen only by the native
;; host. The worker is not blocked waiting on the OS dialog.
(define (planning-file-generation args)
  (unless (product-worker?) (require-e2e!))
  (unless (and (hash? args) (= (hash-count args) 2)
               (hash-has-key? args 'generation)
               (let ([payload (hash-ref args 'payload #f)])
                 (and (hash? payload) (zero? (hash-count payload)))))
    (bad-param "Expected planning generation and empty file-operation payload."))
  (hash-ref args 'generation))

(define (host-planning-export! args)
  (define generation (planning-file-generation args))
  (planning-candidate-export! generation)
  (define target
    (or (consume-staged-pick!)
        (save-file-dialog
         #:title (if (equal? (config-language (read-config)) "zh")
                     "保存数据库备份" "Save database snapshot")
         #:default-name "taskly-snapshot.sqlite"
         #:filters '())))
  (cond
    [(not (path-string? target)) (hasheq 'status "cancelled")]
    [else
     (planning-candidate-export! generation target)
     (hasheq 'status "exported")]))

;; Choosing a source and a new destination is deliberately separate
;; from activation. The user keeps both original and current database.
(define (host-planning-copy! kind args)
  (define generation (planning-file-generation args))
  (planning-candidate-copy-check! generation)
  (define zh? (equal? (config-language (read-config)) "zh"))
  (define upgrade? (eq? kind 'upgrade))
  (define source
    (host-pick-file
     (if upgrade?
         (if zh? "选择已关闭的 V5 数据库" "Choose a closed V5 database")
         (if zh? "选择独立数据库备份" "Choose a standalone database snapshot"))
     '()))
  (cond
    [(not (path-string? source)) (hasheq 'status "cancelled")]
    [else
     (define target
       (or (consume-staged-pick!)
           (save-file-dialog
            #:title (if upgrade?
                        (if zh? "保存升级后的新副本" "Save upgraded database copy")
                        (if zh? "恢复为新数据库" "Restore to a new database"))
            #:default-name (if upgrade? "taskly-upgraded.sqlite" "taskly-recovered.sqlite")
            #:filters '())))
     (cond
       [(not (path-string? target)) (hasheq 'status "cancelled")]
       [else
        (planning-candidate-prepare-copy! generation kind source target)
        (hasheq 'status "prepared")])]))

(define (host-planning-select! args)
  (define generation (planning-file-generation args))
  (planning-candidate-select! generation)
  (define target
    (host-pick-file
     (if (equal? (config-language (read-config)) "zh")
         "打开 V6 数据库" "Open V6 database")
     '()))
  (if (path-string? target)
      (let ([state (planning-candidate-select! generation target)])
        (wake-product-reminders!)
        (hasheq 'status "selected" 'generation (hash-ref state 'generation)))
      (hasheq 'status "cancelled")))

;; New databases are prepared, not implicitly selected.
(define (host-planning-new! args)
  (define generation (planning-file-generation args))
  (planning-candidate-prepare-new! generation)
  (define target
    (or (consume-staged-pick!)
        (save-file-dialog
         #:title (if (equal? (config-language (read-config)) "zh")
                     "创建新数据库" "Create new database")
         #:default-name "taskly.sqlite"
         #:filters '())))
  (cond
    [(not (path-string? target)) (hasheq 'status "cancelled")]
    [else
     (planning-candidate-prepare-new! generation target)
     (hasheq 'status "prepared")]))

(define (require-e2e!)
  (unless (e2e-enabled?) (bad-param "e2e harness disabled (set TASKLY_E2E=1)")))

(define (host-e2e-state)
  (require-e2e!)
  (hasheq 'enabled #t
          'home (path->string (build-path (find-system-path 'temp-dir)
                                          (format "taskly-e2e-~a" (current-seconds))))
          'reports (reverse (unbox e2e-reports))))

(define (host-e2e-report! id ok detail)
  (require-e2e!)
  (set-box! e2e-reports (cons (hasheq 'id id 'ok ok 'detail detail) (unbox e2e-reports))))

(define (host-e2e-fs op path data)
  (require-e2e!)
  (cond
    [(string=? op "exists") (hasheq 'exists (file-exists? path))]
    [(string=? op "stage_pick")
     ;; Acceptance seam: the next native picker call returns this path
     ;; instead of opening an OS modal (headless runners cannot click one).
     (set-box! e2e-next-pick path)
     (hasheq 'exists #t)]
    [(string=? op "stage_pick_cancel")
     ;; A non-path sentinel short-circuits the native modal exactly once.
     ;; Only the gated test harness can stage it.
     (set-box! e2e-next-pick 'cancelled)
     (hasheq 'exists #t)]
    [(string=? op "stage_pick_pair")
     ;; Two native selections, consumed once in order by the verifier.
     (unless (and (non-empty-string? path) (non-empty-string? data))
       (bad-param "Two staged paths are required."))
     (set-box! e2e-next-pick (list path data))
     (hasheq 'exists #t)]
    [(string=? op "unlink")
     (with-handlers ([exn:fail? (lambda (_) (void))]) (delete-file path))
     (hasheq 'exists (file-exists? path))]
    [(string=? op "write")
     (make-directory* (or (path-only path) (current-directory)))
     (call-with-output-file path (lambda (out) (display data out)) #:exists 'truncate)
     (hasheq 'exists #t)]
    [(string=? op "copy")
     (copy-file path data #t)
     (hasheq 'exists (file-exists? data))]
    [else (bad-param (format "e2e_fs: unknown op ~v" op))]))

;; Product reminder timer is independent of page visibility and the
;; window count. Native notification work never holds the business worker.
(define reminder-wake (make-semaphore 0))
(define reminder-stop (box #f))
(define reminder-thread (box #f))
(define reminder-custodian (box #f))
(define (wake-product-reminders!)
  (when (product-worker?) (semaphore-post reminder-wake)))
(define (start-product-reminders!)
  (when (and (product-worker?) (not (unbox reminder-thread)))
    (set-box! reminder-stop #f)
    (define owner (make-custodian))
    (set-box! reminder-custodian owner)
    (define tick
      (make-planning-reminder-tick
       planning-candidate/json
       (lambda (title body) (notify! title body))
       (lambda () (config-language (read-config)))))
    (set-box! reminder-thread
              (parameterize ([current-custodian owner])
                (thread
                 (lambda ()
                   (let loop ()
                     (unless (unbox reminder-stop)
                       (with-handlers ([exn:fail? (lambda (_) (log-warning "Planning reminder poll failed."))])
                         (tick))
                       (unless (unbox reminder-stop)
                         (sync/timeout 60 reminder-wake)
                         ;; Collapse redundant activation wakeups.
                         (let drain ()
                           (when (semaphore-try-wait? reminder-wake) (drain)))
                         (loop))))))))))
(define (stop-product-reminders!)
  (define running (unbox reminder-thread))
  (when running
    (set-box! reminder-stop #t)
    (semaphore-post reminder-wake)
    ;; Do not block shutdown indefinitely on an OS notification command.
    (sync/timeout 3 running)
    (custodian-shutdown-all (unbox reminder-custodian))
    (set-box! reminder-thread #f)
    (set-box! reminder-custodian #f)))

;; Called from #:on-ready (app entry and verifier): remember the window,
;; install the tray and register the recorded accelerator.
(define (install-host! wv url)
  (set-box! main-wv wv)
  (set-box! base-url url)
  (set-box! host-app (current-app))
  (start-product-reminders!)
  (define strings (host-strings))
  (when (tray-supported?)
    (with-handlers ([exn:fail? (lambda (_) (void))]) ; tray loss never blocks startup
      (set-box! tray-handle
                (make-tray
                 #:icon (if (eq? (system-type 'os) 'windows) icon-ico icon-png)
                 #:tooltip "Taskly"
                 #:menu (list
                         (make-menu-item (host-t strings 'trayShow "Show Taskly")
                                         #:action show-main!)
                         (menu-separator)
                         (make-menu-item (host-t strings 'trayQuit "Quit")
                                         #:action (lambda ()
                                                    (with-host-app
                                                     (lambda () (app-quit! (unbox host-app)))))))
                 #:on-event (lambda (e)
                              (when (memq e '(click left-click)) (show-main!)))))))
  (with-handlers ([exn:fail? (lambda (_) (void))]) ; a taken hotkey never blocks startup
    (host-apply-shortcut! (config-ref (read-config) "global-quick-add" ""))))

(define (host-teardown!)
  (stop-product-reminders!)
  (close-planning-candidate!)
  (hotkey-unregister-all!)
  (define t (unbox tray-handle))
  (when t (with-handlers ([exn:fail? (lambda (_) (void))]) (tray-close t)))
  (set-box! tray-handle #f))

;; Only trusted host code can choose the worker owner. The default main
;; module still uses legacy; a second call must not hide a mode mismatch.
(define (start-engine! #:database-owner [owner 'legacy])
  (start-business-worker! #:database-owner owner))

;; Trusted entry for the product-mode verifier and eventual desktop cutover.
;; Never set TASKLY_E2E. Selection/lease paths are independent of overrides.
(define (start-product-engine!)
  (define dir (path->complete-path (taskly-directory)))
  (when (link-exists? dir) (error 'taskly "Invalid product data directory."))
  (make-directory* dir)
  (start-business-worker! #:database-owner 'planning
                          #:product-config (list (product-planning-selection-file)
                                                 (product-planning-lease-root))))

;; Product entry: the packaged app runs the planning worker with the
;; fixed application-home selection and lease paths. The legacy store is
;; reachable only through the explicit legacy ownership the verifier and
;; the V5 upgrade copy use; the packaged entry never selects it.
(module+ main
  (start-product-engine!)

  ;; TASKLY_TRANSPORT=http switches to the explicit dev adapter; the
  ;; production shape is the native GLZ1 carrier (no loopback TCP).
  (define transport
    (or (let ([v (getenv "TASKLY_TRANSPORT")])
          (and (member v '("native" "http")) (string->symbol v)))
        'native))
  (define-values (_kind stop)
    (run-app
     #:public-dir frontend-dist
     #:api api
     #:transport transport
     #:api-token (or (getenv "GLAZE_API_TOKEN") #t)
     #:events bus
     #:title "Taskly"
     #:width 1100
     #:height 760
     #:app-id "taskly"
     #:window-state #t
     ;; Tray-resident: closing the last window does not quit by itself;
     ;; main-close! applies the engine's close-to-tray preference.
     #:quit-on-last-window? #f
     #:on-close main-close!
     #:on-ready (lambda (wv url) (install-host! wv url))
     #:current-version app-version))
  (stop)
  (host-teardown!))
;; Test-only bindings, not a new host route or public RPC.
(module+ e2e-test
  (provide host-e2e-state host-e2e-fs host-e2e-report!))
