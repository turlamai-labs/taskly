#lang racket/base

;; Release-kind acceptance runner (#58 slice 1): runs the release-update
;; suite — signed-feed rejection, download cancellation, the N→N+1
;; lifecycle, data preservation, and the platform's install arm — and
;; archives evidence under .glaze/acceptance/ on success, the executable
;; record the acceptance contract requires for `release` suites.

(require json
         racket/file
         racket/path
         racket/system)

(define platform
  (case (system-type 'os)
    [(windows) "windows"]
    [(macosx) "macos"]
    [(unix) "linux"]
    [else (error 'taskly-acceptance "unsupported platform")]))

(define raco
  (or (find-executable-path "raco")
      (error 'taskly-acceptance "raco was not found")))

(unless (system* raco "test" "racket/tests/release-update-test.rkt")
  (error 'taskly-acceptance "release-update suite failed"))

;; The evidence path is the one declared in taskly-acceptance.rktd —
;; each platform's acceptance run executes on its own runner, so the
;; single path carries that run's record. It sits under .glaze/acceptance/
;; with every other suite so the CI artifact upload carries it (#222).
(define evidence-directory
  (build-path (current-directory) ".glaze" "acceptance"))
(make-directory* evidence-directory)
(call-with-output-file (build-path evidence-directory "release-update.json")
  #:exists 'truncate/replace
  (lambda (output)
    (write-json
     (hash 'platform platform
           'release-update-verified #t
           'source "raco test racket/tests/release-update-test.rkt")
     output)
    (newline output)))
