#lang racket/base
;; Direct business contract regression. Positional projections are test-only
;; so the existing task, list, lifecycle and error assertions remain intact.
(require rackunit racket/file racket/list racket/path racket/string
         "../taskly/backend.rkt"
         (prefix-in dto: "../taskly/dto.rkt")
         "../taskly/paths.rkt" "../taskly/updater.rkt" "../taskly/version.rkt")
(define root (make-temporary-file "taskly-contract-~a" 'directory))
(current-taskly-home root)
(current-update-base-url "https://127.0.0.1:9/taskly")
(define handlers (hash
  'acknowledge_reminder acknowledge_reminder
  'add_task add_task
  'app_info app_info
  'check_updates check_updates
  'close_database close_database
  'create_database create_database
  'create_list create_list
  'default_database default_database
  'delete_list delete_list
  'delete_task delete_task
  'export_backup export_backup
  'get_setting get_setting
  'get_settings get_settings
  'load_snapshot load_snapshot
  'migrate_database migrate_database
  'open_database open_database
  'parse_due parse_due
  'parse_quick_add parse_quick_add
  'preview_backup preview_backup
  'reminder_decisions reminder_decisions
  'restore_backup restore_backup
  'search_tasks search_tasks
  'set_completed set_completed
  'set_setting set_setting
  'start_download start_download
  'update_list update_list
  'update_state update_state
  'update_task update_task
  'update_task_text update_task_text))
(define (project v)
  (cond
    [(dto:AppInfo? v) (list (project (dto:AppInfo-version v)) (project (dto:AppInfo-platform v)) (project (dto:AppInfo-architecture v)) (project (dto:AppInfo-database-path v)) (project (dto:AppInfo-config-path v)))]
    [(dto:BackupPreview? v) (list (project (dto:BackupPreview-format v)) (project (dto:BackupPreview-version v)) (project (dto:BackupPreview-list-count v)) (project (dto:BackupPreview-task-count v)))]
    [(dto:QuickAddParse? v) (list (project (dto:QuickAddParse-text v)) (project (dto:QuickAddParse-due-date v)) (project (dto:QuickAddParse-due-time v)))]
    [(dto:ReminderDecision? v) (list (project (dto:ReminderDecision-token v)) (project (dto:ReminderDecision-kind v)) (project (dto:ReminderDecision-count v)) (project (dto:ReminderDecision-task v)))]
    [(dto:Settings? v) (list (project (dto:Settings-language v)) (project (dto:Settings-theme v)) (project (dto:Settings-close-to-tray v)) (project (dto:Settings-last-selected-list-id v)) (project (dto:Settings-database-path v)) (project (dto:Settings-database-name v)) (project (dto:Settings-default-list-id v)))]
    [(dto:SmartCounts? v) (list (project (dto:SmartCounts-today v)) (project (dto:SmartCounts-planned v)) (project (dto:SmartCounts-all v)) (project (dto:SmartCounts-completed v)))]
    [(dto:Snapshot? v) (list (project (dto:Snapshot-counts v)) (project (dto:Snapshot-lists v)) (project (dto:Snapshot-tasks v)))]
    [(dto:Subtask? v) (list (project (dto:Subtask-text v)) (project (dto:Subtask-done v)))]
    [(dto:Task? v) (list (project (dto:Task-id v)) (project (dto:Task-list-id v)) (project (dto:Task-list-name v)) (project (dto:Task-text v)) (project (dto:Task-completed v)) (project (dto:Task-due-date v)) (project (dto:Task-due-time v)) (project (dto:Task-notes v)) (project (dto:Task-created-at v)) (project (dto:Task-priority v)) (project (dto:Task-tags v)) (project (dto:Task-subtasks v)) (project (dto:Task-url v)))]
    [(dto:TodoList? v) (list (project (dto:TodoList-id v)) (project (dto:TodoList-name v)) (project (dto:TodoList-icon v)) (project (dto:TodoList-color v)) (project (dto:TodoList-pending-count v)))]
    [(dto:UpdateCheck? v) (list (project (dto:UpdateCheck-status v)) (project (dto:UpdateCheck-error v)) (project (dto:UpdateCheck-current-version v)) (project (dto:UpdateCheck-available-version v)) (project (dto:UpdateCheck-build v)) (project (dto:UpdateCheck-published-at v)) (project (dto:UpdateCheck-installer v)) (project (dto:UpdateCheck-size-bytes v)))]
    [(dto:UpdateState? v) (list (project (dto:UpdateState-phase v)) (project (dto:UpdateState-percent v)) (project (dto:UpdateState-message v)) (project (dto:UpdateState-downloaded-path v)) (project (dto:UpdateState-available-version v)))]
    [(list? v) (map project v)]
    [else v]))
(define last-events '())
(set-change-handler! (lambda (snapshot) (set! last-events (cons (list "changed" (project snapshot)) last-events))))
(define (call-rpc name . args)
  (set! last-events '())
  (with-handlers ([exn:fail? (lambda (e) (values #f (exn-message e)))])
    (define handler (hash-ref handlers name (lambda () (error 'contract "unknown RPC ~a" name))))
    (unless (procedure-arity-includes? handler (length args))
      (error 'contract "expected ~a argument(s)" (procedure-arity handler)))
    (define actual
      (case name
        [(update_task)
         (define fields (car args))
         (list (apply dto:Task (list-set fields 11 (map (lambda (s) (apply dto:Subtask s)) (list-ref fields 11)))))]
        [(update_list) (list (apply dto:TodoList (car args)))]
        [else args]))
    (values (project (apply handler actual)) #f)))
(check-equal? (hash-count handlers) 29)
(define date-shape #px"^\\d{4}-\\d{2}-\\d{2}$")

(dynamic-wind
 void
 (lambda ()
   ;; ---- RPCs that work with no database open ----------------------------

   (define-values (default-db _db-err) (call-rpc 'default_database))
   (check-true (string-prefix? default-db (path->string root))
               "default_database resolves under the taskly home")

   ;; app_info (#157 About): record crosses the wire with its five fields in
   ;; order and both paths land under the throwaway home.
   (define-values (info _info-err) (call-rpc 'app_info))
   (check-pred list? info)
   (check-equal? (length info) 5)
   (check-equal? (car info) app-version)
   (check-not-false (member (cadr info) '("windows" "macos" "linux")))
   (check-true (string-prefix? (list-ref info 3) (path->string root))
               "app_info database path resolves under the taskly home")
   (check-true (string-prefix? (list-ref info 4) (path->string root))
               "app_info config path resolves under the taskly home")

   ;; parse_due: pure date stays a date; relative days resolve to a date;
   ;; garbage raises the validation error as an error frame.
   (define-values (due-fixed _df-err) (call-rpc 'parse_due "2099-01-01"))
   (check-equal? due-fixed "2099-01-01")
   (define-values (due-rel _dr-err) (call-rpc 'parse_due "tomorrow"))
   (check-true (regexp-match? date-shape due-rel))
   (define-values (_pd-val pd-err) (call-rpc 'parse_due "not a date at all"))
   (check-true (and (string? pd-err) (string-contains? pd-err "Cannot parse"))
               "unparseable expressions surface the validation error")

   ;; parse_quick_add: the trailing @time command splits off and parses;
   ;; plain text round-trips with both optionals empty ((void) on the wire).
   (define-values (qa-plain _qp-err) (call-rpc 'parse_quick_add "plain task"))
   (check-equal? qa-plain (list "plain task" (void) (void)))
   (define-values (qa-due _qd-err) (call-rpc 'parse_quick_add "pay rent @10am"))
   (check-equal? (list-ref qa-due 0) "pay rent")
   (check-true (regexp-match? date-shape (list-ref qa-due 1)))
   (check-equal? (list-ref qa-due 2) "10:00")

   ;; Error shape before open: require-service fails as an error frame, not
   ;; a crash and not an empty success.
   (define-values (_pre-open pre-open-err)
     (call-rpc 'search_tasks "anything"))
   (check-true (and (string? pre-open-err)
                    (string-contains? pre-open-err "database is not open")))

   ;; ---- open + the data plane -------------------------------------------

   ;; §2a: opening refuses a missing file instead of silently creating a
   ;; replacement — the startup gate's recovery flow depends on it.
   (define-values (_absent _ab-err) (call-rpc 'open_database "never-created.db"))
   (check-true (and (string? _ab-err)
                    (string-contains? _ab-err "database file not found"))
               "a missing file is refused, not created")
   ;; The gate's create flow: exclusive create at <folder>/taskly.sqlite,
   ;; recorded with the entered display name.
   (define db-path (path->string (build-path root "taskly.sqlite")))
   (define-values (snap0 create-err) (call-rpc 'create_database (path->string root) "Wire Home"))
   (check-false create-err)
   ;; Snapshot wire shape: [counts lists tasks], counts [today planned all
   ;; completed] (all counts incomplete tasks), lists [id name icon color
   ;; pending-count], tasks [id list-id list-name text completed due-date
   ;; due-time notes created-at priority tags subtasks url].
   (check-equal? (length snap0) 3)
   (check-equal? (list-ref snap0 0) (list 0 0 0 0))
   (check-equal? (list-ref snap0 1)
                 (list (list 1 "工作" "📋" -16745729 0)))
   (check-equal? (list-ref snap0 2) '())
   ;; A second create over the same target is rejected before writing.
   (define-values (_dup _dup-err) (call-rpc 'create_database (path->string root) "Again"))
   (check-true (and (string? _dup-err) (string-contains? _dup-err "already exists")))

   (define-values (task-a-wire _add-a-err)
     (call-rpc 'add_task "write wire test" (void) (void) (void) (void)))
   (check-false _add-a-err)
   (check-equal? (length task-a-wire) 13)
   (check-equal? (list-ref task-a-wire 0) 1)
   (check-equal? (list-ref task-a-wire 1) 1)
   (check-equal? (list-ref task-a-wire 2) "工作")
   (check-equal? (list-ref task-a-wire 3) "write wire test")
   (check-equal? (list-ref task-a-wire 4) #f)
   (check-equal? (list-ref task-a-wire 5) (void))
   (check-equal? (list-ref task-a-wire 7) (void))
   (check-true (string? (list-ref task-a-wire 8)) "created-at travels")
   (check-equal? (list-ref task-a-wire 9) 0)
   (check-equal? (list-ref task-a-wire 10) '())
   (check-equal? (list-ref task-a-wire 11) '())
   (check-equal? (list-ref task-a-wire 12) (void))
   ;; Every mutation publishes the changed event with a wire snapshot.
   (check-equal? (length last-events) 1)
   (check-equal? (car (car last-events)) "changed")
   (check-equal? (length (cadr (car last-events))) 3)

   (define-values (task-b-wire _add-b-err)
     (call-rpc 'add_task "with due" (void) "2099-01-01" "09:30" "some notes"))
   (check-false _add-b-err)
   (check-equal? task-b-wire
                 (list 2 1 "工作" "with due" #f "2099-01-01" "09:30"
                       "some notes" (list-ref task-b-wire 8)
                       0 '() '() (void)))

   (define-values (snap-all _ls-err) (call-rpc 'load_snapshot "all" (void) #f))
   (check-equal? (list-ref snap-all 0) (list 0 1 2 0)
                 "counts: today/planned/all/completed; planned counts dated rows")
   ;; all-view orders incomplete tasks newest first.
   (check-equal? (map (lambda (t) (list-ref t 0)) (list-ref snap-all 2))
                 (list 2 1))

   (define-values (_bv-val bad-view-err)
     (call-rpc 'load_snapshot "bogus" (void) #f))
   (check-true (and (string? bad-view-err)
                    (string-contains? bad-view-err "Unknown task view")))

   (define-values (snap-planned _lp-err)
     (call-rpc 'load_snapshot "planned" (void) #f))
   (check-equal? (map (lambda (t) (list-ref t 0)) (list-ref snap-planned 2))
                 (list 2)
                 "planned view keeps only dated tasks")

   ;; update_task takes a record back over the wire (wire->typed decode)
   ;; and returns the freshly persisted row.
   (define modified (list-set task-b-wire 3 "edited over the wire"))
   (define-values (upd-wire _ut-err) (call-rpc 'update_task modified))
   (check-false _ut-err)
   (check-equal? (list-ref upd-wire 3) "edited over the wire")
   (check-equal? (list-ref upd-wire 5) "2099-01-01")
   (check-equal? (list-ref upd-wire 7) "some notes")

   ;; v5 detail fields travel over the wire (priority, tags, subtask
   ;; [text done] pairs, url) and validation rejects out-of-range values.
   (define wire-subtasks (list (list "buy milk" #f) (list "call back" #t)))
   (define detailed
     (list-set (list-set (list-set (list-set task-b-wire 9 2)
                                   10 (list "work" " week "))
                         11 wire-subtasks)
               12 "https://example.com/okr"))
   (define-values (detailed-wire _ud-err) (call-rpc 'update_task detailed))
   (check-false _ud-err)
   (check-equal? (list-ref detailed-wire 9) 2)
   (check-equal? (list-ref detailed-wire 10) (list "work" "week"))
   (check-equal? (list-ref detailed-wire 11) wire-subtasks)
   (check-equal? (list-ref detailed-wire 12) "https://example.com/okr")
   (define-values (_bp-val bad-prio-err)
     (call-rpc 'update_task (list-set task-b-wire 9 7)))
   (check-true (and (string? bad-prio-err)
                    (string-contains? bad-prio-err "Priority must be an integer from 0 to 3.")))

   (define-values (renamed-wire _rt-err)
     (call-rpc 'update_task_text 2 "renamed over wire"))
   (check-equal? (list-ref renamed-wire 3) "renamed over wire")

   (define-values (done-wire _sc-err) (call-rpc 'set_completed 2 #t))
   (check-equal? (list-ref done-wire 4) #t)
   (define-values (snap-after-done _sa-err)
     (call-rpc 'load_snapshot "all" (void) #f))
   (check-equal? (list-ref snap-after-done 0) (list 0 0 1 1))
   (define-values (snap-completed _lc-err)
     (call-rpc 'load_snapshot "completed" (void) #f))
   (check-equal? (map (lambda (t) (list-ref t 0)) (list-ref snap-completed 2))
                 (list 2))
   (define-values (snap-open _lo-err)
     (call-rpc 'load_snapshot "all" (void) #t))
   (check-equal? (length (list-ref snap-open 2)) 2
                 "show-completed surfaces both rows")

   (define-values (hits _sh-err) (call-rpc 'search_tasks "wire"))
   (check-equal? (sort (map (lambda (t) (list-ref t 0)) hits) <)
                 (list 1 2)
                 "search matches across completed and open rows")
   (define-values (misses _sm-err) (call-rpc 'search_tasks "zzz-none"))
   (check-equal? misses '())

   ;; ---- list CRUD --------------------------------------------------------

   (define-values (side-list _cl-err)
     (call-rpc 'create_list "side" (void) (void)))
   (check-equal? side-list (list 2 "side" "📋" -16745729 0)
                 "unset icon/color fall back to the defaults")

   (define-values (side-task _as-err)
     (call-rpc 'add_task "in second list" 2 (void) (void) (void)))
   (check-equal? (list-ref side-task 1) 2)
   (check-equal? (list-ref side-task 2) "side")

   (define-values (renamed-list _ul-err)
     (call-rpc 'update_list (list-set side-list 1 "side-two")))
   (check-equal? (list-ref renamed-list 1) "side-two")
   (check-equal? (list-ref renamed-list 4) 1 "pending-count re-reads the db")

   (define-values (snap-list2 _lf-err) (call-rpc 'load_snapshot "all" 2 #f))
   (check-equal? (map (lambda (t) (list-ref t 0)) (list-ref snap-list2 2))
                 (list 3))

   (define-values (del-true _dt1-err) (call-rpc 'delete_task 3))
   (check-equal? del-true #t)
   (define-values (del-false _dt2-err) (call-rpc 'delete_task 3))
   (check-equal? del-false #f "a second delete of the same row is #f")
   (define-values (del-list _dl-err) (call-rpc 'delete_list 2))
   (check-equal? del-list #t)
   (define-values (del-list-miss _dlm-err) (call-rpc 'delete_list 99))
   (check-equal? del-list-miss #f)

   ;; ---- reminder decisions + native handoff acknowledgement --------------

   (define-values (_reminder-task _ra-err)
     (call-rpc 'add_task "wire reminder" (void) "2000-01-01" "00:00" (void)))
   (check-false _ra-err)
   (define-values (decisions _rd-err) (call-rpc 'reminder_decisions #f))
   (check-false _rd-err)
   (check-equal? (length decisions) 1)
   ;; ReminderDecision wire shape: [token kind count optional-task].
   (define decision (car decisions))
   (check-equal? (length decision) 4)
   (check-true (string? (list-ref decision 0)))
   (check-equal? (take (cdr decision) 2) (list "task" 1))
   (check-equal? (list-ref (list-ref decision 3) 3) "wire reminder")
   (define token (list-ref decision 0))
   (define-values (attempted _ar1-err)
     (call-rpc 'acknowledge_reminder token "attempted"))
   (check-equal? attempted #t)
   (define-values (delivered _ar2-err)
     (call-rpc 'acknowledge_reminder token "delivered"))
   (check-equal? delivered #t)
   (define-values (no-duplicate _rd2-err) (call-rpc 'reminder_decisions #f))
   (check-equal? no-duplicate '())
   (define-values (_bad-phase bad-phase-err)
     (call-rpc 'acknowledge_reminder token "retry"))
   (check-true (and (string? bad-phase-err)
                    (string-contains? bad-phase-err "Unknown reminder phase")))

   ;; ---- settings ----------------------------------------------------------

   (define-values (settings0 _gs-err) (call-rpc 'get_settings))
   ;; Settings wire shape: [language theme close-to-tray
   ;; last-selected-list-id database-path database-name default-list-id];
   ;; fresh config defaults (create_database recorded "Wire Home").
   (check-equal? (length settings0) 7)
   (check-equal? (take settings0 4) (list "zh" "system" "1" 0))
   (check-true (string-prefix? (list-ref settings0 4) (path->string root)))
   (check-equal? (list-ref settings0 5) "Wire Home")
   (check-equal? (list-ref settings0 6) 0)

   (define-values (settings-dark _ss1-err)
     (call-rpc 'set_setting "theme" "dark"))
   (check-equal? (list-ref settings-dark 1) "dark")
   (define-values (_sv1 bad-value-err) (call-rpc 'set_setting "theme" "neon"))
   (check-true (and (string? bad-value-err)
                    (string-contains? bad-value-err "invalid value")))
   (define-values (_sk1 unknown-key-err)
     (call-rpc 'set_setting "no-such-key" "1"))
   (check-true (and (string? unknown-key-err)
                    (string-contains? unknown-key-err "unknown setting")))

   ;; Integer-as-string keys round-trip through the raw config: the update
   ;; throttle and the 新任务 default list (PRODUCT-SPEC §2a).
   (define-values (_ss2 _th-err)
     (call-rpc 'set_setting "last-update-check" "1728460800"))
   (check-false _th-err)
   (define-values (throttle _gt-err)
     (call-rpc 'get_setting "last-update-check"))
   (check-equal? throttle "1728460800")
   (define-values (_dflt _dflt-err) (call-rpc 'set_setting "default-list-id" "2"))
   (check-false _dflt-err)
   (check-equal? (list-ref settings-dark 6) 0)
   (define-values (settings-list _dl2-err) (call-rpc 'set_setting "default-list-id" "1"))
   (check-equal? (list-ref settings-list 6) 1)
   (define-values (_free _fq-err) (call-rpc 'set_setting "global-quick-add" "ctrl+alt+space"))
   (check-false _fq-err)
   (define-values (accel _gq-err) (call-rpc 'get_setting "global-quick-add"))
   (check-equal? accel "ctrl+alt+space")
   (define-values (unset _gu-err) (call-rpc 'get_setting "never-set"))
   (check-equal? unset "" "unset keys read as the empty string")

   ;; ---- update surface, pinned offline ------------------------------------

   (define-values (check-wire _cu-err) (call-rpc 'check_updates))
   (check-false _cu-err)
   ;; UpdateCheck wire shape: [status error current-version available-version
   ;; build published-at installer size-bytes]. The unreachable local feed
   ;; surfaces the honest error record instead of raising.
   (check-equal? (length check-wire) 8)
   (check-equal? (list-ref check-wire 0) "error")
   (check-true (string-contains? (list-ref check-wire 1) "127.0.0.1"))
   (check-equal? (list-ref check-wire 2) app-version)
   (check-equal? (list-ref check-wire 3) (void))

   (define-values (state0 _us1-err) (call-rpc 'update_state))
   ;; UpdateState wire shape: [phase percent message downloaded-path
   ;; available-version].
   (check-equal? (length state0) 5)
   (check-equal? (list-ref state0 0) "error")
   (check-true (string-contains? (list-ref state0 2) "127.0.0.1"))

   ;; No candidate yet: start_download fails into the state machine, and
   ;; Void travels as (void).
   (define-values (dl-void _sd-err) (call-rpc 'start_download))
   (check-true (void? dl-void))
   (define-values (state1 _us2-err) (call-rpc 'update_state))
   (check-true (string-contains? (list-ref state1 2) "no update"))

   ;; ---- database lifecycle: migrate + backup JSON (PRODUCT-SPEC §2a) ------

   ;; Wire shape reminders at this point: tasks 1 (open) + 2 (completed) +
   ;; 4 (overdue reminder), one list (工作).
   (define migrate-dir (build-path root "migrated"))
   (define-values (mig-snap _mig-err)
     (call-rpc 'migrate_database (path->string migrate-dir)))
   (check-false _mig-err)
   ;; The snapshot's default view carries the open tasks only (task 2 is
   ;; completed); the copy verification inside the RPC checks total counts.
   (check-equal? (length (list-ref mig-snap 2)) 2)
   (check-true (file-exists? (build-path migrate-dir "taskly.sqlite")))
   (check-true (file-exists? (build-path root "taskly.sqlite"))
               "the source file stays in place")
   (define-values (mig-settings _ms-err) (call-rpc 'get_settings))
   (check-true (string-prefix? (list-ref mig-settings 4)
                               (path->string migrate-dir))
               "the new location is recorded")
   ;; Occupied target and same-location targets are rejected before writing.
   (define-values (_mig-occupied occupied-err)
     (call-rpc 'migrate_database (path->string root)))
   (check-true (and (string? occupied-err)
                    (string-contains? occupied-err "target already exists")))
   (define-values (_mig-same same-err)
     (call-rpc 'migrate_database (path->string migrate-dir)))
   (check-true (and (string? same-err)
                    (string-contains? same-err "target equals the current location")))

   ;; Backup export → preview → restore round trip over the wire.
   (define backup-path (path->string (build-path root "backup.json")))
   (define-values (exported _ex-err) (call-rpc 'export_backup backup-path))
   (check-false _ex-err)
   (check-equal? exported 3)
   (define-values (preview _pv-err) (call-rpc 'preview_backup backup-path))
   (check-false _pv-err)
   ;; BackupPreview wire shape: [format version list-count task-count].
   (check-equal? preview (list "taskly-backup" 1 1 3))
   ;; Restore replaces the open database: wipe the tasks, restore, verify.
   (for ([id (in-list (list 1 2 4))])
     (call-rpc 'delete_task id))
   (define-values (restored _rs-err) (call-rpc 'restore_backup backup-path))
   (check-false _rs-err)
   (check-equal? (length (list-ref restored 2)) 2
                 "restore brings every open exported task back (view default)")
   (define-values (restored-preview _rp-err) (call-rpc 'preview_backup backup-path))
   (check-equal? restored-preview (list "taskly-backup" 1 1 3))
   (define-values (_bad-preview bad-preview-err)
     (call-rpc 'preview_backup (path->string (build-path root "never.db"))))
   (check-true (and (string? bad-preview-err)
                    (string-contains? bad-preview-err "backup file not found")))

   ;; ---- close + dispatch-level errors --------------------------------------

   (define-values (close-void _cd-err) (call-rpc 'close_database))
   (check-true (void? close-void))
   (define-values (_post-close post-close-err) (call-rpc 'load_snapshot "all" (void) #f))
   (check-true (and (string? post-close-err)
                    (string-contains? post-close-err "database is not open")))

   (define-values (_unk unknown-rpc-err) (call-rpc 'no_such_rpc "x"))
   (check-true (and (string? unknown-rpc-err)
                    (string-contains? unknown-rpc-err "unknown RPC")))
   (define-values (_arity arity-err) (call-rpc 'delete_task))
   (check-true (and (string? arity-err)
                    (string-contains? arity-err "expected 1 argument")))
   (set-change-handler! #f))
 (lambda ()
   (close_database)
   (delete-directory/files root)))
