#lang racket/base
;; Discovery only. Never open a database, create a file or write
;; metadata here. A present file is only a candidate, not proof of
;; its schema or integrity. Hosts must validate before activation.
(require racket/path racket/string
         "config.rkt" "paths.rkt"
         "planning-selection-file.rkt")
(provide discover-planning-startup (struct-out planning-startup))

(struct planning-startup (mode path) #:transparent)

(define (nonblank v)
  (and (string? v) (not (string=? (string-trim v) "")) v))
;; 0.1–0.3 wrote the path unquoted; tolerate a quoted value too.
(define (remembered-path v)
  (and v (regexp-replace #px"^\"(.*)\"$" (string-trim v) "\\1")))

(define (candidate-state path present missing invalid)
  (cond [(directory-exists? path) (planning-startup invalid #f)]
        [(file-exists? path) (planning-startup present path)]
        [(link-exists? path) (planning-startup invalid #f)]
        [else (planning-startup missing path)]))

;; Databases written by Taskly 0.1–0.3: the path remembered in config.ini
;; or the old default location. Presence only suggests an upgrade into a
;; separate copy; the host validates the file and the user confirms.
(define (discover-previous)
  (with-handlers ([exn:fail? (lambda (_) (planning-startup 'legacy-invalid #f))])
    (define cfg-path (config-file-path))
    (when (or (directory-exists? cfg-path)
              (and (link-exists? cfg-path) (not (file-exists? cfg-path))))
      (error 'planning-startup "Invalid previous configuration."))
    (define cfg (read-config))
    ;; Both recorded spellings are preserved. A blank current key must
    ;; not suppress a nonblank older spelling, or imply a fresh install.
    (define remembered
      (let ([v (or (nonblank (config-ref cfg "last-db-path"))
                   (nonblank (config-ref cfg "last_db_path")))])
        (and v (remembered-path v))))
    (define path (path->complete-path (or remembered (default-database-path))))
    (candidate-state path 'legacy-present
                     (if remembered 'legacy-missing 'fresh)
                     'legacy-invalid)))

;; Without a selection record there is nothing to open: first run, an
;; earlier 0.1–0.3 installation, or a record that was never written.
;; Hosts offer explicit creation or an upgrade copy only.
(define (discover-planning-startup selection-file)
  (with-handlers ([exn:fail? (lambda (_) (planning-startup 'selection-invalid #f))])
    (define selected (read-planning-selection selection-file))
    (if selected
        ;; Missing/invalid persisted selection is a recovery state, never
        ;; permission to open another file or create a new database.
        (candidate-state selected 'selection-present 'selection-missing 'selection-invalid)
        (discover-previous))))
