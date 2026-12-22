#lang racket/base
;; Discovery only. Never open a database, create a file or write
;; metadata here. A present file is only a candidate, not proof of
;; its schema or integrity. Hosts must validate before activation.
(require racket/path
         "planning-selection-file.rkt")
(provide discover-planning-startup (struct-out planning-startup))

(struct planning-startup (mode path) #:transparent)

(define (candidate-state path present missing invalid)
  (cond [(directory-exists? path) (planning-startup invalid #f)]
        [(file-exists? path) (planning-startup present path)]
        [(link-exists? path) (planning-startup invalid #f)]
        [else (planning-startup missing path)]))

;; Without a selection record there is nothing to open: first run, or
;; the record was never written. Hosts offer explicit creation only.
(define (discover-planning-startup selection-file)
  (with-handlers ([exn:fail? (lambda (_) (planning-startup 'selection-invalid #f))])
    (define selected (read-planning-selection selection-file))
    (if selected
        ;; Missing/invalid persisted selection is a recovery state, never
        ;; permission to open another file or create a new database.
        (candidate-state selected 'selection-present 'selection-missing 'selection-invalid)
        (planning-startup 'fresh #f))))
