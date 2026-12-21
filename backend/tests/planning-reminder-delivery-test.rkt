#lang racket/base
(require rackunit "../planning-reminder-delivery.rkt")
(define (task token [title "Task"])
  (hasheq 'token token 'kind "task" 'count 1
          'task (hasheq 'id 1 'title title 'deadline "2026-12-10" 'dueTime "09:00")))
(define summary (hasheq 'token "summary" 'kind "summary" 'count 4 'task 'null))

(test-case "unbound, startup, ordinary poll and next generation"
  (define generation #f)
  (define calls '())
  (define decisions '())
  (define sent '())
  (define (request method args)
    (set! calls (append calls (list (list method args))))
    (cond
      [(equal? method "status")
       (if generation (hasheq 'enabled #t 'generation generation) (hasheq 'enabled #f))]
      [(equal? method "reminders")
       (begin0 decisions (set! decisions '()))]
      [else (hasheq 'ok #t)]))
  (define tick (make-planning-reminder-tick
                request
                (lambda (title body) (set! sent (cons (list title body) sent)) #t)
                (lambda () "en")))
  (check-equal? (tick) 'unbound)
  (set! generation 1)
  (set! decisions (list (task "a")))
  (check-equal? (tick) 'ok)
  (check-equal? sent '(("Task due" "Task\nDue: 2026-12-10 09:00")))
  (check-equal? (map car calls) '("status" "status" "reminders" "reminder-ack" "reminder-ack"))
  (check-equal? (cadr (list-ref calls 2))
                (hasheq 'generation 1 'payload (hasheq 'startup #t)))
  (check-equal? (hash-ref (hash-ref (cadr (list-ref calls 3)) 'payload) 'phase) "attempted")
  (check-equal? (hash-ref (hash-ref (cadr (list-ref calls 4)) 'payload) 'phase) "delivered")
  (set! calls '())
  (check-equal? (tick) 'ok)
  (check-equal? (hash-ref (hash-ref (cadr (cadr calls)) 'payload) 'startup) #f)
  (set! generation 2)
  (set! decisions (list summary))
  (set! calls '())
  (check-equal? (tick) 'ok)
  (check-equal? (car sent) '("Task due" "4 tasks overdue"))
  (check-equal? (cadr (cadr calls)) (hasheq 'generation 2 'payload (hasheq 'startup #t))))

(test-case "native failure disables process delivery, acknowledges remaining batch"
  (define phases '())
  (define sends 0)
  (define polls 0)
  (define (request method args)
    (cond
      [(equal? method "status") (hasheq 'enabled #t 'generation 1)]
      [(equal? method "reminders") (set! polls (add1 polls)) (list (task "a") (task "b"))]
      [else
       (define payload (hash-ref args 'payload))
       (set! phases (append phases (list (list (hash-ref payload 'token) (hash-ref payload 'phase)))))
       (hasheq 'ok #t)]))
  (define tick (make-planning-reminder-tick request
                                          (lambda (_title _body) (set! sends (add1 sends)) #f)
                                          (lambda () "zh")))
  (check-equal? (tick) 'disabled)
  (check-equal? (tick) 'disabled)
  (check-equal? sends 1)
  (check-equal? polls 1)
  (check-equal? phases '(("a" "attempted") ("a" "failed") ("b" "failed"))))

(test-case "stale token prevents notification and the rest of its batch"
  (define sends 0)
  (define acks 0)
  (define (request method args)
    (cond [(equal? method "status") (hasheq 'enabled #t 'generation 1)]
          [(equal? method "reminders") (list (task "a") (task "b"))]
          [else (set! acks (add1 acks)) (hasheq 'ok #f)]))
  (define tick (make-planning-reminder-tick request
                                          (lambda (_title _body) (set! sends (add1 sends)) #t)
                                          (lambda () "en")))
  (check-equal? (tick) 'stale)
  (check-equal? sends 0)
  (check-equal? acks 1))

(test-case "throwing transport is treated as failed, never retried"
  (define phases '())
  (define (request method args)
    (cond [(equal? method "status") (hasheq 'enabled #t 'generation 1)]
          [(equal? method "reminders") (list (task "a"))]
          [else
           (set! phases (cons (hash-ref (hash-ref args 'payload) 'phase) phases))
           (hasheq 'ok #t)]))
  (define tick (make-planning-reminder-tick request
                                          (lambda (_title _body) (error 'notify "unavailable"))
                                          (lambda () "en")))
  (check-equal? (tick) 'disabled)
  (check-equal? (tick) 'disabled)
  (check-equal? (reverse phases) '("attempted" "failed")))
