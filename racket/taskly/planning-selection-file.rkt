#lang racket/base
;; Private host-owned selection metadata, never a database or app config.
(require json racket/file racket/path "errors.rkt")
(provide read-planning-selection write-planning-selection!)
(define (fail msg) (raise-taskly 'validation 2 msg))
(define (read-planning-selection file)
  (when (or (link-exists? file) (directory-exists? file))
    (fail "Invalid planning selection file."))
  (cond
    [(not (file-exists? file)) #f]
    [else
     (when (> (file-size file) (* 128 1024))
       (fail "Planning selection file is too large."))
     (define data
       (with-handlers ([exn:fail? (lambda (_) (fail "Invalid planning selection JSON."))])
         (call-with-input-file file
           (lambda (in)
             (define value (read-json in))
             (unless (eof-object? (read-json in))
               (fail "Unexpected data after planning selection."))
             value))))
     (unless (and (hash? data) (= (hash-count data) 3)
                  (equal? (hash-ref data 'format #f) "taskly-planning-selection")
                  (equal? (hash-ref data 'version #f) 1)
                  (string? (hash-ref data 'path #f))
                  (path-string? (hash-ref data 'path #f))
                  (complete-path? (hash-ref data 'path #f)))
       (fail "Invalid planning selection format."))
     (string->path (hash-ref data 'path))]))

(define (write-planning-selection! file target)
  (define dest (path->complete-path file))
  (define db-path (path->complete-path target))
  ;; Refuse to replace arbitrary files, including the selected database.
  (define existing (read-planning-selection dest))
  (when (or (equal? dest db-path)
            (and (file-exists? dest)
                 (equal? (file-or-directory-identity dest)
                         (file-or-directory-identity db-path))))
    (fail "Selection metadata cannot replace a database."))
  (define parent (path-only dest))
  (unless (and parent (directory-exists? parent))
    (fail "Planning selection directory does not exist."))
  (define stage (make-temporary-file ".taskly-selection-~a" 'directory parent))
  (define staged (build-path stage "selection.json"))
  (dynamic-wind
   void
   (lambda ()
     (call-with-output-file staged
       (lambda (out)
         (write-json (hasheq 'format "taskly-planning-selection" 'version 1
                             'path (path->string db-path)) out)
         (newline out)))
     (unless (equal? (read-planning-selection staged) db-path)
       (fail "Could not verify planning selection."))
     (unless (equal? (read-planning-selection dest) existing)
       (fail "Planning selection changed during publication."))
     (rename-file-or-directory staged dest (and existing #t)))
   (lambda () (delete-directory/files stage))))
