#!/usr/bin/env bash
# Generate the Ed25519 keypair used to sign update manifests
# (contract: shared/spec/UPDATE.md).
#
#   scripts/update-keys.sh [private-key-path]
#
# Default private key location: ~/.taskly/update-signing-key.pem — OUTSIDE
# the repository. Generate an Ed25519 PEM using Glaze's signing helper.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEY_PATH="${1:-$HOME/.taskly/update-signing-key.pem}"
KEY_ID="$(sed -n 's/^(define update-key-id "\([^"]*\)".*/\1/p' "$ROOT/racket/taskly/updater.rkt")"
[[ "$KEY_ID" =~ ^[A-Za-z0-9._-]+$ ]] || {
  echo "error: could not read a valid update-key-id from racket/taskly/updater.rkt" >&2
  exit 1
}

exec racket "$ROOT/scripts/generate-update-key.rkt" "$KEY_PATH" "$KEY_ID"
