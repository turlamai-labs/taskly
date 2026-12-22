#lang racket/base
(require rackunit racket/file db
         "../taskly/sync-journal.rkt" "../taskly/errors.rkt")
(define (id n)
  (define hex (number->string n 16))
  (string-append (make-string (- 32 (string-length hex)) #\0) hex))
(define workspace (id 1))
(define mac (id 2))
(define phone (id 3))
(define task (id 4))
(define (op n device parents value)
  (hasheq 'version 1 'kind "task" 'workspace workspace 'device device 'entity task
          'operation (id n) 'parents (map id parents) 'value value))
(define origin (op 10 mac '() (hasheq 'title "Inbox")))
(define a (op 11 mac '(10) (hasheq 'title "Computer edit")))
(define b (op 12 phone '(10) (hasheq 'title "Phone edit")))
(define resolved (op 13 mac '(11 12) (hasheq 'title "Resolved")))
(define deleted (op 14 phone '(13) 'null))
(define root (make-temporary-file "taskly-sync-journal-~a" 'directory))
(define path-a (build-path root "a.sqlite"))
(define path-b (build-path root "b.sqlite"))
(define (with-journal path device proc)
  (define j (open-sync-journal path workspace device))
  (dynamic-wind void (lambda () (proc j)) (lambda () (close-sync-journal! j))))
(define (status j)
  (hash-ref (car (hash-ref (sync-journal-state j) 'entities)) 'status))
(dynamic-wind
 void
 (lambda ()
   (create-sync-journal! path-a workspace mac)
   (create-sync-journal! path-b workspace phone)
   (check-exn exn:fail:taskly? (lambda () (create-sync-journal! path-a workspace mac)))
   (check-exn exn:fail:taskly? (lambda () (open-sync-journal path-a workspace phone)))
   (check-exn exn:fail:taskly? (lambda () (open-sync-journal path-a (id 99) mac)))
   (check-exn exn:fail:taskly? (lambda () (open-sync-journal (build-path root "missing") workspace mac)))
   (define unrelated (build-path root "unrelated.sqlite"))
   (define conn (sqlite3-connect #:database unrelated #:mode 'create))
   (query-exec conn "CREATE TABLE keep (v INTEGER)")
   (disconnect conn)
   (define before (file->bytes unrelated))
   (check-exn exn:fail:taskly? (lambda () (open-sync-journal unrelated workspace mac)))
   (check-equal? (file->bytes unrelated) before)
   (with-journal
    path-a mac
    (lambda (j)
      (sync-journal-append! j origin)
      (sync-journal-append! j a)
      (check-equal? (sync-journal-outbox j) (list origin a))
      ;; A failed multi-ID ack must not remove an earlier valid ID.
      (check-exn exn:fail:taskly? (lambda () (sync-journal-ack! j (list (id 10) (id 99)))))
      (check-equal? (sync-journal-outbox j) (list origin a))))
   ;; Restart preserves both history and unacknowledged operations.
   (with-journal
    path-a mac
    (lambda (j)
      (check-equal? (sync-journal-outbox j) (list origin a))
      (sync-journal-ack! j (list (id 10)))
      (sync-journal-ack! j (list (id 10)))
      (sync-journal-append! j origin)
      (check-equal? (sync-journal-outbox j) (list a))
      (check-exn exn:fail:taskly?
                 (lambda () (sync-journal-append! j (op 20 mac '(99) 'null))))
      (check-equal? (sync-journal-outbox j) (list a))))
   (with-journal
    path-b phone
    (lambda (j)
      (sync-journal-import! j (list a))
      (check-equal? (sync-journal-state j) (hasheq 'entities '() 'pending (list a)))))
   (with-journal
    path-b phone
    (lambda (j)
      (check-equal? (hash-ref (sync-journal-state j) 'pending) (list a))
      (sync-journal-import! j (list origin origin))
      (sync-journal-append! j b)
      (check-equal? (status j) "conflict")
      (check-equal? (sync-journal-outbox j) (list b))
      ;; Known operation ID corruption must reject the entire batch.
      (define state-before (sync-journal-state j))
      (check-exn exn:fail:taskly?
                 (lambda () (sync-journal-import! j (list resolved (hash-set origin 'value (hasheq 'title "corrupt"))))))
      (check-equal? (sync-journal-state j) state-before)
      ;; Failure after insertion of an earlier valid revision rolls back.
      (check-exn exn:fail:taskly?
                 (lambda () (sync-journal-import! j (list resolved (op 30 phone '(13) 'null)))))
      (check-equal? (sync-journal-state j) state-before)
      (check-exn exn:fail:taskly? (lambda () (sync-journal-ack! j (list (id 10)))))))
   (with-journal
    path-a mac
    (lambda (j)
      (sync-journal-import! j (list b a))
      (check-equal? (status j) "conflict")
      (sync-journal-append! j resolved)
      (check-equal? (status j) "active")
      (sync-journal-ack! j (list (id 11) (id 13)))
      (check-equal? (sync-journal-outbox j) '())))
   (with-journal
    path-b phone
    (lambda (j)
      (sync-journal-import! j (list resolved))
      (check-equal? (status j) "active")
      (sync-journal-append! j deleted)
      (check-equal? (status j) "deleted")
      (sync-journal-ack! j (list (id 12)))
      (check-equal? (sync-journal-outbox j) (list deleted))))
   (with-journal
    path-a mac
    (lambda (j)
      (sync-journal-import! j (list deleted))
      (check-equal? (status j) "deleted")
      (with-journal path-b phone
        (lambda (other) (check-equal? (sync-journal-state j) (sync-journal-state other))))))
   (define j (open-sync-journal path-a workspace mac))
   (close-sync-journal! j)
   (close-sync-journal! j)
   (check-exn exn:fail:taskly? (lambda () (sync-journal-state j))))
 (lambda () (delete-directory/files root)))
