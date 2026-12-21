#lang racket/base
;; Thin host orchestration; eligibility, summary and de-duplication
;; remain exclusively in the generation-bound Racket planning session.
(require racket/string)
(provide make-planning-reminder-tick)

(define (make-planning-reminder-tick request deliver language)
  ;; The caller owns one serialized timer for the whole product process.
  (define last-generation #f)
  (define disabled? #f)
  (define (call generation method payload)
    (request method (hasheq 'generation generation 'payload payload)))
  (define (ack generation token phase)
    (eq? (hash-ref (call generation "reminder-ack"
                         (hasheq 'token token 'phase phase))
                   'ok #f)
         #t))
  (define (message decision)
    (define zh? (equal? (language) "zh"))
    (define title (if zh? "任务到期" "Task due"))
    (if (equal? (hash-ref decision 'kind) "summary")
        (values title (if zh?
                          (format "~a 项任务已逾期" (hash-ref decision 'count))
                          (format "~a tasks overdue" (hash-ref decision 'count))))
        (let* ([task (hash-ref decision 'task)]
               [time (hash-ref task 'dueTime 'null)]
               [when-due (string-append (hash-ref task 'deadline)
                                        (if (string? time) (string-append " " time) ""))])
          (values title
                  (string-append (hash-ref task 'title) "\n"
                                 (if zh? "到期：" "Due: ") when-due)))))
  (define (send-batch generation decisions)
    (let loop ([remaining decisions])
      (cond
        [(null? remaining) (if disabled? 'disabled 'ok)]
        [else
         (define decision (car remaining))
         (define token (hash-ref decision 'token))
         (cond
           [disabled?
            ;; Already emitted, but no transport attempt is permitted.
            (if (ack generation token "failed") (loop (cdr remaining)) 'stale)]
           [(not (ack generation token "attempted")) 'stale]
           [else
            (define delivered?
              (with-handlers ([exn:fail? (lambda (_) #f)])
                (define-values (title body) (message decision))
                (eq? (deliver title body) #t)))
            (unless delivered? (set! disabled? #t))
            (if (ack generation token (if delivered? "delivered" "failed"))
                (loop (cdr remaining))
                'stale)])])))
  (lambda ()
    (cond
      [disabled? 'disabled]
      [else
       (define status (request "status" (hasheq)))
       (if (not (eq? (hash-ref status 'enabled #f) #t))
           (begin (set! last-generation #f) 'unbound)
           (let* ([generation (hash-ref status 'generation)]
                  [startup? (not (equal? generation last-generation))]
                  [decisions (call generation "reminders" (hasheq 'startup startup?))])
             (set! last-generation generation)
             (send-batch generation decisions)))])))
