#lang info

(define collection 'multi)
;; Native Racket business core with shared Glaze update lifecycle.
(define deps '("base"
               "db-lib"
               "net-lib"
               "glaze"))
(define build-deps '("rackunit-lib"))
(define pkg-desc "Taskly shared Racket application core")
(define version "0.3.0")
(define pkg-authors '("turlamai"))
