#lang racket/base

;; Host-neutral planning semantics. No database, clock, transport or UI
;; dependency: callers supply the local civil day. PRODUCT-SPEC §13.
(require racket/date racket/format racket/list racket/match
         "errors.rkt" "validation.rkt")
(provide (struct-out task-plan)
         validate-plan! civil-day? next-occurrence
         plan-in-view? plan-future-day daily-focus-toggle
         legacy-task-plan)

;; #f means absent. recurrence is 'none, 'daily, 'weekly or 'monthly.
;; Monthly anchor is independent of the clamped occurrence start.
(struct task-plan (schedule start deadline recurrence anchor) #:transparent)

(define (invalid message) (raise-taskly 'validation 2 message))
(define (pad n width) (~r n #:min-width width #:pad-string "0"))
(define (date-text y m d)
  (string-append (pad y 4) "-" (pad m 2) "-" (pad d 2)))
(define (leap? y)
  (and (zero? (modulo y 4))
       (or (not (zero? (modulo y 100))) (zero? (modulo y 400)))))
(define (month-days y m)
  (case m
    [(2) (if (leap? y) 29 28)]
    [(4 6 9 11) 30]
    [else 31]))
(define (parts s)
  (and (string? s)
       (match (regexp-match #px"^([0-9]{4})-([0-9]{2})-([0-9]{2})$" s)
         [(list _ y m d) (map string->number (list y m d))]
         [_ #f])))
(define (civil-day? s)
  (match (parts s)
    [(list y m d)
     (and (<= min-year y max-year) (<= 1 m 12)
          (<= 1 d (month-days y m)))]
    [_ #f]))
(define (check-day! s)
  (unless (civil-day? s) (invalid "Expected a valid civil date (1900–2100)."))
  s)
;; UTC is used only for arithmetic on date labels, never for interpreting
;; the user's local day. No DST arithmetic on local timestamps.
(define (day-seconds s)
  (match-define (list y m d) (parts (check-day! s)))
  (find-seconds 0 0 0 d m y #f))
(define (seconds-day s)
  (define d (seconds->date s #f))
  (check-day! (date-text (date-year d) (date-month d) (date-day d))))
(define (add-days s n) (seconds-day (+ (day-seconds s) (* n 86400))))
(define (before-or-equal? a b) (or (string<? a b) (string=? a b)))

(define (validate-plan! p)
  (match-define (task-plan schedule start deadline recurrence anchor) p)
  (unless (memq schedule '(inbox anytime someday dated)) (invalid "Unknown schedule."))
  (unless (memq recurrence '(none daily weekly monthly)) (invalid "Unknown recurrence."))
  (when start (check-day! start))
  (when deadline (check-day! deadline))
  (unless (eq? (eq? schedule 'dated) (and start #t))
    (invalid "Only dated tasks have a start date."))
  (when (and start deadline (string<? deadline start))
    (invalid "Deadline cannot precede start."))
  (when (and (memq schedule '(inbox someday))
             (or deadline (not (eq? recurrence 'none))))
    (invalid "Schedule the task before adding a deadline or recurrence."))
  (when (and (not (eq? recurrence 'none)) (not start))
    (invalid "Recurring tasks need a start date."))
  (when (if (eq? recurrence 'monthly)
            (not (and (exact-integer? anchor) (<= 1 anchor 31)))
            anchor)
    (invalid "Only monthly recurrence has an anchor day (1–31)."))
  p)

(define (plan-in-view? p view today)
  (validate-plan! p)
  (check-day! today)
  (match-define (task-plan schedule start deadline _ _) p)
  (case view
    [(inbox someday anytime) (eq? schedule view)]
    [(today)
     (and (not (memq schedule '(inbox someday)))
          (or (and deadline (before-or-equal? deadline today))
              (and start (before-or-equal? start today))) #t)]
    [(upcoming) (and (plan-future-day p today) #t)]
    [else (invalid "Unknown planning view.")]))
(define (plan-future-day p today)
  (validate-plan! p)
  (check-day! today)
  (match-define (task-plan schedule start deadline _ _) p)
  (and (not (memq schedule '(inbox someday)))
       (let ([days (sort (filter (lambda (d) (and d (string<? today d)))
                                 (list start deadline)) string<?)])
         (and (pair? days) (car days)))))

;; Jump directly to the first occurrence strictly after both start and
;; today. The completion transaction must not walk years of missed dates.
(define (next-fixed-day start today step)
  (define elapsed (- (day-seconds today) (day-seconds start)))
  (define periods (max 1 (add1 (quotient elapsed (* step 86400)))))
  (add-days start (* periods step)))

(define (month-index date)
  (match-define (list y m _) (parts date))
  (+ (* y 12) (sub1 m)))

(define (anchored-month index anchor)
  (define y (quotient index 12))
  (define m (add1 (remainder index 12)))
  (check-day! (date-text y m (min anchor (month-days y m)))))

(define (next-monthly-day start today anchor)
  ;; Even an early completion advances at least one month from start.
  (define index (max (add1 (month-index start)) (month-index today)))
  (define candidate (anchored-month index anchor))
  (if (before-or-equal? candidate today)
      (anchored-month (add1 index) anchor)
      candidate))

(define (next-occurrence p today)
  (validate-plan! p)
  (check-day! today)
  (match-define (task-plan schedule start deadline recurrence anchor) p)
  (if (eq? recurrence 'none)
      #f
      (let* ([next (case recurrence
                     [(daily) (next-fixed-day start today 1)]
                     [(weekly) (next-fixed-day start today 7)]
                     [(monthly) (next-monthly-day start today anchor)])]
             [offset (and deadline (quotient (- (day-seconds deadline)
                                                (day-seconds start)) 86400))])
        (validate-plan! (task-plan schedule next
                                   (and offset (add-days next offset))
                                   recurrence anchor)))))

;; Caller supplies the eligible unfinished IDs; completed selections remain
;; in the existing daily set until explicitly removed. No implicit changes.
(define (daily-focus-toggle ids id eligible?)
  (cond [(member id ids) (values 'removed (remove id ids))]
        [(not eligible?) (values 'ineligible ids)]
        [(>= (length ids) 3) (values 'full ids)]
        [else (values 'added (append ids (list id)))]))

;; Non-destructive v5 projection: due_date is a deadline, never an invented
;; start; the original timestamp remains in the legacy fields. Completed
;; date is unknown and must not be invented from created_at.
(define (legacy-task-plan due-date)
  (when due-date (check-day! due-date))
  (task-plan 'anytime #f due-date 'none #f))
