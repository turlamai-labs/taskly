#lang racket/base

(require racket/path
         "config.rkt"
         "model.rkt"
         "reminder.rkt"
         "service.rkt")

(provide (all-defined-out))

;; Framework-independent product DTOs.
(struct SmartCounts (today planned all completed) #:transparent)

(struct TodoList (id name icon color pending-count) #:transparent)

(struct Subtask (text done) #:transparent)

(struct Task (id list-id list-name text completed due-date due-time notes created-at priority tags subtasks url) #:transparent)

(struct Snapshot (counts lists tasks) #:transparent)

;; Host preferences resolved from config.ini. Strings are kept in the config
;; vocabulary ("zh"/"en", "system"/"light"/"dark", "0"/"1") so hosts never
;; re-parse the file or re-validate the values. `default-list-id` feeds the
;; 新任务 default-list picker (0 = unset → first list); `database-name` is
;; the display name for the sidebar identity and the 数据 group.
(struct Settings (language theme close-to-tray last-selected-list-id database-path database-name default-list-id) #:transparent)

;; Canonical quick-add split (parse_quick_add): the cleaned text plus the
;; due date/time the trailing command expressed. Every host calls this
;; instead of keeping its own grammar — one quick-add language everywhere.
(struct QuickAddParse (text due-date due-time) #:transparent)

;; A shared-core reminder decision. `kind` is "task" or "summary"; task is
;; present only for the former. The opaque token is acknowledged by hosts as
;; emitted -> attempted -> delivered|failed.
(struct ReminderDecision (token kind count task) #:transparent)

;; Result of check_updates. status: "available" | "up-to-date" | "error";
;; the descriptive fields are only filled for "available".
(struct UpdateCheck (status error current-version available-version build published-at installer size-bytes) #:transparent)

;; Polled by the host while a download runs. phase: idle | checking |
;; downloading | downloaded | error.
(struct UpdateState (phase percent message downloaded-path available-version) #:transparent)

;; Result of app_info: release identity and data locations for the settings
;; 关于 group and its diagnostics block (#157). Platform and architecture
;; are the engine's release identity; the paths are the same strings the
;; 数据 group reports.
(struct AppInfo (version platform architecture database-path config-path) #:transparent)

;; Result of preview_backup: what restore_backup would replace, so the host
;; can show the counts inside its confirmation dialog before applying.
;; Validation failures raise instead of filling this record.
(struct BackupPreview (format version list-count task-count) #:transparent)

(define (nullable value)
  (if value value (void)))

(define (optional->false value)
  (if (void? value) #f value))

(define (subtask->dto item)
  (Subtask (subtask-text item) (subtask-done item)))

(define (dto->subtask dto)
  (subtask (record-ref dto 'text) (record-ref dto 'done)))

(define (task->dto task)
  (Task (task-item-id task)
        (task-item-list-id task)
        (nullable (task-item-list-name task))
        (task-item-text task)
        (task-item-completed task)
        (nullable (task-item-due-date task))
        (nullable (task-item-due-time task))
        (nullable (task-item-notes task))
        (task-item-created-at task)
        (or (task-item-priority task) 0)
        (or (task-item-tags task) (list))
        (map subtask->dto (or (task-item-subtasks task) (list)))
        (nullable (task-item-url task))))

(define (dto->task dto)
  (task-item (record-ref dto 'id)
             (record-ref dto 'list-id)
             (record-ref dto 'text)
             (optional->false (record-ref dto 'due-date))
             (optional->false (record-ref dto 'due-time))
             (record-ref dto 'completed)
             (record-ref dto 'created-at)
             (optional->false (record-ref dto 'notes))
             (optional->false (record-ref dto 'list-name))
             (record-ref dto 'priority)
             (record-ref dto 'tags)
             (map dto->subtask (record-ref dto 'subtasks))
             (optional->false (record-ref dto 'url))))

(define (list->dto item)
  (TodoList (todo-list-id item)
            (todo-list-name item)
            (nullable (todo-list-icon item))
            (nullable (todo-list-color item))
            (todo-list-pending-count item)))

(define (dto->list dto)
  (todo-list (record-ref dto 'id)
             (record-ref dto 'name)
             (optional->false (record-ref dto 'icon))
             (optional->false (record-ref dto 'color))
             (record-ref dto 'pending-count)))

(define (counts->dto counts)
  (SmartCounts (list-ref counts 0)
               (list-ref counts 1)
               (list-ref counts 2)
               (list-ref counts 3)))

(define (settings->dto)
  (define config (read-config))
  (Settings
   (config-language config)
   (config-theme config)
   (config-close-to-tray config)
   (config-last-selected-list-id config)
   (path->string (resolve-database-path #f config))
   (config-last-db-name config)
   (config-default-list-id config)))

(define (reminder-decision->dto decision)
  (ReminderDecision
   (reminder-decision-token decision)
   (reminder-decision-kind decision)
   (reminder-decision-count decision)
   (nullable (and (reminder-decision-task decision)
                  (task->dto (reminder-decision-task decision))))))

(define (snapshot->dto service #:view [view 'all] #:list-id [list-id #f]
                       #:show-completed [show-completed #f])
  (Snapshot
   (counts->dto (service-counts service))
   (map list->dto (service-lists service))
   (map task->dto
        (service-tasks service
                       #:view view
                       #:list-id list-id
                       #:show-completed show-completed))))

;; Field access for the remaining schema-driven JSON boundary.
(define (record-ref value field)
  (cond
    [(AppInfo? value)
     (case field
       [(version) (AppInfo-version value)]
       [(platform) (AppInfo-platform value)]
       [(architecture) (AppInfo-architecture value)]
       [(database-path) (AppInfo-database-path value)]
       [(config-path) (AppInfo-config-path value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(BackupPreview? value)
     (case field
       [(format) (BackupPreview-format value)]
       [(version) (BackupPreview-version value)]
       [(list-count) (BackupPreview-list-count value)]
       [(task-count) (BackupPreview-task-count value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(QuickAddParse? value)
     (case field
       [(text) (QuickAddParse-text value)]
       [(due-date) (QuickAddParse-due-date value)]
       [(due-time) (QuickAddParse-due-time value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(ReminderDecision? value)
     (case field
       [(token) (ReminderDecision-token value)]
       [(kind) (ReminderDecision-kind value)]
       [(count) (ReminderDecision-count value)]
       [(task) (ReminderDecision-task value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(Settings? value)
     (case field
       [(language) (Settings-language value)]
       [(theme) (Settings-theme value)]
       [(close-to-tray) (Settings-close-to-tray value)]
       [(last-selected-list-id) (Settings-last-selected-list-id value)]
       [(database-path) (Settings-database-path value)]
       [(database-name) (Settings-database-name value)]
       [(default-list-id) (Settings-default-list-id value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(SmartCounts? value)
     (case field
       [(today) (SmartCounts-today value)]
       [(planned) (SmartCounts-planned value)]
       [(all) (SmartCounts-all value)]
       [(completed) (SmartCounts-completed value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(Snapshot? value)
     (case field
       [(counts) (Snapshot-counts value)]
       [(lists) (Snapshot-lists value)]
       [(tasks) (Snapshot-tasks value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(Subtask? value)
     (case field
       [(text) (Subtask-text value)]
       [(done) (Subtask-done value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(Task? value)
     (case field
       [(id) (Task-id value)]
       [(list-id) (Task-list-id value)]
       [(list-name) (Task-list-name value)]
       [(text) (Task-text value)]
       [(completed) (Task-completed value)]
       [(due-date) (Task-due-date value)]
       [(due-time) (Task-due-time value)]
       [(notes) (Task-notes value)]
       [(created-at) (Task-created-at value)]
       [(priority) (Task-priority value)]
       [(tags) (Task-tags value)]
       [(subtasks) (Task-subtasks value)]
       [(url) (Task-url value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(TodoList? value)
     (case field
       [(id) (TodoList-id value)]
       [(name) (TodoList-name value)]
       [(icon) (TodoList-icon value)]
       [(color) (TodoList-color value)]
       [(pending-count) (TodoList-pending-count value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(UpdateCheck? value)
     (case field
       [(status) (UpdateCheck-status value)]
       [(error) (UpdateCheck-error value)]
       [(current-version) (UpdateCheck-current-version value)]
       [(available-version) (UpdateCheck-available-version value)]
       [(build) (UpdateCheck-build value)]
       [(published-at) (UpdateCheck-published-at value)]
       [(installer) (UpdateCheck-installer value)]
       [(size-bytes) (UpdateCheck-size-bytes value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [(UpdateState? value)
     (case field
       [(phase) (UpdateState-phase value)]
       [(percent) (UpdateState-percent value)]
       [(message) (UpdateState-message value)]
       [(downloaded-path) (UpdateState-downloaded-path value)]
       [(available-version) (UpdateState-available-version value)]
       [else (error 'record-ref "unknown field ~a" field)])]
    [else (raise-argument-error 'record-ref "Taskly DTO" value)]))
