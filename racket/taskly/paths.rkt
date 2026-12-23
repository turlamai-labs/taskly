#lang racket/base

(require racket/path)

(provide current-taskly-home
         taskly-home
         taskly-directory
         default-database-path
         config-file-path
         product-planning-selection-file
         product-planning-selection-present?
         product-planning-lease-root)

;; #f means use the real process environment. Tests may parameterize this to a
;; temporary directory without mutating HOME/USERPROFILE.
(define current-taskly-home (make-parameter #f))

(define (taskly-home)
  (or (current-taskly-home)
      (let* ([windows? (eq? (system-type 'os) 'windows)]
             [preferred (and windows? (getenv "USERPROFILE"))]
             [fallback (getenv "HOME")])
        (cond
          [(and preferred (not (string=? preferred ""))) (string->path preferred)]
          [(and fallback (not (string=? fallback ""))) (string->path fallback)]
          [else (find-system-path 'home-dir)]))))

(define (taskly-directory)
  (build-path (taskly-home) ".taskly"))

;; Location used by Taskly 0.1–0.2 when no database was chosen. Only
;; startup discovery reads it, to offer an upgrade copy.
(define (default-database-path)
  (build-path (taskly-directory) "tasks.db"))

(define (config-file-path)
  (build-path (taskly-directory) "config.ini"))

;; One canonical product coordination location for every participating
;; desktop and CLI process under the same user application home.
(define (product-planning-selection-file)
  (build-path (path->complete-path (taskly-directory)) "planning-selection.json"))

(define (product-planning-selection-present?)
  (define path (product-planning-selection-file))
  ;; Even damaged metadata must prevent implicit access to the old DB.
  (or (file-exists? path) (directory-exists? path) (link-exists? path)))

(define (product-planning-lease-root)
  (define dir (path->complete-path (taskly-directory)))
  (when (link-exists? dir)
    (error 'taskly "Invalid product data directory."))
  (build-path dir "planning-locks"))
