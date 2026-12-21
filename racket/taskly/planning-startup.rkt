#lang racket/base
;; Discovery only. Never open a database, migrate, create a file or
;; write metadata here. A present file is only a candidate, not proof
;; of its schema or integrity. Hosts must validate before activation.
(require racket/path racket/string
         "config.rkt" "paths.rkt" "planning-selection-file.rkt")
(provide discover-planning-startup (struct-out planning-startup))

(struct planning-startup (mode path) #:transparent)

(define (nonblank v)
  (and (string? v) (not (string=? (string-trim v) "")) v))

(define (candidate-state path present missing invalid)
  (cond [(directory-exists? path) (planning-startup invalid #f)]
        [(file-exists? path) (planning-startup present path)]
        [(link-exists? path) (planning-startup invalid #f)]
        [else (planning-startup missing path)]))

(define (discover-legacy)
  (with-handlers ([exn:fail? (lambda (_) (planning-startup 'legacy-invalid #f))])
    (define cfg-path (config-file-path))
    (when (or (directory-exists? cfg-path) (and (link-exists? cfg-path) (not (file-exists? cfg-path))))
      (error 'planning-startup "Invalid legacy configuration."))
    (define cfg (read-config))
    ;; Preserve both recorded spellings. A blank current key must not
    ;; suppress a nonblank legacy spelling, or imply a fresh install.
    (define remembered
      (or (nonblank (config-ref cfg "last-db-path"))
          (nonblank (config-ref cfg "last_db_path"))))
    (define path (path->complete-path (or remembered (default-database-path))))
    (candidate-state path 'legacy-present
                     (if remembered 'legacy-missing 'fresh)
                     'legacy-invalid)))

(define (discover-planning-startup selection-file)
  (with-handlers ([exn:fail? (lambda (_) (planning-startup 'selection-invalid #f))])
    (define selected (read-planning-selection selection-file))
    (if selected
        ;; Missing/invalid persisted V6 selection is a recovery state,
        ;; never permission to open an old V5 file or create a new DB.
        (candidate-state selected 'selection-present 'selection-missing 'selection-invalid)
        (discover-legacy))))
