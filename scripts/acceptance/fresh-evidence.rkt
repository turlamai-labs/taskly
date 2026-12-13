#lang racket/base

;; A passing suite must produce its own nonempty regular evidence files.
;; Never delete directories or follow a symbolic link at an evidence target.
(require racket/file)
(provide clear-evidence! missing-evidence)

(define (clear-evidence! path)
  (cond
    [(or (link-exists? path) (directory-exists? path))
     (error 'taskly-acceptance "unsafe evidence target: ~a" path)]
    [(file-exists? path) (delete-file path)]
    [else (void)]))

(define (missing-evidence root paths)
  (for/list ([ev (in-list paths)]
             #:unless
             (let ([path (build-path root ev)])
               (and (not (link-exists? path))
                    (file-exists? path)
                    (> (file-size path) 0))))
    ev))
