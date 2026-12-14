#lang racket/base
(require rackunit
         "../taskly/sync-task-revisions.rkt"
         "../taskly/errors.rkt")

(define (id n) (string-append (make-string (- 32 (string-length (number->string n 16))) #\0)
                              (number->string n 16)))
(define workspace (id 1))
(define task (id 2))
(define other (id 3))
(define mac (id 4))
(define phone (id 5))
(define (op n device parents value #:task [t task] #:workspace [w workspace])
  (hasheq 'version 1 'workspace w 'task t 'operation (id n) 'device device
          'parents (map id parents) 'value value))
(define original (op 10 mac '() (hasheq 'title "First")))
(define edit-a (op 11 mac '(10) (hasheq 'title "Computer edit")))
(define edit-b (op 12 phone '(10) (hasheq 'title "Phone edit")))
(define deletion (op 13 phone '(10) 'null))
(define resolution (op 14 mac '(11 12) (hasheq 'title "Both edits reviewed")))
(define second (op 15 phone '() (hasheq 'title "Independent task") #:task other))
(define (merge ops) (reconcile-task-revisions workspace ops))
(define (first-task result) (car (hash-ref result 'tasks)))
(define (status result) (hash-ref (first-task result) 'status))
(define (heads result) (hash-ref (first-task result) 'heads))

(check-equal? (merge '()) (hasheq 'tasks '() 'pending '()))
(check-equal? (status (merge (list original))) "active")
(check-equal? (heads (merge (list edit-a original original edit-a))) (list edit-a))
(define conflict (merge (list original edit-a edit-b)))
(check-equal? (status conflict) "conflict")
(check-equal? (heads conflict) (list edit-a edit-b))
(check-equal? (merge (list edit-b edit-a original edit-b)) conflict)
(check-equal? (status (merge (list deletion original))) "deleted")
(check-equal? (heads (merge (list deletion original))) (list deletion))
(check-equal? (status (merge (list deletion original edit-a))) "conflict")
(check-equal? (heads (merge (list deletion original edit-a))) (list edit-a deletion))
(check-equal? (heads (merge (list resolution edit-b original edit-a))) (list resolution))
;; Resolution cannot erase a concurrent head it did not observe.
(check-equal? (heads (merge (list resolution deletion edit-b edit-a original)))
              (list deletion resolution))
;; Out-of-order arrival: only causally complete revisions become heads.
(check-equal? (merge (list edit-a resolution))
              (hasheq 'tasks '() 'pending (list edit-a resolution)))
(define partial (merge (list original resolution edit-a)))
(check-equal? (heads partial) (list edit-a))
(check-equal? (hash-ref partial 'pending) (list resolution))
(check-equal? (length (hash-ref (merge (list second original)) 'tasks)) 2)
(check-exn exn:fail:taskly?
           (lambda () (merge (list original (hash-set original 'value (hasheq 'title "Collision"))))))
(check-exn exn:fail:taskly?
           (lambda () (merge (list (op 20 mac '() 'null #:workspace other)))))
(check-exn exn:fail:taskly?
           (lambda () (merge (list second (op 21 mac '(15) 'null)))))
(check-exn exn:fail:taskly? (lambda () (merge (list (op 22 mac '(22) 'null)))))
(check-exn exn:fail:taskly?
           (lambda () (merge (list (op 23 mac '(24) 'null) (op 24 phone '(23) 'null)))))
;; Missing ancestry cannot hide a cycle among known revisions.
(check-exn exn:fail:taskly?
           (lambda () (merge (list (op 25 mac '(24 26) 'null) (op 26 phone '(25) 'null)))))
(check-exn exn:fail:taskly? (lambda () (merge (list (op 27 mac '(12 10) 'null)))))
(check-exn exn:fail:taskly? (lambda () (merge (list (op 28 mac '(10 10) 'null)))))
(check-exn exn:fail:taskly? (lambda () (merge (list (op 29 mac '() "not a record")))))
(check-exn exn:fail:taskly? (lambda () (merge (list (hash-remove original 'value)))))
