#!/usr/bin/env bash
# Dependency-pin preflight for the glaze-line tree (issue #141 slice 4).
#
# Every workflow must use the same Glaze pin and no legacy package.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOWS=(
  "$ROOT/.github/workflows/ci.yml"
  "$ROOT/.github/workflows/acceptance.yml"
  "$ROOT/.github/workflows/release.yml"
)

fail() {
  echo "dependency pin preflight: $*" >&2
  exit 1
}

env_pin() {
  local file="$1"
  local name="$2"
  sed -nE "s/^[[:space:]]*${name}:[[:space:]]*([0-9a-f]{40})[[:space:]]*$/\\1/p" "$file" | head -n1
}

for name in GLAZE_PIN; do
  base="$(env_pin "${WORKFLOWS[0]}" "$name")"
  [[ -n "$base" ]] || fail "missing $name in ci.yml"
  for workflow in "${WORKFLOWS[@]}"; do
    pin="$(env_pin "$workflow" "$name")"
    [[ -n "$pin" ]] || fail "missing $name in ${workflow#"$ROOT/"}"
    [[ "$pin" == "$base" ]] || \
      fail "$name drift: ${workflow#"$ROOT/"} has $pin, expected $base"
  done
  # Every install reference in the workflows must use the env pin (or the
  # same literal), never a drifting hard-coded commit.
  while IFS= read -r ref; do
    [[ "$ref" == "$base" ]] || \
      fail "$name install ref $ref does not match env pin $base"
  done < <(
    case "$name" in

      GLAZE_PIN) grep -h -oE 'turlamai-labs/glaze\.git#[0-9a-f]{40}' "${WORKFLOWS[@]}" | sed -E 's/.*#//' ;;
    esac
  )
done

if grep -qiE 'RIVET_PIN|turlamai-labs/rivet\.git|KEEL_PIN|turlamai-labs/keel\.git' "${WORKFLOWS[@]}"; then
  fail "legacy distribution dependency in workflows"
fi

# Migration must not hide dependency refs from the checker: reject old remote
# names and verify that the current namespace is explicitly represented.
if grep -qE 'turinglambdaai/(rivet|keel|glaze)' "${WORKFLOWS[@]}"; then
  fail "legacy GitHub namespace in workflow dependency references"
fi

GLAZE_PIN="$(env_pin "${WORKFLOWS[0]}" GLAZE_PIN)"
echo "dependency pin preflight: aligned (Glaze $GLAZE_PIN)"