#lang racket/base

;; First host-neutral sync slice (#213): reconcile immutable logical
;; entity revisions. An entity is a task or a project identified by a stable
;; random ID; the kind keeps the two ID spaces and their parents apart.
;; No filesystem, networking, SQLite, wall-clock or device-order
;; dependency. This is not yet a persistent log or a V6 mutation adapter.
(require json racket/list "errors.rkt")
(provide reconcile-revisions sync-id? sync-kind?)

(define kinds '("task" "project"))
(define (bad message) (raise-taskly 'validation 2 message))
(define (sync-id? x)
  (and (string? x) (= (string-length x) 32)
       (regexp-match? #px"^[0-9a-f]{32}$" x)))
(define (sync-kind? x) (and (member x kinds) #t))
(define (id-of op) (hash-ref op 'operation))
(define (entity-of op) (hash-ref op 'entity))
(define (kind-of op) (hash-ref op 'kind))
(define (parents-of op) (hash-ref op 'parents))

(define (validate! workspace op)
  (unless (and (hash? op) (= (hash-count op) 8)
               (equal? (hash-ref op 'version #f) 1)
               (sync-kind? (hash-ref op 'kind #f))
               (equal? (hash-ref op 'workspace #f) workspace)
               (sync-id? (hash-ref op 'entity #f))
               (sync-id? (hash-ref op 'operation #f))
               (sync-id? (hash-ref op 'device #f))
               (list? (hash-ref op 'parents #f))
               (andmap sync-id? (hash-ref op 'parents))
               (equal? (hash-ref op 'parents)
                       (sort (remove-duplicates (hash-ref op 'parents)) string<?))
               (not (member (id-of op) (parents-of op)))
               (hash-has-key? op 'value)
               ;; null is a retained tombstone; a JSON object is a full
               ;; logical entity revision. Business validation belongs to
               ;; the V6 adapter, not this transport-independent reducer.
               (or (eq? (hash-ref op 'value) 'null)
                   (and (hash? (hash-ref op 'value))
                        (jsexpr? (hash-ref op 'value)))))
    (bad "Invalid synchronization revision.")))

;; Given a finite revision set from ONE workspace, return all currently
;; causally complete heads per entity and all incomplete revisions.
;; Missing parents never become implicit roots. Replays are idempotent;
;; two payloads under the same operation ID are corruption. Multiple heads
;; are explicit conflicts, including delete/edit. A resolution is simply
;; another revision referencing every resolved head; any unreferenced
;; concurrent head survives. A parent always belongs to the same entity.
(define (reconcile-revisions workspace operations)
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
    (when (and target (not (and (equal? (kind-of op) (kind-of target))
                                (equal? (entity-of op) (entity-of target)))))
      (bad "Synchronization parent belongs to a different entity.")))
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
    (define key (cons (kind-of op) (entity-of op)))
    (hash-set! grouped key (cons op (hash-ref grouped key '()))))
  ;; Deterministic output: tasks first, then projects, each by entity ID.
  (define (key<? x y)
    (if (equal? (car x) (car y))
        (string<? (cdr x) (cdr y))
        (equal? (car x) "task")))
  (define entities
    (for/list ([key (in-list (sort (hash-keys grouped) key<?))])
      (define heads (sort (hash-ref grouped key) string<? #:key id-of))
      (hasheq 'kind (car key) 'entity (cdr key)
              'status (cond [(pair? (cdr heads)) "conflict"]
                            [(eq? (hash-ref (car heads) 'value) 'null) "deleted"]
                            [else "active"])
              'heads heads)))
  (hasheq 'entities entities 'pending pending))
