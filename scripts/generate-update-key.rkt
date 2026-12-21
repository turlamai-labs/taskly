#lang racket/base
(require racket/file racket/path racket/system net/base64
         (only-in glaze/signing signing-keygen openssl-path))
(define args (current-command-line-arguments))
(unless (= (vector-length args) 2) (error 'generate-update-key "expected private PEM path and key id"))
(define private (path->complete-path (vector-ref args 0)))
(define public (path-replace-extension private #".pub.pem"))
(when (or (file-exists? private) (file-exists? public))
  (error 'generate-update-key "refusing to overwrite an existing keypair"))
(make-parent-directory* private)
(define-values (_private _public) (signing-keygen #:private-key private #:public-key public))
(file-or-directory-permissions private #o600)
(define der (make-temporary-file "taskly-public-~a.der"))
(dynamic-wind void
  (lambda ()
    (unless (system* (openssl-path) "pkey" "-pubin" "-in" public "-outform" "DER" "-out" der)
      (error 'generate-update-key "public key conversion failed"))
    (printf "Key id: ~a\nPrivate PEM: ~a\nPublic PEM: ~a\nSPKI base64: ~a\n" (vector-ref args 1) private public
            (bytes->string/utf-8 (base64-encode (file->bytes der) #""))))
  (lambda () (delete-file der)))
