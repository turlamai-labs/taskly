#lang racket/base

(require rackunit
         racket/file
         "../taskly/clock.rkt"
         "../taskly/config.rkt"
         "../taskly/model.rkt"
         "../taskly/paths.rkt"
         "../taskly/dto.rkt"
         "../taskly/service.rkt")

(define temp-root (make-temporary-file "taskly-dto-~a" 'directory))

(dynamic-wind
 void
 (lambda ()
   (parameterize ([current-taskly-home temp-root])

     ;; AppInfo (#157 About): five positional fields, read back by name.
     (define info (AppInfo "0.0.0-test" "windows" "x64" "db.sqlite3" "config.ini"))
     (check-equal? (record-ref info 'version) "0.0.0-test")
     (check-equal? (record-ref info 'platform) "windows")
     (check-equal? (record-ref info 'architecture) "x64")
     (check-equal? (record-ref info 'database-path) "db.sqlite3")
     (check-equal? (record-ref info 'config-path) "config.ini")

     ;; The Settings record grew the 数据-group fields (§2a): display name
     ;; and quick-add default list resolve from the persisted config.
     (define lifecycle-config (read-config))
     (hash-set! lifecycle-config "last-db-name" "Screened Name")
     (hash-set! lifecycle-config "default-list-id" "2")
     (write-config! lifecycle-config)
     (define settings-dto (settings->dto))
     (check-equal? (record-ref settings-dto 'database-name) "Screened Name")
     (check-equal? (record-ref settings-dto 'default-list-id) 2)
     (check-equal? (record-ref settings-dto 'database-path)
                   (path->string (default-database-path)))

     (define service (open-taskly-service (build-path temp-root "schema.db")))
     (define created (service-add-task! service "typed task" #:due-date "2026-09-20"))
     (define dto (task->dto created))
     (check-equal? (record-ref dto 'id) (task-item-id created))
     (check-equal? (record-ref dto 'text) "typed task")
     (check-equal? (record-ref dto 'due-date) "2026-09-20")
     (check-true (void? (record-ref dto 'due-time)))

     (define restored-task (dto->task dto))
     (check-equal? (task-item-id restored-task) (task-item-id created))
     (check-equal? (task-item-list-id restored-task) (task-item-list-id created))
     (check-equal? (task-item-text restored-task) (task-item-text created))
     (check-equal? (task-item-due-date restored-task) "2026-09-20")
     (check-false (task-item-due-time restored-task))
     (check-equal? (record-ref dto 'priority) 0)
     (check-equal? (record-ref dto 'tags) (list))
     (check-equal? (record-ref dto 'subtasks) (list))

     ;; v5 detail fields survive the record round trip.
     (define detailed
       (service-update-task!
        service
        (struct-copy task-item created
                     [priority 2]
                     [tags (list "work" "week")]
                     [subtasks (list (subtask "step one" #t)
                                     (subtask "step two" #f))]
                     [url "https://example.com/okr"])))
     (define detailed-dto (task->dto detailed))
     (check-equal? (record-ref detailed-dto 'priority) 2)
     (check-equal? (record-ref detailed-dto 'tags) (list "work" "week"))
     (check-equal? (map (lambda (s) (list (record-ref s 'text) (record-ref s 'done)))
                        (record-ref detailed-dto 'subtasks))
                   (list (list "step one" #t) (list "step two" #f)))
     (check-equal? (record-ref detailed-dto 'url) "https://example.com/okr")
     (define restored-detailed (dto->task detailed-dto))
     (check-equal? (task-item-priority restored-detailed) 2)
     (check-equal? (task-item-tags restored-detailed) (list "work" "week"))
     (check-equal? (task-item-subtasks restored-detailed)
                   (list (subtask "step one" #t) (subtask "step two" #f)))
     (check-equal? (task-item-url restored-detailed) "https://example.com/okr")

     (define first-list (car (service-lists service)))
     (define list-dto (list->dto first-list))
     (define restored-list (dto->list list-dto))
     (check-equal? (todo-list-id restored-list) (todo-list-id first-list))
     (check-equal? (todo-list-name restored-list) (todo-list-name first-list))
     (check-equal? (todo-list-icon restored-list) (todo-list-icon first-list))
     (check-equal? (todo-list-color restored-list) (todo-list-color first-list))

     (define snapshot (snapshot->dto service))
     (define counts (record-ref snapshot 'counts))
     (check-equal? (record-ref counts 'all) 1)
     (check-equal? (length (record-ref snapshot 'lists)) 1)
     (check-equal? (length (record-ref snapshot 'tasks)) 1)

     (define decisions
       (service-reminder-decisions!
        service #f #:now-date "2026-09-20" #:now-time "00:00"))
     (define reminder-dto (reminder-decision->dto (car decisions)))
     (check-equal? (record-ref reminder-dto 'kind) "task")
     (check-equal? (record-ref reminder-dto 'count) 1)
     (check-equal? (record-ref (record-ref reminder-dto 'task) 'text)
                   "typed task")

     (close-taskly-service service)))
 (lambda ()
   (delete-directory/files temp-root)))
