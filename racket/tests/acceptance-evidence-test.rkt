#lang racket/base
(require rackunit racket/file
         "../../scripts/acceptance/fresh-evidence.rkt")

(define root (make-temporary-file "taskly-acceptance-evidence-~a" 'directory))
(dynamic-wind
 void
 (lambda ()
   (define relative "shot.png")
   (define target (build-path root relative))
   (define summary (build-path root "summary.json"))
   (define (write-file path text)
     (call-with-output-file path #:exists 'truncate/replace
       (lambda (out) (display text out))))
   (write-file target "stale screenshot")
   (write-file summary "stale success")
   (clear-evidence! target)
   (clear-evidence! summary)
   (check-false (file-exists? target))
   (check-false (file-exists? summary))
   ;; A successful process which produces no evidence cannot pass.
   (check-equal? (missing-evidence root (list relative)) (list relative))
   (clear-evidence! target)
   (write-file target "")
   (check-equal? (missing-evidence root (list relative)) (list relative))
   (write-file target "new screenshot")
   (check-equal? (missing-evidence root (list relative "missing.json"))
                 (list "missing.json"))
   (check-equal? (missing-evidence root (list relative)) '())
   (clear-evidence! target)
   (make-directory target)
   (check-exn exn:fail? (lambda () (clear-evidence! target)))
   (check-true (directory-exists? target))
   (check-equal? (missing-evidence root (list relative)) (list relative)))
 (lambda () (delete-directory/files root)))
