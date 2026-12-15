#lang racket/base

;; Experimental local-directory transport for the common revision journal.
;; A file provider transports immutable JSON files, never SQLite or its WAL.
(require json racket/file racket/path racket/list
         "errors.rkt" "sync-journal.rkt" "sync-task-revisions.rkt")
(provide prepare-sync-directory! sync-directory-publish! sync-directory-receive!)

(define max-revision-bytes (* 1024 1024))
(define (bad message) (raise-taskly 'validation 2 message))
(define (fail message) (raise-taskly 'database 4 message))
(define (occupied? p)
  (or (file-exists? p) (directory-exists? p) (link-exists? p)))
(define (check-dir! p)
  (unless (and (directory-exists? p) (not (link-exists? p)))
    (fail "Synchronization directory is missing or invalid.")))
(define (workspace-path root workspace)
  (unless (sync-id? workspace) (bad "Invalid synchronization workspace identity."))
  (define base (path->complete-path root))
  (check-dir! base)
  (build-path base (string-append "taskly-sync-v1-" workspace)))

;; Creation is explicit. A failed or missing binding never creates an
;; alternate workspace or overwrites an existing directory.
(define (prepare-sync-directory! root workspace)
  (define dir (workspace-path root workspace))
  (when (occupied? dir) (fail "Synchronization directory already exists."))
  (make-directory dir)
  dir)
(define (bound-directory root workspace)
  (define dir (workspace-path root workspace))
  (check-dir! dir)
  dir)
(define (operation-name id)
  (unless (sync-id? id) (bad "Invalid synchronization operation identity."))
  (string-append id ".json"))
(define (candidate-name? name)
  (and (= (string-length name) 37)
       (string=? (substring name 32) ".json")
       (sync-id? (substring name 0 32))))

(define (validate-revision! workspace id op)
  (unless (and (hash? op) (equal? (hash-ref op 'operation #f) id))
    (bad "Synchronization filename does not match its revision."))
  ;; A single revision may have unknown parents; the journal performs
  ;; graph validation against its complete history on import.
  (reconcile-task-revisions workspace (list op))
  op)
(define (read-revision path workspace id)
  (unless (and (file-exists? path) (not (link-exists? path))
               (not (directory-exists? path)))
    (fail "Synchronization revision file is missing or invalid."))
  (define raw
    (call-with-input-file path
      (lambda (in) (read-bytes (add1 max-revision-bytes) in))
      #:mode 'binary))
  (unless (and (bytes? raw) (<= (bytes-length raw) max-revision-bytes))
    (bad "Synchronization revision file is empty or exceeds the size limit."))
  (define op
    (with-handlers ([exn:fail? (lambda (_) (bad "Invalid synchronization revision JSON."))])
      (define in (open-input-bytes raw))
      (define value (read-json in))
      (unless (eof-object? (read-json in))
        (bad "Unexpected data after synchronization revision."))
      value))
  (validate-revision! workspace id op))

(define (verify-published! dest workspace id op)
  (unless (equal? (read-revision dest workspace id) op)
    (bad "Conflicting immutable synchronization revision file."))
  (void))
(define (publish-one! dir workspace op)
  (define id (hash-ref op 'operation))
  (validate-revision! workspace id op)
  (define dest (build-path dir (operation-name id)))
  (cond
    [(occupied? dest) (verify-published! dest workspace id op)]
    [else
     (define raw (jsexpr->bytes op))
     (when (> (bytes-length raw) max-revision-bytes)
       (bad "Synchronization revision exceeds the size limit."))
     ;; Stage in the same directory tree so publication never copies a
     ;; partially written canonical filename. Only our private staging
     ;; directory is cleaned; scanners ignore it.
     (define stage (make-temporary-file ".taskly-sync-stage-~a" 'directory dir))
     (define staged (build-path stage "revision.tmp"))
     (dynamic-wind
      void
      (lambda ()
        (call-with-output-file staged
          (lambda (out) (write-bytes raw out))
          #:mode 'binary)
        (verify-published! staged workspace id op)
        (check-dir! dir)
        ;; A concurrent exact publication is safe; any different content
        ;; is an error, never an overwrite.
        (with-handlers ([exn:fail:filesystem?
                         (lambda (e)
                           (unless (occupied? dest) (raise e))
                           (verify-published! dest workspace id op))])
          (rename-file-or-directory staged dest #f))
        (verify-published! dest workspace id op))
      (lambda () (delete-directory/files stage)))]))

;; Publishing and receiving are separate operations. Acknowledgement
;; means verified local directory publication, NOT remote receipt.
;; Earlier successful publications survive a later failure; the failed
;; operation and untouched outbox tail remain retryable.
(define (sync-directory-publish! j root)
  (define workspace (sync-journal-workspace j))
  (define dir (bound-directory root workspace))
  (for/sum ([op (in-list (sync-journal-outbox j))])
    (publish-one! dir workspace op)
    (sync-journal-ack! j (list (hash-ref op 'operation)))
    1))

;; Read the complete recognized file set before importing one atomic
;; batch. Unrelated files and private staging entries are ignored.
;; Canonical invalid files are errors, not silently skipped. Out-of-order
;; ancestors remain pending in the journal until they arrive.
(define (read-directory-revisions root workspace)
  (define dir (bound-directory root workspace))
  (define names
    (sort (filter candidate-name? (map path->string (directory-list dir))) string<?))
  (define revisions
    (for/list ([name (in-list names)])
      (read-revision (build-path dir name) workspace (substring name 0 32))))
  revisions)
(define (sync-directory-receive! j root)
  (sync-journal-import! j (read-directory-revisions root (sync-journal-workspace j))))
;; Trusted transport primitives reused by the integrated business store.
(module+ planning-transport
  (provide read-directory-revisions publish-directory-revision! max-revision-bytes)
  (define (publish-directory-revision! root workspace op)
    (publish-one! (bound-directory root workspace) workspace op)))
