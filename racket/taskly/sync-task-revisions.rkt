#lang racket/base

;; First host-neutral sync slice (#213): reconcile immutable logical task
;; revisions. No filesystem, networking, SQLite, wall-clock or device-order
;; dependency. This is not yet a persistent log or a V6 mutation adapter.
(require json racket/list "errors.rkt")
(provide reconcile-task-revisions sync-id?)

(define (bad message) (raise-taskly 'validation 2 message))
(define (sync-id? x)
  (and (string? x) (= (string-length x) 32)
       (regexp-match? #px"^[0-9a-f]{32}$" x)))
(define (id-of op) (hash-ref op 'operation))
(define (task-of op) (hash-ref op 'task))
(define (parents-of op) (hash-ref op 'parents))

(define (validate! workspace op)
  (unless (and (hash? op) (= (hash-count op) 7)
               (equal? (hash-ref op 'version #f) 1)
               (equal? (hash-ref op 'workspace #f) workspace)
               (sync-id? (hash-ref op 'task #f))
               (sync-id? (hash-ref op 'operation #f))
               (sync-id? (hash-ref op 'device #f))
               (list? (hash-ref op 'parents #f))
               (andmap sync-id? (hash-ref op 'parents))
               (equal? (hash-ref op 'parents)
                       (sort (remove-duplicates (hash-ref op 'parents)) string<?))
               (not (member (id-of op) (parents-of op)))
               (hash-has-key? op 'value)
               ;; null is a retained tombstone; a JSON object is a full
               ;; logical task revision. Business validation belongs to the
               ;; future V6 adapter, not this transport-independent reducer.
               (or (eq? (hash-ref op 'value) 'null)
                   (and (hash? (hash-ref op 'value))
                        (jsexpr? (hash-ref op 'value)))))
    (bad "Invalid task synchronization revision.")))

;; Given a finite revision set from ONE workspace, return all currently
;; causally complete heads per task and all incomplete revisions. Missing
;; parents never become implicit roots. Replays are idempotent; two payloads
;; under the same operation ID are corruption. Multiple heads are explicit
;; conflicts, including delete/edit. A resolution is simply another revision
;; referencing every resolved head; any unreferenced concurrent head survives.
(define (reconcile-task-revisions workspace operations)
  (unless (and (sync-id? workspace) (list? operations))
    (bad "Invalid synchronization workspace or revision list."))
  (define by-id (make-hash))
  (for ([op (in-list operations)])
    (validate! workspace op)
    (define id (id-of op))
    (define existing (hash-ref by-id id #f))
    (when (and existing (not (equal? existing op)))
      (bad "Conflicting payload for synchronization operation ID."))
    (hash-set! by-id id op))
  (define ordered (sort (hash-values by-id) string<? #:key id-of))
  ;; Validate every known parent edge before resolving any revisions.
  (for* ([op (in-list ordered)] [parent (in-list (parents-of op))])
    (define target (hash-ref by-id parent #f))
    (when (and target (not (equal? (task-of op) (task-of target))))
      (bad "Synchronization parent belongs to a different task.")))
  (define marks (make-hash))
  (define (ready? id)
    (case (hash-ref marks id #f)
      [(ready) #t]
      [(pending) #f]
      [(visiting) (bad "Cyclic synchronization revision ancestry.")]
      [else
       (define op (hash-ref by-id id #f))
       (cond
         [(not op) #f]
         [else
          (hash-set! marks id 'visiting)
          ;; Visit ALL parents, even when one is missing, to reject a known
          ;; cycle rather than accidentally hiding it behind a missing edge.
          (define parents-ready (for/list ([p (in-list (parents-of op))]) (ready? p)))
          (define complete? (andmap values parents-ready))
          (hash-set! marks id (if complete? 'ready 'pending))
          complete?])]))
  (for ([op (in-list ordered)]) (ready? (id-of op)))
  (define ready (filter (lambda (op) (eq? (hash-ref marks (id-of op)) 'ready)) ordered))
  (define pending (filter (lambda (op) (eq? (hash-ref marks (id-of op)) 'pending)) ordered))
  (define superseded (make-hash))
  (for* ([op (in-list ready)] [parent (in-list (parents-of op))])
    (hash-set! superseded parent #t))
  (define grouped (make-hash))
  (for ([op (in-list ready)] #:unless (hash-has-key? superseded (id-of op)))
    (define task (task-of op))
    (hash-set! grouped task (cons op (hash-ref grouped task '()))))
  (define tasks
    (for/list ([task (in-list (sort (hash-keys grouped) string<?))])
      (define heads (sort (hash-ref grouped task) string<? #:key id-of))
      (hasheq 'task task
              'status (cond [(pair? (cdr heads)) "conflict"]
                            [(eq? (hash-ref (car heads) 'value) 'null) "deleted"]
                            [else "active"])
              'heads heads)))
  (hasheq 'tasks tasks 'pending pending))
