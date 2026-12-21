#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
TAG="${1:-}"

fail() {
  echo "release preflight: $*" >&2
  exit 1
}

[[ -n "$VERSION" ]] || fail "VERSION is empty"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$ ]] || \
  fail "VERSION '$VERSION' is not a supported semantic version"

if [[ -n "$TAG" ]]; then
  TAG_VERSION="${TAG#v}"
  [[ "$TAG_VERSION" == "$VERSION" ]] || \
    fail "tag '$TAG' does not match VERSION '$VERSION'"
  # Release tags must be annotated — lightweight tags have slipped in
  # (v0.1.0, v0.1.4, v0.2.0) and the family convention requires the tag
  # message to travel with the ref. CI checkouts may not carry the tag
  # object (actions/checkout hands back a detached commit), so fetch the
  # real ref explicitly first; locally this is a no-op.
  git -C "$ROOT" fetch -q --no-tags --force origin "refs/tags/$TAG:refs/tags/$TAG" 2>/dev/null || true
  [[ "$(git -C "$ROOT" cat-file -t "$TAG" 2>/dev/null)" == "tag" ]] || \
    fail "tag '$TAG' is lightweight — release tags must be annotated (git tag -a)"
fi

# The product manifest carries the product version on this tree.
PRODUCT_RKTD_VERSION="$(grep -o '"[0-9]*\.[0-9]*\.[0-9]*"' "$ROOT/product.rktd" | head -n1 | tr -d '"')"
[[ "$PRODUCT_RKTD_VERSION" == "$VERSION" ]] || \
  fail "product.rktd version '$PRODUCT_RKTD_VERSION' does not match VERSION '$VERSION'"

# The release identity lives in the leaf version module (updater.rkt and
# the CLI both consume it from there).
grep -qF "(define app-version \"$VERSION\")" "$ROOT/racket/taskly/version.rkt" || \
  fail "racket/taskly/version.rkt app-version does not match VERSION '$VERSION'"

# The Racket package metadata carries the same identity (it drifted to
# 0.1.0 while the tree released 0.1.1–0.2.0 unnoticed).
grep -qF "(define version \"$VERSION\")" "$ROOT/racket/info.rkt" || \
  fail "racket/info.rkt version does not match VERSION '$VERSION'"

# The release notes are part of the release, not an afterthought: the
# publish job aborts without a matching section after all three platform
# builds have run. Catch it in the cheap preflight instead.
grep -qF "## [$VERSION]" "$ROOT/CHANGELOG.md" || \
  fail "CHANGELOG.md has no '## [$VERSION]' release section"

# The app manifest build number travels in the update manifest beside the
# version; a stale build silently weakens version ordering.
PRODUCT_RKTD_BUILD="$(sed -nE 's/.*\(build \. ([0-9]+)\).*/\1/p' "$ROOT/product.rktd" | head -n1)"
APP_BUILD="$(sed -nE 's/^\(define app-build ([0-9]+)\).*/\1/p' "$ROOT/racket/taskly/version.rkt" | head -n1)"
[[ -n "$PRODUCT_RKTD_BUILD" && "$PRODUCT_RKTD_BUILD" == "$APP_BUILD" ]] || \
  fail "product.rktd build '${PRODUCT_RKTD_BUILD:-missing}' does not match app-build '${APP_BUILD:-missing}'"

# The web app package carries the same release identity (glaze build stamps
# --version from it in CI; a drift would ship a mislabelled bundle).
PYBIN=python3
"$PYBIN" -c 'pass' >/dev/null 2>&1 || PYBIN=python
NODE_VERSION="$("$PYBIN" -c "import json,sys;print(json.load(open(sys.argv[1],encoding='utf-8'))['version'])" "$ROOT/package.json" 2>/dev/null || true)"
[[ "$NODE_VERSION" == "$VERSION" ]] || \
  fail "package.json version '${NODE_VERSION:-missing}' does not match VERSION '$VERSION'"

# Keep the signing key identity aligned across the backend and the documented
# manifest contract. The manifest generator reads the backend key id, so a
# mismatch here would make a correctly signed release unusable.
BACKEND_KEY_ID="$(sed -n 's/^(define update-key-id "\([^"]*\)".*/\1/p' "$ROOT/racket/taskly/updater.rkt")"
SPEC_KEY_ID="$(grep -oE '"key_id": "[^"]+"' "$ROOT/shared/spec/UPDATE.md" | head -n1 | cut -d '"' -f4 || true)"
[[ -n "$BACKEND_KEY_ID" && "$BACKEND_KEY_ID" == "$SPEC_KEY_ID" ]] || \
  fail "update key id differs between backend and shared UPDATE contract"

echo "release preflight: version $VERSION and update key identity are aligned"
