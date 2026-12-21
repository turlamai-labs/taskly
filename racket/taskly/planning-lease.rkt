#lang racket/base
;; Candidate only. One shared private local lock root is required.
;; Never lock SQLite itself: Windows may enforce mandatory file locks.
(require racket/file racket/path "errors.rkt")
(provide acquire-planning-lease! release-planning-lease! configured-planning-lease-root)
(struct lease (port identity) #:transparent)
;; OS lock semantics differ within a process. Do not rely on reentrancy
;; behavior for two sessions in the same Racket module instance.
(define registry-lock (make-semaphore 1))
(define registry (make-hash))
(define (fail message) (raise-taskly 'database 4 message))
(define (configured-planning-lease-root)
  (define raw (getenv "TASKLY_PLANNING_LEASE_ROOT"))
  (cond [(or (not raw) (equal? raw "")) #f]
        [(and (path-string? raw) (complete-path? raw)) (string->path raw)]
        [else (fail "Planning lease root must be an absolute private local directory.")]))
(define (acquire-planning-lease! path lock-root)
  (with-handlers ([exn:fail:taskly? raise]
                  [exn:fail? (lambda (_) (fail "Planning database lease is unavailable."))])
    (unless (file-exists? path) (fail "Planning database does not exist."))
    (define identity (file-or-directory-identity path))
    (call-with-semaphore registry-lock
      (lambda ()
        (define previous (hash-ref registry identity #f))
        (when (and previous (not (port-closed? (lease-port previous))))
          (fail "Planning database is already in use in this process."))
        (define root (path->complete-path lock-root))
        (when (link-exists? root) (fail "Invalid planning lease directory."))
        (make-directory* root)
        (define marker (build-path root (format "~a.lock" identity)))
        (when (or (link-exists? marker) (directory-exists? marker))
          (fail "Invalid planning lease marker."))
        ;; Append never truncates an existing marker, even under contention.
        ;; Never unlink a marker: doing so could split ownership.
        (define port (open-output-file marker #:exists 'append))
        (with-handlers ([exn? (lambda (e) (close-output-port port) (raise e))])
          (unless (port-try-file-lock? port 'exclusive)
            (fail "Planning database is in use by another participant."))
          (unless (and (file-exists? path)
                       (equal? identity (file-or-directory-identity path)))
            (fail "Planning database changed during lease acquisition."))
          (define held (lease port identity))
          (hash-set! registry identity held)
          held)))))
(define (release-planning-lease! held)
  (call-with-semaphore registry-lock
    (lambda ()
      ;; Close releases the OS lock. A repeated release cannot remove a
      ;; subsequently acquired lease from the registry.
      (unless (port-closed? (lease-port held))
        (close-output-port (lease-port held)))
      (when (eq? (hash-ref registry (lease-identity held) #f) held)
        (hash-remove! registry (lease-identity held))))))
