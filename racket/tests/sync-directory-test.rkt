#lang racket/base
(require rackunit racket/file json
         "../taskly/sync-directory.rkt" "../taskly/sync-journal.rkt"
         "../taskly/errors.rkt")
(define (id n)
  (define hex (number->string n 16))
  (string-append (make-string (- 32 (string-length hex)) #\0) hex))
(define workspace (id 1))
(define mac (id 2))
(define phone (id 3))
(define task (id 4))
(define (op n device parents value #:workspace [w workspace])
  (hasheq 'version 1 'kind "task" 'workspace w 'device device 'entity task
          'operation (id n) 'parents (map id parents) 'value value))
(define origin (op 10 mac '() (hasheq 'title "Inbox")))
(define a (op 11 mac '(10) (hasheq 'title "Computer edit")))
(define b (op 12 phone '(10) (hasheq 'title "Phone edit")))
(define resolved (op 13 mac '(11 12) (hasheq 'title "Reviewed both")))
(define deleted (op 14 phone '(13) 'null))
(define root (make-temporary-file "taskly-directory-test-~a" 'directory))
(define exchange (build-path root "exchange"))
(define path-a (build-path root "computer.sqlite"))
(define path-b (build-path root "phone.sqlite"))
(define (with-journal path device proc)
  (define j (open-sync-journal path workspace device))
  (dynamic-wind void (lambda () (proc j)) (lambda () (close-sync-journal! j))))
(define (status j) (hash-ref (car (hash-ref (sync-journal-state j) 'entities)) 'status))
(define (write-op path value)
  (call-with-output-file path (lambda (out) (write-json value out))))
(dynamic-wind
 void
 (lambda ()
   (make-directory exchange)
   (create-sync-journal! path-a workspace mac)
   (create-sync-journal! path-b workspace phone)
   (define dir (prepare-sync-directory! exchange workspace))
   (define (file n) (build-path dir (string-append (id n) ".json")))
   (check-exn exn:fail:taskly? (lambda () (prepare-sync-directory! exchange workspace)))
   (check-exn exn:fail:taskly? (lambda () (prepare-sync-directory! exchange "../bad")))
   (with-journal
    path-a mac
    (lambda (j)
      (sync-journal-append! j origin)
      (sync-journal-append! j a)
      (check-exn exn:fail:taskly?
                 (lambda () (sync-directory-publish! j (build-path root "missing"))))
      (check-equal? (sync-journal-outbox j) (list origin a))
      ;; Simulate a crash after publication but before acknowledgement:
      ;; exact file already exists, so retry must not replace it.
      (write-op (file 10) origin)
      (define original-bytes (file->bytes (file 10)))
      ;; Conflicting file cannot be replaced or acknowledged. Earlier
      ;; successful publication is retained; only a stays queued.
      (write-op (file 11) (hash-set a 'value (hasheq 'title "Collision")))
      (define collision (file->bytes (file 11)))
      (check-exn exn:fail:taskly? (lambda () (sync-directory-publish! j exchange)))
      (check-equal? (file->bytes (file 10)) original-bytes)
      (check-equal? (file->bytes (file 11)) collision)
      (check-equal? (sync-journal-outbox j) (list a))
      (delete-file (file 11))
      (check-equal? (sync-directory-publish! j exchange) 1)
      (check-equal? (sync-directory-publish! j exchange) 0)
      (check-equal? (sync-journal-outbox j) '())))
   ;; Simulate a provider delivering a child before its parent.
   (define held (build-path root "held.json"))
   (rename-file-or-directory (file 10) held)
   (make-directory (build-path dir ".taskly-sync-stage-interrupted"))
   (call-with-output-file (build-path dir "unrelated.txt") (lambda (out) (display "ignore" out)))
   (with-journal
    path-b phone
    (lambda (j)
      (check-equal? (sync-directory-receive! j exchange)
                    (hasheq 'entities '() 'pending (list a)))
      (check-equal? (sync-journal-outbox j) '())))
   (rename-file-or-directory held (file 10))
   (with-journal
    path-b phone
    (lambda (j)
      (check-equal? (hash-ref (sync-journal-state j) 'pending) (list a))
      (sync-directory-receive! j exchange)
      (check-equal? (status j) "active")
      (sync-journal-append! j b)
      (check-equal? (status j) "conflict")
      (check-equal? (sync-directory-publish! j exchange) 1)
      (check-equal? (sync-journal-outbox j) '())))
   (with-journal
    path-a mac
    (lambda (j)
      (sync-directory-receive! j exchange)
      (check-equal? (status j) "conflict")
      (sync-journal-append! j resolved)
      (check-equal? (sync-directory-publish! j exchange) 1)
      (check-equal? (status j) "active")))
   (with-journal
    path-b phone
    (lambda (j)
      (sync-directory-receive! j exchange)
      (check-equal? (status j) "active")
      (sync-journal-append! j deleted)
      (check-equal? (sync-directory-publish! j exchange) 1)
      (check-equal? (status j) "deleted")))
   (with-journal
    path-a mac
    (lambda (j)
      (define before (sync-journal-state j))
      ;; A valid new deletion is present, but a malformed canonical
      ;; file prevents the entire import; existing state remains intact.
      (call-with-output-file (file 20) (lambda (out) (display "{" out)))
      (check-exn exn:fail:taskly? (lambda () (sync-directory-receive! j exchange)))
      (check-equal? (sync-journal-state j) before)
      (delete-file (file 20))
      ;; Filename mismatch, wrong workspace, trailing JSON, oversized
      ;; file and directory masquerading as a revision are rejected.
      (write-op (file 20) origin)
      (check-exn exn:fail:taskly? (lambda () (sync-directory-receive! j exchange)))
      (delete-file (file 20))
      (write-op (file 20) (op 20 phone '(14) 'null #:workspace (id 99)))
      (check-exn exn:fail:taskly? (lambda () (sync-directory-receive! j exchange)))
      (delete-file (file 20))
      (call-with-output-file (file 20)
        (lambda (out) (write-json (op 20 phone '(14) 'null) out) (display " null" out)))
      (check-exn exn:fail:taskly? (lambda () (sync-directory-receive! j exchange)))
      (delete-file (file 20))
      (call-with-output-file (file 20)
        (lambda (out) (write-bytes (make-bytes (add1 (* 1024 1024)) 32) out))
        #:mode 'binary)
      (check-exn exn:fail:taskly? (lambda () (sync-directory-receive! j exchange)))
      (delete-file (file 20))
      (make-directory (file 20))
      (check-exn exn:fail:taskly? (lambda () (sync-directory-receive! j exchange)))
      (delete-directory (file 20))
      (check-equal? (sync-journal-state j) before)
      (sync-directory-receive! j exchange)
      (check-equal? (status j) "deleted")
      (check-equal? (sync-directory-receive! j exchange) (sync-journal-state j))
      (with-journal path-b phone
        (lambda (other) (check-equal? (sync-journal-state j) (sync-journal-state other))))))
   (check-equal? (sort (map path->string (directory-list dir)) string<?)
                 (sort (append (for/list ([n '(10 11 12 13 14)])
                                 (string-append (id n) ".json"))
                               '(".taskly-sync-stage-interrupted" "unrelated.txt"))
                       string<?)))
 (lambda () (delete-directory/files root)))
