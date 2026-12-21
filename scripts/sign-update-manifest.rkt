#lang racket/base
(require racket/cmdline racket/file racket/path racket/string racket/list
         (only-in glaze/managed-update update-artifact update-manifest
                  sha256-file/hex read-ed25519-private-key write-signed-manifest
                  manifest->payload-bytes payload-bytes->manifest rfc3339-now))
(define app #f)
(define version #f)
(define build #f)
(define channel #f)
(define base-url #f)
(define key-id #f)
(define private-key #f)
(define output #f)
(define artifacts '())
(define rollback? #f)
(command-line
 #:once-each
 [("--application-id") v "Application identity" (set! app v)]
 [("--version") v "Release version" (set! version v)]
 [("--build") v "Build number" (set! build (string->number v))]
 [("--channel") v "Release channel" (set! channel (string->symbol v))]
 [("--base-url") v "Release asset URL" (set! base-url v)]
 [("--key-id") v "Signing key identity" (set! key-id v)]
 [("--private-key") v "DER private key" (set! private-key v)]
 [("--output") v "Manifest path" (set! output v)]
 [("--rollback-allowed") "Permit rollback" (set! rollback? #t)]
 #:multi
 [("--artifact") spec "platform:architecture:installer:path"
  (set! artifacts (cons spec artifacts))]
 #:args () (void))
(unless (and app version (exact-positive-integer? build) channel base-url key-id private-key output (pair? artifacts))
  (error 'sign-update-manifest "missing release metadata"))
(define entries
  (for/list ([spec (in-list (reverse artifacts))])
    (define parts (regexp-match #px"^([^:]+):([^:]+):([^:]+):(.+)$" spec))
    (unless parts (error 'sign-update-manifest "invalid artifact spec: ~a" spec))
    (define path (list-ref parts 4))
    (unless (file-exists? path) (error 'sign-update-manifest "missing artifact: ~a" path))
    (update-artifact (string->symbol (list-ref parts 1))
                     (string->symbol (list-ref parts 2))
                     (string-append (string-trim base-url "/" #:right? #t) "/" (path->string (file-name-from-path path)))
                     (sha256-file/hex path) (file-size path)
                     (string->symbol (list-ref parts 3)) '() #f)))
(define manifest (update-manifest app version build channel (rfc3339-now) "0.0.0" #f rollback? 100 entries))
(payload-bytes->manifest (manifest->payload-bytes manifest))
(define key (read-ed25519-private-key private-key))
(define temporary (make-temporary-file "taskly-manifest-~a" #f (or (path-only (path->complete-path output)) (current-directory))))
(dynamic-wind void
  (lambda ()
    (call-with-output-file temporary #:exists 'truncate
      (lambda (port) (write-signed-manifest manifest key key-id port)))
    (rename-file-or-directory temporary output #t))
  (lambda () (when (file-exists? temporary) (delete-file temporary))))
